import Foundation
import Testing

@testable import DuskKit

/// Nothing here signs in to a real account, writes to a real gist or pairs
/// with a real host. What is tested is the Swift above the bridge: where the
/// sign-in is kept, what a screen is told about it, and the rules that stop a
/// pairing that will not happen from being attempted on every sweep.

@Suite("Keeping the sign-in")
struct AccountStoreTests {
    @Test("A sign-in survives a round trip and can be cleared")
    func roundTrips() throws {
        let store = EphemeralAccountStore()
        #expect(try store.load() == nil)
        try store.save("{\"token\":\"x\"}")
        #expect(try store.load() == "{\"token\":\"x\"}")
        try store.clear()
        #expect(try store.load() == nil)
    }

    /// The distinction the whole sign-in rests on. "Nothing stored" is a
    /// settled answer and a device may sign in; "the Keychain would not say"
    /// is not, and signing in there would mint a replacement identity for a
    /// device that may already have one — orphaning its entry on the account
    /// and losing every sealed message addressed to it.
    @Test("A store that will not answer throws rather than saying signed out")
    func aStoreThatWillNotAnswerThrows() {
        let store = EphemeralAccountStore(failing: AccountStoreError.keychain(-25300))
        #expect(throws: (any Error).self) { try store.load() }
    }

    /// The sign-in is this device's alone: a copy on a restored device would
    /// be a second machine answering to one entry on the account, with the
    /// same key. `ThisDeviceOnly` is what keeps it out of an iCloud backup.
    @Test("The Keychain item is this device only")
    func theKeychainItemIsThisDeviceOnly() throws {
        let store = KeychainAccountStore(service: "dev.dusk.app.test", account: "github-test")
        do {
            try store.clear()
            try store.save("{\"token\":\"x\"}")
            #expect(try store.load() == "{\"token\":\"x\"}")

            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "dev.dusk.app.test",
                kSecAttrAccount as String: "github-test",
                kSecReturnAttributes as String: true,
                kSecUseDataProtectionKeychain as String: true,
            ]
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            #expect(SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess)
            let attributes = item as? [String: Any]
            #expect(
                attributes?[kSecAttrAccessible as String] as? String
                    == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
            try store.clear()
        } catch AccountStoreError.keychain(let status) {
            // A test bundle is not a signed app and may have no keychain to
            // reach. Skipped out loud rather than silently passing.
            print("skipping: no keychain reachable (OSStatus \(status))")
        }
    }
}

@Suite("What a screen is told")
struct AccountStateTests {
    /// A device with no sign-in. The only bridge call this path makes is the
    /// local "was this build made with a client ID", so it touches nothing.
    @Test("Signed out is a settled answer, not a failure")
    func signedOutIsSettled() async {
        let account = Account(store: EphemeralAccountStore(), deviceName: "Pocket")
        let state = await account.refresh()
        #expect(!state.isSignedIn)
        #expect(state.machines.isEmpty)
        #expect(state.unreadable == nil)
        #expect(state.expired == nil)
        await #expect(account.machineIDs().isEmpty)
    }

    @Test("A Keychain that will not answer is said, and is not a sign-out")
    func aKeychainThatWillNotAnswerIsSaid() async {
        let account = Account(
            store: EphemeralAccountStore(failing: AccountStoreError.keychain(-25308)),
            deviceName: "Pocket")
        let state = await account.refresh()
        #expect(!state.isSignedIn)
        let notice = try? #require(state.unreadable)
        #expect(notice?.contains("signed in") == true)
        // No OSStatus in front of anyone: it means nothing to read.
        #expect(notice?.contains("-25308") == false)
    }

    /// Asked on every sweep, read from GitHub rarely. Without this the grid's
    /// own tick would spend the account's rate limit on the machine list.
    @Test("The machine list is not read again before it is due")
    func theListIsNotReadBeforeItIsDue() async {
        let clock = Clock()
        let account = Account(
            store: EphemeralAccountStore(), deviceName: "Pocket", now: { clock.now })
        _ = await account.refresh()
        let first = await account.lastReadForTests
        _ = await account.refresh()
        #expect(await account.lastReadForTests == first, "not due yet")

        clock.advance(by: Account.listMaxAge + 1)
        _ = await account.refresh()
        #expect(await account.lastReadForTests != first, "due, so read again")
    }

    @Test("Nothing a screen is given carries a secret")
    func nothingAScreenIsGivenCarriesASecret() async {
        // `AccountState` is the whole of what leaves the actor. If a token
        // could be reached through it, the Keychain rules would be decoration.
        let account = Account(
            store: EphemeralAccountStore("{\"token\":\"gho_secret\"}"), deviceName: "Pocket")
        let state = await account.state
        #expect("\(state)".contains("gho_") == false)
    }

    /// A tiny settable clock, so ageing the list costs no wall time.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_700_000_000)
        var now: Date { lock.withLock { date } }
        func advance(by seconds: TimeInterval) {
            lock.withLock { date = date.addingTimeInterval(seconds) }
        }
    }
}

