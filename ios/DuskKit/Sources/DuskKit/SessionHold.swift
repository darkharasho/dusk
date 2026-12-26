import Foundation

/// Whose session this is, and what leaving it should do about that.
///
/// # What went wrong
///
/// A phone opened a desktop on a Windows host, streamed, and left. The host
/// kept the session — `SERVER_BUSY` — so Sunshine never restored the
/// displays it had changed for the stream, and the machine's real monitor
/// stayed off. Nothing on the phone was wrong to look at; the session simply
/// outlived the client that made it.
///
/// So the rule is not "leaving is polite" or "leaving is tidy". **A session
/// this device started must not be left behind.** The host changed its
/// displays to make it and only closing it puts them back.
///
/// # And the opposite rule, which is also true
///
/// A session this device merely *joined* was somebody else's first. Closing
/// that one takes their desktop away, which is why joining and starting are
/// told apart here rather than cancelling everything to be safe.
///
/// # Why a type
///
/// Because "did we start it" is not one answer read once. The first reply
/// decides it, and everything after — Try again, coming back from the
/// background, the retries that wait out a sleeping Mac, a launch that timed
/// out on this device and landed on the host anyway — must keep the first
/// answer rather than reaching its own. A resume that follows a launch *we*
/// made is still our session.
///
/// No clock of its own: the time is passed in, for the same reason
/// ``HostWaking`` has none.
public struct SessionHold: Sendable, Equatable {
    /// How long the app may be away before a session this device started is
    /// closed rather than kept warm for a quick return.
    ///
    /// Long enough for the usual interruption — a glance at a message, a
    /// notification pulled down — and short enough that an app which is not
    /// coming back does not hold somebody's monitor off. iOS gives a
    /// backgrounded app on the order of 30 seconds of grace, so there is no
    /// use in a number near it: the work still has to happen inside what is
    /// left.
    public static let patience: TimeInterval = 20

    /// Where the session came from.
    public enum Origin: Sendable, Equatable {
        /// Nothing is open: nothing has been asked for, or what was asked
        /// for has been closed.
        case none
        /// This screen's own launch made it.
        case started
        /// It was already running when this screen first asked.
        case joined
    }

    public private(set) var origin: Origin = .none

    public init() {}

    /// The host answered a launch or a resume.
    ///
    /// Only the **first** answer decides. Every reconnect after it —
    /// retrying, coming back, waiting out a Mac — resumes the session that
    /// is already there and would otherwise read as "joined", which is how a
    /// session this device started comes to be left behind.
    public mutating func firstReply(resumed: Bool) {
        guard origin == .none else { return }
        origin = resumed ? .joined : .started
    }

    /// A launch went unanswered, and may have worked anyway.
    ///
    /// The measured macOS hang is a reply that never comes rather than a
    /// request that never arrives, so a launch that timed out may well have
    /// created a session. Counted as started: the cost of being wrong is one
    /// `/cancel` to a host with nothing to cancel, and the cost of the other
    /// mistake is a monitor left off.
    public mutating func launchMayHaveLanded() {
        guard origin == .none else { return }
        origin = .started
    }

    /// The session is closed, or gone. The next reply decides afresh.
    public mutating func closed() {
        origin = .none
    }

    /// Whether this device is the reason the session exists.
    public var weStartedIt: Bool { origin == .started }

    /// Whether the tray should offer End session.
    ///
    /// Only for a session this device joined: where Disconnect already
    /// closes it, a second button that also closes it is two controls doing
    /// one thing with nothing on screen admitting it.
    public var offerEndSession: Bool { origin == .joined }

    // ------------------------------------------------------------ leaving

    public enum Leave: Sendable, Equatable {
        /// Close it on the host on the way out.
        case cancel
        /// Leave it running for whoever is using it.
        case justGo
    }

    /// What leaving should do.
    ///
    /// `endSessionAsked` is the tray's End session, which is offered only
    /// where Disconnect does not already close the session.
    public func leaving(endSessionAsked: Bool) -> Leave {
        switch origin {
        case .none: return .justGo
        case .started: return .cancel
        case .joined: return endSessionAsked ? .cancel : .justGo
        }
    }

    // ------------------------------------------------------- going away

    public enum Away: Sendable, Equatable {
        /// Keep the session warm; coming back resumes it.
        case waitToComeBack
        /// Close it now, with what time is left.
        case cancel
        /// Nothing here is this device's to close.
        case nothingToCancel
    }

    /// What to do about the app having been away this long.
    ///
    /// `aboutToExpire` is iOS saying the background time is nearly up, which
    /// overrides the clock: there is no later to decide this in.
    public func away(for seconds: TimeInterval, aboutToExpire: Bool) -> Away {
        switch origin {
        case .none, .joined:
            return .nothingToCancel
        case .started:
            if aboutToExpire || seconds >= Self.patience { return .cancel }
            return .waitToComeBack
        }
    }

    // --------------------------------------------------------- the notice

    /// What to tell somebody back on the grid when a close did not get
    /// through.
    ///
    /// One sentence, naming the machine, because by then the stream screen
    /// is gone and this is the only chance to say it. No address and no
    /// error in it: what matters is which machine may still be holding a
    /// session, and that is something a person can act on.
    public static func couldNotClose(machine name: String) -> String {
        "Dusk could not tell \(name) to close the session, so that machine may still have one "
            + "open. Open it again and use End session, or start a stream and disconnect."
    }
}
