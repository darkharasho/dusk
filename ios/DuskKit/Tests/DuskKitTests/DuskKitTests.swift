import Foundation
import Network
import Testing

@testable import DuskKit

/// These run against the macOS slice of `libdusk_ffi.a`, so they exercise the
/// real bridge — the same C ABI an iOS build links, the same Rust behind it.
/// What they cannot cover is iOS itself; that needs a simulator.
@Suite("The bridge to dusk-core")
struct BridgeTests {
    @Test("The library is linked and strings cross intact")
    func versionCrosses() async throws {
        let version = try await Dusk().version()
        #expect(!version.isEmpty)
        // Matches the crate version, so a stale library is visible rather
        // than silently answering something plausible.
        #expect(version.split(separator: ".").count == 3)
    }

    @Test("An identity comes back as usable PEM")
    func identityCrosses() async throws {
        let identity = try await Dusk().generateIdentity(commonName: "dusk-kit-test")
        #expect(identity.certPem.hasPrefix("-----BEGIN CERTIFICATE-----"))
        #expect(identity.keyPem.contains("PRIVATE KEY"))
    }

    @Test("Minting twice makes two different clients")
    func identityIsFresh() async throws {
        let dusk = Dusk()
        let first = try await dusk.generateIdentity(commonName: "dusk-kit-test")
        let second = try await dusk.generateIdentity(commonName: "dusk-kit-test")
        // Each is a separate client to every host, which is why a caller has
        // to store the one it minted.
        #expect(first.certPem != second.certPem)
    }

    @Test("An unreachable host is a described failure, not a crash")
    func unreachableHostThrows() async throws {
        do {
            // Port 1: nothing listens, and the connection is refused fast.
            _ = try await Dusk().probe("127.0.0.1", port: 1)
            Issue.record("a probe of a dead port should not have succeeded")
        } catch DuskError.failed(let why) {
            #expect(!why.isEmpty)
        }
    }

    @Test("A TLS probe with a nonsense identity says which part was wrong")
    func badIdentityThrows() async throws {
        let nonsense = Identity(certPem: "not a certificate", keyPem: "nor this", uniqueID: "A1B2C3D4E5F60718")
        do {
            _ = try await Dusk().probe("127.0.0.1", port: 1, as: nonsense)
            Issue.record("a nonsense identity should not have built a client")
        } catch DuskError.failed(let why) {
            #expect(why.contains("usable identity"))
        }
    }

    /// Against a real host: `DUSK_TEST_HOST=192.168.x.y swift test`.
    ///
    /// The same escape hatch the Rust side uses, so one address exercises
    /// both. Skipped rather than failed when unset — most runs have no
    /// Sunshine on the network.
    @Test("A real host answers with its name", .enabled(if: ProcessInfo.processInfo.environment["DUSK_TEST_HOST"] != nil))
    func realHostAnswers() async throws {
        let address = ProcessInfo.processInfo.environment["DUSK_TEST_HOST"]!
        let host = try await Dusk().probe(address)
        #expect(host.hostname?.isEmpty == false)
        // Over the plain port this is all Sunshine will say about pairing.
        #expect(host.pairing == .unknown)
        #expect(host.authenticated == false)
    }
}

@Suite("Decoding what core sends")
struct DecodingTests {
    /// Guards the seam most likely to rot: core renames a field, and Swift
    /// decodes `nil` instead of failing. These are the exact shapes
    /// `serde` emits for `PairingState` and `Activity`.
    @Test("A hosting reply decodes to the app it is running")
    func hostingDecodes() throws {
        let json = """
            {"uniqueId":"ABC","hostname":"tower","rttMs":4,
             "pairing":{"kind":"paired"},
             "activity":{"kind":"hosting","appId":"881448767","appName":null},
             "details":{"hostname":"tower","mac":null,"appVersion":"0.23.1","localIp":"10.0.0.2"},
             "authenticated":true}
            """
        let host = try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        #expect(host.uniqueID == "ABC")
        #expect(host.pairing == .paired)
        #expect(host.activity == .hosting(appID: "881448767", appName: nil))
        #expect(host.details.appVersion == "0.23.1")
        #expect(host.rttMs == 4)
    }

    @Test("An idle, unpaired reply decodes")
    func idleDecodes() throws {
        let json = """
            {"uniqueId":null,"hostname":"mini","rttMs":11,
             "pairing":{"kind":"notPaired"},"activity":{"kind":"idle"},
             "details":{"hostname":"mini","mac":null,"appVersion":null,"localIp":null},
             "authenticated":true}
            """
        let host = try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        #expect(host.pairing == .notPaired)
        #expect(host.activity == .idle)
        #expect(host.uniqueID == nil)
    }

    @Test("A pairing state this build does not know reads as unknown")
    func unknownPairingDegrades() throws {
        // A newer core adding a state must not make an older client throw.
        let json = """
            {"uniqueId":null,"hostname":null,"rttMs":0,
             "pairing":{"kind":"somethingNewer"},"activity":{"kind":"idle"},
             "details":{"hostname":null,"mac":null,"appVersion":null,"localIp":null},
             "authenticated":false}
            """
        let host = try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        #expect(host.pairing == .unknown)
    }
}

@Suite("Bonjour discovery")
struct BrowserTests {
    @Test("The service type is the one Moonlight browses for")
    func serviceType() {
        // Shared with the Rust side's `discovery::SERVICE_TYPE`, minus the
        // trailing `.local.` that `mdns-sd` wants and `NWBrowser` does not.
        #expect(HostBrowser.serviceType == "_nvstream._tcp")
    }

    @Test("An IPv6 scope is stripped, because Sunshine's URL cannot carry it")
    func ipv6ScopeStripped() {
        let scoped = NWEndpoint.hostPort(host: .ipv6(IPv6Address("fe80::1%en0")!), port: 47989)
        #expect(HostBrowser.address(of: scoped) == "fe80::1")
    }

    @Test("An IPv4 address survives intact")
    func ipv4Kept() {
        let v4 = NWEndpoint.hostPort(host: .ipv4(IPv4Address("192.168.1.50")!), port: 47989)
        #expect(HostBrowser.address(of: v4) == "192.168.1.50")
    }

    /// The bug a live run found: on a plain LAN, resolving a Bonjour service
    /// yields an interface-scoped *IPv4* address. Left on, it reaches reqwest
    /// as "invalid international domain name" and every host reads as
    /// offline. Only IPv6 was being unscoped.
    @Test("An IPv4 scope is stripped, as a resolve on a real LAN produces one")
    func ipv4ScopeStripped() {
        let scoped = NWEndpoint.hostPort(
            host: .ipv4(IPv4Address("192.168.50.33%en1")!), port: 47989)
        #expect(HostBrowser.address(of: scoped) == "192.168.50.33")
    }

    @Test("An unresolved service endpoint yields no address")
    func serviceEndpointHasNoAddress() {
        let service = NWEndpoint.service(
            name: "tower", type: HostBrowser.serviceType, domain: "local", interface: nil)
        #expect(HostBrowser.address(of: service) == nil)
    }

    /// Starting a browser must not trap even where there is nothing to find,
    /// which is the usual case in CI.
    @Test("A browser starts and can be stopped")
    func browserStartsAndStops() async throws {
        let browser = HostBrowser()
        let stream = await browser.hosts()
        let probe = Task {
            for await _ in stream { break }
        }
        try? await Task.sleep(for: .milliseconds(300))
        await browser.stop()
        probe.cancel()
    }
}
