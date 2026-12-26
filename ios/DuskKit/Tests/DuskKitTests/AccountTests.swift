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
        #expect(!HostRegistry.shouldTry(.done(at: now, byPin: false), at: now))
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

    /// The case the whole of build 4 fell over on: a machine of the owner's
    /// that has not paired. It answers the TLS probe with nothing but "not
    /// paired", and until the plain port was asked as well it had no id —
    /// so the sweep skipped it, every time, and every machine wanted a PIN.
    @Test("An unpaired machine of yours is due to be paired with")
    func anUnpairedMachineOfYoursIsDue() {
        var machine = Machine(
            address: "10.0.0.5", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 4), pairing: .notPaired, activity: .idle, details: nil)
        machine.machineID = "m-workshop"
        machine.mine = true
        #expect(HostRegistry.due([machine], attempts: [:], at: Date()).count == 1)

        // Without an id there is nothing to sign a request for, so it is
        // skipped — which is exactly what used to happen to every one.
        var nameless = machine
        nameless.uniqueID = nil
        #expect(HostRegistry.due([nameless], attempts: [:], at: Date()).isEmpty)

        // Not yours, already paired, or offline: all left alone.
        var stranger = machine
        stranger.mine = false
        var paired = machine
        paired.pairing = .paired
        var away = machine
        away.reachability = .offline(why: "no route")
        #expect(HostRegistry.due([stranger, paired, away], attempts: [:], at: Date()).isEmpty)

        // And one that has just been tried waits its turn.
        #expect(
            HostRegistry.due([machine], attempts: ["AAAA": .trying], at: Date()).isEmpty)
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

@Suite("One machine, one card")
@MainActor
struct FoldingTests {
    private func machine(
        _ address: String, uniqueID: String?, rtt: UInt32?, publishedBy: String? = nil,
        foundBy: String? = nil
    ) -> Machine {
        var m = Machine(
            address: address, uniqueID: uniqueID, name: address,
            reachability: rtt.map { Machine.Reachability.online(rttMs: $0) } ?? .offline(
                why: "no route to host"),
            pairing: .notPaired, activity: .idle, details: nil)
        m.publishedBy = publishedBy
        m.foundBy = foundBy
        return m
    }

    /// What the owner was looking at: two cards for one Mac, one of them
    /// dead. Bonjour resolves a service to every interface the machine has,
    /// and the address that does not answer from here never gets a
    /// `uniqueID` — so nothing ever folded it away, and it sat there beside
    /// the live card with no Pair button on it.
    @Test("A dead address from the same service is not a second card")
    func aDeadAddressFromTheSameServiceIsNotASecondCard() {
        let live = machine("192.168.1.37", uniqueID: "AAAA", rtt: 4, foundBy: "Workshop PC")
        let dead = machine("192.168.1.35", uniqueID: nil, rtt: nil, foundBy: "Workshop PC")
        #expect(HostRegistry.visible([live, dead]).map(\.address) == ["192.168.1.37"])

        // And while nothing of it answers, the one card is still shown.
        let bothDown = [
            machine("192.168.1.37", uniqueID: nil, rtt: nil, foundBy: "Workshop PC"),
            machine("192.168.1.35", uniqueID: nil, rtt: nil, foundBy: "Workshop PC"),
        ]
        #expect(HostRegistry.visible(bothDown).count == 1)
    }

    /// Two different machines that happen to be found at once must not be
    /// folded into one another just because neither is answering.
    @Test("Two silent machines are two cards")
    func twoSilentMachinesAreTwoCards() {
        let one = machine("10.0.0.5", uniqueID: nil, rtt: nil, foundBy: "Workshop PC")
        let other = machine("10.0.0.9", uniqueID: nil, rtt: nil, foundBy: "Studio PC")
        #expect(HostRegistry.visible([one, other]).count == 2)
    }

    /// The gap the page could see through: a sweep applies each answer as
    /// it arrives and only folds at the end, and the page asks every two
    /// seconds. So for a moment two addresses for one machine were both
    /// freshly online, and both were drawn.
    @Test("Two online cards for one machine are never both shown")
    func twoOnlineCardsForOneMachineAreNeverBothShown() {
        let fast = machine("192.168.1.37", uniqueID: "AAAA", rtt: 3)
        let slow = machine("100.64.0.2", uniqueID: "AAAA", rtt: 40)
        let shown = HostRegistry.visible([fast, slow])
        #expect(shown.count == 1)
        #expect(shown.first?.address == "192.168.1.37", "the faster way in")

        // Whichever order they arrived in.
        #expect(HostRegistry.visible([slow, fast]).map(\.address) == ["192.168.1.37"])
    }

