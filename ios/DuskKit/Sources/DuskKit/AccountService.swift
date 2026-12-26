import Foundation

/// A sign-in in progress: the code to type, or what went wrong with it.
public struct SignInProgress: Sendable, Equatable {
    /// Shown while this device waits for the code to be entered.
    public let code: DeviceCode?
    /// Why the last attempt ended, if it ended badly. Cleared by the next.
    public let error: String?

    public static let idle = SignInProgress(code: nil, error: nil)
}

/// This device's sign-in, and the only thing allowed to touch it.
///
/// Owns the Keychain blob and never lets it out: ``state`` is what a screen
/// binds to and has no token and no key in it. Everything that needs the
/// sign-in — reading the account's machine list, pairing with a host —
/// happens in here, and hands back only what is safe to show.
///
/// An actor because the bridge below it blocks: the `await` at every call
/// site is the reminder that none of this is main-thread work.
public actor Account {
    /// How old the machine list may get before it is read again.
    ///
    /// The list is read from GitHub each time, so this is a rate limit as
    /// much as a freshness rule: five minutes is twelve reads an hour
    /// against a limit of five thousand, and it is quick enough that a
    /// machine which joined the account turns up without a relaunch.
    public static let listMaxAge: TimeInterval = 5 * 60

    /// How soon a read that failed is tried again. Sooner than a good one
    /// ages, because until it works nothing here is known to be yours and
    /// nothing pairs; not so soon that being offline is a stream of tries.
    static let retryListAfter: TimeInterval = 30

    private let dusk: Dusk
    private let store: any AccountStoring
    private let deviceName: String
    /// Now, injectable so a test can age the list without sleeping.
    private let now: @Sendable () -> Date

    /// The Keychain blob, once read. Private to this actor, and the reason
    /// every call that needs the sign-in is a method on it.
    private var stored: String?
    private var storedRead = false
    /// The Keychain would not say. Not the same as "no sign-in": nothing
    /// here may sign in over it, because that would mint a replacement
    /// identity for a device that may already have one.
    private var unreadable: String?

    private var cached: AccountState = .signedOut
    private var lastRead: Date?
    private var progress: SignInProgress = .idle
    private var waiting: Task<Void, Never>?

    public init(
        dusk: Dusk = Dusk(),
        store: any AccountStoring = KeychainAccountStore(),
        deviceName: String,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dusk = dusk
        self.store = store
        self.deviceName = deviceName
        self.now = now
    }

    // ------------------------------------------------------------- reading

    /// What the account knows, as last read.
    public var state: AccountState {
        cached
    }

    public var signIn: SignInProgress {
        progress
    }

    /// When the machine list was last asked for, whether or not that
    /// worked. Internal: a test ages the list rather than waiting out five
    /// real minutes.
    var lastReadForTests: Date? { lastRead }

    /// Whether this build can sign in at all.
    public func isAvailable() async -> Bool {
        (try? await dusk.signInAvailable()) ?? false
    }

    /// Read the account's machine list, at most every ``listMaxAge``.
    ///
    /// Returns what it knows either way, so a caller can ask on every tick
    /// and only pay for a GitHub read when one is due.
    @discardableResult
    public func refresh(force: Bool = false) async -> AccountState {
        let due = force || lastRead.map { now().timeIntervalSince($0) >= Self.listMaxAge } ?? true
        guard due else { return cached }
        // Stamped before the read, not after: a read that fails must not be
        // tried again on the very next tick.
        lastRead = now()

        let held: String?
        do {
            held = try currentStored()
        } catch {
            // A Keychain that will not answer is said out loud, and nothing
            // acts as though this device were signed out.
            cached = AccountState(
                available: await isAvailable(), user: nil, machines: [], expired: nil,
                unreadable: Self.describe(keychain: error), machine: nil)
            return cached
        }
        guard held != nil else {
            cached = AccountState(
                available: await isAvailable(), user: nil, machines: [], expired: nil,
                unreadable: nil, machine: nil)
            return cached
        }

        do {
            let read = try await dusk.accountMachines(stored: held)
            // A sign-in from before sealing mints a key to receive with on
            // its first load. Keeping it matters: a device that minted one
            // and forgot it publishes a different public key every launch
            // and can never open a box addressed to any of them.
            if let fresh = read.stored, fresh != held {
                keep(fresh)
            }
            cached = AccountState(
                available: await isAvailable(), user: read.user, machines: read.machines,
                expired: read.expired, unreadable: nil, machine: read.machine)
        } catch {
            lastRead = now().addingTimeInterval(Self.retryListAfter - Self.listMaxAge)
            // The list could not be read. The sign-in is still whatever it
            // was, so the screen keeps saying who is signed in — an empty
            // list here would read as "none of these are yours".
            cached = AccountState(
                available: await isAvailable(), user: cached.user, machines: cached.machines,
                expired: cached.expired ?? Self.describe(error), unreadable: nil,
                machine: cached.machine)
        }
        return cached
    }

    /// The ids of the machines on the account, as last read.
    ///
    /// Empty before the first read, which a caller must treat as "not known
    /// yet" rather than as "you own nothing" — claiming nothing is yours
    /// would send every pairing back to the PIN.
    public func machineIDs() -> Set<String> {
        Set(cached.machines.map(\.id))
    }

    // ----------------------------------------------------------- signing in

    /// Start signing in. Returns the code to show; the rest happens in the
    /// background, and ``signIn`` says how it ended.
    public func begin() async throws -> DeviceCode {
        waiting?.cancel()
        progress = .idle
        let code = try await dusk.beginSignIn()
        progress = SignInProgress(code: code, error: nil)
        waiting = Task { [weak self] in
            await self?.wait(for: code)
        }
        return code
    }

    /// Stop waiting for a code that was shown and not entered.
    public func cancel() {
        waiting?.cancel()
        waiting = nil
        progress = .idle
    }

    private func wait(for code: DeviceCode) async {
        var interval = max(code.interval, 5)
        let deadline = now().addingTimeInterval(TimeInterval(code.expiresIn))
        while !Task.isCancelled && now() < deadline {
            try? await Task.sleep(for: .seconds(interval))
            if Task.isCancelled { return }
            do {
                switch try await dusk.pollSignIn(code) {
                case .pending:
                    continue
                // GitHub's rule, not a suggestion: five seconds more each
                // time it asks.
                case .slowDown:
                    interval += 5
                case .token(let token):
                    try await finish(token)
                    return
                }
            } catch {
                finished(with: Self.describe(error))
                return
            }
        }
        if !Task.isCancelled {
            finished(with: "The code expired before it was entered. Try again.")
        }
    }

    private func finish(_ token: String) async throws {
        // The existing blob goes in, so signing in again as the same person
        // keeps this device's machine id and replaces its entry on the
        // account rather than leaving a stale one beside it.
        let held = try currentStored()
        let signedIn = try await dusk.finishSignIn(
            stored: held, token: token, deviceName: deviceName)
        keep(signedIn.stored)
        progress = .idle
        waiting = nil
        await refresh(force: true)
    }

    private func finished(with error: String) {
        progress = SignInProgress(code: nil, error: error)
        waiting = nil
    }

    /// Forget the sign-in here and take this device off the account's list,
    /// so the other machines stop trusting it.
    ///
    /// The Keychain is cleared whatever GitHub said: a device signing out
    /// with no network should still sign out. Its entry then stays on the
    /// list until it is removed by hand, which is the lesser wrong.
    public func signOut() async {
        cancel()
        let held = try? currentStored()
        if held != nil {
            try? await dusk.signOutOfAccount(stored: held)
        }
        try? store.clear()
        stored = nil
        storedRead = true
        unreadable = nil
        cached = AccountState(
            available: await isAvailable(), user: nil, machines: [], expired: nil,
            unreadable: nil, machine: nil)
        lastRead = nil
    }

    // ------------------------------------------------------------- pairing

    /// Pair with one of your own machines, with nobody pressing anything.
    ///
    /// By certificate first; if that machine will not — one that cannot read
    /// its own certificate says so outright — by handing its Dusk a PIN it
    /// enters itself. Both are silent, and the second is what the desktop
    /// has always done. Only ever called for a machine on the account: the
    /// PIN half would otherwise put a prompt in front of a stranger.
    ///
    /// `skipCertificate` goes straight to the second, for a machine that has
    /// already accepted the certificate and then not kept it.
    ///
    /// Throws ``DuskError/usePin(_:)`` when neither worked and the person
    /// has to type a PIN after all.
    ///
    /// `nonisolated`, and the blocking call runs detached, because this can
    /// take the better part of a minute: holding the actor would stop the
    /// machine list being read and every other pairing behind it.
    public nonisolated func pairQuietly(
        address: String, hostUniqueID: String, identity: Identity,
        skipCertificate: Bool = false
    ) async throws -> PairedByCertificate {
        guard let held = try await signInForPairing() else {
            throw DuskError.usePin("This device is not signed in, so pairing needs a PIN.")
        }
        let name = deviceName
        do {
            if skipCertificate {
                throw DuskError.usePin("it took one before and did not keep it")
            }
            return try await offTheActor {
                try self.dusk.pairByCertificate(
                    stored: held, address: address, hostUniqueID: hostUniqueID,
                    certPem: identity.certPem, deviceName: name)
            }
        } catch DuskError.usePin(let why) {
            // The machine is one of yours and said no to a certificate. The
            // desktop's answer is to hand it a PIN rather than hand one to a
            // person, so that is tried before anyone is bothered.
            do {
                let paired = try await offTheActor {
                    try self.dusk.pairByCarriedPin(
                        stored: held, address: address, identity: identity, deviceName: name)
                }
                print("dusk: a machine would not pair by certificate (\(why)); handed it a PIN")
                return PairedByCertificate(
                    serverCertPem: paired.serverCertPem, uniqueID: hostUniqueID, ready: true)
            } catch {
                // Both quiet ways are spent, so this is a PIN for a person
                // — which is a slower thing to try again than a pairing
                // that merely went wrong. The host's own words are kept,
                // because they are what the card will show.
                throw DuskError.usePin(Self.describe(error))
            }
        }
    }

    /// The stored sign-in, for a pairing about to run off the actor.
    ///
    /// Isolated and quick, so the long part can be nonisolated: this is the
    /// only piece of a pairing that touches the actor's state.
    private func signInForPairing() throws -> String? {
        try currentStored()
    }

    /// Run a blocking bridge call where it cannot hold anything up.
    ///
    /// Detached rather than inline: the bridge blocks the thread it is on,
    /// and the threads worth keeping free are this actor's and the main one.
    private nonisolated func offTheActor<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .utility) { try work() }.value
    }

    // ------------------------------------------------------------ the blob

    /// The stored sign-in, read once and kept for the run.
    ///
    /// Read once because a Keychain read is not free and, on other Apple
    /// platforms, can put a prompt on screen. A read that *failed* is not
    /// remembered as an answer: one refusal must not strand the whole run.
    private func currentStored() throws -> String? {
        if storedRead { return stored }
        do {
            stored = try store.load()
            storedRead = true
            unreadable = nil
            return stored
        } catch {
            unreadable = Self.describe(keychain: error)
            throw error
        }
    }

    private func keep(_ blob: String) {
        stored = blob
        storedRead = true
        unreadable = nil
        // A sign-in that cannot be kept is a device that is a stranger again
        // at the next launch. Worth a line; not worth refusing the sign-in,
        // which still works for as long as the app is open.
        do {
            try store.save(blob)
        } catch {
            print("dusk: could not keep this device's sign-in in the Keychain")
        }
    }

    // -------------------------------------------------------------- wording

    /// What to show. Never the underlying error for a Keychain failure: an
    /// `OSStatus` means nothing to anyone reading it.
    static func describe(keychain error: any Error) -> String {
        "Dusk could not check whether this device is signed in. Unlock the device and try again."
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case DuskError.failed(let why): return why
        case DuskError.usePin(let why): return why
        case DuskError.rejectedArguments: return "Dusk could not use those details."
        case DuskError.undecodable: return "Dusk could not read a reply from GitHub."
        default: return "Something went wrong signing in. Try again."
        }
    }
}
