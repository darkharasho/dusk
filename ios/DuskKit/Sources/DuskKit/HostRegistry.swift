import Foundation

/// A machine as a card would show it.
///
/// One per *machine*, not per address: a host reachable over Wi-Fi and a VPN
/// advertises twice, and two cards for one tower is the bug this type exists
/// to prevent. `uniqueID` is Sunshine's own key and is what collapses them.
public struct Machine: Identifiable, Sendable, Equatable {
    /// Sunshine's `uniqueid` once the host has answered; until then the
    /// address, so a machine still has a stable identity while it is being
    /// probed for the first time.
    public var id: String { uniqueID ?? address }

    public let address: String
    public var uniqueID: String?
    /// What the machine calls itself, preferring what it said over what
    /// Bonjour advertised — Bonjour names are frequently stale.
    public var name: String
    public var reachability: Reachability
    public var pairing: Host.Pairing
    public var activity: Host.Activity
    public var details: Host.Details?
    /// Whether this device has paired with this machine before.
    ///
    /// Read from the stored list once the machine has said who it is, which
    /// is why it cannot precede the *first* probe: the key is Sunshine's
    /// `uniqueid` and that only arrives with an answer. What it saves is the
    /// TLS round trip — a plain probe reports pairing as `unknown`, and a
    /// grid that showed every machine as unpaired until the TLS probe landed
    /// would read as broken.
    ///
    /// Deliberately *not* folded into `pairing`. Only the host can say
    /// whether it still trusts this certificate, and it may have forgotten
    /// it; this is what the device remembers, which is a different claim.
    public var pairedBefore: Bool = false

    /// This machine's id on its own account, once it has been asked.
    ///
    /// The join between the account's machine list, which is keyed by id,
    /// and what is advertising on this network. A name will not join them: a
    /// Mac can be one thing on the account and another over Bonjour.
    public var machineID: String?
    /// On the owner's account, so it pairs with no PIN.
    ///
    /// Decided again from the list on every sweep rather than kept from the
    /// one answer: at launch a machine can say who it is before the list has
    /// been read, and a machine filed under "other" because of that timing
    /// would stay there until the app was relaunched.
    public var mine: Bool = false
    /// A pairing with no PIN is under way. Quiet by design — nobody has to
    /// do anything, and the card says so rather than offering a button.
    public var isPairing: Bool = false

    public enum Reachability: Sendable, Equatable {
        case online(rttMs: UInt32)
        case offline(why: String)
        /// Found, not yet asked.
        case unknown
    }

    public var isOnline: Bool {
        if case .online = reachability { return true }
        return false
    }
}

/// Everything the grid shows, kept current.
///
/// Browses for hosts, resolves each to an address, and probes it — over TLS
/// when there is an identity, which is the only way to know whether a host
/// is paired.
///
/// `@MainActor` because this is view state: SwiftUI observes `machines`, and
/// anything mutating it from elsewhere is a data race the compiler should
/// catch. The blocking work happens inside `Dusk`, which is its own actor.
@MainActor
@Observable
public final class HostRegistry {
    public private(set) var machines: [Machine] = []
    /// True while a browse is in flight and nothing has answered yet, so the
    /// view can say "looking" rather than "no machines".
    public private(set) var isSearching = false

    private let dusk: Dusk
    private let browser: HostBrowser
    private let identity: Identity?
    private let known: PairedHosts?
    private let account: Account?
    private var pollTask: Task<Void, Never>?

    /// When each address was last asked which machine it is, so a host with
    /// no Dusk is not asked again every two seconds for an answer it does
    /// not have.
    private var askedWhoTheyAre: [String: Date] = [:]
    /// How a pairing with no PIN went, by machine, so one that will not
    /// happen is not attempted on every sweep. The whole point of pairing
    /// without a PIN is that nobody notices; a loop of refusals against a
    /// machine on someone else's account is the opposite.
    private var pairings: [String: PairingAttempt] = [:]

