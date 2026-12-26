// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import Capacitor
import UIKit

/// Opening a machine's desktop, from the grid.
///
/// An extension in a file of its own rather than more of `DuskPlugin.swift`:
/// everything in that file is a forwarder onto DuskKit, and this is the one
/// call that puts a view controller on the screen.
///
/// It reaches none of the plugin's own state, which is deliberate. The page
/// already knows everything a stream needs about a machine — it is drawing a
/// card from exactly those fields — so passing them in beats reaching into
/// the registry for a second copy that may have been re-folded since the tap.
/// The identity and the host's certificate come from the stores directly,
/// which are the same Keychain item and the same file the plugin reads.
extension DuskPlugin {
    /// Open a paired machine's desktop, full screen over the web view.
    ///
    /// Resolves as soon as the view is up, not when the stream connects. The
    /// page has nothing to show while it connects — the native view owns the
    /// whole screen from that point — and a promise that waited would leave
    /// the card's tap looking dead for several seconds.
    @objc func startStream(_ call: CAPPluginCall) {
        guard let address = call.getString("address"), !address.isEmpty else {
            call.reject("Streaming needs an address.")
            return
        }
        let name = call.getString("name") ?? address
        let uniqueID = call.getString("uniqueId")
        let rttMs = UInt32(max(0, call.getInt("rttMs") ?? 0))

        Task { @MainActor in
            let identity: Identity?
            do {
                identity = try KeychainIdentityStore().load()
            } catch {
                call.reject(
                    "Dusk could not reach the Keychain to read this device's identity. "
                        + "Unlock the device and try again.")
                return
            }
            guard let identity else {
                call.reject("This device has no identity yet. Reopen Dusk and try again.")
                return
            }
            guard let presenter = bridge?.viewController else {
                call.reject("Dusk could not open a window for the stream.")
                return
            }

            // Two quick taps, or a second card under the first one's finger.
            guard presenter.presentedViewController == nil else {
                call.resolve()
                return
            }

            // The certificate this host presented when it paired. Without
            // one nothing is pinned — which is the state a device that has
            // never paired is in, and that is a machine the grid does not
            // offer this on.
            let serverCert = uniqueID.flatMap {
                try? PairedHosts(store: FilePairedHostStore()).certificate(for: $0)
            }

            let machine = StreamMachine(
                address: address, name: name, rttMs: rttMs, serverCertPem: serverCert ?? nil)
            let controller = StreamViewController(
                machine: machine, dusk: Dusk(), identity: identity)
            // Closing a session on the host can outlast the screen that
            // asked for it, and if it fails there is nowhere else left to
            // say so. The grid is behind this view and is where the person
            // ends up.
            controller.onNotice = { [weak self] text in
                self?.notifyListeners("duskNotice", data: ["text": text])
            }

            // Nothing from the grid touches the network while this is up.
            // A host busy with /launch stops answering its HTTPS port, so
            // every probe underneath a stream comes back "it did not say" —
            // and the grid used to read that as a reason to pair again,
            // which is how one certificate came to be listed five times on
            // a host that then refused all of them.
            registry?.suspend()
            controller.onFinished = { [weak self] in
                Task { @MainActor in await self?.registry?.resume() }
            }
            presenter.present(controller, animated: true)
            call.resolve()
        }
    }
}
