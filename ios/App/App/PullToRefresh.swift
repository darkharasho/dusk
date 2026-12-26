import UIKit
import WebKit

/// Pull the grid down to refresh it, with the system's own control.
///
/// A `UIRefreshControl` on the web view's scroll view rather than anything
/// drawn in the page. The real one is what a person's hand already knows:
/// the rubber-band resistance, the arc filling as it is pulled, the snap and
/// the haptic at the threshold, and the VoiceOver action that comes with it.
/// Every imitation in CSS gets some part of that wrong, and the part it gets
/// wrong is the part that makes it feel like an imitation.
///
/// # Why pulling no longer takes the header with it
///
/// Because the header is not in here any more. The web view starts below
/// ``MastheadView``, so its scroll view holds the list and nothing else —
/// see that file for the two ways of keeping the masthead in the page that
/// were built, measured and thrown away.
///
/// # What a Capacitor web view needs before this works
///
/// Capacitor turns `bounces` off, and with it off there is nothing to pull:
/// a scroll view that will not travel past its top never reaches the
/// control. It is turned back on here, along with `alwaysBounceVertical` so
/// a grid with two cards on it pulls like a grid with twenty.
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
    /// The web view's scroller, which now holds only the list.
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
        // The page is dark and the window behind it is not: without this a
        // pull exposes a white band above the grid, which is the one thing
        // the whole dark theme is for.
        scrollView.backgroundColor = .clear
        scrollView.superview?.backgroundColor = Self.pageColour
    }

    /// Matches `capacitor.config.ts`'s `backgroundColor`, so nothing behind
    /// the page is a different colour from it.
    private static let pageColour = UIColor(
        red: 0x0f / 255, green: 0x0f / 255, blue: 0x12 / 255, alpha: 1)

    /// Whether the grid can be pulled at all.
    ///
    /// Off on Settings, which is not a list of anything to refresh, and off
    /// while a sheet is open, where a pull would drag the list about behind
    /// the sheet.
    var enabled: Bool = false {
        didSet {
            guard let scrollView else { return }
            scrollView.bounces = enabled
            scrollView.alwaysBounceVertical = enabled
            if enabled {
                scrollView.refreshControl = control
            } else {
                if control.isRefreshing { control.endRefreshing() }
                scrollView.refreshControl = nil
            }
        }
    }

    /// Put the spinner below the masthead rather than behind it.
    ///
    /// A refresh control draws itself in the scroll view's top inset, and
    /// that inset is exactly the strip's height — so by default the spinner
    /// comes down behind the brand and is never seen. A negative bounds
    /// origin moves a view's content *down* within its own frame, which is
    /// the one lever a refresh control offers.
    func spinnerBelow(_ inset: CGFloat) {
        // Its own height and a little air, not the whole inset: the control
        // already sits at the top of the content, and the gap a pull opens
        // is below that. Shifted by the inset it lands under the first card
        // instead, which is just as invisible as being behind the brand.
        let wanted = -(control.bounds.height + 12)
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
