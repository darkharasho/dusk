import Foundation
import Testing

@testable import DuskKit

@Suite("Pairing from a phone")
struct PairingTests {
    @Test("A PIN is four digits, and keeps its leading zeros")
    func aPinIsFourDigits() {
        for _ in 0..<200 {
            // `DUSK_PAIR_PIN` lets something else submit the PIN for an
        // unattended run; without it a person reads this off the screen.
        let pin = ProcessInfo.processInfo.environment["DUSK_PAIR_PIN"]
            .flatMap(Int.init).map(PairingPin.init(value:)) ?? PairingPin.generate()
            #expect(pin.digits.count == 4)
            #expect(pin.digits.allSatisfy { $0.isNumber })
        }
        // The PIN is its digits, not a number: core hashes the ASCII, so
        // "0042" and "42" derive different keys and only one of them is
        // what the person typed.
        #expect(PairingPin(value: 42).digits == "0042")
        #expect(PairingPin(value: 0).digits == "0000")
        #expect(PairingPin(value: 9999).digits == "9999")
    }

    @Test("A wrong PIN is distinguishable from everything else")
    func aWrongPinIsItsOwnError() async throws {
        // Nothing listens on port 1, so this is unreachable and must NOT
        // surface as a wrong PIN — the one it would be wrong to retry.
        do {
            _ = try await Dusk().pair(
                with: Dusk.HostPorts(address: "127.0.0.1", httpPort: 1, httpsPort: 1),
                pin: PairingPin(value: 4821),
                as: Identity(certPem: "c", keyPem: "k", uniqueID: "A1"),
                deviceName: "test")
            Issue.record("pairing a dead port should not have succeeded")
        } catch DuskError.wrongPin {
            Issue.record("an unreachable host was reported as a wrong PIN")
        } catch DuskError.failed(let why) {
            #expect(!why.isEmpty)
        }
    }

    @Test("A nonsense identity is refused before the network is touched")
    func aNonsenseIdentityIsRefused() async throws {
        do {
            _ = try await Dusk().pair(
                with: Dusk.HostPorts(address: "127.0.0.1", httpPort: 1, httpsPort: 1),
                pin: PairingPin(value: 1234),
                as: Identity(certPem: "not a certificate", keyPem: "nor this", uniqueID: "A1"),
                deviceName: "test")
            Issue.record("a nonsense identity should not have paired")
        } catch DuskError.failed(let why) {
            #expect(why.contains("usable identity"))
        }
    }
}

@Suite("Remembering paired hosts")
struct PairedHostsTests {
    @Test("A paired host is remembered by Sunshine's id, not its address")
    func pairedHostsAreKeyedById() throws {
        let hosts = PairedHosts(store: EphemeralPairedHostStore())
        try hosts.remember(uniqueID: "TOWER", certPem: "cert", name: "tower")
        #expect(try hosts.isPaired("TOWER"))
        #expect(try !hosts.isPaired("OTHER"))
        // Keyed by the machine, so a host that moved address is still known.
        #expect(try hosts.certificate(for: "TOWER") == "cert")
    }

    @Test("Remembering the same machine twice updates rather than duplicates")
    func rememberingTwiceUpdates() throws {
        let hosts = PairedHosts(store: EphemeralPairedHostStore())
        try hosts.remember(uniqueID: "TOWER", certPem: "old", name: "tower")
        try hosts.remember(uniqueID: "TOWER", certPem: "new", name: "tower-renamed")
        #expect(try hosts.all().count == 1)
        // A host that minted a new certificate is the same machine.
        #expect(try hosts.certificate(for: "TOWER") == "new")
    }

    @Test("Forgetting a machine leaves the others alone")
    func forgettingIsNarrow() throws {
        let hosts = PairedHosts(store: EphemeralPairedHostStore())
        try hosts.remember(uniqueID: "A", certPem: "a", name: "a")
        try hosts.remember(uniqueID: "B", certPem: "b", name: "b")
        try hosts.forget("A")
        #expect(try !hosts.isPaired("A"))
        #expect(try hosts.isPaired("B"))
    }

    /// The failure this guards: a second pairing attempt mints a second
    /// identity, the host files it as a different client, and the first
    /// pairing is dead with nothing said.
    @Test("Pairing twice reuses the stored identity")
    func pairingTwiceReusesTheStoredIdentity() async throws {
        let store = EphemeralIdentityStore()
        let dusk = Dusk()
        let a = try await store.loadOrCreate(using: dusk, commonName: "t")
        let b = try await store.loadOrCreate(using: dusk, commonName: "t")
        #expect(a.uniqueID == b.uniqueID)
        #expect(a.certPem == b.certPem)
    }
}

