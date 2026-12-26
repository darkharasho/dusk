import CDuskFFI
import Foundation

/// Who is signed in.
public struct AccountUser: Codable, Sendable, Equatable {
    public let id: UInt64
    public let login: String
    public let avatarURL: String

    private enum CodingKeys: String, CodingKey {
        case id, login
        case avatarURL = "avatarUrl"
    }
}

/// One machine on the account's list.
public struct AccountMachine: Codable, Sendable, Equatable, Identifiable {
    /// The machine's id on the account. The join key between this list and
    /// whatever is advertising on the network — a name will not do it, since
    /// a machine can be called one thing on the account and another over
    /// Bonjour.
    public let id: String
    public let name: String
    /// Where it said it answers, out of the sealed entry only this account's
    /// machines can open. Empty for a machine that published none.
    public let addresses: [String]
    /// It can only ever connect — another phone or tablet. Never something
    /// to offer a stream from.
    public let client: Bool
    public let thisMachine: Bool
}

/// The code to type at github.com, and what to poll with.
public struct DeviceCode: Codable, Sendable, Equatable {
    /// Kept for the polls. Not the code anyone is shown.
    public let deviceCode: String
    /// The code the person types.
    public let userCode: String
    public let verificationURL: String
    public let expiresIn: UInt64
    /// Seconds GitHub asks to be left between polls.
    public let interval: UInt64

    private enum CodingKeys: String, CodingKey {
        case deviceCode, userCode, expiresIn, interval
        case verificationURL = "verificationUrl"
    }
}

/// What the account knows, with nothing secret in it.
///
/// This is what a screen binds to. There is deliberately no way to get the
/// token or either private key out of ``Account`` — they go from the bridge
/// to the Keychain and are never handed upwards.
public struct AccountState: Sendable, Equatable {
    /// False when this build has no GitHub client ID, so signing in cannot
    /// work at all and the screen should say so.
    public let available: Bool
    public let user: AccountUser?
    public let machines: [AccountMachine]
    /// Set when GitHub has stopped accepting this sign-in, worded for a
    /// person. Shown, because the only other symptom is every machine
    /// quietly ceasing to be yours.
    public let expired: String?
    /// Set when the Keychain would not say whether this device is signed in.
    /// Shown instead of the sign-in button, which on a device that already
    /// has a sign-in would invite a second identity on the account.
    public let unreadable: String?
    /// This device's id on the account, if it has one.
    public let machine: String?

    public var isSignedIn: Bool { user != nil }

    public static let signedOut = AccountState(
        available: true, user: nil, machines: [], expired: nil, unreadable: nil, machine: nil)
}

/// What pairing by certificate left behind.
public struct PairedByCertificate: Codable, Sendable, Equatable {
    public let serverCertPem: String
    /// The id the host filed the pairing under, which is Sunshine's own.
    public let uniqueID: String
    /// False while the host has to wait for a stream to end before it can
    /// stream here. The pairing is already recorded there.
    public let ready: Bool

    private enum CodingKeys: String, CodingKey {
        case serverCertPem, ready
        case uniqueID = "uniqueId"
    }
}

/// What a machine said when asked which one it is.
public struct MachineIdentity: Codable, Sendable, Equatable {
    /// Its id on its account, or nil when it is signed out — which reads as
    /// "not one of yours" rather than as an error.
    public let machine: String?
    public let name: String
    public let version: String?
}

// ------------------------------------------------------------ the raw calls

extension Dusk {
    /// How a poll of the device flow came back.
    public enum SignInPoll: Sendable, Equatable {
        case pending
        /// GitHub asked to be left alone for five seconds longer.
        case slowDown
        /// Entered. The payload is a secret and goes straight to
        /// ``finishSignIn(stored:token:deviceName:)``.
        case token(String)
    }

    /// Whether this build can sign in at all.
    public func signInAvailable() throws -> Bool {
        struct Out: Decodable { let available: Bool }
        return try decode(Out.self, from: dusk_account_available()).available
    }

    /// Ask GitHub for a code for the person to type.
    public func beginSignIn() throws -> DeviceCode {
        try decode(DeviceCode.self, from: dusk_account_begin())
    }

    /// Ask once whether the code has been entered.
    ///
    /// One poll, deliberately: the waiting belongs to whoever is showing the
    /// code and the Cancel button beside it.
    public func pollSignIn(_ code: DeviceCode) throws -> SignInPoll {
        struct Out: Decodable {
            let status: String
            let token: Token?
            /// Opaque on purpose: nothing here reads inside it, so there is
            /// nothing in Swift that can accidentally log a field of it.
            struct Token: Decodable {
                let raw: String
                init(from decoder: any Decoder) throws {
                    let any = try decoder.singleValueContainer().decode(AnyJSON.self)
                    raw = try any.jsonString()
                }
            }
        }
        let out = try decode(Out.self, from: code.deviceCode.withCString(dusk_account_poll))
        switch (out.status, out.token) {
        case ("token", .some(let token)): return .token(token.raw)
        case ("slowDown", _): return .slowDown
        default: return .pending
        }
    }

    /// What finishing a sign-in produced: a blob for the Keychain, and who
    /// it belongs to.
    public struct SignedIn: Sendable, Equatable {
        /// The Keychain's business and nobody else's.
        let stored: String
        public let user: AccountUser
    }

    /// Record the sign-in and publish this device to the account.
    ///
    /// `stored` is whatever the Keychain already holds. It matters: signing
    /// in again as the same person keeps this device's machine id, so its
    /// entry on the account is replaced rather than joined by a stale one.
    public func finishSignIn(stored: String?, token: String, deviceName: String) throws -> SignedIn
    {
        struct Out: Decodable {
            let stored: String
            let user: AccountUser
        }
        let out = try decode(
            Out.self,
            from: withOptionalCString(stored) { s in
                token.withCString { t in
                    deviceName.withCString { n in
                        dusk_account_finish(s, t, n)
                    }
                }
            })
        return SignedIn(stored: out.stored, user: out.user)
    }

