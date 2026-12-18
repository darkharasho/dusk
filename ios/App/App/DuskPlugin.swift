import Capacitor
import Foundation


/// The phone app's way into `dusk-core` (`src/phone/dusk.ts`).
///
/// A forwarder and nothing more. Every decision it looks like it makes is
/// made below it — in `DuskKit`, which the package's own tests exercise
/// against real hosts, or in the Rust behind that. Keeping it thin is the
/// point: this file is the one layer with no tests of its own, because a
/// Capacitor plugin cannot be run without a simulator.
///
/// Why the grid is polled rather than pushed: `HostRegistry` is already an
/// observable on the main actor, and a bridge event per change would mean
/// reimplementing that diffing in JavaScript. A two-second poll of a
/// struct that is already built is cheaper than it sounds and much less to
/// get wrong. If the grid ever grows past a handful of machines it should
/// become `notifyListeners`.
@objc(DuskPlugin)
public class DuskPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "DuskPlugin"
    public let jsName = "Dusk"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "version", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "prepareIdentity", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "grid", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "addManual", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "generatePin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pair", returnType: CAPPluginReturnPromise),
    ]

    private let dusk = Dusk()
    private let identityStore = KeychainIdentityStore()
    private let pairedHosts = PairedHosts(store: FilePairedHostStore())

    /// Built on the first `start`, because it needs the identity that
    /// `prepareIdentity` mints or reads.
    @MainActor private var registry: HostRegistry?

    /// The identity this device pairs and probes with. Read once.
    private var identity: Identity?

    // ------------------------------------------------------------- identity

    @objc func version(_ call: CAPPluginCall) {
        Task {
            do {
                call.resolve(["version": try await dusk.version()])
            } catch {
                call.reject(describe(error), code(for: error))
            }
        }
    }

    /// Read the stored identity, or mint one and store it.
    ///
    /// The name is `prepare`, not `create`, because minting is the path it
    /// takes least often and the one with consequences: a second certificate
    /// is a second client to every host and silently drops every pairing.
    @objc func prepareIdentity(_ call: CAPPluginCall) {
        Task {
            do {
                let identity = try await identityStore.loadOrCreate(
                    using: dusk, commonName: UIDeviceName.current)
                self.identity = identity
                call.resolve(["uniqueId": identity.uniqueID])
            } catch {
                call.reject(describe(error), code(for: error))
            }
        }
    }

    // ----------------------------------------------------------------- grid

    @objc func start(_ call: CAPPluginCall) {
        Task { @MainActor in
            if registry == nil {
                registry = HostRegistry(
                    dusk: dusk, identity: identity, known: pairedHosts)
            }
            registry?.start()
            call.resolve()
        }
    }

    @objc func stop(_ call: CAPPluginCall) {
        Task { @MainActor in
            registry?.stop()
            call.resolve()
        }
    }

    @objc func grid(_ call: CAPPluginCall) {
        Task { @MainActor in
            guard let registry else {
                // Not an error: the view polls as soon as it mounts, which
                // can beat `start`. An empty grid that is still looking is
                // the honest answer.
                call.resolve(["machines": [], "searching": true])
                return
            }
            call.resolve([
                "machines": registry.machines.map(Self.encode),
                "searching": registry.isSearching,
            ])
        }
    }

    @objc func addManual(_ call: CAPPluginCall) {
        guard let address = call.getString("address"), !address.isEmpty else {
            call.reject("An address is needed.")
            return
        }
        Task { @MainActor in
            registry?.add(address: address)
            call.resolve()
        }
    }

    // -------------------------------------------------------------- pairing

    @objc func generatePin(_ call: CAPPluginCall) {
        call.resolve(["pin": PairingPin.generate().digits])
    }

    /// Pair, and record it if the host agrees.
    ///
    /// Does not resolve until the PIN has been typed on the host — Sunshine
    /// refuses a PIN nobody is waiting on, so the exchange waits. The view
    /// shows the PIN before calling this, never after.
    @objc func pair(_ call: CAPPluginCall) {
        guard let address = call.getString("address"),
            let digits = call.getString("pin"),
            let pin = PairingPin(digits: digits),
            let identity
        else {
            call.reject("Pairing needs an address, a four-digit PIN, and an identity.")
            return
        }
        Task {
            do {
                let paired = try await dusk.pair(
                    with: Dusk.HostPorts(address: address),
                    pin: pin,
                    as: identity,
                    deviceName: UIDeviceName.current)

                // Ask the host who it is before recording anything: the list
                // is keyed on Sunshine's id, and an entry filed under an
                // address would not survive the machine moving.
                let host = try await dusk.probe(address, as: identity)
                if let uniqueID = host.uniqueID {
                    try pairedHosts.remember(
                        uniqueID: uniqueID,
                        certPem: paired.serverCertPem,
                        name: host.hostname ?? address)
                }
                call.resolve(["name": host.hostname ?? address])
            } catch {
                call.reject(describe(error), code(for: error))
            }
        }
    }

    // ------------------------------------------------------------- plumbing

    /// A machine as the page expects it, with the enums as tagged objects —
    /// the same shape `dusk-core` serialises for the desktop.
    private static func encode(_ machine: Machine) -> [String: Any] {
        var reachability: [String: Any]
        switch machine.reachability {
        case .online(let rttMs):
            reachability = ["kind": "online", "rttMs": Int(rttMs)]
        case .offline(let why):
            reachability = ["kind": "offline", "why": why]
        case .unknown:
            reachability = ["kind": "unknown"]
        }

        var activity: [String: Any]
        switch machine.activity {
        case .idle:
            activity = ["kind": "idle"]
        case .hosting(let appID, _):
            activity = ["kind": "hosting", "appId": appID as Any]
        case .unknown:
            activity = ["kind": "unknown"]
        }

        return [
            "id": machine.id,
            "address": machine.address,
            "uniqueId": machine.uniqueID as Any,
            "name": machine.name,
            "reachability": reachability,
            "pairing": machine.pairing.rawValue,
            "pairedBefore": machine.pairedBefore,
            "activity": activity,
        ]
    }

    /// What to show. Safe: these come from core and name a host's own words.
    private func describe(_ error: Error) -> String {
        switch error {
        case DuskError.wrongPin:
            return "That PIN did not match. Try pairing again."
        case DuskError.failed(let why):
            return why
        case DuskError.rejectedArguments:
            return "Dusk could not use those details."
        case DuskError.undecodable(let what):
            return "Dusk could not read a reply: \(what)"
        default:
            return String(describing: error)
        }
    }

    /// The handle the page branches on, for the one failure worth retrying.
    private func code(for error: Error) -> String? {
        if case DuskError.wrongPin = error { return "wrongPin" }
        return nil
    }
}

/// What this device calls itself, for the host's paired-client list.
enum UIDeviceName {
    static var current: String {
        #if canImport(UIKit)
            return UIDevice.current.name
        #else
            return "Dusk"
        #endif
    }
}

