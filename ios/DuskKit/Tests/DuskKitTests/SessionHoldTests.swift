import Foundation
import Testing

@testable import DuskKit

/// Whose session it is, and what leaving does about that.
///
/// Every rule here is one half of a real failure. A phone left a session it
/// had started on a Windows host and the host never put its displays back,
/// so the monitor stayed off. The other half is the reason the fix is not
/// "always cancel": a session this device joined belongs to whoever was
/// already watching it.
@Suite("Whose session this is")
struct SessionHoldTests {

    @Test("A launch that was not a resume is ours")
    func launchingMakesItOurs() {
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        #expect(hold.origin == .started)
        #expect(hold.weStartedIt)
        #expect(hold.leaving(endSessionAsked: false) == .cancel)
    }

    @Test("A session that was already running is not ours to close")
    func joiningLeavesItAlone() {
        var hold = SessionHold()
        hold.firstReply(resumed: true)
        #expect(hold.origin == .joined)
        #expect(!hold.weStartedIt)
        // Leaving must not take somebody else's desktop away...
        #expect(hold.leaving(endSessionAsked: false) == .justGo)
        // ...but there has to be a way to close it on purpose.
        #expect(hold.offerEndSession)
        #expect(hold.leaving(endSessionAsked: true) == .cancel)
    }

    @Test("End session is not offered where Disconnect already closes it")
    func noSecondButtonForTheSameThing() {
        var ours = SessionHold()
        ours.firstReply(resumed: false)
        #expect(!ours.offerEndSession)
        #expect(!SessionHold().offerEndSession)
    }

    @Test("Our own reconnects keep the session ours")
    func reconnectsKeepOwnership() {
        // Try again, coming back from the background, and the retries that
        // wait out a sleeping Mac all resume the session this device just
        // made. Reading each answer afresh is exactly how a session we
        // started comes to look like somebody else's.
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        for _ in 0..<5 {
            hold.firstReply(resumed: true)
        }
        #expect(hold.origin == .started)
        #expect(hold.leaving(endSessionAsked: false) == .cancel)
    }

    @Test("Joining stays joined however many times we rejoin")
    func joinedStaysJoined() {
        var hold = SessionHold()
        hold.firstReply(resumed: true)
        hold.firstReply(resumed: false)
        hold.firstReply(resumed: true)
        #expect(hold.origin == .joined)
    }

    @Test("A launch that timed out and may have landed counts as ours")
    func aTimedOutLaunchCounts() {
        // The macOS hang is a reply that never comes, not a request that
        // never arrives. One pointless /cancel is a far cheaper mistake
        // than a monitor left off.
        var hold = SessionHold()
        hold.launchMayHaveLanded()
        #expect(hold.weStartedIt)
        #expect(hold.leaving(endSessionAsked: false) == .cancel)

        // And it does not overwrite a session we know we joined.
        var joined = SessionHold()
        joined.firstReply(resumed: true)
        joined.launchMayHaveLanded()
        #expect(joined.origin == .joined)
    }

    @Test("Nothing open is nothing to close")
    func nothingOpen() {
        let hold = SessionHold()
        #expect(hold.leaving(endSessionAsked: false) == .justGo)
        #expect(hold.leaving(endSessionAsked: true) == .justGo)
        #expect(hold.away(for: 600, aboutToExpire: true) == .nothingToCancel)
    }

    @Test("Closing one lets the next reply decide afresh")
    func closingResets() {
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        hold.closed()
        #expect(hold.origin == .none)
        // Coming back after the session was closed starts a new one, and
        // that one is ours too.
        hold.firstReply(resumed: false)
        #expect(hold.weStartedIt)
    }

    // ------------------------------------------------------- going away

    @Test("A short absence keeps the session warm")
    func shortAbsence() {
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        #expect(hold.away(for: 0, aboutToExpire: false) == .waitToComeBack)
        #expect(hold.away(for: SessionHold.patience - 1, aboutToExpire: false) == .waitToComeBack)
    }

    @Test("A long absence closes a session we started")
    func longAbsence() {
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        #expect(hold.away(for: SessionHold.patience, aboutToExpire: false) == .cancel)
        #expect(hold.away(for: 600, aboutToExpire: false) == .cancel)
    }

    @Test("Background time running out decides it whatever the clock says")
    func expiryOverridesTheClock() {
        // There is no later: iOS is about to suspend the app, and a session
        // not closed now is a session not closed at all.
        var hold = SessionHold()
        hold.firstReply(resumed: false)
        #expect(hold.away(for: 0, aboutToExpire: true) == .cancel)
    }

    @Test("Going away never closes somebody else's session")
    func awayLeavesAJoinedSessionAlone() {
        var hold = SessionHold()
        hold.firstReply(resumed: true)
        #expect(hold.away(for: 600, aboutToExpire: true) == .nothingToCancel)
    }

    // --------------------------------------------------------- the notice

    @Test("The notice names the machine and nothing else")
    func theNotice() {
        let text = SessionHold.couldNotClose(machine: "Workshop")
        #expect(text.contains("Workshop"))
        #expect(text.contains("may still"))
        // What to do about it, because a notice nobody can act on is noise.
        #expect(text.contains("End session"))
        // No address and no error code: which machine is the actionable
        // part, and the rest would only be alarming.
        #expect(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression) == nil)
        #expect(!text.contains("-"))
    }
}
