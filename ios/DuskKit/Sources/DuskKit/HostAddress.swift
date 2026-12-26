import Foundation
import Network

/// What kind of network an address is on.
///
/// # Why this replaced a latency test
///
/// The bitrate ceiling used to be chosen from ``Host/rttMs``: above 15 ms
/// was remote, and remote is capped at 15 Mbps. Both of the hosts in the
/// first real run were on the same Wi-Fi as the device and both were capped,
/// which is most of why the picture looked the way it did.
///
/// The number was never a round trip. `rttMs` times a whole HTTPS request —
/// a TCP connect, a fresh TLS handshake with a client certificate, a
/// request, an answer — over Wi-Fi, against a host that is also busy. Fifteen
/// milliseconds is not a generous budget for that on a *LAN*; it is roughly
/// the cost of doing it at all.
///
/// An address, by contrast, says what it says. A machine at 192.168.x.x is
/// on this network whether its first handshake took 4 ms or 90, and a
/// machine at a Tailscale address is through a tunnel however fast the
/// tunnel happens to be.
public enum HostAddress: Sendable, Equatable {
    /// Somewhere on this network: RFC 1918, link-local, a unique local
    /// address, loopback, or a `.local` name.
    case thisNetwork
    /// Through a tunnel. Carrier-grade NAT space, which is what Tailscale
    /// hands out, and Tailscale's own IPv6 prefix.
    case tunnel
    /// A routable address, or a name that is not `.local`.
    case elsewhere

    /// What an address looks like.
    ///
    /// Takes a zone (`fe80::1%en0`) and brackets (`[::1]`), because both
    /// turn up: a Bonjour resolution on a plain LAN yields an
    /// interface-scoped address, and a URL-shaped one arrives in brackets.
    public init(_ address: String) {
        let bare = Self.bare(address)

        if let v4 = IPv4Address(bare) {
            self = Self.of(v4.rawValue)
        } else if let v6 = IPv6Address(bare) {
            self = Self.of6(v6.rawValue)
        } else if bare.lowercased().hasSuffix(".local") {
            // What Bonjour names a machine on this network.
            self = .thisNetwork
        } else {
            // Any other name could be anything, and the cost of guessing
            // wrong is asymmetric: a LAN host capped at 15 Mbps is a
            // readable desktop, and a host over somebody's phone connection
            // asked for 80 is a slideshow. Names are also the rare case —
            // the grid resolves a service to an address before it probes.
            self = .elsewhere
        }
    }

    /// Which bitrate ceiling this address deserves.
    ///
    /// Latency still has a say, but only at the far end of the scale: a host
    /// on this network that takes more than
    /// ``StreamSettings/Network/tooSlowForLocal`` to answer is not on a link
    /// that will carry 80 Mbps, whatever its address says. A congested
    /// 2.4 GHz network looks exactly like that.
    public func network(rttMs: UInt32) -> StreamSettings.Network {
        switch self {
        case .tunnel, .elsewhere:
            return .remote
        case .thisNetwork:
            return rttMs > StreamSettings.Network.tooSlowForLocal ? .remote : .local
        }
    }

    // -------------------------------------------------------------- IPv4

    private static func of(_ bytes: Data) -> HostAddress {
        guard bytes.count == 4 else { return .elsewhere }
        let b = [UInt8](bytes)
        switch b[0] {
        case 10: return .thisNetwork
        case 127: return .thisNetwork
        // 100.64.0.0/10 — carrier-grade NAT, and what Tailscale hands every
        // machine on a tailnet.
        case 100 where b[1] >= 64 && b[1] <= 127: return .tunnel
        case 169 where b[1] == 254: return .thisNetwork
        case 172 where b[1] >= 16 && b[1] <= 31: return .thisNetwork
        case 192 where b[1] == 168: return .thisNetwork
        default: return .elsewhere
        }
    }

    // -------------------------------------------------------------- IPv6

    private static func of6(_ bytes: Data) -> HostAddress {
        guard bytes.count == 16 else { return .elsewhere }
        let b = [UInt8](bytes)

        // ::1
        if b.dropLast().allSatisfy({ $0 == 0 }) && b[15] == 1 { return .thisNetwork }
        // fd7a:115c:a1e0::/48 — Tailscale's own prefix. Checked before the
        // unique-local test below, which it is otherwise inside.
        if b[0] == 0xfd, b[1] == 0x7a, b[2] == 0x11, b[3] == 0x5c, b[4] == 0xa1, b[5] == 0xe0 {
            return .tunnel
        }
        // fe80::/10, link-local.
        if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return .thisNetwork }
        // fc00::/7, unique local — somebody's own network, by definition.
        if b[0] & 0xfe == 0xfc { return .thisNetwork }
        // An IPv4 address in IPv6 clothing, which is what a dual-stack
        // resolver hands back for a LAN host.
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff {
            return of(Data(b[12..<16]))
        }
        return .elsewhere
    }

    // ------------------------------------------------------------ tidying

    /// The address without its zone or its brackets.
    static func bare(_ address: String) -> String {
        var text = address.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            text = String(text[text.index(after: text.startIndex)..<close])
        }
        if let percent = text.firstIndex(of: "%") {
            text = String(text[text.startIndex..<percent])
        }
        return text
    }
}

extension StreamSettings.Network {
    /// Above this, a host on this network is not on a link worth asking for
    /// 80 Mbps — a congested network, or a machine too busy to answer.
    ///
    /// Deliberately far above anything a LAN does when it is working: this
    /// is a backstop, not a measurement, and the mistake being corrected was
    /// a threshold low enough to catch every host on the network.
    public static let tooSlowForLocal: UInt32 = 150
}
