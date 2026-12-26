import Foundation
import Testing

@testable import DuskKit

/// Which hosts are on this network, and which are somewhere else.
///
/// Worth its own suite because the answer decides the bitrate ceiling, and
/// the previous answer — a latency threshold of 15 ms — put *both* hosts on
/// the first real run into the remote bucket while they sat on the same
/// Wi-Fi as the device.
@Suite("Where a host is")
struct HostAddressTests {

    @Test("Private IPv4 is this network")
    func privateFour() {
        for address in [
            "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.254",
            "192.168.1.50", "192.168.255.1", "127.0.0.1", "169.254.10.3",
        ] {
            #expect(HostAddress(address) == .thisNetwork, "\(address)")
        }
    }

    @Test("The edges of 172.16/12 are not 172 generally")
    func theAwkwardPrivateRange() {
        // 172.15 and 172.32 are ordinary routable addresses, and treating
        // the whole of 172/8 as private is the classic way to get this
        // wrong.
        #expect(HostAddress("172.15.0.1") == .elsewhere)
        #expect(HostAddress("172.32.0.1") == .elsewhere)
        #expect(HostAddress("172.16.0.1") == .thisNetwork)
        #expect(HostAddress("172.31.0.1") == .thisNetwork)
    }

    @Test("Carrier-grade NAT is a tunnel, and its edges are exact")
    func cgnat() {
        // 100.64.0.0/10, which is what a tailnet hands out.
        #expect(HostAddress("100.64.0.1") == .tunnel)
        #expect(HostAddress("100.84.12.7") == .tunnel)
        #expect(HostAddress("100.127.255.254") == .tunnel)
        // Either side of it is ordinary public space.
        #expect(HostAddress("100.63.255.255") == .elsewhere)
        #expect(HostAddress("100.128.0.1") == .elsewhere)
    }

    @Test("Public IPv4 is elsewhere")
    func publicFour() {
        for address in ["8.8.8.8", "1.1.1.1", "203.0.113.7"] {
            #expect(HostAddress(address) == .elsewhere, "\(address)")
        }
    }

    @Test("Link-local and unique-local IPv6 are this network")
    func privateSix() {
        #expect(HostAddress("fe80::1") == .thisNetwork)
        #expect(HostAddress("fe80::18a1:2bff:fe3c:4d5e") == .thisNetwork)
        #expect(HostAddress("fd00::1") == .thisNetwork)
        #expect(HostAddress("fc00::1") == .thisNetwork)
        #expect(HostAddress("::1") == .thisNetwork)
    }

    @Test("A tailnet's own IPv6 prefix is a tunnel, not a local address")
    func tailscaleSix() {
        // fd7a:115c:a1e0::/48 sits inside fc00::/7, so checking unique-local
        // first would call every tailnet address a LAN and ask a tunnel for
        // 80 Mbps.
        #expect(HostAddress("fd7a:115c:a1e0::1") == .tunnel)
        #expect(HostAddress("fd7a:115c:a1e0:ab12:4843:cd96:1234:5678") == .tunnel)
        // One group different and it is an ordinary unique-local address.
        #expect(HostAddress("fd7a:115c:a1e1::1") == .thisNetwork)
    }

    @Test("Public IPv6 is elsewhere")
    func publicSix() {
        #expect(HostAddress("2606:4700:4700::1111") == .elsewhere)
        #expect(HostAddress("2001:db8::1") == .elsewhere)
    }

    @Test("An IPv4 address wearing IPv6 clothing is read as the address it is")
    func mapped() {
        #expect(HostAddress("::ffff:192.168.1.50") == .thisNetwork)
        #expect(HostAddress("::ffff:8.8.8.8") == .elsewhere)
    }

    @Test("A zone and brackets are not part of the address")
    func tidying() {
        // What resolving a Bonjour service on a plain LAN actually yields.
        #expect(HostAddress("fe80::1%en0") == .thisNetwork)
        #expect(HostAddress("192.168.50.33%en1") == .thisNetwork)
        #expect(HostAddress("[fd00::1]") == .thisNetwork)
        #expect(HostAddress(" 10.0.0.1 ") == .thisNetwork)
    }

    @Test("A Bonjour name is this network; any other name is not")
    func names() {
        #expect(HostAddress("workshop.local") == .thisNetwork)
        #expect(HostAddress("WORKSHOP.LOCAL") == .thisNetwork)
        // Could be anything, and the cost of guessing wrong is asymmetric:
        // a LAN host capped is readable, a phone connection asked for
        // 80 Mbps is a slideshow.
        #expect(HostAddress("example.invalid") == .elsewhere)
        #expect(HostAddress("") == .elsewhere)
    }

    // ------------------------------------------------------- the ceiling

    @Test("Only a very slow answer moves a local host to the remote cap")
    func latencyIsABackstop() {
        let local = HostAddress("192.168.1.50")
        #expect(local.network(rttMs: 0) == .local)
        #expect(local.network(rttMs: 90) == .local)
        #expect(local.network(rttMs: StreamSettings.Network.tooSlowForLocal) == .local)
        #expect(local.network(rttMs: StreamSettings.Network.tooSlowForLocal + 1) == .remote)
    }

    @Test("Nothing makes a tunnel or a public address local")
    func noLatencyMakesATunnelLocal() {
        #expect(HostAddress("100.84.3.9").network(rttMs: 0) == .remote)
        #expect(HostAddress("8.8.8.8").network(rttMs: 0) == .remote)
    }

    @Test("A LAN host gets a LAN's bitrate end to end")
    func thebitrateThatFollows() {
        // The whole point: 1080p60 on this network is 20 Mbps, not the
        // 15 Mbps remote cap that both hosts were getting.
        let settings = StreamSettings.forStream(
            size: (1920, 1080),
            network: .seen(address: "192.168.1.50", rttMs: 90))
        #expect(settings.bitrateKbps == 20_000)
    }
}
