import XCTest

/// The pull, driven by something with a finger.
///
/// This is the only way to see what a pull actually does: a refresh control
/// draws its arc from the scroll view's *tracking* state, so moving the
/// content offset in code gets the page to move and the arc never to fill.
/// A UI test is also the only check that the masthead stays where it is,
/// which is the whole point of the layout under it.
///
/// Out of the shipping target by construction — a UI test bundle is its own
/// target and is never linked into the app.
final class PullToRefreshUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Where the brand sits before, during and after a pull.
    ///
    /// Read from the masthead's own tab, because it is a real element with
    /// a frame: the owner's complaint was that the header came down with
    /// the list, and a frame that does not move is that complaint answered.
    private func mastheadTop(_ app: XCUIApplication) -> CGFloat {
        let tab = app.buttons["Machines"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "the Machines tab should be on screen")
        return tab.frame.origin.y
    }

    func testPullingMovesTheListAndNotTheHeader() throws {
        let app = XCUIApplication()
        app.launch()

        let before = mastheadTop(app)
        // Wait for cards. WebKit only gives the list its own scroll view
        // once there is something to scroll, and that is the scroll view
        // the pull lives on — so a pull before the grid fills does nothing,
        // and a test that did not wait would be testing nothing.
        let aCard = app.buttons.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "Pair")
        ).firstMatch
        XCTAssertTrue(aCard.waitForExistence(timeout: 40), "the grid should have machines in it")
        // And a moment more, so the list is taller than its box and WebKit
        // has made the scroll view.
        Thread.sleep(forTimeInterval: 5)

        // A point inside the list, below the masthead and above the home
        // indicator, so the drag is unambiguously the list's.
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let shortPull = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.58))
        let longPull = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))

        // Held at the end of the drag, which is what lets a screenshot catch
        // the control part-way rather than after it has sprung back.
        start.press(
            forDuration: 0.1, thenDragTo: shortPull, withVelocity: .slow,
            thenHoldForDuration: 1.5)
        attach(XCUIScreen.main.screenshot(), named: "pull-mid")
        XCTAssertEqual(
            mastheadTop(app), before, accuracy: 1,
            "the masthead must not move while the list is pulled")

        start.press(
            forDuration: 0.1, thenDragTo: longPull, withVelocity: .slow,
            thenHoldForDuration: 2.0)
        attach(XCUIScreen.main.screenshot(), named: "pull-refreshing")
        XCTAssertEqual(
            mastheadTop(app), before, accuracy: 1,
            "nor while it is refreshing")

        // And it comes back to where it was once the refresh has ended.
        _ = app.staticTexts["Your machines"].waitForExistence(timeout: 15)
        XCTAssertEqual(mastheadTop(app), before, accuracy: 1)
    }

    /// Settings is not a list of anything to refresh, and nothing there
    /// should move when it is pulled.
    func testSettingsDoesNotPull() throws {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        let before = mastheadTop(app)
        settings.tap()

        let heading = app.staticTexts["Account"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        let headingBefore = heading.frame.origin.y

        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(
            forDuration: 0.1,
            thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)),
            withVelocity: .slow, thenHoldForDuration: 1.0)
        attach(XCUIScreen.main.screenshot(), named: "settings-pull")
        XCTAssertEqual(mastheadTop(app), before, accuracy: 1)
        XCTAssertEqual(
            heading.frame.origin.y, headingBefore, accuracy: 1,
            "Settings has nothing to refresh, so a pull there does nothing")
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
