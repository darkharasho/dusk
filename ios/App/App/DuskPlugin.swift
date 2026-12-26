import Capacitor
import Foundation
import UIKit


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
        CAPPluginMethod(name: "pairQuietly", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "refresh", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setPullToRefresh", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setTab", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "accountState", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "signIn", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cancelSignIn", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "signOut", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "openSignInPage", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "appVersion", returnType: CAPPluginReturnPromise),
        // Implemented in `DuskPluginStream.swift`, which is the one call
        // here that puts a view controller on the screen rather than
        // forwarding onto DuskKit.
        CAPPluginMethod(name: "startStream", returnType: CAPPluginReturnPromise),
    ]

    private let dusk = Dusk()
    private let identityStore = KeychainIdentityStore()
    private let pairedHosts = PairedHosts(store: FilePairedHostStore())
    /// The sign-in, and the only thing that touches it. Nothing it hands
    /// back has a token or a private key in it, so nothing here can forward
    /// one to the page.
    private lazy var account = Account(dusk: dusk, deviceName: UIDeviceName.current)

    /// Built on the first `start`, because it needs the identity that
    /// `prepareIdentity` mints or reads.
    // Reached from `DuskPluginStream` too, which suspends it while a
    // stream is up.
    @MainActor var registry: HostRegistry?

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
                    dusk: dusk, identity: identity, known: pairedHosts, account: account)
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
                // `visible`, not everything known: an address a machine
                // published that cannot be reached from here is not a card.
                "machines": registry.visible.map(Self.encode),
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
        let dusk = dusk
        Task { @MainActor in
            // Every PIN pairing appends an entry to the host's list, and a
            // host with this device listed twice answers 401 to it. So this
            // takes the same lock the grid's automatic pairing does — the
            // card hides its button while one is running, but the page
            // polls every two seconds and that is long enough to press it.
            let claimed = registry?.visible.first { $0.address == address }?.uniqueID
            guard registry?.claimForPinPairing(uniqueID: claimed) ?? true else {
                call.reject("Dusk is already pairing with this machine.")
                return
            }
            var worked = false
            defer { registry?.releasePinPairing(uniqueID: claimed, paired: worked) }

            do {
                // Detached, because this blocks until the PIN is typed on
                // the host — up to two minutes — and the threads worth
                // keeping free are the main one and the pool the grid's own
                // sweep runs on.
                let paired = try await Task.detached(priority: .userInitiated) {
                    try dusk.pair(
                        with: Dusk.HostPorts(address: address),
                        pin: pin,
                        as: identity,
                        deviceName: UIDeviceName.current)
                }.value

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
                worked = true
                call.resolve(["name": host.hostname ?? address])
            } catch {
                call.reject(describe(error), code(for: error))
            }
        }
    }

    /// Try the automatic way with one of your own machines, now.
    ///
    /// What the Pair button calls first on a card that is yours: the quiet
    /// path deserves an honest try before anyone is shown a PIN, and the
    /// grid's own timer may be minutes from the next one. `paired` false
    /// means the PIN is the way in after all.
    @objc func pairQuietly(_ call: CAPPluginCall) {
        guard let address = call.getString("address") else {
            call.reject("Pairing needs an address.")
            return
        }
        Task { @MainActor in
            guard let registry, let machine = registry.visible.first(where: {
                $0.address == address
            }) else {
                call.resolve(["paired": false])
                return
            }
            call.resolve(["paired": await registry.pairNow(machine)])
        }
    }

    /// Everything a pull to refresh should do, ending when it really ends.
    ///
    /// The page does not drive the spinner: the control does, and it stops
    /// when this returns. So this must not return early — see
    /// `HostRegistry.refreshNow`.
    @MainActor
    func refreshFromPull() async {
        await registry?.refreshNow()
        // The page polls the grid every two seconds anyway, but a refresh
        // that leaves the old account state on the Settings screen for two
        // more seconds is a refresh that looks like it did nothing.
        notifyListeners("duskRefreshed", data: [:])
    }

    /// The same, for the page — a Refresh button, or a test.
    @objc func refresh(_ call: CAPPluginCall) {
        Task { @MainActor in
            await refreshFromPull()
            call.resolve()
        }
    }

    /// The page has moved to a tab of its own accord — at launch, or by
    /// opening Settings from the sign-in prompt. The masthead has to agree.
    @objc func setTab(_ call: CAPPluginCall) {
        let tab = call.getString("tab") ?? "machines"
        Task { @MainActor in
            let controller = bridge?.viewController as? MainViewController
            controller?.masthead?.select(tab)
            controller?.pullToRefresh?.enabled = tab != "settings"
            call.resolve()
        }
    }

    /// The masthead was pressed. The page is told; it owns what is drawn.
    @MainActor
    func tabPicked(_ tab: String) {
        notifyListeners("duskTab", data: ["tab": tab])
    }

    /// Whether the grid can be pulled down at all.
    ///
    /// Off on Settings, which is not a list of anything to refresh, and off
    /// while a sheet is open, where a pull would drag the page behind it.
    /// The page knows which of those it is showing; the shell does not.
    @objc func setPullToRefresh(_ call: CAPPluginCall) {
        let enabled = call.getBool("enabled") ?? false
        Task { @MainActor in
            (bridge?.viewController as? MainViewController)?.pullToRefresh?.enabled = enabled
            call.resolve()
        }
    }

    // ------------------------------------------------------------- account

    /// Everything the Account screen shows, and nothing it must not have.
    ///
    /// The code being waited on comes back here too, so the page can poll
    /// one call rather than listen for an event — the grid already polls,
    /// and a second mechanism for one screen is not worth the bridge event
    /// it would take.
    @objc func accountState(_ call: CAPPluginCall) {
        Task {
            // Rate-limited inside `Account`, so this is safe to call as often
            // as the screen is open.
            let state = await account.refresh()
            let progress = await account.signIn
            var reply: [String: Any] = [
                "available": state.available,
                "machines": state.machines.map {
                    ["id": $0.id, "name": $0.name, "client": $0.client,
                     "thisMachine": $0.thisMachine]
                },
                "signingIn": progress.code != nil,
            ]
            if let user = state.user {
                reply["user"] = ["login": user.login, "avatarUrl": user.avatarURL]
            }
            if let code = progress.code {
                reply["code"] = [
                    "userCode": code.userCode, "verificationUrl": code.verificationURL,
                ]
            }
            reply["error"] = progress.error as Any
            reply["expired"] = state.expired as Any
            reply["unreadable"] = state.unreadable as Any
            call.resolve(reply)
        }
    }

    /// Start signing in. Resolves with the code to show; the waiting happens
    /// below, and `account` reports how it ended.
    @objc func signIn(_ call: CAPPluginCall) {
        Task {
            do {
                let code = try await account.begin()
                call.resolve([
                    "userCode": code.userCode, "verificationUrl": code.verificationURL,
                ])
            } catch {
                call.reject(describe(error), code(for: error))
            }
        }
    }

    @objc func cancelSignIn(_ call: CAPPluginCall) {
        Task {
            await account.cancel()
            call.resolve()
        }
    }

    @objc func signOut(_ call: CAPPluginCall) {
        Task {
            await account.signOut()
            // A sign-out changes which machines are yours, so what was tried
            // before means nothing now.
            await MainActor.run { registry?.forgetPairingAttempts() }
            call.resolve()
        }
    }

    /// Open github.com/login/device in Safari.
    ///
    /// In the browser rather than a web view: this is where someone types
    /// their GitHub password, and a password belongs in a browser they can
    /// see the address bar of.
    @objc func openSignInPage(_ call: CAPPluginCall) {
        Task { @MainActor in
            guard let url = URL(string: "https://github.com/login/device") else {
                call.reject("Dusk could not open GitHub.")
                return
            }
            UIApplication.shared.open(url)
            call.resolve()
        }
    }

    /// What this build of the app is called, for the About screen.
    @objc func appVersion(_ call: CAPPluginCall) {
        let info = Bundle.main.infoDictionary
        Task {
            call.resolve([
                "version": info?["CFBundleShortVersionString"] as? String ?? "",
                "build": info?["CFBundleVersion"] as? String ?? "",
                // The bridge's own version, which is where the pairing and
                // the probes live. Worth showing beside the app's: they are
                // built together, but which is which is the first thing a
                // bug report needs.
                "core": (try? await dusk.version()) ?? "",
            ])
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
            // Nothing secret: the public half of a machine id is on the
            // account's list already, and `mine` is the answer the page
            // needs to put your machines first.
            "machineId": machine.machineID as Any,
            "mine": machine.mine,
            "isPairing": machine.isPairing,
            "problem": machine.problem as Any,
            // The host took the pairing and has not finished loading it.
            "finishing": machine.finishing(),
            // It streams but its Dusk is not answering, so nothing can pair
            // without a PIN until someone opens it there.
            "duskSilent": machine.duskSilent,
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
        case DuskError.usePin(let why):
            return why
        case DuskError.undecodable(let what):
            return "Dusk could not read a reply: \(what)"
        // An OSStatus in front of someone is no better than nothing: it
        // names a failure they cannot act on. What they can act on is that
        // the device has to be unlocked.
        case IdentityStoreError.keychain, IdentityStoreError.malformed:
            return "Dusk could not reach the Keychain to read this device's identity. "
                + "Unlock the device and try again."
        case AccountStoreError.keychain, AccountStoreError.malformed:
            return "Dusk could not reach the Keychain to read this device's sign-in. "
                + "Unlock the device and try again."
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

