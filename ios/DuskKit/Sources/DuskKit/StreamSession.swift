import CDuskFFI
import Foundation

/// Which machine to stream from, and as whom.
///
/// Everything a session needs that is not a setting. The identity is this
/// device's own — the one in the Keychain that hosts already trust — and
/// `serverCertPem` is what that host handed over when it paired, so the
/// request is made to the machine that was paired with rather than to
/// whatever answers at the address today.
public struct StreamTarget: Sendable, Equatable {
    public let address: String
    public let httpsPort: UInt16
    public let identity: Identity
    /// The host's certificate, from ``PairedHosts``. Optional only because a
    /// caller may not have one; without it nothing is pinned, which is the
    /// state a device that has never paired is in anyway.
    public let serverCertPem: String?
    /// Which app. Empty means the desktop, which the bridge looks up in the
    /// host's own list — Sunshine numbers it differently on every machine.
    public let appID: String

    public init(
        address: String,
        httpsPort: UInt16 = Dusk.tlsPort,
        identity: Identity,
        serverCertPem: String? = nil,
        appID: String = ""
    ) {
        self.address = address
        self.httpsPort = httpsPort
        self.identity = identity
        self.serverCertPem = serverCertPem
        self.appID = appID
    }
}

/// What the host said when it started the session.
///
/// Decoded from what `dusk_stream_begin` answers, which is
/// `dusk_core::launch::StreamSession`.
public struct StreamSession: Codable, Sendable, Equatable {
    /// The host was already streaming and this rejoined that session.
    ///
    /// Not a detail: resuming leaves the host's desktop exactly as it was,
    /// which is what makes coming back after the app was backgrounded work
    /// rather than restarting someone's session under them.
    public let resumed: Bool
    public let rtspSessionUrl: String?
    public let appVersion: String
    public let gfeVersion: String?
    public let serverCodecModeSupport: Int32
    /// This session's input key, as hex.
    ///
    /// A secret with a short life. It goes to `LiStartConnection` and
    /// nowhere else; nothing in Dusk prints it, and `CustomStringConvertible`
    /// is written by hand below so a stray interpolation cannot either.
    public let riKey: String
    public let riKeyId: Int32
    public let width: UInt32
    public let height: UInt32
    public let fps: UInt32
    public let audioConfiguration: UInt32

    /// The key as the sixteen bytes the decoder wants.
    ///
    /// `nil` for a reply that is not sixteen bytes of hex, which is a bridge
    /// that has gone wrong rather than a host that has.
    public var riKeyBytes: Data? {
        guard riKey.count == 32 else { return nil }
        var bytes = Data(capacity: 16)
        var index = riKey.startIndex
        while index < riKey.endIndex {
            let next = riKey.index(index, offsetBy: 2)
            guard let byte = UInt8(riKey[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}

extension StreamSession: CustomStringConvertible {
    /// Hand-written so a `print` or an error message cannot carry the
    /// session key. The same reason `ClientIdentity`'s `Debug` is
    /// hand-written in the Rust.
    public var description: String {
        "StreamSession(\(width)x\(height)@\(fps), resumed: \(resumed), key: <redacted>)"
    }
}

extension Dusk {
    /// Start — or rejoin — a session on a host.
    ///
    /// Blocks while the host starts the app, which on a machine that has to
    /// switch display modes first is seconds. `Dusk` is an actor, so the
    /// `await` says so.
    ///
    /// Throws ``DuskError/failed(_:)`` with words for a person. The one
    /// failure worth branching on is a host that no longer recognises this
    /// device, which arrives as ``DuskError/notPaired``: "pair again" is a
    /// different offer from "try again".
    public func beginStream(
        _ target: StreamTarget, _ settings: StreamSettings, extraQuery: String = ""
    ) throws -> StreamSession {
        let json = try Self.requestJSON(target, settings, extraQuery: extraQuery)
        return try decode(StreamSession.self, from: json.withCString(dusk_stream_begin))
    }

    /// Tell the host the session is over.
    ///
    /// Best effort, and nothing waits on it. What it buys is the host
    /// closing the session down now rather than when the stream times out,
    /// which is the difference between a machine that can be streamed to
    /// again at once and one that reads as busy for the next half minute.
    @discardableResult
    public func cancelStream(
        _ target: StreamTarget, _ settings: StreamSettings, extraQuery: String = ""
    ) throws -> Bool {
        let json = try Self.requestJSON(target, settings, extraQuery: extraQuery)
        return try decode(Bool.self, from: json.withCString(dusk_stream_cancel))
    }

    /// The one document both calls take.
    ///
    /// Built here rather than in each: the two have to agree about the
    /// identity and the pinned certificate, and a `/cancel` sent as a
    /// different client is a `/cancel` the host ignores.
    ///
    /// `extraQuery` is `LiGetLaunchUrlQueryParameters()`, passed in rather
    /// than read here: DuskKit is compiled both into the app, where the
    /// streaming client is linked, and by `swift test`, where it is not. A
    /// hardcoded copy would also be a copy to keep in step with a submodule,
    /// and the string says which version of the protocol the linked library
    /// speaks — a stale one has the host encrypt a stream this client cannot
    /// read.
    static func requestJSON(
        _ target: StreamTarget, _ settings: StreamSettings, extraQuery: String = ""
    ) throws -> String {
        var fields: [String: Any] = [
            "address": target.address,
            "httpsPort": Int(target.httpsPort),
            "certPem": target.identity.certPem,
            "keyPem": target.identity.keyPem,
            "uniqueId": target.identity.uniqueID,
            "appId": target.appID,
            "width": Int(settings.width),
            "height": Int(settings.height),
            "fps": Int(settings.fps),
            // On, and the name is misleading: for Sunshine this is the flag
            // that says "change the display to the size I asked for".
            //
            // Measured on a Windows host, which logged `"Optimize game
            // settings" is not set in the client! Resolution will not be
            // changed` and left its virtual display at 800x600 — then padded
            // that into the stream, which is where the black bars came from.
            // The old reasoning here, that it would merely change resolution
            // twice, is a game client's: asking a host for a screen the shape
            // of this device is the whole point of Dusk's stream, and this is
            // the flag that asks.
            "sops": true,
            "playAudioOnHost": false,
            "extraQuery": extraQuery,
        ]
        if let cert = target.serverCertPem {
            fields["serverCertPem"] = cert
        }
        let data = try JSONSerialization.data(withJSONObject: fields)
        guard let json = String(data: data, encoding: .utf8) else {
            throw DuskError.undecodable("a stream request would not encode")
        }
        return json
    }
}