    enum PairingAttempt: Equatable {
        case trying
        /// It worked, or the host has already recorded it.
        case done
        /// It would not pair without a PIN this time. The card offers the PIN,
        /// and it is asked again much later: the bridge says the same thing
        /// for a dropped connection, a host still reading the account's list
        /// and a host with no Dusk, and the first two pass on their own.
        case usePin(at: Date)
        /// Something went wrong that might not next time — the host went
        /// away mid-exchange. Tried again once it is this old.
        case failed(at: Date)
    }

    /// How long a pairing that failed for a reason that may pass is left
    /// alone. Long enough that a host rebooting is not hammered, short
    /// enough that someone watching the grid sees it pair.
    static let retryAfter: TimeInterval = 60
    /// How long one that asked for a PIN is left alone. Only machines on the
    /// owner's own account get here, so this is never a stranger's machine
    /// being pestered, and at this pace it is not a loop either.
    static let askForPinAgainAfter: TimeInterval = 5 * 60
    /// How long before a machine that would not say which one it is gets
    /// asked again.
    static let askAgainAfter: TimeInterval = 60

    /// `identity` nil means plain probes only: hosts will report their
    /// pairing as `.unknown`, because Sunshine tells everyone the same thing
    /// over plain HTTP.
    /// `account` nil means every pairing needs a PIN, which is what a
    /// device that is not signed in gets.
    public init(
        dusk: Dusk = Dusk(),
        browser: HostBrowser = HostBrowser(),
        identity: Identity?,
        known: PairedHosts? = nil,
        account: Account? = nil
    ) {
        self.dusk = dusk
        self.browser = browser
        self.identity = identity
        self.known = known
        self.account = account
    }

    /// The owner's machines, and then everything else on this network.
    ///
    /// Two lists rather than one flag, because that is how they are shown:
    /// yours first, and the rest under a heading of their own. Grouping only
    /// once something is known to be yours — signed out, or before the list
    /// has been read, Dusk cannot tell whose is whose, and a "Your machines"
    /// heading over an empty list with your machines below it would be a lie.
    public var mine: [Machine] { machines.filter(\.mine) }
    public var others: [Machine] { machines.filter { !$0.mine } }