    /// Hiding is for addresses that do not reach a machine which is plainly
    /// up. A machine known to be yours by its own answer must not be hidden
    /// by somebody else's card.
    @Test("A card is only hidden by its own machine")
    func aCardIsOnlyHiddenByItsOwnMachine() {
        var up = machine("10.0.0.5", uniqueID: "AAAA", rtt: 3)
        up.machineID = "m-workshop"
        var down = machine("10.0.0.9", uniqueID: nil, rtt: nil)
        down.machineID = "m-studio"
        #expect(HostRegistry.visible([up, down]).count == 2)
    }

    /// The fold kept whichever address was faster and threw the other struct
    /// away whole — with the answer to "which machine is this" in it. A card
    /// could fall out of "your machines" that way and stay out, because a
    /// machine that already has an id is never asked again.
    @Test("Folding keeps what the dropped card knew")
    func foldingKeepsWhatTheDroppedCardKnew() {
        var slow = machine("100.64.0.2", uniqueID: "AAAA", rtt: 40, publishedBy: "m-workshop")
        slow.machineID = "m-workshop"
        slow.mine = true
        slow.pairedBefore = true
        slow.problem = "This machine couldn't find its own certificate."
        let quick = machine("10.0.0.5", uniqueID: "AAAA", rtt: 3)

        let kept = HostRegistry.carrying(slow, into: quick)
        #expect(kept.address == "10.0.0.5", "the faster address is the one to use")
        #expect(kept.machineID == "m-workshop")
        #expect(kept.mine)
        #expect(kept.pairedBefore)
        #expect(kept.problem != nil)
        #expect(kept.publishedBy == "m-workshop")
    }

