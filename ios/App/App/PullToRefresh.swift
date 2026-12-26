import UIKit

/// Pull the grid down to refresh it, with the system's own control.
///
/// A `UIRefreshControl` on the web view's scroll view rather than anything
/// drawn in the page. The real one is what a person's hand already knows:
/// the rubber-band resistance, the arc filling as it is pulled, the snap and
/// the haptic at the threshold, and the VoiceOver action that comes with it.
/// Every imitation in CSS gets some part of that wrong, and the part it gets
/// wrong is the part that makes it feel like an imitation.
///
/// # What a Capacitor web view needs before this works
///
/// **Bouncing.** Capacitor turns `bounces` off, and with it off there is
/// nothing to pull: a scroll view that will not travel past its top never
/// reaches the control. It is turned back on here, along with
/// `alwaysBounceVertical` so a grid with two cards on it pulls like a grid
/// with twenty.
///
/// **The inset.** `contentInset: "never"` with `viewport-fit=cover` is what
/// lets the page lay itself out under the status bar, and it means the top
/// of the scroll view is the top of the screen — so the spinner would appear
/// behind the Dynamic Island. It is pushed down by the safe area instead.
@MainActor
final class PullToRefresh {
    /// What refreshing actually is. Set by whoever owns the work; the
    /// control spins until it returns.
    var onRefresh: (@MainActor () async -> Void)?

    /// The longest the spinner stays up, however long the work takes. A
    /// sweep waits on hosts that may never answer, and a spinner that never
    /// stops reads as a hung app.
    private static let cap: Duration = .seconds(10)
    /// And the shortest. Below about this a spinner is a flash that looks
    /// like a glitch rather than an answer.
    private static let floor: Duration = .milliseconds(600)

    private let control = UIRefreshControl()
    private weak var scrollView: UIScrollView?
    private var refreshing = false
    /// Pulls started, and the last one whose work ended. Numbered because
    /// work that outlives the cap ends during some later pull, and must not
    /// be taken for that one's.
    private var pulls = 0
    private var ended = 0

    init(scrollView: UIScrollView) {
        self.scrollView = scrollView
        // Dim rather than the accent: this is a progress indicator, not an
        // action, and the accent in this language is spent on what to press.
        control.tintColor = UIColor(white: 1, alpha: 0.45)
        control.addTarget(self, action: #selector(pulled), for: .valueChanged)
        scrollView.refreshControl = control
        // The page is dark and the window behind it is not: without this a
        // pull exposes a white band above the grid, which is the one thing
        // the whole dark theme is for.
        scrollView.backgroundColor = .clear
        scrollView.superview?.backgroundColor = Self.pageColour
        enabled = false
    }

    /// Matches `capacitor.config.ts`'s `backgroundColor`, so nothing behind
    /// the page is a different colour from it.
    private static let pageColour = UIColor(
        red: 0x0f / 255, green: 0x0f / 255, blue: 0x12 / 255, alpha: 1)

    /// Whether the grid can be pulled at all.
    ///
    /// Off on Settings, which is not a list of anything to refresh, and off
    /// while a sheet is open, where a pull would drag the page behind the
    /// sheet. Turning it off restores Capacitor's own setting rather than
    /// leaving the view bouncing with nothing to bounce to.
    var enabled: Bool = false {
        didSet {
            guard let scrollView else { return }
            scrollView.bounces = enabled
            scrollView.alwaysBounceVertical = enabled
            scrollView.refreshControl = enabled ? control : nil
            if !enabled, control.isRefreshing { control.endRefreshing() }
        }
    }

    /// Push the spinner clear of the status bar and the Dynamic Island.
    ///
    /// Called from `viewDidLayoutSubviews`: the safe area is not known when
    /// the control is made, and it changes when the device is turned.
    func layOut(safeAreaTop: CGFloat) {
        // Negative origin moves the control's content *down* within its own
        // bounds, which is the only lever a refresh control gives.
        let wanted = -safeAreaTop
        guard control.bounds.origin.y != wanted else { return }
        control.bounds = CGRect(
            x: control.bounds.origin.x, y: wanted,
            width: control.bounds.width, height: control.bounds.height)
    }

    @objc private func pulled() {
        guard !refreshing else { return }
        refreshing = true
        Task { @MainActor in
            let started = ContinuousClock.now
            // Capped rather than awaited to the end: a sweep waits on hosts
            // that may never answer, and the spinner is a promise about this
            // pull, not about the network.
            //
            // Not a task group: one waits for every child before it returns,
            // cancelled or not, so the cap would never have been one.
            pulls += 1
            let pull = pulls
            Task { @MainActor in
                await self.onRefresh?()
                self.ended = max(self.ended, pull)
            }
            while true {
                let spent = ContinuousClock.now - started
                if spent >= Self.cap { break }
                if ended >= pull && spent >= Self.floor { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            control.endRefreshing()
            refreshing = false
        }
    }
}
