import CDuskFFI
import Foundation

/// What a host said when Dusk asked.
///
/// Decoded straight from the JSON `dusk-core` already produces, so these
/// names track the Rust types rather than being restated by hand.
public struct Host: Codable, Sendable, Equatable {
    /// Sunshine's stable per-host id. Prefer it over the address as a key:
    /// one machine reachable at two addresses has one `uniqueID`.
    public let uniqueID: String?
    public let hostname: String?
    public let rttMs: UInt32
    public let pairing: Pairing
    public let activity: Activity
    public let details: Details
    /// Whether the answer came from the TLS port with a certificate
    /// presented. `pairing` means nothing unless this is true.
    public let authenticated: Bool

    private enum CodingKeys: String, CodingKey {
        case uniqueID = "uniqueId"
        case hostname, rttMs, pairing, activity, details, authenticated
    }

    public struct Details: Codable, Sendable, Equatable {
        public let hostname: String?
        public let mac: String?
        public let appVersion: String?
        public let localIp: String?
    }

    /// Mirrors core's `PairingState`, which is `{"kind":"paired"}` on the wire.
    public enum Pairing: String, Codable, Sendable {
        case paired, notPaired, unknown

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            let kind = try c.decode(String.self, forKey: .kind)
            self = Pairing(rawValue: kind) ?? .unknown
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(rawValue, forKey: .kind)
        }

        private enum Key: String, CodingKey { case kind }
    }

    /// Mirrors core's `Activity`: idle, or hosting with an optional app.
    public enum Activity: Codable, Sendable, Equatable {
        case idle
        case hosting(appID: String?, appName: String?)
        case unknown

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            switch try c.decode(String.self, forKey: .kind) {
            case "idle": self = .idle
            case "hosting":
                self = .hosting(
                    appID: try c.decodeIfPresent(String.self, forKey: .appId),
                    appName: try c.decodeIfPresent(String.self, forKey: .appName))
            default: self = .unknown
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            switch self {
            case .idle: try c.encode("idle", forKey: .kind)
            case .unknown: try c.encode("unknown", forKey: .kind)
            case .hosting(let id, let name):
                try c.encode("hosting", forKey: .kind)
                try c.encodeIfPresent(id, forKey: .appId)
                try c.encodeIfPresent(name, forKey: .appName)
            }
        }

        private enum Key: String, CodingKey { case kind, appId, appName }
    }
}

/// This client's identity. A host binds a pairing to exactly these bytes.
///
/// Mint once with ``Dusk/generateIdentity(commonName:)`` and keep it — the
/// Keychain, not `UserDefaults`. Minting again makes a different client that
/// has to pair again.
public struct Identity: Codable, Sendable, Equatable {
    public let certPem: String
    public let keyPem: String
    /// The id a host files this client's pairing under.
    ///
    /// Sunshine keys its paired-client list on it, so every request about
    /// this pairing has to carry the same one. Minted with the certificate
    /// and stored with it: an identity without its id cannot pair, and an id
    /// without its certificate pairs as a client that cannot then connect.
    public let uniqueID: String

    private enum CodingKeys: String, CodingKey {
        case certPem, keyPem
        case uniqueID = "uniqueId"
    }

    public init(certPem: String, keyPem: String, uniqueID: String) {
        self.certPem = certPem
        self.keyPem = keyPem
        self.uniqueID = uniqueID
    }
}

public enum DuskError: Error, Equatable {
    /// The library refused the arguments outright — the only failure it does
    /// not describe in words.
    case rejectedArguments
    /// What core said went wrong, in its own words. Safe to show.
    case failed(String)
    /// The PIN did not match. The one failure worth offering a retry for,
    /// which is why it is a case of its own rather than a string to read:
    /// matching on the wording would break the next time it improves.
    case wrongPin
    /// Nothing went wrong: this host is not one this device can pair with
    /// silently, so the PIN is the way in. A case of its own because it is
    /// not a failure to report — showing it as one would put an error in
    /// front of someone whose pairing is about to work.
    case usePin(String)
    /// The host does not recognise this device any more — it has forgotten
    /// the pairing, or minted a new certificate. A case of its own because
    /// what it needs is pairing, and offering "try again" to someone whose
    /// host has forgotten them is offering a button that cannot work.
    case notPaired(String)
    /// The host took the request and never answered it.
    ///
    /// A case of its own because of what it may mean: a Mac whose display
    /// was asleep blocks its own launch while the screen wakes, and the
    /// right answer there is to wait and ask again rather than to put a
    /// failure in front of someone. See ``HostWaking``.
    case timedOut(String)
    /// Nothing answered at the address — refused, reset, or gone.
    ///
    /// Ordinarily a failure to report. It is also what a host looks like for
    /// the minute its service spends restarting, which is why ``HostWaking``
    /// will sit through it *after* a timeout and not before one.
    case unreachable(String)
    case undecodable(String)
}

