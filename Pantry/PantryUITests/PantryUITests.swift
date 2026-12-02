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
        // that lands too early does nothing at all — after which every tile
        // the test goes looking for is simply missing, and the failure reads
        // as a broken grid rather than a lost tap.
        for _ in 0..<3 {
            importButton.tap()
            if importButton.waitForNonExistence(timeout: 5) { break }
        }

        // The starter pantry has a perishable in it, so importing it is the
        // moment the app first asks to send notifications. The question is
        // the system's, drawn over the app, and a long press aimed at a tile
        // underneath it would land on the alert instead.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) {
            allow.tap()
        }
        return app
    }

    /// Scrolls until a named tile is actually on screen, and clear of the tab bar.
    ///
    /// `waitForExistence` is not enough: the grid is lazy, so a tile far
    /// down has not been made yet, and one that has may sit off the bottom
    /// of the screen, where a press does nothing at all — which looks exactly
    /// like a broken menu.
    ///
    /// `isHittable` is not enough either. iOS 26's tab bar floats over the
    /// grid rather than ending it, so a tile half under the bar still counts
    /// as hittable — and a press aimed at its middle lands on the bar instead.
    @MainActor
    private func tile(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tile = app.buttons["tile-\(name)"]
        let tabBar = app.tabBars.firstMatch
        func clear() -> Bool {
            guard tile.exists, tile.isHittable else { return false }
            return !tabBar.exists || tile.frame.maxY <= tabBar.frame.minY
        }
        for _ in 0..<10 where !clear() {
            app.swipeUp()
        }
        return tile
    }

    /// Eating, binning and recounting are the gestures that close the loop —
    /// without them food goes into the ledger and never comes out. They live
    /// on a long press, so a menu that stops opening breaks the app's
    /// purpose while every screen still renders perfectly.
    @MainActor
    func testLongPressingATileOffersTheLedgerActions() throws {
        let app = launchWithData()

        let honey = tile("Honey", in: app)
        XCTAssertTrue(honey.exists, "the pantry should show Honey")
        honey.press(forDuration: 1)

        XCTAssertTrue(app.buttons["Ate some"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Threw it out"].exists)
        XCTAssertTrue(app.buttons["Recount"].exists)
        XCTAssertTrue(app.buttons["Open item"].exists)
    }

    @MainActor
    func testRecordingThatSomethingWasEaten() throws {
        let app = launchWithData()

        let honey = tile("Honey", in: app)
        XCTAssertTrue(honey.exists)
        honey.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Ate some"].waitForExistence(timeout: 5))
        app.buttons["Ate some"].tap()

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

    /// Where food is kept is how the pantry is browsed (ADR 012), so the
    /// chips have to cut the grid — and the purple pill has to show the lots
    /// with a question (ADR 002). The starter pantry's only freezer item is
    /// the frozen chicken wings.
    @MainActor
    func testThePlaceChipsFilterTheGrid() throws {
        let app = launchWithData()

        let freezer = app.buttons["filter-Freezer"]
        for _ in 0..<5 where !freezer.isHittable { app.swipeUp() }
        freezer.tap()

        XCTAssertTrue(app.buttons["tile-Chicken wing pieces"].waitForExistence(timeout: 5),
                      "the frozen wings are in the freezer")
        XCTAssertFalse(app.buttons["tile-Honey"].exists, "and the honey is not")

        app.buttons["filter-Cupboard"].tap()
        XCTAssertTrue(tile("Honey", in: app).exists, "the honey is in the cupboard")
        XCTAssertFalse(app.buttons["tile-Chicken wing pieces"].exists)

        let needALook = app.buttons["filter-need-a-look"]
        for _ in 0..<5 where !needALook.isHittable { app.swipeDown() }
        needALook.tap()
        XCTAssertTrue(app.buttons["tile-Basmati rice"].waitForExistence(timeout: 5),
                      "rice whose amount was never recorded needs a look")
        XCTAssertFalse(app.buttons["tile-Honey"].exists)

        app.buttons["filter-All"].tap()
        XCTAssertTrue(tile("Honey", in: app).exists, "All brings everything back")
    }

    /// Tapping a tile is the only way to an item's page, and the page is the
    /// only way to correct anything once it is saved. A link that stops
    /// pushing, or a sheet whose save does not reach the page, leaves every
    /// mistake permanent while each screen still renders perfectly.
    @MainActor
    func testCorrectingAnItemFromItsPage() throws {
        let app = launchWithData()

        let honey = tile("Honey", in: app)
        XCTAssertTrue(honey.exists, "the pantry should show Honey")
        honey.tap()
        let edit = app.navigationBars.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "the tile opens the item's page")

        // How it keeps is one line of the facts card, read as "Keeps, …".
        // Choose whichever class Honey does not have yet. The simulator keeps
        // its data between runs, so a test that always picked the same one
        // would find nothing changed — and Save disabled — the second time.
        let keeps = app.descendants(matching: .any)["fact-keeps"]
        XCTAssertTrue(keeps.waitForExistence(timeout: 5))
        let target = keeps.label.contains("Keeps until opened")
            ? "Doesn't really expire" : "Keeps until opened"

        edit.tap()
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

        XCTAssertTrue(edit.waitForExistence(timeout: 5), "back on the item's page")
        let saved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", target), object: keeps)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed,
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