    /// The account's machine list, read from GitHub.
    ///
    /// **Goes to GitHub every time.** For a launch, a sign-in, and a timer
    /// measured in minutes — never a grid's poll tick.
    public func accountMachines(stored: String?) throws -> AccountMachines {
        try decode(
            AccountMachines.self,
            from: withOptionalCString(stored, dusk_account_machines))
    }

    public struct AccountMachines: Decodable, Sendable, Equatable {
        public let user: AccountUser?
        public let machines: [AccountMachine]
        public let expired: String?
        public let machine: String?
        /// A blob to keep, if reading changed it. Never shown.
        let stored: String?
    }

    /// Take this device off the account's list.
    ///
    /// Best effort against GitHub: a device signing out with no network
    /// should still sign out, so the caller clears the Keychain whatever
    /// this does.
    public func signOutOfAccount(stored: String?) throws {
        _ = try decode(Bool.self, from: withOptionalCString(stored, dusk_account_sign_out))
    }

    /// Pair with a host by certificate, with no PIN and nothing on its
    /// screen.
    ///
    /// Throws ``DuskError/usePin(_:)`` when nothing went wrong and the PIN is
    /// simply the way in — a host that is not one of yours, or too old to
    /// know the request. That is a different thing from a failure, and the
    /// difference decides whether anyone is shown an error.
    ///
    /// `nonisolated`, like every call here that can block for the better
    /// part of a minute: the actor exists to keep blocking work off the main
    /// thread, not to make one pairing hold up every probe behind it. The
    /// bridge itself is safe to call from several threads — each call builds
    /// its own session over the blob it is handed.
    public nonisolated func pairByCertificate(
        stored: String?,
        address: String,
        hostUniqueID: String,
        certPem: String,
        deviceName: String
    ) throws -> PairedByCertificate {
        try decode(
            PairedByCertificate.self,
            from: withOptionalCString(stored) { s in
                address.withCString { a in
                    hostUniqueID.withCString { h in
                        certPem.withCString { c in
                            deviceName.withCString { n in
                                dusk_account_pair_cert(s, a, h, c, n)
                            }
                        }
                    }
                }
            })
    }

    /// Pair with one of *your own* machines by handing its Dusk a PIN.
    ///
    /// The fallback for a host on your account that will not pair by
    /// certificate. It makes up a PIN below the bridge, begins the ordinary
    /// pairing with it, and asks the host's Dusk to enter that PIN itself
    /// with a signed proof — so nobody is shown anything and the PIN never
    /// comes back up here.
    ///
    /// **Only for a machine on your own account.** It is the signature that
    /// makes the host enter the PIN without asking a person; on a stranger's
    /// machine it would put a prompt in front of whoever is sitting there.
    public nonisolated func pairByCarriedPin(
        stored: String?,
        address: String,
        httpPort: UInt16 = Dusk.plainPort,
        httpsPort: UInt16 = Dusk.tlsPort,
        identity: Identity,
        deviceName: String
    ) throws -> PairedHost {
        try decode(
            PairedHost.self,
            from: withOptionalCString(stored) { s in
                address.withCString { a in
                    identity.certPem.withCString { c in
                        identity.keyPem.withCString { k in
                            identity.uniqueID.withCString { u in
                                deviceName.withCString { n in
                                    dusk_account_pair_pin(
                                        s, a, httpPort, httpsPort, c, k, u, n)
                                }
                            }
                        }
                    }
                }
            })
    }

    /// Which machine is this?
    ///
    /// Throws when nothing answered, or when a Dusk too old to know the
    /// question did. Not a fault: a machine Dusk cannot identify is one the
    /// grid cannot claim as yours.
    public func identify(_ address: String) throws -> MachineIdentity {
        try decode(MachineIdentity.self, from: address.withCString(dusk_identify))
    }
}

/// `withCString` for something that may be absent, since the bridge takes
/// NULL for "there is no sign-in yet".
private func withOptionalCString<T>(
    _ value: String?, _ body: (UnsafePointer<CChar>?) -> T
) -> T {
    guard let value else { return body(nil) }
    return value.withCString { body($0) }
}

/// Just enough JSON to carry a value back out as the text it arrived as.
///
/// Used for the token, which Swift has no business looking inside: keeping
/// it opaque means there is no field of it anything here could print.
enum AnyJSON: Decodable {
    case object([String: AnyJSON])
    case array([AnyJSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: any Decoder) throws {
        if let c = try? decoder.container(keyedBy: Key.self) {
            var out: [String: AnyJSON] = [:]
            for key in c.allKeys {
                out[key.stringValue] = try c.decode(AnyJSON.self, forKey: key)
            }
            self = .object(out)
            return
        }
        if var c = try? decoder.unkeyedContainer() {
            var out: [AnyJSON] = []
            while !c.isAtEnd { out.append(try c.decode(AnyJSON.self)) }
            self = .array(out)
            return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else {
            self = .string(try c.decode(String.self))
        }
    }

    /// Back to JSON text, for handing straight back across the bridge.
    func jsonString() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: untyped(), options: [.fragmentsAllowed])
        guard let text = String(data: data, encoding: .utf8) else {
            throw DuskError.undecodable("a reply that is not UTF-8")
        }
        return text
    }

    private func untyped() -> Any {
        switch self {
        case .object(let o): return o.mapValues { $0.untyped() }
        case .array(let a): return a.map { $0.untyped() }
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? Int(n) : n
        case .bool(let b): return b
        case .null: return NSNull()
        }
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}
