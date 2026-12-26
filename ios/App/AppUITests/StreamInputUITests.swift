import XCTest

/// Whether an ordinary finger on the picture reaches the input path at all.
///
/// The question this answers came from a real session where the pointer
/// would not move: everything between a finger and `StreamInput` — the
/// full-screen presentation, the controls overlay's hit-testing, the pinch
/// recognizer, the new pointer recognizers — is UIKit behaviour that no unit
/// test reaches and that looks right in the source either way.
///
/// It reads the preview's own recorder, which is a `#if DEBUG` label fed by
/// `StreamVideoView.send` — the last thing in the view before the events go
/// to the library. So a drag that shows up there has travelled the whole of
/// the view's half of the path.
final class StreamInputUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func streamingPreview() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-dusk-stream-preview", "streaming"]
        app.launch()
        return app
    }

    /// The recorder's text, which is one event per line, newest last.
    private func recorded(_ app: XCUIApplication) -> String {
        let label = app.staticTexts["stream-input-recorder"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 30), "the preview should be up")
        return label.label
    }

    func testADragMovesThePointer() throws {
        let app = streamingPreview()
        _ = recorded(app)

        let window = app.windows.firstMatch
        // Well inside the picture and away from the controls handle, which
        // is at the top leading corner.
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.55))
        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)

        let text = recorded(app)
        attach(XCUIScreen.main.screenshot(), named: "drag-recorded")
        XCTAssertTrue(
            text.contains("move "),
            "a finger dragged across the picture should produce relative moves, got:\n\(text)")
        // Relative, not absolute: a finger is a trackpad under the pointer.
        XCTAssertFalse(text.contains("moveTo"), "a finger must not send an absolute position")
    }

    func testATapIsALeftClick() throws {
        let app = streamingPreview()
        _ = recorded(app)

        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()

        let text = recorded(app)
        attach(XCUIScreen.main.screenshot(), named: "tap-recorded")
        XCTAssertTrue(text.contains("click left"), "a tap should be a left click, got:\n\(text)")
    }

    /// Fit and Fill, which is the other thing a screenshot has to show.
    func testFillTakesTheWholeViewAndFitGivesItBack() throws {
        let app = streamingPreview()
        _ = recorded(app)

        let handle = app.buttons["Stream controls"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 30))
        handle.tap()

        let fill = app.buttons["Fill screen"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 10), "the tray should offer Fill screen")
        attach(XCUIScreen.main.screenshot(), named: "tray-fit")
        fill.tap()

        // The button says what tapping it would do, so after filling it
        // offers to fit.
        let fit = app.buttons["Fit screen"].firstMatch
        XCTAssertTrue(fit.waitForExistence(timeout: 10), "filling should offer Fit screen back")
        attach(XCUIScreen.main.screenshot(), named: "tray-fill")
        fit.tap()
        XCTAssertTrue(app.buttons["Fill screen"].firstMatch.waitForExistence(timeout: 10))
    }

    /// The Details panel, which is meant to be the whole of a bug report.
    func testTheTrayShowsWhatTheStreamIsDoing() throws {
        let app = streamingPreview()

        let handle = app.buttons["Stream controls"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 30))
        handle.tap()

        let details = app.staticTexts["stream-details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10), "the tray should show Details")
        attach(XCUIScreen.main.screenshot(), named: "tray-details")

        let text = details.label
        for heading in ["Picture", "Codec", "Stream", "Input"] {
            XCTAssertTrue(text.contains(heading), "Details should say \(heading), got:\n\(text)")
        }
        // Nothing anyone would mind sending to anyone.
        XCTAssertNil(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression))
        XCTAssertFalse(text.contains("Workshop"))

        // A session this device started: Disconnect closes it on the host,
        // so a second button that also closes it is not offered.
        XCTAssertTrue(app.buttons["Disconnect"].exists)
        XCTAssertFalse(
            app.buttons["End session"].exists,
            "End session is for a session we joined, where Disconnect leaves it running")
    }

    /// A session that was already running when this device arrived.
    func testAJoinedSessionOffersEndSessionAsWell() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-dusk-stream-preview", "joined"]
        app.launch()

        let endSession = app.buttons["End session"].firstMatch
        XCTAssertTrue(
            endSession.waitForExistence(timeout: 30),
            "a session we joined needs a way to close it on purpose")
        attach(XCUIScreen.main.screenshot(), named: "tray-joined")
        XCTAssertTrue(app.buttons["Disconnect"].exists)
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