/// Dusk's core, as Swift sees it.
///
/// An actor because the C calls block: serialising them here keeps any
/// caller from accidentally running a probe on the main thread, and the
/// `await` at each call site makes that visible.
public actor Dusk {
    public init() {}

    /// Sunshine's plain GameStream port.
    public static let plainPort: UInt16 = 47989
    /// Sunshine's TLS port, the only one that can answer "are we paired".
    public static let tlsPort: UInt16 = 47984

    /// Which Dusk the linked library is. A smoke test for the whole bridge.
    public func version() throws -> String {
        try decode(String.self, from: dusk_version())
    }

    /// Mint an identity for this device. See ``Identity``.
    public func generateIdentity(commonName: String) throws -> Identity {
        try decode(Identity.self, from: commonName.withCString(dusk_identity_generate))
    }

    /// Is the host up, and is it busy?
    ///
    /// Cannot tell paired from unpaired: Sunshine answers `PairStatus` as 0
    /// to everyone over plain HTTP, so ``Host/pairing`` comes back
    /// ``Host/Pairing/unknown``. Use ``probe(_:port:as:)`` for that.
    public func probe(_ address: String, port: UInt16 = Dusk.plainPort) throws -> Host {
        try decode(Host.self, from: address.withCString { dusk_probe_host($0, port) })
    }

    /// Is the host up, is it busy, and does it know us?
    ///
    /// An *unpaired* host answers this with nothing but "not paired" — no
    /// id, no name, no state — so the plain port is asked as well and the
    /// answers merged below the bridge. Pass `plainPort: 0` to ask only over
    /// TLS; the grid never does, because a machine with no id cannot be
    /// folded onto one card or paired with automatically.
    public func probe(
        _ address: String,
        port: UInt16 = Dusk.tlsPort,
        plainPort: UInt16 = Dusk.plainPort,
        as identity: Identity
    ) throws -> Host {
        try decode(
            Host.self,
            from: address.withCString { a in
                identity.certPem.withCString { c in
                    identity.keyPem.withCString { k in
                        dusk_probe_host_tls(a, port, plainPort, c, k)
                    }
                }
            })
    }

    // ------------------------------------------------------------- decoding

    /// Take ownership of a reply, decode it, and free it.
    ///
    /// `defer` rather than a free at each exit: a decode that throws must
    /// still release the string, and this is the only place that can go
    /// wrong.
    /// `internal` rather than `private` so the calls can be grouped into
    /// files by subject — `hostScreen` lives next to the screen types it is
    /// about, not here with the probes.
    /// `nonisolated` because it reads nothing of the actor's: that is what
    /// lets a call which blocks for a minute — a pairing — run without
    /// holding up every probe behind it.
    nonisolated func decode<T: Decodable>(_ type: T.Type, from ptr: UnsafeMutablePointer<CChar>?)
        throws -> T
    {
        guard let ptr else { throw DuskError.rejectedArguments }
        defer { dusk_string_free(ptr) }

        let json = String(cString: ptr)
        guard let data = json.data(using: .utf8) else {
            throw DuskError.undecodable(json)
        }
        let reply: Reply<T>
        do {
            reply = try JSONDecoder().decode(Reply<T>.self, from: data)
        } catch {
            throw DuskError.undecodable("\(error): \(json)")
        }
        guard reply.ok, let value = reply.value else {
            // `kind` is the handle, `error` the words. A failure with no
            // kind is an ordinary one and is reported as it was described.
            if reply.kind == "wrongPin" {
                throw DuskError.wrongPin
            }
            if reply.kind == "notPaired" {
                throw DuskError.notPaired(
                    reply.error ?? "That machine no longer recognises this device.")
            }
            if reply.kind == "timedOut" {
                throw DuskError.timedOut(
                    reply.error ?? "That machine took the request and never answered it.")
            }
            if reply.kind == "unreachable" {
                throw DuskError.unreachable(reply.error ?? "Dusk could not reach that machine.")
            }
            if reply.kind == "usePin" {
                throw DuskError.usePin(reply.error ?? "That machine would not pair without a PIN.")
            }
            throw DuskError.failed(reply.error ?? "Dusk failed without saying why.")
        }
        return value
    }

    private struct Reply<T: Decodable>: Decodable {
        let ok: Bool
        let value: T?
        let error: String?
        /// Absent for every failure that is not one of a known few.
        let kind: String?
    }
}