    /// Browse, and keep probing whatever is found until cancelled.
    public func start(every interval: Duration = .seconds(5)) {
        guard pollTask == nil else { return }
        isSearching = true

        pollTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.watchForHosts() }
                group.addTask { await self.pollForever(every: interval) }
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        Task { await browser.stop() }
    }

    /// Add a machine by address, for a host mDNS cannot reach.
    ///
    /// Multicast rarely survives a VPN hop, so this is a peer of discovery
    /// rather than a fallback — the same conclusion the desktop reached.
    public func add(address: String, name: String? = nil) {
        guard !machines.contains(where: { $0.address == address }) else { return }
        machines.append(
            Machine(
                address: address, uniqueID: nil, name: name ?? address,
                reachability: .unknown, pairing: .unknown, activity: .unknown, details: nil))
    }

    // ------------------------------------------------------------ browsing

    private func watchForHosts() async {
        for await found in await browser.hosts() {
            for host in found {
                guard let address = await browser.resolve(host) else { continue }
                // Resolve gives an address; the probe gives the real name, so
                // Bonjour's is only a placeholder until the host answers.
                add(address: address, name: host.name)
            }
            if !found.isEmpty { isSearching = false }
        }
    }

    // ------------------------------------------------------------- probing

    private func pollForever(every interval: Duration) async {
        while !Task.isCancelled {
            await probeAll()
            isSearching = false
            await followTheAccount()
            await askWhoTheyAre()
            await pairWithYourOwn()
            try? await Task.sleep(for: interval)
        }
    }

    // ------------------------------------------------------------ the account

    /// Take the account's machine list into the grid.
    ///
    /// Two things come of it: the addresses a machine published, which is
    /// how one reached over a VPN is found at all, and which cards are
    /// yours. The read itself is rate-limited inside ``Account``, so this
    /// can be called on every sweep.
    private func followTheAccount() async {
        guard let account else { return }
        let state = await account.refresh()
        guard state.isSignedIn else {
            // Signed out, nothing is claimed as yours. Not the same as a
            // list that has not been read yet, which leaves them as they are.
            for i in machines.indices { machines[i].mine = false }
            return
        }
        let ids = Set(state.machines.map(\.id))
        guard !ids.isEmpty else { return }
        claim(onAccount: ids)
        // Where your machines said they answer. Discovery is preferred — the
        // LAN path is the faster one when both work — so these are only
        // ever added, never put in front.
        for entry in state.machines where !entry.client && !entry.thisMachine {
            for address in entry.addresses {
                add(address: address, name: entry.name)
            }
        }
    }

    /// Mark the cards whose machine is on the account.
    ///
    /// Internal so a test can drive it with a list: the alternative is a
    /// fake GitHub for what is a set lookup per card.
    ///
    /// Only machines that have actually answered are touched. No id is
    /// "never said", which is not the same as "said it is not yours" — a
    /// card is left where it is until the machine can be asked.
    func claim(onAccount ids: Set<String>) {
        for i in machines.indices {
            if let machine = machines[i].machineID {
                machines[i].mine = ids.contains(machine)
            }
        }
    }

    /// Record what a machine answered when asked which one it is.
    ///
    /// Kept even when it says it has no account: "asked and has none" is a
    /// different state from "never answered", and only the first is a
    /// settled answer about whether the machine is yours.
    func said(machine: String?, at address: String, onAccount ids: Set<String> = []) {
        guard let i = index(of: address) else { return }
        machines[i].machineID = machine
        machines[i].mine = machine.map(ids.contains) ?? false
    }

    private func index(of address: String) -> Int? {
        machines.firstIndex { $0.address == address }
    }

    /// Whether a pairing with no PIN should be attempted, given how the last
    /// one went.
    ///
    /// A static rule rather than an inline condition because it is the rule
    /// that keeps a refusal from becoming a loop, and that is worth a test
    /// of its own rather than one that needs a host to refuse something.
    static func shouldTry(_ attempt: PairingAttempt?, at now: Date) -> Bool {
        switch attempt {
        case .none: return true
        case .failed(let at): return now.timeIntervalSince(at) >= retryAfter
        case .usePin(let at): return now.timeIntervalSince(at) >= askForPinAgainAfter
        case .trying, .done: return false
        }
    }

    /// Ask each machine which one it is, so the account's list can be
    /// matched against it.
    ///
    /// Only machines that answered a probe, only those with no id yet, and
    /// not more often than ``askAgainAfter`` — a host with no Dusk never
    /// answers this, and asking it every two seconds would spend the whole
    /// sweep waiting for a timeout.
    private func askWhoTheyAre() async {
        let due = machines.filter { machine in
            guard machine.isOnline, machine.machineID == nil else { return false }
            guard let asked = askedWhoTheyAre[machine.address] else { return true }
            return Date().timeIntervalSince(asked) >= Self.askAgainAfter
        }
        guard !due.isEmpty else { return }
        let ids = await account?.machineIDs() ?? []

        await withTaskGroup(of: (String, MachineIdentity?).self) { group in
            for machine in due {
                askedWhoTheyAre[machine.address] = Date()
                group.addTask { [dusk, address = machine.address] in
                    (address, try? await dusk.identify(address))
                }
            }
            for await (address, identity) in group {
                guard let identity else { continue }
                said(machine: identity.machine, at: address, onAccount: ids)
                // What it calls itself beats what Bonjour advertised, which
                // is frequently stale.
                if !identity.name.isEmpty, let i = index(of: address) {
                    machines[i].name = identity.name
                }
            }
        }
    }

    /// Pair with the owner's own machines, without anyone pressing anything.
    ///
    /// Only machines known to be yours, only ones that answered, and each
    /// attempted once — see ``PairingAttempt``.
    private func pairWithYourOwn() async {
        guard let account, let identity else { return }
        let due = machines.filter { machine in
            guard machine.mine, machine.isOnline, machine.pairing != .paired,
                let id = machine.uniqueID, !id.isEmpty
            else { return false }

            return Self.shouldTry(pairings[id], at: Date())
        }

        for machine in due {
            guard let uniqueID = machine.uniqueID else { continue }
            pairings[uniqueID] = .trying
            setPairing(true, on: uniqueID)
            do {
                let paired = try await account.pair(
                    address: machine.address, hostUniqueID: uniqueID, identity: identity)
                // Recorded under the id the host filed it under, which is the
                // one it answers TLS probes about.
                try? known?.remember(
                    uniqueID: paired.uniqueID, certPem: paired.serverCertPem, name: machine.name)
                pairings[uniqueID] = .done
                if let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) {
                    machines[i].pairedBefore = true
                }
            } catch DuskError.usePin {
                pairings[uniqueID] = .usePin(at: Date())
            } catch {
                pairings[uniqueID] = .failed(at: Date())
            }
            setPairing(false, on: uniqueID)
        }
    }

    private func setPairing(_ pairing: Bool, on uniqueID: String) {
        guard let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) else { return }
        machines[i].isPairing = pairing
    }

    /// Forget what was tried, so a sign-in makes the grid try again.
    ///
    /// Signing in is exactly the change that makes a machine which needed a
    /// PIN a moment ago pair without one.
    public func forgetPairingAttempts() {
        pairings.removeAll()
    }

    private func probeAll() async {
        // Snapshot the addresses: probing is slow and `machines` may gain
        // entries from the browser while this runs.
        let addresses = machines.map(\.address)
        await withTaskGroup(of: (String, Result<Host, Error>).self) { group in
            for address in addresses {
                group.addTask { [dusk, identity] in
                    do {
                        let host =
                            if let identity {
                                try await dusk.probe(address, as: identity)
                            } else {
                                try await dusk.probe(address)
                            }
                        return (address, .success(host))
                    } catch {
                        return (address, .failure(error))
                    }
                }
            }
            for await (address, result) in group {
                apply(result, to: address)
            }
        }
        collapseDuplicates()
    }

    /// Internal rather than private so the tests can drive it with a
    /// scripted reply: the alternative is a fake host over real TCP for what
    /// is a pure state transition.
    func apply(_ result: Result<Host, Error>, to address: String) {
        guard let i = machines.firstIndex(where: { $0.address == address }) else { return }
        switch result {
        case .success(let host):
            machines[i].uniqueID = host.uniqueID
            machines[i].name = host.hostname ?? machines[i].name
            machines[i].reachability = .online(rttMs: host.rttMs)
            machines[i].pairing = host.pairing
            machines[i].activity = host.activity
            machines[i].details = host.details
            // Once it has said who it is, the stored list can answer whether
            // this device has paired with it before.
            if let uniqueID = host.uniqueID, let known {
                machines[i].pairedBefore = (try? known.isPaired(uniqueID)) ?? false
            }
        case .failure(let error):
            let why =
                if case DuskError.failed(let text) = error { text } else { "\(error)" }
            machines[i].reachability = .offline(why: why)
            // Pairing and activity are now stale rather than known. Saying a
            // machine is still "paired and idle" while it is unreachable is
            // the kind of lie a grid should not tell.
            machines[i].pairing = .unknown
            machines[i].activity = .unknown
            // `pairedBefore` is left as it was: what this device remembers
            // does not stop being true because the machine went away.
        }
    }

    /// Fold two addresses for one machine into one card.
    ///
    /// Keeps the fastest, because that is the one worth streaming over: a
    /// tower on both Wi-Fi and a VPN should not be reached over the VPN.
    func collapseDuplicates() {
        var best: [String: Machine] = [:]
        var order: [String] = []
        for machine in machines {
            guard let key = machine.uniqueID else { continue }
            if let existing = best[key] {
                best[key] = Self.faster(existing, machine)
            } else {
                best[key] = machine
                order.append(key)
            }
        }
        // Anything without a uniqueID yet has not answered and cannot be
        // folded, so it stays as it is.
        let unidentified = machines.filter { $0.uniqueID == nil }
        machines = order.compactMap { best[$0] } + unidentified
    }

    private static func faster(_ a: Machine, _ b: Machine) -> Machine {
        switch (a.reachability, b.reachability) {
        case (.online(let ra), .online(let rb)):
            return ra <= rb ? a : b
        case (.online, _):
            return a
        case (_, .online):
            return b
        default:
            return a
        }
    }
}
