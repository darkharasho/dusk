import CDuskFFI
import Foundation

/// The four digits shown on this device and typed on the host.
///
/// A string rather than a number, because that is what it is: core hashes
/// the ASCII digits, so `"0042"` and `"42"` derive different keys and only
/// one of them is what the person typed. A number that lost its leading
/// zeros would pair about one time in ten and fail the rest, which is the
/// worst kind of bug to go looking for.
public struct PairingPin: Sendable, Equatable {
    public let digits: String

    /// A PIN from a number, zero-padded to four digits.
    public init(value: Int) {
        digits = String(format: "%04d", value % 10_000)
    }

    /// A PIN already decided elsewhere — read back from a view that showed
    /// it, say. Non-digits and anything but four characters are refused,
    /// because a PIN the host cannot have been shown is not worth a round
    /// trip to discover.
    public init?(digits: String) {
        guard digits.count == 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        self.digits = digits
    }

    /// A fresh PIN. Not a secret worth cryptographic randomness — it is
    /// shown on screen and typed by hand — but there is no reason to use
    /// anything weaker than the system's generator for it.
    public static func generate() -> PairingPin {
        PairingPin(value: Int.random(in: 0..<10_000))
    }
}

/// What a completed pairing leaves behind.
public struct PairedHost: Codable, Sendable, Equatable {
    /// The host's certificate, so a later probe can pin it and notice a host
    /// that has minted a new one.
    public let serverCertPem: String
}

extension Dusk {
    /// Where a host is, and on which ports.
    ///
    /// Both ports travel together because pairing needs both: the exchange
    /// runs on the plain port and the confirmation on the TLS one.
    public struct HostPorts: Sendable, Equatable {
        public let address: String
        public let httpPort: UInt16
        public let httpsPort: UInt16

        public init(
            address: String,
            httpPort: UInt16 = Dusk.plainPort,
            httpsPort: UInt16 = Dusk.tlsPort
        ) {
            self.address = address
            self.httpPort = httpPort
            self.httpsPort = httpsPort
        }
    }

    /// Pair with a host, using a PIN the person types on that host.
    ///
    /// **Show `pin` before calling this.** Sunshine refuses a PIN nobody is
    /// waiting on, so the exchange begins and then waits for it — which
    /// means this does not return until they have typed it or the host has
    /// given up. A caller that waited for this to return before showing the
    /// PIN would never show one.
    ///
    /// The PIN is a parameter rather than something this invents for the
    /// same reason: a `pair` that generated its own would have to hand it
    /// back before returning, and there is nothing in this bridge to hand it
    /// back through.
    ///
    /// Throws ``DuskError/wrongPin`` for the one failure worth offering a
    /// retry for, and ``DuskError/failed(_:)`` for everything else —
    /// including a host that cannot be reached, which is not worth retrying
    /// with different digits.
    ///
    /// `nonisolated`: this blocks for as long as someone takes to type the
    /// PIN, and the grid behind it must keep probing in the meantime.
    public nonisolated func pair(
        with host: HostPorts,
        pin: PairingPin,
        as identity: Identity,
        deviceName: String
    ) throws -> PairedHost {
        try decode(
            PairedHost.self,
            from: host.address.withCString { address in
                identity.certPem.withCString { cert in
                    identity.keyPem.withCString { key in
                        identity.uniqueID.withCString { uniqueID in
                            deviceName.withCString { name in
                                pin.digits.withCString { pin in
                                    dusk_pair(
                                        address, host.httpPort, host.httpsPort,
                                        cert, key, uniqueID, name, pin)
                                }
                            }
                        }
                    }
                }
            })
    }
}
