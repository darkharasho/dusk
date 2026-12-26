import Foundation

/// Whether there is a session to close, and how long the app may be away
/// before it closes one.
///
/// # What went wrong
///
/// A phone opened a desktop on a Windows host, streamed, and left. The host
/// kept the session — `SERVER_BUSY` — so Sunshine never restored the
/// displays it had changed for it, and the machine's real monitor stayed
/// off. A session a client leaves behind is not a tidiness problem.
///
/// # The rule, which is the desktop's
///
/// **Leaving a stream on purpose ends the session.** Disconnect, Close,
/// Cancel — if a launch has gone out that may have reached the host, going
/// back to the grid closes it. A connection that *drops* is the other case
/// and keeps the session, so Try again rejoins what is still running
/// rather than throwing away whatever was on the screen.
///
/// Nothing here is about who started the session. The desktop decided that
/// at v0.3.75 and the reason is worth repeating: a client that cannot say
/// whether somebody else is watching cannot make a safe guess either way,
/// and of the two mistakes, a session nobody closes is the one that leaves
/// a monitor off.
///
/// No clock of its own: the time is passed in, for the same reason
/// ``HostWaking`` has none.
public struct SessionGrace: Sendable, Equatable {
    /// How long the app may be away before the session is closed rather
    /// than kept warm for a quick return.
    ///
    /// Long enough for the usual interruption — a glance at a message, a
    /// notification pulled down — and short enough that an app which is not
    /// coming back does not hold somebody's monitor off. iOS gives a
    /// backgrounded app on the order of 30 seconds of grace, so there is no
    /// use in a number near it: the closing still has to happen inside what
    /// is left.
    public static let patience: TimeInterval = 20

    /// Whether a launch has gone out that the host may have acted on.
    ///
    /// Set *before* the request rather than after its answer, because the
    /// answer is the part that can go missing: the measured macOS hang is a
    /// reply that never comes, not a request that never arrives. One
    /// pointless `/cancel` to a host with nothing to cancel is a far
    /// cheaper mistake than a session nobody closes.
    public private(set) var mayBeOpen = false

    public init() {}

    /// A launch or resume is about to be sent.
    public mutating func launchSent() {
        mayBeOpen = true
    }

    /// It has been closed, or there is nothing there any more.
    public mutating func closed() {
        mayBeOpen = false
    }

    // ------------------------------------------------------------ leaving

    public enum Leave: Sendable, Equatable {
        /// Close it on the host on the way out.
        case cancel
        /// There is nothing open to close.
        case justGo
    }

    /// What going back to the grid should do.
    ///
    /// One answer, for every way of leaving on purpose. A drop does not
    /// come through here — nothing leaves the screen on its own — so the
    /// session a dropped connection left behind is still there for Try
    /// again to rejoin.
    public func leaving() -> Leave {
        mayBeOpen ? .cancel : .justGo
    }

    // ------------------------------------------------------- going away

    public enum Away: Sendable, Equatable {
        /// Keep the session warm; coming back resumes it.
        case waitToComeBack
        /// Close it now, with what time is left.
        case cancel
        /// Nothing is open.
        case nothingToCancel
    }

    /// What to do about the app having been away this long.
    ///
    /// A short absence keeps the session, because that is what makes coming
    /// straight back a resume rather than a relaunch that throws away
    /// whatever was on the screen. Longer and it is closed: an app that is
    /// not coming back is an app that will never close it.
    ///
    /// `aboutToExpire` is iOS saying the background time is nearly up,
    /// which overrides the clock. There is no later to decide this in.
    public func away(for seconds: TimeInterval, aboutToExpire: Bool) -> Away {
        guard mayBeOpen else { return .nothingToCancel }
        if aboutToExpire || seconds >= Self.patience { return .cancel }
        return .waitToComeBack
    }

    // --------------------------------------------------------- the notice

    /// What to tell somebody back on the grid when a close did not get
    /// through.
    ///
    /// One sentence, naming the machine, because by then the stream screen
    /// is gone and this is the only chance to say it. No address and no
    /// error in it: which machine may still be holding a session is
    /// something a person can act on, and the rest would only be alarming.
    public static func couldNotClose(machine name: String) -> String {
        "Dusk could not tell \(name) to close the session, so that machine may still have one "
            + "open. Open it again and disconnect to close it."
    }
}
