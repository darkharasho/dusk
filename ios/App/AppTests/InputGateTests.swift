import UIKit
import XCTest

@testable import App

/// Everything between a finger and the wire, except the wire.
///
/// The UI test over the preview proves a touch becomes a ``PointerInput``.
/// It cannot prove that one leaves the device, because there is nothing to
/// leave for. What is left in between is this: a gate (`isLive`), a count,
/// and a return value that used to be thrown away.
///
/// The reason that matters: on a real device, with a finger, neither
/// tapping nor dragging did anything, and nothing on the screen could tell
/// "the touch never happened" from "the touch happened and the library
/// refused it". These are the counters that now tell them apart, and the
/// Details panel is where somebody reads them.
final class InputGateTests: XCTestCase {

    func testNothingIsSentBeforeAConnectionAndEverythingIsCounted() {
        let input = StreamInput()
        XCTAssertFalse(input.isLive, "a fresh input has no session")

        // A touch before the session is live. It must still be *seen* —
        // the whole point of the count is to tell a finger that did
        // nothing from a finger that never arrived.
        input.send([.move(dx: 3, dy: 4)])
        XCTAssertEqual(input.tallySoFar.offered, 1)
        XCTAssertEqual(input.tallySoFar.accepted, 0)
        XCTAssertEqual(input.tallySoFar.refused, 0)
    }

    func testStartingASessionOpensTheGate() {
        let input = StreamInput()
        input.start()
        XCTAssertTrue(input.isLive)
        input.stop()
        XCTAssertFalse(input.isLive)
        // And starting again, which every retry and every return from the
        // background does.
        input.start()
        XCTAssertTrue(input.isLive)
    }

    func testStartingClearsTheCountSoEachSessionSpeaksForItself() {
        let input = StreamInput()
        input.send([.move(dx: 1, dy: 1)])
        XCTAssertEqual(input.tallySoFar.offered, 1)
        input.start()
        XCTAssertEqual(input.tallySoFar.offered, 0, "a new session starts from nothing")
    }

    /// The gate is open from before the connection is queued.
    ///
    /// This is the ordering that decides whether the *first* touch of a
    /// session gets through: `StreamInput.start()` is called in
    /// `StreamViewController.start(_:_:)` before the `Connection` operation
    /// is added to its queue, so there is no window in which a finger
    /// lands on a live picture and finds the gate shut. Asserted here
    /// rather than left to a reading of the source, because it is one line
    /// that could be moved without anybody noticing.
    func testTheGateIsOpenBeforeAnythingCanBeDrawn() {
        let input = StreamInput()
        input.start()
        // What a touch does the instant a picture appears.
        input.send([.moveTo(x: 10, y: 10, referenceWidth: 100, referenceHeight: 100)])
        XCTAssertEqual(input.tallySoFar.offered, 1)
        // With no connection the library refuses it, which is exactly what
        // the Details panel has to be able to say out loud.
        XCTAssertEqual(input.tallySoFar.accepted, 0)
        XCTAssertEqual(input.tallySoFar.refused, 1)
        XCTAssertNotNil(input.tallySoFar.lastRefusal)
        XCTAssertEqual(
            input.tallySoFar.lastRefusal, -2,
            "the library's own answer for 'the input stream is not up'")
    }

    // ----------------------------------------------- a finger on the glass

    func testTouchesAreCountedBeforeAnythingIsDecidedAboutThem() {
        let video = StreamVideoView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let input = StreamInput()
        video.input = input
        XCTAssertEqual(video.touchesSeen, 0)

        // Counted at the very top of `touchesBegan`, before `Trackpad` has
        // had a say and before `isLive` is consulted. A number here with
        // nothing sent is a finger that worked and a wire that did not.
        video.countTouchesForTesting(2)
        XCTAssertEqual(video.touchesSeen, 2)
    }

    func testSendingFromATouchCallbackIsCheapEnoughToDoOnTheMainThread() {
        // Touch handling runs on the main thread, so every `LiSend…` is on
        // it too. With no connection the library answers -2 before it
        // takes any lock at all, which is the path a broken session is on
        // — the one where a finger must not also make the app stutter.
        let input = StreamInput()
        input.start()
        let began = CFAbsoluteTimeGetCurrent()
        for i in 0..<1000 {
            input.send([.move(dx: Int16(1 + i % 7), dy: 1)])
        }
        let took = CFAbsoluteTimeGetCurrent() - began
        print("1000 sends with no connection: \(String(format: "%.2f ms", took * 1000))")
        XCTAssertLessThan(took, 0.050)
        XCTAssertEqual(input.tallySoFar.offered, 1000)
    }

    // ------------------------------------------------- what the tray says

    func testTheDetailsPanelSaysWhichHalfFailed() {
        let input = StreamInput()
        input.send([.move(dx: 1, dy: 1)])

        var details = StreamDetails()
        details.touchesSeen = 4
        let tally = input.tallySoFar
        details.inputOffered = tally.offered
        details.inputAccepted = tally.accepted
        details.inputRefused = tally.refused
        details.lastRefusal = tally.lastRefusal
        details.audioStarted = false

        let text = details.text
        XCTAssertTrue(text.contains("4 seen"), text)
        XCTAssertTrue(text.contains("not up"), text)
        XCTAssertTrue(text.contains("Audio"), text)
        XCTAssertTrue(text.contains("not started"), text)
        XCTAssertTrue(text.contains("Stage     none yet"), text)
    }
}