@Suite("Decoding what the bridge says")
struct AccountDecodingTests {
    /// The exact JSON `dusk_account_machines` produces. Decoded here rather
    /// than against a live call, so a field renamed on one side of the bridge
    /// fails a test instead of quietly reading as nil.
    @Test("A machine list decodes as the bridge writes it")
    func aMachineListDecodes() throws {
        let json = """
            {"user":{"id":42,"login":"darkharasho","avatarUrl":"https://example.invalid/a.png"},
             "machine":"aa11bb22",
             "machines":[
               {"id":"aa11bb22","name":"Pocket","addresses":[],"client":true,"thisMachine":true},
               {"id":"cc33","name":"Workshop PC","addresses":["100.101.8.12"],"client":false,
                "thisMachine":false}],
             "expired":"Your GitHub sign-in has expired."}
            """
        let read = try JSONDecoder().decode(
            Dusk.AccountMachines.self, from: Data(json.utf8))
        #expect(read.user?.login == "darkharasho")
        #expect(read.machine == "aa11bb22")
        #expect(read.machines.count == 2)
        #expect(read.machines[0].client, "this device can only ever connect")
        #expect(read.machines[1].addresses == ["100.101.8.12"])
        #expect(read.expired?.isEmpty == false)
    }

    @Test("A device code decodes, including the URL to open")
    func aDeviceCodeDecodes() throws {
        let json = """
            {"deviceCode":"d","userCode":"ABCD-1234",
             "verificationUrl":"https://github.com/login/device",
             "expiresIn":899,"interval":5}
            """
        let code = try JSONDecoder().decode(DeviceCode.self, from: Data(json.utf8))
        #expect(code.userCode == "ABCD-1234")
        #expect(code.verificationURL == "https://github.com/login/device")
        #expect(code.interval == 5)
    }

    /// The token crosses back the way it came, as text, so nothing in Swift
    /// ever reads a field of it and nothing can print one by accident.
    @Test("A token is carried back opaquely")
    func aTokenIsCarriedBackOpaquely() throws {
        let json = #"{"access":"gho_x","refresh":null,"expires_at":1792550000}"#
        let any = try JSONDecoder().decode(AnyJSON.self, from: Data(json.utf8))
        let back = try any.jsonString()
        let again = try JSONSerialization.jsonObject(with: Data(back.utf8)) as? [String: Any]
        #expect(again?["access"] as? String == "gho_x")
        #expect(again?["expires_at"] as? Int == 1_792_550_000)
    }
}

@Suite("Pairing without a PIN")
@MainActor
struct AutoPairingTests {
    /// The rule that keeps a refusal from becoming a loop. A machine on
    /// somebody else's account refuses every time, and the grid polls every
    /// two seconds; asking it again each tick would be a stream of pointless
    /// requests at a stranger's machine.
    @Test("A machine that needs a PIN is not asked again")
    func aMachineThatNeedsAPinIsNotAskedAgain() {
        let now = Date()
        #expect(HostRegistry.shouldTry(nil, at: now), "never tried, so try")
        #expect(!HostRegistry.shouldTry(.usePin(at: now), at: now))
        #expect(!HostRegistry.shouldTry(.done, at: now))
        #expect(!HostRegistry.shouldTry(.trying, at: now))
    }

    /// A host that went away mid-exchange may be back. That is not the same
    /// as one that will never pair silently, and it is tried again — once
    /// the wait has passed, not on the next tick.
    @Test("A pairing that failed is tried again later, not at once")
    func aFailedPairingIsTriedAgainLater() {
        let now = Date()
        #expect(!HostRegistry.shouldTry(.failed(at: now), at: now))
        #expect(
            !HostRegistry.shouldTry(
                .failed(at: now), at: now.addingTimeInterval(HostRegistry.retryAfter - 1)))
        #expect(
            HostRegistry.shouldTry(
                .failed(at: now), at: now.addingTimeInterval(HostRegistry.retryAfter)))
    }

    /// "Use the PIN" is also what a dropped connection looks like, so it must
    /// not strand one of your own machines on the PIN until a relaunch.
    @Test("A machine that asked for a PIN is tried again much later")
    func aPinAnswerIsNotForever() {
        let now = Date()
        let wait = HostRegistry.askForPinAgainAfter
        #expect(!HostRegistry.shouldTry(.usePin(at: now), at: now.addingTimeInterval(wait - 1)))
        #expect(HostRegistry.shouldTry(.usePin(at: now), at: now.addingTimeInterval(wait)))
        #expect(wait > HostRegistry.retryAfter)
    }

    /// Which cards are yours is decided from the account's list on every
    /// sweep. A machine that answered before the list had been read would
    /// otherwise stay under "other machines" until the app was relaunched.
    @Test("Your machines are the ones the account lists")
    func yourMachinesAreTheOnesTheAccountLists() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "10.0.0.5", name: "Workshop PC")
        registry.add(address: "10.0.0.9", name: "Someone else's")
        registry.apply(.success(host(uniqueID: "AAAA", name: "Workshop PC")), to: "10.0.0.5")
        registry.apply(.success(host(uniqueID: "BBBB", name: "Someone else's")), to: "10.0.0.9")

        // Nothing has been asked who it is yet: no card may be claimed.
        registry.claim(onAccount: ["m-workshop"])
        #expect(registry.mine.isEmpty)
        #expect(registry.others.count == 2)

        registry.said(machine: "m-workshop", at: "10.0.0.5")
        registry.said(machine: "m-stranger", at: "10.0.0.9")
        registry.claim(onAccount: ["m-workshop"])
        #expect(registry.mine.map(\.name) == ["Workshop PC"])
        #expect(registry.others.map(\.name) == ["Someone else's"])
    }

    /// Qualified, because `Host` on a Mac is also Foundation's `NSHost`.
    private func host(uniqueID: String, name: String) -> DuskKit.Host {
        DuskKit.Host(
            uniqueID: uniqueID, hostname: name, rttMs: 4, pairing: .notPaired, activity: .idle,
            details: DuskKit.Host.Details(
                hostname: name, mac: nil, appVersion: nil, localIp: nil),
            authenticated: true)
    }
}
