import Foundation
import Testing

@testable import DuskKit

@Suite("Pairing from a phone")
struct PairingTests {
    @Test("A PIN is four digits, and keeps its leading zeros")
    func aPinIsFourDigits() {
        for _ in 0..<200 {
            let pin = PairingPin.generate()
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
