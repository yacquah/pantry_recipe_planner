import XCTest

/// The cook sheet, driven the way a person would: cook for more than the
/// recipe serves, say what really went in, and cook it.
///
/// What the sheet says — the footers, which typed text becomes an amount —
/// is checked in milliseconds by `CookSheetTests`, and the arithmetic is the
/// engine's, tested in PantryCore. What only a running app can show is the
/// wiring: that the stepper really asks for a new plan, that the switch
/// really turns the amounts into fields, and that Cook it really writes the
/// typed number to the ledger rather than the recipe's.
///
/// Unlike `RecipesUITests`, this one cooks. It has to: a sheet whose Cook it
/// stopped writing would pass every test that only opens and cancels it.
/// The simulator keeps its data between runs, so each run takes 550 g of
/// rice and 510 g of tomato paste; uninstalling the app before a run, as the
/// test instructions do, starts it from the starter pantry again. Nothing
/// that runs after it depends on how much rice there is — Jollof-ish rice
/// is still ready with a run's worth gone.
final class CookSheetUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches with the starter inventory present — a copy of the helper
    /// in `AddUITests`, for the reason `RecipesUITests` gives for copying.
    @MainActor
    private func launchWithData() -> XCUIApplication {
        // Upright, whatever the last test left: the launch test runs once
        // per orientation and can leave the simulator on its side.
        XCUIDevice.shared.orientation = .portrait

        let app = XCUIApplication()
        app.launch()

        let importButton = app.buttons["Import starter inventory"]
        guard importButton.waitForExistence(timeout: 3) else { return app }
        // Tapped until it goes: a tap that lands while a fresh launch is
        // still settling does nothing.
        for _ in 0..<3 {
            importButton.tap()
            if importButton.waitForNonExistence(timeout: 5) { break }
        }

        // The starter pantry has a perishable in it, so importing it is when
        // the app first asks to send notifications — an alert of the
        // system's, over the app, that would take the next tap.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) {
            allow.tap()
        }
        return app
    }

    /// Scrolls until an element is clear of the floating tab bar — see
    /// `tile(_:in:)` in PantryUITests for why on-screen is not enough.
    @MainActor
    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let tabBar = app.tabBars.firstMatch
        func clear() -> Bool {
            guard element.exists, element.isHittable else { return false }
            return !tabBar.exists || element.frame.maxY <= tabBar.frame.minY
        }
        for _ in 0..<10 where !clear() {
            app.swipeUp()
        }
        return element
    }

    /// The cook sheet for Jollof-ish rice, open. The recipe serves 2 and
    /// asks for 400 g of rice and 340 g of tomato paste.
    @MainActor
    private func openJollofCookSheet(_ app: XCUIApplication) {
        app.tabBars.buttons["Recipes"].tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5))

        let tile = app.buttons["recipe-Jollof-ish rice"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        scrolledTo(tile, in: app).tap()

        let cook = app.buttons["Cook this"]
        XCTAssertTrue(cook.waitForExistence(timeout: 5), "the tile opens the recipe")
        XCTAssertTrue(cook.isEnabled, "Jollof-ish rice is ready to cook")
        cook.tap()
        XCTAssertTrue(app.navigationBars["Jollof-ish rice"].waitForExistence(timeout: 5),
                      "Cook this opens the cook sheet")
    }

    /// The element carrying an ingredient's amount: the row as a whole when
    /// it went by the recipe, the field or stepper when it didn't.
    @MainActor
    private func amount(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["cook-amount-\(name)"].firstMatch
    }

    /// Waits for an element's accessibility value to become `expected` —
    /// a new plan lands a moment after the tap that asked for it.
    @MainActor
    private func waitForValue(_ expected: String, of element: XCUIElement,
                              _ message: String) {
        let landed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 5), .completed,
                       "\(message) (was \(element.value ?? "nothing"))")
    }

    // MARK: Tests

    /// Three servings of a recipe for two, then 550 g of rice instead of
    /// the 600 the recipe would take — and that 550 is what the ledger gets.
    @MainActor
    func testCookingForThreeWithLessRice() throws {
        let app = launchWithData()
        openJollofCookSheet(app)

        let rice = amount("Jasmine rice", in: app)
        XCTAssertTrue(rice.waitForExistence(timeout: 5))
        XCTAssertEqual(rice.value as? String, "400 g", "the sheet opens on the recipe's servings")

        let servings = app.steppers["cook-servings"]
        XCTAssertTrue(servings.exists, "the sheet asks how many it was cooked for")
        servings.buttons["cook-servings-Increment"].tap()

        // 400 g for two is 600 g for three, and 340 g of paste is 510 g.
        waitForValue("600 g", of: rice, "three servings scale the rice")
        XCTAssertEqual(amount("Tomato paste", in: app).value as? String, "510 g",
                       "and the tomato paste")

        app.segmentedControls["cook-mode"].buttons["Used different amounts"].tap()

        let field = app.textFields["cook-amount-Jasmine rice"]
        XCTAssertTrue(field.waitForExistence(timeout: 5),
                      "used different amounts turns the rice into a field")
        XCTAssertEqual(field.value as? String, "600", "which starts at the planned amount")

        // The first tap puts the cursor wherever it lands, which in a
        // right-aligned field can be before the number; the second selects
        // the number, so typing replaces it.
        field.tap()
        field.doubleTap()
        field.typeText("550")
        XCTAssertEqual(field.value as? String, "550")

        let cookIt = app.buttons["Cook it"]
        XCTAssertTrue(cookIt.isEnabled, "550 g of rice is there to cook with")
        cookIt.tap()

        XCTAssertTrue(app.navigationBars["Jollof-ish rice"].waitForNonExistence(timeout: 5),
                      "cooking closes the sheet")
        XCTAssertTrue(app.buttons["Cook this"].waitForExistence(timeout: 5),
                      "back on the recipe's page")

        // And it landed: the rice's page lists the cook, at the typed amount,
        // as measured — somebody said how much, so it wasn't worked out.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Pantry"].tap()
        XCTAssertTrue(app.navigationBars["Pantry"].waitForExistence(timeout: 5))

        let tile = app.buttons["tile-Jasmine rice"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        scrolledTo(tile, in: app).tap()

        let cooked = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@",
                        "Cooked 550 g in Jollof-ish rice · measured")).firstMatch
        XCTAssertTrue(cooked.waitForExistence(timeout: 5),
                      "the rice's history has the 550 g cook, recorded as measured")
    }
}