    @Test("Two addresses for one machine end as one card")
    func twoAddressesEndAsOneCard() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "10.0.0.5")
        registry.add(address: "100.64.0.2", publishedBy: "m-workshop")
        registry.apply(.success(answered(uniqueID: "AAAA", rtt: 3)), to: "10.0.0.5")
        registry.apply(.success(answered(uniqueID: "AAAA", rtt: 40)), to: "100.64.0.2")
        registry.said(machine: "m-workshop", at: "10.0.0.5", onAccount: ["m-workshop"])

        registry.collapseDuplicates()
        #expect(registry.visible.map(\.address) == ["10.0.0.5"])
        #expect(registry.mine.count == 1, "and it is still yours")
    }

    /// An address a machine published that this phone cannot reach — another
    /// VPN, a container bridge — must not become a second, offline card
    /// beside the machine that is plainly answering.
    @Test("An unreachable published address is not a second card")
    func anUnreachablePublishedAddressIsNotASecondCard() {
        let here = {
            var m = machine("10.0.0.5", uniqueID: "AAAA", rtt: 3)
            m.machineID = "m-workshop"
            return m
        }()
        let elsewhere = machine("172.17.0.1", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")

        let shown = HostRegistry.visible([here, elsewhere])
        #expect(shown.map(\.address) == ["10.0.0.5"])
    }

    /// But a machine that is off is still a machine, and should be one card
    /// rather than one per address it ever published.
    @Test("A machine that is off everywhere is one card")
    func aMachineThatIsOffEverywhereIsOneCard() {
        let first = machine("10.0.0.5", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")
        let second = machine("172.17.0.1", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")
        let third = machine("100.64.0.2", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")
        #expect(HostRegistry.visible([first, second, third]).count == 1)
    }

    /// One card, but every address: away from home the first one published
    /// may be dead here and a later one the way in.
    @Test("Every address of a machine that answers nowhere is tried")
    func everyAddressOfASilentMachineIsTried() {
        let lan = machine("10.0.0.5", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")
        let vpn = machine("100.64.0.2", uniqueID: nil, rtt: nil, publishedBy: "m-workshop")
        #expect(HostRegistry.worthProbing([lan, vpn]).count == 2)

        // Some other machine at the LAN address here is not this one.
        let stranger = machine("10.0.0.5", uniqueID: "CCCC", rtt: 3, publishedBy: "m-workshop")
        #expect(HostRegistry.worthProbing([stranger, vpn]).count == 2)

        // Once it answers at one, the dead one is left alone.
        var found = machine("100.64.0.2", uniqueID: "AAAA", rtt: 30, publishedBy: "m-workshop")
        found.machineID = "m-workshop"
        #expect(HostRegistry.worthProbing([lan, found]).map(\.address) == ["100.64.0.2"])
    }

    /// Discovery's own cards are never hidden: they are the ones that know
    /// an address really reaches something.
    @Test("A card discovery found is always shown")
    func aCardDiscoveryFoundIsAlwaysShown() {
        let found = machine("10.0.0.9", uniqueID: nil, rtt: nil)
        let online = {
            var m = machine("10.0.0.5", uniqueID: "AAAA", rtt: 3)
            m.machineID = "m-workshop"
            return m
        }()
        #expect(HostRegistry.visible([found, online]).count == 2)
    }

    /// A published address is a claim about where a machine answers, not
    /// about whose it is. Only the machine's own answer decides that.
    @Test("A published address does not make a machine yours")
    func aPublishedAddressDoesNotMakeAMachineYours() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "10.0.0.9", publishedBy: "m-workshop")
        registry.apply(.success(answered(uniqueID: "BBBB", rtt: 5)), to: "10.0.0.9")
        registry.claim(onAccount: ["m-workshop"])
        #expect(registry.mine.isEmpty, "nothing has said which machine it is")

        // It says it is a different machine, and the claim does not survive.
        registry.said(machine: "m-stranger", at: "10.0.0.9", onAccount: ["m-workshop"])
        #expect(registry.mine.isEmpty)
    }

    /// The flicker: the account publishes an address, the sweep folds it
    /// into the faster card, and the next sweep puts it straight back as a
    /// fresh "Checking" card. Every two seconds, for every machine
    /// reachable two ways.
    @Test("A folded address is not put back while the machine answers")
    func aFoldedAddressIsNotPutBack() {
        let registry = HostRegistry(identity: nil)
        let entry = AccountMachine(
            id: "m-workshop", name: "Workshop PC", addresses: ["100.64.0.2"], client: false,
            thisMachine: false)

        registry.add(address: "10.0.0.5")
        registry.takeAddresses(from: [entry])
        #expect(registry.machines.count == 2)

        registry.apply(.success(answered(uniqueID: "AAAA", rtt: 3)), to: "10.0.0.5")
        registry.apply(.success(answered(uniqueID: "AAAA", rtt: 40)), to: "100.64.0.2")
        registry.collapseDuplicates()
        #expect(registry.machines.count == 1)

        // The next sweep, and the one after.
        registry.takeAddresses(from: [entry])
        registry.takeAddresses(from: [entry])
        #expect(registry.machines.count == 1, "it must not come back as a new card")

        // Until that machine stops answering, when the other address is
        // worth trying again.
        registry.apply(.failure(DuskError.failed("no route to host")), to: "10.0.0.5")
        registry.takeAddresses(from: [entry])
        #expect(registry.machines.count == 2)
    }

    /// This device publishes an entry too, and a card for the phone you are
    /// holding is not a machine to connect to.
    @Test("This device and other clients are never cards")
    func thisDeviceIsNeverACard() {
        let registry = HostRegistry(identity: nil)
        registry.takeAddresses(from: [
            AccountMachine(
                id: "m-phone", name: "Pocket", addresses: ["10.0.0.3"], client: true,
                thisMachine: true),
            AccountMachine(
                id: "m-tablet", name: "Slate", addresses: ["10.0.0.4"], client: true,
                thisMachine: false),
        ])
        #expect(registry.machines.isEmpty)
    }

    private func answered(uniqueID: String, rtt: UInt32) -> DuskKit.Host {
        DuskKit.Host(
            uniqueID: uniqueID, hostname: "Workshop PC", rttMs: rtt, pairing: .notPaired,
            activity: .idle,
            details: DuskKit.Host.Details(
                hostname: "Workshop PC", mac: nil, appVersion: nil, localIp: nil),
            authenticated: true)
    }
}

@Suite("What a card says while pairing")
@MainActor
struct PairingStateTests {
    private func accepted(_ ago: TimeInterval, pairing: DuskKit.Host.Pairing) -> Machine {
        var m = Machine(
            address: "10.0.0.5", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 4), pairing: pairing, activity: .idle, details: nil)
        m.mine = true
        m.acceptedAt = Date().addingTimeInterval(-ago)
        return m
    }

    /// The host said yes and has to restart its hosting before it answers
    /// as paired. Left as "Not paired" with a button, that reads as a
    /// pairing that failed — and pressing the button starts a second one
    /// over the top of the one being loaded.
    @Test("A host that accepted is finishing, not unpaired")
    func aHostThatAcceptedIsFinishing() {
        #expect(accepted(5, pairing: .notPaired).finishing())
        // Once it answers as paired there is nothing left to wait for.
        #expect(!accepted(5, pairing: .paired).finishing())
        // And a host that never came back does not hold the card for ever.
        #expect(!accepted(Machine.finishingWindow + 1, pairing: .notPaired).finishing())
        // A machine nothing has been attempted with is not finishing.
        var fresh = accepted(0, pairing: .notPaired)
        fresh.acceptedAt = nil
        #expect(!fresh.finishing())
    }

    /// A machine that is finishing is not offered again, and is not asked
    /// again by the sweep either — both would be a second handshake.
    @Test("A machine that is finishing is not due to be paired with")
    func aFinishingMachineIsNotDue() {
        let machine = accepted(5, pairing: .notPaired)
        let attempts: [String: HostRegistry.PairingAttempt] = ["AAAA": .done(at: Date(), byPin: false)]
        #expect(HostRegistry.due([machine], attempts: attempts, at: Date()).isEmpty)
    }

    /// A host can accept a certificate, restart, and come back without it.
    /// Waiting on that for ever leaves the owner's own machine asking for a
    /// PIN, so the other quiet way is tried once it has had its chance.
    @Test("A machine that accepted and did not keep it is tried by PIN")
    func aPairingThatDidNotStickIsTriedByPin() {
        let now = Date()
        let late = now.addingTimeInterval(Machine.finishingWindow)
        let took: HostRegistry.PairingAttempt = .done(at: now, byPin: false)
        let machine = accepted(5, pairing: .notPaired)
        #expect(HostRegistry.due([machine], attempts: ["AAAA": took], at: late).count == 1)
        #expect(HostRegistry.skipsCertificate(after: took))
        #expect(!HostRegistry.skipsCertificate(after: nil))
        #expect(!HostRegistry.skipsCertificate(after: .failed(at: now)))

        // One that merely did not say is restarting, not forgetting.
        let vague = accepted(5, pairing: .unknown)
        #expect(HostRegistry.due([vague], attempts: ["AAAA": took], at: late).isEmpty)

        // And a PIN that did not stick either is not a two minute loop.
        #expect(!HostRegistry.shouldTry(.done(at: now, byPin: true), at: late))
    }

    /// A machine that streams but whose Dusk says nothing cannot be paired
    /// with quietly, and must not be taken for one of yours on the strength
    /// of an address.
    @Test("A machine whose Dusk is silent is not yours and not auto-paired")
    func aSilentDuskIsNotYours() {
        var machine = Machine(
            address: "10.0.0.5", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 4), pairing: .notPaired, activity: .idle, details: nil)
        machine.publishedBy = "m-workshop"
        machine.duskSilent = true
        #expect(!machine.mine, "an address it published does not make it yours")
        #expect(HostRegistry.due([machine], attempts: [:], at: Date()).isEmpty)
    }

    /// Silence is about the machine, not the address: one card answering is
    /// enough to know its Dusk is running.
    @Test("Folding keeps the answer from whichever address answered")
    func foldingKeepsTheAnswerFromWhicheverAddressAnswered() {
        var quiet = Machine(
            address: "100.64.0.2", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 40), pairing: .notPaired, activity: .idle, details: nil)
        quiet.duskSilent = true
        var spoke = Machine(
            address: "10.0.0.5", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 3), pairing: .notPaired, activity: .idle, details: nil)
        spoke.duskSilent = false
        spoke.machineID = "m-workshop"

        let kept = HostRegistry.carrying(quiet, into: spoke)
        #expect(!kept.duskSilent)
        #expect(kept.machineID == "m-workshop")

        // And the other way round, where the one that answered is dropped.
        let other = HostRegistry.carrying(spoke, into: quiet)
        #expect(!other.duskSilent)
        #expect(other.machineID == "m-workshop", "what it said is not lost")
    }
}
