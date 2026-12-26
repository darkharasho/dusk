import Foundation

/// Where a session is, as the view shows it.
///
/// Five states and nothing in between. The reason this is a type rather than
/// a handful of booleans on a view controller: every transition here is
/// driven from somewhere else — the bridge, a C callback on a thread inside
/// the streaming library, the app going to the background — and a view that
/// kept the state as flags ends up showing a spinner over a picture because
/// two of those arrived in the wrong order.
public enum StreamState: Sendable, Equatable {
    /// Asking the host, and then waiting for the first frame.
    ///
    /// `stage` is whatever the library last said it was doing, in its own
    /// words, or `nil` before it has started. Shown because the slow part
    /// varies — a host switching display mode takes seconds in `launch`,
    /// and a host on a bad network takes them in `RTSP handshake`.
    case connecting(stage: String?)
    /// Connecting still, and the host is a machine that was asleep.
    ///
    /// Its own case rather than a stage string because what it needs said is
    /// a paragraph and a different one — "this can take a minute or two" is
    /// not a progress label — and because it must survive the stage updates
    /// a retry produces. See ``HostWaking`` for the measurement behind it.
    case waking
    /// A picture has arrived. Not "connected": a connection that produces no
    /// frames is not something to call a stream in front of someone.
    case streaming
    /// Over, and why.
    case failed(StreamFailure)
    /// Over because somebody meant it to be — this device disconnected, or
    /// the host closed the session.
    case ended(StreamEnding)
}

/// Why a session ended on purpose.
public enum StreamEnding: Sendable, Equatable {
    /// Disconnect, or the view being dismissed.
    case disconnected
    /// The host ended it: somebody closed the app on it, or another client
    /// took the session.
    case hostEnded
}

/// Why a session failed, in words for a person.
///
/// Every case carries what to say and whether trying again could possibly
/// help, because those are the two things the failure view needs and
/// deciding them at the point of display means deciding them twice.
public struct StreamFailure: Sendable, Equatable {
    /// One sentence, in plain words, with no error code in it.
    public let reason: String
    /// Whether "Try again" is an honest offer.
    ///
    /// False for a host that has forgotten this device: the button would do
    /// the same thing and fail the same way, and offering it is worse than
    /// saying what has to happen instead.
    public let worthRetrying: Bool
    /// Whether what it needs is pairing, so the view can say so.
    public let needsPairing: Bool

    public init(reason: String, worthRetrying: Bool = true, needsPairing: Bool = false) {
        self.reason = reason
        self.worthRetrying = worthRetrying
        self.needsPairing = needsPairing
    }

    /// What to say about an error from the bridge.
    ///
    /// The host's own words are preferred wherever there are any — core
    /// phrases these for a person already, and rewording them here would
    /// mean two places to improve.
    public static func from(_ error: Error) -> StreamFailure {
        switch error {
        case DuskError.notPaired(let why):
            return StreamFailure(reason: why, worthRetrying: false, needsPairing: true)
        case DuskError.failed(let why):
            return StreamFailure(reason: why)
        case DuskError.timedOut:
            return StreamFailure(
                reason: "This machine took the request to start a stream and never answered. "
                    + "It may be busy, or its screen may still be waking up.")
        case DuskError.unreachable(let why):
            return StreamFailure(reason: why)
        case DuskError.rejectedArguments:
            return StreamFailure(reason: "Dusk could not use this machine's details.")
        case DuskError.undecodable:
            return StreamFailure(reason: "Dusk could not read what that machine answered.")
        case IdentityStoreError.keychain, IdentityStoreError.malformed:
            return StreamFailure(
                reason: "Dusk could not reach the Keychain to read this device's identity. "
                    + "Unlock the device and try again.")
        default:
            return StreamFailure(reason: "\(error)")
        }
    }

    /// Waited as long as ``HostWaking/limit`` and the machine never came up.
    ///
    /// Worth retrying, and honestly so: by the time somebody reads this the
    /// screen has very likely finished waking, and the next launch is the
    /// one that works.
    public static let didNotWake = StreamFailure(
        reason: "This machine did not finish waking up. Its screen was asleep and starting a "
            + "stream on it has not worked yet — give it a moment and try again.")

    // ------------------------------------------------- the library's codes

    /// `ML_ERROR_GRACEFUL_TERMINATION`: not a failure at all.
    public static let gracefulTermination: Int32 = 0
    static let noVideoTraffic: Int32 = -100
    static let noVideoFrame: Int32 = -101
    static let unexpectedEarlyTermination: Int32 = -102
    static let protectedContent: Int32 = -103
    static let frameConversion: Int32 = -104

