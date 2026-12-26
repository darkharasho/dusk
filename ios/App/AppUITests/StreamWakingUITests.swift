import XCTest

/// The screen a machine that was asleep puts up, and the way off it.
///
/// Both halves need a real presentation to check: the words are a layout
/// question, and Cancel is a button that has to dismiss a view controller
/// that deliberately refuses a swipe. Neither is reachable from a unit test,
/// and the state they are in needs a sleeping Mac to produce for real —
/// which is what `-dusk-stream-preview waking` stands in for.
final class StreamWakingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func preview(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-dusk-stream-preview", screen]
        app.launch()
        return app
    }

    func testWakingSaysWhatIsHappeningAndHowLong() throws {
        let app = preview("waking")

        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "waking should offer a way out")
        attach(XCUIScreen.main.screenshot(), named: "waking")

        // The two things somebody needs: that nothing is wrong, and roughly
        // how long to give it.
        let said = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        XCTAssertTrue(said.contains("asleep"), "it should say the machine was asleep, got:\n\(said)")
        XCTAssertTrue(
            said.lowercased().contains("minute"),
            "it should say how long this can take, got:\n\(said)")
        // Not a failure screen: Try again belongs to something that has
        // stopped trying.
        XCTAssertFalse(app.buttons["Try again"].exists)
    }

    func testCancelLeavesTheStreamAndGoesBackToTheGrid() throws {
        let app = preview("waking")

        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30))
        cancel.tap()

        // The grid is what is behind it, and getting back to it is the whole
        // of what Cancel means.
        XCTAssertTrue(
            app.buttons["Machines"].firstMatch.waitForExistence(timeout: 20),
            "cancelling should put the grid back")
        XCTAssertFalse(app.buttons["Cancel"].exists)
    }

    /// Connecting had no way out at all before this.
    func testConnectingOffersCancelToo() throws {
        let app = preview("connecting")
        XCTAssertTrue(
            app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 30),
            "every connect needs a way out, not just a slow one")
        attach(XCUIScreen.main.screenshot(), named: "connecting")
    }

    func testGivingUpSaysSoAndOffersToTryAgain() throws {
        let app = preview("didNotWake")
        let retry = app.buttons["Try again"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 30), "giving up is worth a retry")
        attach(XCUIScreen.main.screenshot(), named: "did-not-wake")
        let said = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        XCTAssertTrue(said.contains("waking"), "it should say what did not happen, got:\n\(said)")
        // And Close, because a failure is somewhere to leave from.
        XCTAssertTrue(app.buttons["Close"].exists)
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
