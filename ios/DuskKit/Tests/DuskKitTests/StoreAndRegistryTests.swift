import Foundation
import Testing

@testable import DuskKit

@Suite("Keeping the identity")
struct IdentityStoreTests {
    @Test("An identity is minted once and then read")
    func anIdentityIsMintedOnceAndThenRead() async throws {
        let store = EphemeralIdentityStore()
        let dusk = Dusk()
        let first = try await store.loadOrCreate(using: dusk, commonName: "t")
        let second = try await store.loadOrCreate(using: dusk, commonName: "t")
        #expect(first == second)
        #expect(first.uniqueID == second.uniqueID)
    }

    /// The id Sunshine files a pairing under has to survive storage, or a
    /// pairing filed under one id and probed under another reads as not
    /// paired — which looks exactly like a pairing that failed.
    @Test("The unique id is stable across reads")
    func theUniqueIdIsStableAcrossReads() throws {
        let store = KeychainIdentityStore(service: "dev.dusk.app.test", account: "uid")
        let identity = Identity(certPem: "c", keyPem: "k", uniqueID: "A1B2C3D4E5F60718")
        do {
            try store.clear()
            try store.save(identity)
            #expect(try store.load()?.uniqueID == "A1B2C3D4E5F60718")
            try store.clear()
        } catch IdentityStoreError.keychain(let status) {
            print("skipping: no keychain reachable (OSStatus \(status))")
        }
    }

    @Test("An identity survives a round trip")
    func roundTrips() async throws {
        let store = EphemeralIdentityStore()
        #expect(try store.load() == nil)

        let minted = try await Dusk().generateIdentity(commonName: "store-test")
        try store.save(minted)
        #expect(try store.load() == minted)

        try store.clear()
        #expect(try store.load() == nil)
    }

    /// The failure this guards is the expensive one: a client that mints on
    /// every launch is a new client to every host on every launch, and has to
    /// pair again each time.
    @Test("loadOrCreate mints once and then reads")
    func mintsOnlyOnce() async throws {
        let store = EphemeralIdentityStore()
        let dusk = Dusk()
        let first = try await store.loadOrCreate(using: dusk, commonName: "store-test")
        let second = try await store.loadOrCreate(using: dusk, commonName: "store-test")
        #expect(first == second)
    }

    @Test("A pre-seeded store is never minted into")
    func existingWins() async throws {
        let existing = Identity(certPem: "cert", keyPem: "key", uniqueID: "A1B2C3D4E5F60718")
        let store = EphemeralIdentityStore(existing)
        let got = try await store.loadOrCreate(using: Dusk(), commonName: "store-test")
        #expect(got == existing)
    }

    /// The Keychain is only reachable from a signed bundle, which a SwiftPM
    /// test binary is not. Treated as a skip rather than a failure: what is
    /// being checked is that the code path works where a keychain exists, not
    /// that this runner has one.
    @Test("The Keychain store round-trips where a keychain is reachable")
    func keychainRoundTrips() async throws {
        let store = KeychainIdentityStore(service: "dev.dusk.app.test", account: "round-trip")
        let identity = Identity(certPem: "cert-pem", keyPem: "key-pem", uniqueID: "A1B2C3D4E5F60718")
        do {
            try store.clear()
            try store.save(identity)
            #expect(try store.load() == identity)
            // Saving twice must update, not fail with a duplicate.
            let second = Identity(certPem: "cert-2", keyPem: "key-2", uniqueID: "A1B2C3D4E5F60718")
            try store.save(second)
            #expect(try store.load() == second)
            try store.clear()
            #expect(try store.load() == nil)
        } catch IdentityStoreError.keychain(let status) {
            print("skipping: no keychain reachable from this test binary (OSStatus \(status))")
        }
    }
}

