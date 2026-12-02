import XCTest

/// The things only a running app can prove: that the three tabs exist, that
/// they switch, and that each one puts its own screen on the display.
///
/// Deliberately shallow. What each screen *says* is decided in PantryCore and
/// checked there in milliseconds; driving the simulator to re-check a rule
/// would be the slowest possible way to learn something already known. These
/// check the wiring, which nothing else can.
final class PantryUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testTheThreeTabsExist() throws {
        let app = XCUIApplication()
        app.launch()

        for tab in ["Pantry", "Recipes", "Add"] {
            XCTAssertTrue(
                app.tabBars.buttons[tab].waitForExistence(timeout: 5),
                "the \(tab) tab should be reachable"
            )
        }
    }

    @MainActor
    func testEachTabShowsItsOwnScreen() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.navigationBars["Pantry"].waitForExistence(timeout: 5),
                      "the app opens on the pantry")

        app.tabBars.buttons["Recipes"].tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Add"].tap()
        XCTAssertTrue(app.navigationBars["Add"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Pantry"].tap()
        XCTAssertTrue(app.navigationBars["Pantry"].waitForExistence(timeout: 5),
                      "and going back returns to it")
    }

    /// Launches with the starter inventory present, whichever state the
    /// simulator's container was left in by an earlier test.
    @MainActor
    private func launchWithData() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()

        let importButton = app.buttons["Import starter inventory"]
        guard importButton.waitForExistence(timeout: 3) else { return app }

        // Tapped until it goes. On a freshly cloned simulator the first
        // launch can still be settling when the button appears, and a tap
        // that lands too early does nothing at all — after which every row
        // the test goes looking for is simply missing, and the failure reads
        // as a broken list rather than a lost tap.
        for _ in 0..<3 {
            importButton.tap()
            if importButton.waitForNonExistence(timeout: 5) { break }
        }
        return app
    }

    /// Scrolls until a named row is actually on screen, and clear of the tab bar.
    ///
    /// `waitForExistence` is satisfied by an element that exists off the
    /// bottom of a list, and swiping one of those does nothing at all — which
    /// looks exactly like a broken swipe gesture.
    ///
    /// `isHittable` is not enough either. iOS 26's tab bar floats over the
    /// list rather than ending it, so a row half under the bar still counts as
    /// hittable — and a swipe aimed at its middle lands on the bar instead.
    @MainActor
    private func row(_ label: String, in app: XCUIApplication) -> XCUIElement {
        let cell = app.cells.containing(.staticText, identifier: label).firstMatch
        let tabBar = app.tabBars.firstMatch
        func clear() -> Bool {
            guard cell.exists, cell.isHittable else { return false }
            return !tabBar.exists || cell.frame.maxY <= tabBar.frame.minY
        }
        for _ in 0..<10 where !clear() {
            app.swipeUp()
        }
        return cell
    }

    /// Eating, binning and recounting are the gestures that close the loop —
    /// without them food goes into the ledger and never comes out. They live
    /// on a swipe, so a swipe that stops working breaks the app's purpose
    /// while every screen still renders perfectly.
    @MainActor
    func testSwipingALotOffersTheLedgerActions() throws {
        let app = launchWithData()

        let honey = row("Honey", in: app)
        XCTAssertTrue(honey.exists, "the pantry should list Honey")
        honey.swipeLeft()

        XCTAssertTrue(app.buttons["Ate"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Threw out"].exists)
        XCTAssertTrue(app.buttons["Recount"].exists)
    }

    @MainActor
    func testRecordingThatSomethingWasEaten() throws {
        let app = launchWithData()

        let honey = row("Honey", in: app)
        XCTAssertTrue(honey.exists)
        honey.swipeLeft()
        XCTAssertTrue(app.buttons["Ate"].waitForExistence(timeout: 5))
        app.buttons["Ate"].tap()

        XCTAssertTrue(app.navigationBars["Ate some"].waitForExistence(timeout: 5))

        // Nothing can be saved until there is a number: an amount is the one
        // thing this event cannot be recorded without.
        XCTAssertFalse(app.buttons["Save"].isEnabled)

        app.textFields["Amount"].tap()
        app.textFields["Amount"].typeText("20")
        XCTAssertTrue(app.buttons["Save"].isEnabled)

        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Pantry"].waitForExistence(timeout: 5),
                      "the sheet closes and returns to the pantry")
    }

    /// Tapping a row is the only way to an item's page, and the page is the
    /// only way to correct anything once it is saved. A link that stops
    /// pushing, or a sheet whose save does not reach the page, leaves every
    /// mistake permanent while each screen still renders perfectly.
    @MainActor
    func testCorrectingAnItemFromItsPage() throws {
        let app = launchWithData()

        let honey = row("Honey", in: app)
        XCTAssertTrue(honey.exists, "the pantry should list Honey")
        honey.tap()
        let page = app.navigationBars["Honey"]
        XCTAssertTrue(page.waitForExistence(timeout: 5), "the row opens the item's page")

        // Choose whichever class Honey does not have yet. The simulator keeps
        // its data between runs, so a test that always picked the same one
        // would find nothing changed — and Save disabled — the second time.
        let target = app.staticTexts["Keeps until opened"].exists
            ? "Doesn't really expire" : "Keeps until opened"

        page.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled, "nothing to save until something changes")

        // Checked, not assumed: on a loaded simulator a tap on a menu item
        // can land while the menu is still opening, close it, and choose
        // nothing. One more go before calling it a failure.
        let save = app.buttons["Save"]
        for attempt in 1...2 {
            app.buttons["edit-keeps"].tap()
            let choice = app.buttons[target]
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "the Keeps menu offers \(target)")
            choice.tap()
            // A fresh expectation each time: one can only be waited on once.
            let enabled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "isEnabled == true"), object: save)
            if XCTWaiter.wait(for: [enabled], timeout: 5) == .completed { break }
            XCTAssertLessThan(attempt, 2, "choosing \(target) should make Save available")
        }
        save.tap()

        XCTAssertTrue(page.waitForExistence(timeout: 5), "back on the item's page")
        XCTAssertTrue(app.staticTexts[target].waitForExistence(timeout: 5),
                      "and it shows what was saved")
    }

    /// Manual entry has to be reachable and dismissable. It is the only way to
    /// put food in from the phone, so a sheet that cannot be opened or closed
    /// is a broken app however correct the engine underneath is.
    @MainActor
    func testManualCaptureOpensAndCloses() throws {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Add"].tap()
        app.buttons["Enter by hand"].tap()

        XCTAssertTrue(app.navigationBars["Enter by hand"].waitForExistence(timeout: 5))

        // Save stays disabled until there is a name, because identity is the
        // one thing a capture cannot go without (ADR 002).
        XCTAssertFalse(app.buttons["Save"].isEnabled,
                       "an unnamed item cannot be saved")

        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Add"].waitForExistence(timeout: 5))
    }
}