    /// What to say when the streaming library ends a connection.
    ///
    /// `nil` for a graceful end, which is the host or this device closing
    /// the session and not something to put an error in front of anyone
    /// about.
    ///
    /// The codes are moonlight-common-c's `ML_ERROR_*`. Three of them —
    /// no traffic, no frames, early termination — are the ones a person on a
    /// phone will actually hit, and each has a different thing wrong with
    /// it, so each gets its own sentence rather than "the stream ended
    /// (-100)". A number in front of someone names a failure they cannot
    /// act on.
    public static func fromConnectionTerminated(_ code: Int32) -> StreamFailure? {
        switch code {
        case gracefulTermination:
            return nil
        case noVideoTraffic:
            return StreamFailure(
                reason: "No video arrived from this machine. Something between here and there is "
                    + "blocking it — a firewall on the host, or a network that does not pass "
                    + "its video ports.")
        case noVideoFrame:
            return StreamFailure(
                reason: "Video arrived but none of it could be decoded. Try again, and if it "
                    + "keeps happening the host may be encoding something this device cannot "
                    + "play.")
        case unexpectedEarlyTermination:
            return StreamFailure(reason: "The stream stopped unexpectedly.")
        case protectedContent:
            return StreamFailure(
                reason: "This machine will not stream what is on its screen, because something "
                    + "showing on it is copy-protected.")
        case frameConversion:
            return StreamFailure(
                reason: "This device could not convert the video it was sent.")
        default:
            // A code with no words of its own. Say it stopped and leave the
            // number out: it means nothing to the person reading it, and
            // the ones worth naming are named above.
            return StreamFailure(reason: "The stream stopped.")
        }
    }

    /// What to say when the library fails at a named stage.
    ///
    /// The stage name is the library's and is not a sentence, so it goes in
    /// as a clause rather than on its own. The code goes with it, here and
    /// nowhere else: these are the failures with no explanation of their own,
    /// and a screenshot of one has to be enough to find out what happened.
    public static func fromStageFailed(_ stage: String, code: Int32) -> StreamFailure {
        StreamFailure(
            reason: "This machine would not finish setting the stream up (\(stage.lowercased()), \(code)).")
    }
}

/// How a session's state changes, and the rules about which changes count.
///
/// Separated from the view because the interesting rules are about ordering,
/// and ordering is what a test can check and a simulator cannot.
public struct StreamProgress: Sendable {
    public private(set) var state: StreamState = .connecting(stage: nil)

    public init() {}

    /// The library said which stage it is on.
    ///
    /// Ignored once a picture has arrived. The library keeps reporting
    /// stages after the first frame, and a "Starting the stream" label over
    /// a live desktop is worse than no label.
    public mutating func stage(_ name: String) {
        guard case .connecting = state else { return }
        state = .connecting(stage: name)
    }

    /// The host is a machine that was asleep, and is still waking.
    ///
    /// Sticks: once it is known the host is waking, the stage names a retry
    /// produces must not put a progress label back over the explanation
    /// somebody is reading.
    public mutating func isWaking() {
        switch state {
        case .connecting, .waking: state = .waking
        case .streaming, .failed, .ended: return
        }
    }

    /// The first frame arrived.
    public mutating func sawVideo() {
        // Only from connecting. A frame that arrives after a failure — and
        // one can, because the decoder runs on its own thread — must not
        // put the picture back over an error somebody is reading.
        switch state {
        case .connecting, .waking: state = .streaming
        case .streaming, .failed, .ended: return
        }
    }

    /// Something went wrong.
    ///
    /// The *first* reason wins. A failed connection reports a stage failure
    /// and then a termination, and the stage failure is the one that says
    /// what actually happened; letting the second overwrite it turns every
    /// diagnosable failure into "the stream stopped".
    public mutating func failed(_ failure: StreamFailure) {
        switch state {
        case .failed, .ended: return
        case .connecting, .waking, .streaming: state = .failed(failure)
        }
    }

    /// The session ended on purpose.
    ///
    /// Does not overwrite a failure, for the same reason: a stream that
    /// failed also terminates, and "disconnected" over the top of a reason
    /// loses the reason.
    public mutating func ended(_ ending: StreamEnding) {
        switch state {
        case .failed, .ended: return
        case .connecting, .waking, .streaming: state = .ended(ending)
        }
    }

    /// The library ended the connection with a code.
    ///
    /// The one place the two endings are told apart: a graceful code while
    /// streaming is the host closing the session, and anything else is a
    /// failure with words.
    public mutating func connectionTerminated(code: Int32) {
        if let failure = StreamFailure.fromConnectionTerminated(code) {
            failed(failure)
        } else {
            ended(.hostEnded)
        }
    }

    public var isOver: Bool {
        switch state {
        case .failed, .ended: true
        case .connecting, .waking, .streaming: false
        }
    }
}