@Suite("What a card remembers")
struct RememberedPairingTests {
    @Test("A machine that answers is checked against the stored list")
    @MainActor
    func answeringMachineIsCheckedAgainstTheList() throws {
        let store = EphemeralPairedHostStore()
        let known = PairedHosts(store: store)
        try known.remember(uniqueID: "TOWER", certPem: "c", name: "tower")

        let registry = HostRegistry(identity: nil, known: known)
        registry.add(address: "192.168.1.50")
        #expect(registry.machines[0].pairedBefore == false)

        registry.apply(
            .success(
                Host(
                    uniqueID: "TOWER", hostname: "tower", rttMs: 3, pairing: .unknown,
                    activity: .idle,
                    details: .init(hostname: "tower", mac: nil, appVersion: nil, localIp: nil),
                    authenticated: false)), to: "192.168.1.50")
        // A plain probe cannot say whether the host still trusts us, but the
        // device remembers pairing with it, which is a separate claim.
        #expect(registry.machines[0].pairedBefore)
        #expect(registry.machines[0].pairing == .unknown)
    }

    @Test("Going offline does not unremember a pairing")
    @MainActor
    func offlineKeepsWhatWasRemembered() throws {
        let known = PairedHosts(store: EphemeralPairedHostStore())
        try known.remember(uniqueID: "TOWER", certPem: "c", name: "tower")
        let registry = HostRegistry(identity: nil, known: known)
        registry.add(address: "192.168.1.50")
        registry.apply(
            .success(
                Host(
                    uniqueID: "TOWER", hostname: "tower", rttMs: 3, pairing: .paired,
                    activity: .idle,
                    details: .init(hostname: "tower", mac: nil, appVersion: nil, localIp: nil),
                    authenticated: true)), to: "192.168.1.50")
        registry.apply(.failure(DuskError.failed("unreachable")), to: "192.168.1.50")
        #expect(registry.machines[0].pairing == .unknown, "the host's claim is now stale")
        #expect(registry.machines[0].pairedBefore, "what this device remembers is not")
    }
}

@Suite("Against a real host")
struct LivePairingTests {
    /// `DUSK_PAIR_HOST=<address> swift test --filter pairsWithARealHost`
    ///
    /// Prints a PIN and waits for it to be typed on that host, so it needs
    /// someone at the machine. Off by default: a host nobody is standing at
    /// would just time out, which is not a test failing.
    ///
    /// It leaves a paired client on that host, named below so it is obvious
    /// where it came from. That is the point — a pairing the host has not
    /// recorded has not happened.
    @Test(
        "A phone pairs with a real host, and the host agrees",
        .enabled(if: ProcessInfo.processInfo.environment["DUSK_PAIR_HOST"] != nil),
        .timeLimit(.minutes(3))
    )
    func pairsWithARealHost() async throws {
        let address = ProcessInfo.processInfo.environment["DUSK_PAIR_HOST"]!
        let dusk = Dusk()
        let store = EphemeralIdentityStore()
        let identity = try await store.loadOrCreate(using: dusk, commonName: "Dusk pairing test")
        // `DUSK_PAIR_PIN` lets something else submit the PIN for an
        // unattended run; without it a person reads this off the screen.
        let pin = ProcessInfo.processInfo.environment["DUSK_PAIR_PIN"]
            .flatMap(Int.init).map(PairingPin.init(value:)) ?? PairingPin.generate()

        print("\n    ==> Type this PIN on \(address): \(pin.digits)\n")

        let paired = try await dusk.pair(
            with: Dusk.HostPorts(address: address),
            pin: pin,
            as: identity,
            deviceName: "Dusk pairing test")
        #expect(paired.serverCertPem.contains("BEGIN CERTIFICATE"))

        // The real check. `paired=1` on the last step of the handshake is
        // the host's claim about what it just did; this is the host
        // answering this certificate as paired on a fresh connection.
        let after = try await dusk.probe(address, as: identity)
        #expect(after.pairing == .paired, "the host does not consider this client paired")
        #expect(after.authenticated)
        print("    ==> paired with \(after.hostname ?? "?") (\(after.uniqueID ?? "?"))")
        print("    ==> remove \"Dusk pairing test\" from that host when you are done\n")
    }
}
