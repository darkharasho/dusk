import Foundation
import Testing

@testable import DuskKit

/// When a session gets closed, and when it is left running.
///
/// The rule is the desktop's and it is one line — leaving on purpose ends
/// the session, a drop keeps it — but the two edges around that line are
/// where the real failure lived. A phone left a session on a Windows host,
/// the host kept it, and because it was still open Sunshine never restored
/// the displays it had changed.
@Suite("When a session gets closed")
struct SessionGraceTests {

    private func open() -> SessionGrace {
        var grace = SessionGrace()
        grace.launchSent()
        return grace
    }

    @Test("Leaving on purpose closes a session that may be open")
    func leavingCloses() {
        #expect(open().leaving() == .cancel)
    }

    @Test("Nothing asked for is nothing to close")
    func nothingToClose() {
        // Before any launch goes out there is no session, and a /cancel to
        // a host that was never asked for one is a request for nothing.
        #expect(SessionGrace().leaving() == .justGo)
        #expect(SessionGrace().away(for: 600, aboutToExpire: true) == .nothingToCancel)
    }

    @Test("A launch counts from the moment it is sent, not when it answers")
    func theRequestCountsNotTheReply() {
        // The macOS hang is a reply that never comes rather than a request
        // that never arrives, so a launch with no answer may well have made
        // a session. One pointless /cancel is the cheaper mistake.
        var grace = SessionGrace()
        #expect(grace.leaving() == .justGo)
        grace.launchSent()
        #expect(grace.mayBeOpen)
        #expect(grace.leaving() == .cancel)
    }

    @Test("Closing it leaves nothing to close twice")
    func closingIsOnce() {
        var grace = open()
        grace.closed()
        #expect(!grace.mayBeOpen)
        #expect(grace.leaving() == .justGo)
        #expect(grace.away(for: 600, aboutToExpire: false) == .nothingToCancel)
        // And a fresh launch after that is a fresh session.
        grace.launchSent()
        #expect(grace.leaving() == .cancel)
    }

    // ------------------------------------------------------- going away

    @Test("A short absence keeps the session warm")
    func shortAbsence() {
        let grace = open()
        #expect(grace.away(for: 0, aboutToExpire: false) == .waitToComeBack)
        #expect(grace.away(for: SessionGrace.patience - 1, aboutToExpire: false) == .waitToComeBack)
    }

    @Test("A long absence closes it")
    func longAbsence() {
        let grace = open()
        #expect(grace.away(for: SessionGrace.patience, aboutToExpire: false) == .cancel)
        #expect(grace.away(for: 600, aboutToExpire: false) == .cancel)
    }

    @Test("Background time running out decides it whatever the clock says")
    func expiryOverridesTheClock() {
        // There is no later than this: iOS is about to suspend the app, and
        // a session not closed now is a session not closed at all.
        #expect(open().away(for: 0, aboutToExpire: true) == .cancel)
    }

    @Test("The grace is well inside what iOS gives a backgrounded app")
    func thePatienceLeavesRoomToWork() {
        // Roughly 30 seconds, and the closing — three tries a second and a
        // half apart — still has to happen inside what is left.
        #expect(SessionGrace.patience <= 25)
        #expect(SessionGrace.patience >= 10)
    }

    // --------------------------------------------------------- the notice

    @Test("The notice names the machine and nothing else")
    func theNotice() {
        let text = SessionGrace.couldNotClose(machine: "Workshop")
        #expect(text.contains("Workshop"))
        #expect(text.contains("may still"))
        // What to do about it, because a notice nobody can act on is noise.
        #expect(text.contains("disconnect"))
        // No address and no error code: which machine is the actionable
        // part, and the rest would only be alarming.
        #expect(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression) == nil)
        #expect(!text.contains("-"))
    }
}
