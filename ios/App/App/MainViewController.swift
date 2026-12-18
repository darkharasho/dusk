import Capacitor
import UIKit

/// The app's root view controller: Capacitor's bridge, with Dusk's own plugin
/// registered.
///
/// A plugin that lives in the app target rather than in a node package is not
/// discovered — Capacitor scans its installed packages, and this is not one.
/// Without the registration below, every call fails with `"Dusk" plugin is not
/// implemented on ios` and the grid sits at "Looking…" forever, which is
/// exactly how this was found.
class MainViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(DuskPlugin())
    }

    /// Pin the web view at scale 1. This is an app shell, not a document: a
    /// stray pinch otherwise leaves the grid scaled and panned with no way
    /// back, since a phone has no zoom-out affordance. The viewport meta in
    /// `index.phone.html` asks for the same, but WKWebView does not always
    /// honour it.
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let scrollView = webView?.scrollView else { return }
        scrollView.pinchGestureRecognizer?.isEnabled = false
        scrollView.bouncesZoom = false
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 1
    }
}
