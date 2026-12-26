import Foundation
import Testing

@testable import DuskKit

/// Waiting out a Mac whose display was asleep.
///
/// Every number here is from a measured failure: the host takes the launch
/// and never answers it, its watchdog restarts hosting 70–90 seconds later,
/// and the launch after that works. What a test can check is the decision —
/// which failures count as waking, which do not, and when to stop — and that
/// is the whole of what this type is.
@Suite("Waiting for a machine to wake")
struct HostWakingTests {

    private func mac(startedAt: TimeInterval = 0) -> HostWaking {
        HostWaking(hostOS: "macos", startedAt: startedAt)
    }

    @Test("A timeout from a Mac is waited out")
    func aTimeoutIsWaitedOut() {
        var waking = mac()
        #expect(waking.after(.timedOut, at: 30) == .waitAndRetry(after: HostWaking.betweenTries))
        #expect(waking.isWaking)
    }

    @Test("Nothing but a Mac waits at all")
    func onlyAMac() {
        for os in ["linux", "windows", nil] {
            var waking = HostWaking(hostOS: os, startedAt: 0)
            #expect(waking.after(.timedOut, at: 1) == .report)
            #expect(!waking.isWaking)
        }
    }

    @Test("A refusal is a refusal, not a machine waking")
    func aRefusalIsReported() {
        var waking = mac()
        // Whatever it is, the host answered and said no. Sitting on a
        // connecting screen for two and a half minutes over that would be a
        // worse answer than the failure itself.
        #expect(waking.after(.other, at: 1) == .report)
        #expect(!waking.isWaking)
    }

    @Test("Unreachable alone is not waking; unreachable after a timeout is")
    func unreachableNeedsATimeoutFirst() {
        var cold = mac()
        // Nothing has suggested this machine is coming up, so an address
        // with nothing at it is an address with nothing at it.
        #expect(cold.after(.unreachable, at: 1) == .report)

        var warm = mac()
        _ = warm.after(.timedOut, at: 10)
        // Now it is the minute the host spends restarting its service, and
        // giving up inside that would waste the wait already spent.
        #expect(warm.after(.unreachable, at: 20) == .waitAndRetry(after: HostWaking.betweenTries))
        #expect(warm.after(.unreachable, at: 25) == .waitAndRetry(after: HostWaking.betweenTries))
    }

    @Test("The budget runs from the first launch and is given up on in time")
    func theBudgetEnds() {
        var waking = mac(startedAt: 1000)
        #expect(waking.after(.timedOut, at: 1030) == .waitAndRetry(after: 5))
        #expect(waking.after(.timedOut, at: 1100) == .waitAndRetry(after: 5))
        // A try that would start past the limit is not started: beginning
        // one at 149 seconds runs another thirty past it before anyone is
        // told anything.
        #expect(waking.after(.timedOut, at: 1000 + HostWaking.limit - 4) == .gaveUpWaking)
        #expect(waking.after(.timedOut, at: 2000) == .gaveUpWaking)
    }

    @Test("The last try starts inside the budget, not merely at it")
    func theLastTryIsInsideTheBudget() {
        var waking = mac()
        let lastMoment = HostWaking.limit - HostWaking.betweenTries
        #expect(waking.after(.timedOut, at: lastMoment - 1) == .waitAndRetry(after: 5))
        #expect(waking.after(.timedOut, at: lastMoment) == .gaveUpWaking)
    }

    @Test("A bridge error becomes the outcome it means")
    func outcomesComeFromTheBridge() {
        #expect(HostWaking.Outcome(DuskError.timedOut("no answer")) == .timedOut)
        #expect(HostWaking.Outcome(DuskError.unreachable("refused")) == .unreachable)
        #expect(HostWaking.Outcome(DuskError.notPaired("who?")) == .other)
        #expect(HostWaking.Outcome(DuskError.failed("no")) == .other)
    }

    // ---------------------------------------------------- what it looks like

    @Test("Waking survives the stage labels a retry produces")
    func wakingSticks() {
        var progress = StreamProgress()
        progress.isWaking()
        // Each new try reports its stages again, and a progress label over
        // the paragraph explaining the wait is worse than no label.
        progress.stage("launch")
        #expect(progress.state == .waking)
        #expect(!progress.isOver)
    }

    @Test("A stream that starts while waking is a stream")
    func wakingGivesWayToAPicture() {
        var progress = StreamProgress()
        progress.isWaking()
        progress.sawVideo()
        #expect(progress.state == .streaming)
        // And a picture must not put the view back to waking afterwards.
        progress.isWaking()
        #expect(progress.state == .streaming)
    }

    @Test("Giving up says it did not wake, and offers to try again")
    func givingUpIsWorthRetrying() {
        var progress = StreamProgress()
        progress.isWaking()
        progress.failed(.didNotWake)
        #expect(progress.state == .failed(.didNotWake))
        #expect(StreamFailure.didNotWake.worthRetrying)
        #expect(!StreamFailure.didNotWake.needsPairing)
        // By the time somebody reads it the screen has very likely finished
        // waking, so the offer is an honest one.
        #expect(StreamFailure.didNotWake.reason.contains("waking"))
    }

    @Test("Closing while waking ends it, and a later failure cannot reopen it")
    func leavingWins() {
        var progress = StreamProgress()
        progress.isWaking()
        progress.ended(.disconnected)
        #expect(progress.state == .ended(.disconnected))
        progress.isWaking()
        #expect(progress.state == .ended(.disconnected))
    }

    @Test("A timeout that is never waited out still says something useful")
    func aPlainTimeoutHasWords() {
        // A Linux or Windows host that did this gets the failure as it is.
        let failure = StreamFailure.from(DuskError.timedOut("operation timed out"))
        #expect(failure.worthRetrying)
        #expect(!failure.reason.contains("timed out"))
        #expect(failure.reason.hasSuffix("."))
    }
}
