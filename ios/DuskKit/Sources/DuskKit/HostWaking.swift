import Foundation

/// Whether a launch that failed is a machine still waking up, and whether to
/// ask it again.
///
/// # The bug this is for
///
/// Measured against a Mac host that had been left asleep. Asking it what size
/// it will stream at wakes its display; the `/launch` a second later arrives
/// while the screen is still coming up, and Sunshine's HTTPS thread blocks
/// inside `probe_encoders()` waiting for a first frame that is not there yet.
/// The request never returns. Its watchdog restarts hosting 70–90 seconds
/// later, and a launch after *that* works, because by then the screen is
/// awake.
///
/// Two things rule out the obvious fixes. A short fixed delay is not one: the
/// same hang was seen with six seconds between the wake and the launch. And
/// the hosts people have installed will behave this way until there is a
/// desktop release they have taken, so the client is where it has to be
/// handled.
///
/// # The rules, and why each
///
/// - **Only a Mac.** Nothing else has been seen to do this, and sitting on a
///   connecting screen for two and a half minutes is a bad answer to any
///   failure that is really a failure.
/// - **A timeout starts it.** That is the shape of the bug — the host took
///   the request and went quiet. A refusal is the host saying no.
/// - **Unreachable counts, but only after a timeout.** The minute the
///   watchdog spends restarting hosting is a minute of refused connections,
///   and giving up in the middle of it would waste the wait already spent.
///   Before any timeout, a host that cannot be reached is simply not there.
/// - **One launch at a time, with a gap.** A second launch into a host that
///   is already stuck adds a second stuck thread, and hammering a machine
///   that is busy waking does not make it wake faster.
///
/// No clock of its own: the time is passed in. That is what makes the
/// deadline arithmetic testable rather than something to sit and watch.
public struct HostWaking: Sendable, Equatable {
    /// How long to keep trying, from the first launch of this attempt.
    ///
    /// The watchdog takes 70–90 seconds and the launch after it needs its
    /// own run at starting a stream, so 150 is that with room rather than a
    /// round number. Past it, something other than a waking screen is wrong.
    public static let limit: TimeInterval = 150

    /// How long to leave between tries.
    public static let betweenTries: TimeInterval = 5

    /// What to do about a launch that failed.
    public enum Next: Sendable, Equatable {
        /// Stay on the connecting screen, say the machine is waking, and ask
        /// again after this long.
        case waitAndRetry(after: TimeInterval)
        /// Long enough. Fail, and say it did not finish waking.
        case gaveUpWaking
        /// Not this at all — report the failure as it came.
        case report
    }

    /// How a launch failed, as far as this has to care.
    public enum Outcome: Sendable, Equatable {
        /// The host took the request and never answered.
        case timedOut
        /// Nothing answered at the address.
        case unreachable
        /// Anything else: a refusal, an unpaired host, a bad reply.
        case other

        /// What a ``DuskError`` is, in these terms.
        public init(_ error: Error) {
            switch error {
            case DuskError.timedOut: self = .timedOut
            case DuskError.unreachable: self = .unreachable
            default: self = .other
            }
        }
    }

    /// Whether the host said it runs macOS. Nothing waits for anything else.
    private let isMac: Bool
    /// When the first launch of this attempt was asked for.
    private let startedAt: TimeInterval
    /// Whether this attempt has already seen the host go quiet.
    private(set) public var sawATimeout = false

    /// `hostOS` is what the host answered `hostScreen` with, or nil if it
    /// never answered — in which case nothing here applies, because a
    /// machine that cannot say what it is is not known to be the one with
    /// the bug.
    public init(hostOS: String?, startedAt: TimeInterval) {
        isMac = hostOS?.lowercased() == "macos"
        self.startedAt = startedAt
    }

    /// What to do, given how the launch failed and what time it is now.
    public mutating func after(_ outcome: Outcome, at now: TimeInterval) -> Next {
        guard isMac else { return .report }
        switch outcome {
        case .timedOut:
            sawATimeout = true
        case .unreachable:
            // Only once this attempt has seen the host take a request and go
            // quiet. Before that it is an address with nothing at it.
            guard sawATimeout else { return .report }
        case .other:
            return .report
        }
        // The *next* try has to start inside the budget, not merely begin
        // being considered inside it: starting one at 149 seconds would run
        // another 30 past the limit before anyone was told anything.
        guard now + Self.betweenTries - startedAt < Self.limit else { return .gaveUpWaking }
        return .waitAndRetry(after: Self.betweenTries)
    }

    /// Whether anything has yet suggested this host is waking rather than
    /// broken, so a view can decide what to say.
    public var isWaking: Bool { isMac && sawATimeout }
}
