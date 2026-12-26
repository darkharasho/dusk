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
    /// The system's pull to refresh, on the web view's own scroll view.
    /// Owned here because it belongs to the view, and handed to the plugin,
    /// which is what knows how to refresh anything.
    private(set) var pullToRefresh: PullToRefresh?

    /// The brand and the tabs, which are not in the page.
    ///
    /// They sit above the web view so that the thing being pulled holds
    /// only the list — see ``MastheadView`` for the two ways of keeping
    /// them in the page that were built, measured and thrown away.
    private(set) var masthead: MastheadView?

    override func capacitorDidLoad() {
        let plugin = DuskPlugin()
        bridge?.registerPluginInstance(plugin)
        if let scrollView = webView?.scrollView {
            let control = PullToRefresh(scrollView: scrollView)
            control.onRefresh = { [weak plugin] in await plugin?.refreshFromPull() }
            pullToRefresh = control
        }
    }

    /// Put the masthead over the top of the web view.
    ///
    /// *Over*, not above: Capacitor makes the web view the controller's own
    /// view, so there is no room beside it — resizing it resizes the thing
    /// the strip is inside, and the layout walks down the screen a hundred
    /// points per pass. Measured doing exactly that.
    ///
    /// So the strip is a subview of the web view and the scroll view is
    /// inset by its height. It is a sibling of the scrolling content rather
    /// than part of it, which is the whole point: the list scrolls under it
    /// and a pull moves the list while the strip stays still.
    ///
    /// The refresh control then has to be moved down out from behind it —
    /// see ``PullToRefresh/spinnerBelow(_:)``.
    private func installMasthead() {
        guard let webView else { return }
        if masthead == nil {
            let strip = MastheadView()
            strip.onTab = { [weak self] tab in self?.tabPicked(tab) }
            webView.addSubview(strip)
            masthead = strip
        }
        guard let masthead else { return }
        webView.bringSubviewToFront(masthead)

        let height = MastheadView.height(forTopInset: view.safeAreaInsets.top)
        masthead.frame = CGRect(x: 0, y: 0, width: webView.bounds.width, height: height)
        pullToRefresh?.spinnerBelow(height)

        let scrollView = webView.scrollView
        guard scrollView.contentInset.top != height else { return }
        let wasAtTop = scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
        scrollView.contentInset.top = height
        scrollView.verticalScrollIndicatorInsets.top = height
        // A fresh inset leaves the content where it was, which reads as a
        // list that has scrolled itself.
        if wasAtTop { scrollView.contentOffset.y = -height }
    }

    /// Tell the page which tab the person pressed, and turn the pull off
    /// where there is nothing to refresh.
    private func tabPicked(_ tab: String) {
        pullToRefresh?.enabled = tab != "settings"
        (bridge?.plugin(withName: "Dusk") as? DuskPlugin)?.tabPicked(tab)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        installMasthead()
    }


    /// Pin the web view at scale 1. This is an app shell, not a document: a
    /// stray pinch otherwise leaves the grid scaled and panned with no way
    /// back, since a phone has no zoom-out affordance. The viewport meta in
    /// `index.phone.html` asks for the same, but WKWebView does not always
    /// honour it.
    override func viewDidLoad() {
        super.viewDidLoad()
        installMasthead()
        guard let scrollView = webView?.scrollView else { return }
        scrollView.pinchGestureRecognizer?.isEnabled = false
        scrollView.bouncesZoom = false
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 1
    }
}