@Suite("The grid's state")
struct HostRegistryTests {
    @Test("A manually added machine shows as found but not yet asked")
    @MainActor
    func addedMachineStartsUnknown() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "192.168.1.50")
        #expect(registry.machines.count == 1)
        #expect(registry.machines[0].name == "192.168.1.50")
        #expect(registry.machines[0].reachability == .unknown)
        #expect(registry.machines[0].isOnline == false)
    }

    @Test("The same address is not added twice")
    @MainActor
    func noDuplicateAddresses() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "192.168.1.50", name: "tower")
        registry.add(address: "192.168.1.50", name: "tower-again")
        #expect(registry.machines.count == 1)
        #expect(registry.machines[0].name == "tower")
    }

    /// The bug this is here to prevent: one tower on Wi-Fi and a VPN
    /// advertises twice and would otherwise be two cards.
    @Test("Two addresses for one machine collapse to the faster one")
    @MainActor
    func duplicatesCollapse() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "10.8.0.4", name: "tower-vpn")
        registry.add(address: "192.168.1.50", name: "tower-lan")

        let slow = Host(
            uniqueID: "TOWER", hostname: "tower", rttMs: 80, pairing: .paired,
            activity: .idle, details: .init(hostname: "tower", mac: nil, appVersion: nil, localIp: nil),
            authenticated: true)
        let fast = Host(
            uniqueID: "TOWER", hostname: "tower", rttMs: 3, pairing: .paired,
            activity: .idle, details: .init(hostname: "tower", mac: nil, appVersion: nil, localIp: nil),
            authenticated: true)

        registry.apply(.success(slow), to: "10.8.0.4")
        registry.apply(.success(fast), to: "192.168.1.50")
        registry.collapseDuplicates()

        #expect(registry.machines.count == 1)
        #expect(registry.machines[0].address == "192.168.1.50", "the LAN address is the fast one")
        #expect(registry.machines[0].id == "TOWER")
    }

    @Test("A machine that has not answered yet is never folded away")
    @MainActor
    func unidentifiedSurvivesCollapse() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "192.168.1.50")
        registry.add(address: "192.168.1.51")
        registry.collapseDuplicates()
        // Neither has a uniqueID, so there is nothing to fold on and both
        // must still be there.
        #expect(registry.machines.count == 2)
    }

    /// A card must not keep claiming "paired and idle" about a machine it can
    /// no longer reach.
    @Test("Going offline clears what is now only stale")
    @MainActor
    func offlineClearsStaleState() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "192.168.1.50")
        registry.apply(
            .success(
                Host(
                    uniqueID: "T", hostname: "tower", rttMs: 5, pairing: .paired,
                    activity: .hosting(appID: "881448767", appName: nil),
                    details: .init(hostname: "tower", mac: nil, appVersion: nil, localIp: nil),
                    authenticated: true)), to: "192.168.1.50")
        #expect(registry.machines[0].pairing == .paired)

        registry.apply(.failure(DuskError.failed("the host is unreachable")), to: "192.168.1.50")
        #expect(registry.machines[0].reachability == .offline(why: "the host is unreachable"))
        #expect(registry.machines[0].pairing == .unknown)
        #expect(registry.machines[0].activity == .unknown)
    }

    @Test("The host's own name wins over the one Bonjour advertised")
    @MainActor
    func hostNameWins() {
        let registry = HostRegistry(identity: nil)
        registry.add(address: "192.168.1.50", name: "Michael’s Mac mini")
        registry.apply(
            .success(
                Host(
                    uniqueID: "M", hostname: "Michaels-Mini", rttMs: 1, pairing: .unknown,
                    activity: .idle,
                    details: .init(hostname: "Michaels-Mini", mac: nil, appVersion: nil, localIp: nil),
                    authenticated: false)), to: "192.168.1.50")
        #expect(registry.machines[0].name == "Michaels-Mini")
    }
}

@Suite("Against the real network")
struct LiveRegistryTests {
    /// The whole stack at once: Bonjour finds machines, each is resolved to
    /// an address, and each is probed through the C ABI into Rust.
    ///
    /// `DUSK_LIVE=1 swift test` to run it. Off by default because it needs
    /// Sunshine on the network and an empty network is not a failure.
    @Test(
        "Discovery and probing find the machines on this network",
        .enabled(if: ProcessInfo.processInfo.environment["DUSK_LIVE"] != nil),
        .timeLimit(.minutes(1))
    )
    @MainActor
    func findsRealMachines() async throws {
        let registry = HostRegistry(identity: nil)
        registry.start(every: .seconds(2))
        defer { registry.stop() }

        // Bonjour, a resolve per host and a probe per host: a few seconds.
        for _ in 0..<20 where registry.machines.allSatisfy({ !$0.isOnline }) {
            try await Task.sleep(for: .milliseconds(500))
        }

        for machine in registry.machines {
            print("  \(machine.name)  [\(machine.address)]  \(machine.reachability)")
            print("      id=\(machine.uniqueID ?? "—")  pairing=\(machine.pairing)  activity=\(machine.activity)")
        }
        #expect(registry.machines.contains { $0.isOnline }, "no machine answered")
        // Every machine that answered reported Sunshine's own id, which is
        // what the grid keys on.
        #expect(registry.machines.filter(\.isOnline).allSatisfy { $0.uniqueID != nil })
    }
}
