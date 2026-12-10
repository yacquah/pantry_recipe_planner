import XCTest

/// The Recipes tab's wiring: that the banner counts, that a tile opens its
/// recipe, and that a recipe the matcher cannot vouch for cannot be cooked.
///
/// Shallow on purpose, like the rest of the UI tests. What each sentence
/// says is checked in RecipeWordingTests without a simulator; these check
/// what only a running app can — that the tap lands, the page is pushed, and
/// the button that writes to the ledger is switched off when it should be.
///
/// None of them cooks anything. The simulator keeps its data between runs,
/// and a test that cooked Jollof-ish rice would change what every later run
/// sees.
final class RecipesUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches with the starter inventory present, whichever state the
    /// simulator's container was left in by an earlier test.
    ///
    /// A copy of the helper in PantryUITests rather than a shared one: test
    /// classes cannot see each other's private methods, and a shared base
    /// class for one twenty-line function would be more machinery than it
    /// saves.
    @MainActor
    private func launchWithData() -> XCUIApplication {
        // Upright, whatever the last test left. The launch test runs once
        // per orientation and can leave the simulator on its side, and in
        // landscape the first tile sits above the fold, where a tap lands
        // on nothing — "Activation point invalid", which reads like a bug
        // in the tab rather than in the test's starting position.
        XCUIDevice.shared.orientation = .portrait

        let app = XCUIApplication()
        app.launch()

        let importButton = app.buttons["Import starter inventory"]
        guard importButton.waitForExistence(timeout: 3) else { return app }

        // Tapped until it goes. On a freshly cloned simulator the first
        // launch can still be settling when the button appears, and a tap
        // that lands too early does nothing at all.
        for _ in 0..<3 {
            importButton.tap()
            if importButton.waitForNonExistence(timeout: 5) { break }
        }
        return app
    }

    @MainActor
    private func openRecipes(_ app: XCUIApplication) {
        app.tabBars.buttons["Recipes"].tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5))
    }

    /// A tile, scrolled until it is clear of the floating tab bar — see
    /// `row(_:in:)` in PantryUITests for why on-screen is not enough.
    @MainActor
    private func tile(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tile = app.buttons["recipe-\(name)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "the grid should have a tile for \(name)")
        let tabBar = app.tabBars.firstMatch
        func clear() -> Bool {
            guard tile.isHittable else { return false }
            return !tabBar.exists || tile.frame.maxY <= tabBar.frame.minY
        }
        for _ in 0..<6 where !clear() {
            app.swipeUp()
        }
        return tile
    }

    /// The banner's count is the tab's one-line answer. It is a summary, so
    /// it counts against every recipe ("of 4") and names the ready one — and
    /// says nothing more; the tiles below carry the rest.
    @MainActor
    func testTheBannerCountsEveryRecipe() throws {
        let app = launchWithData()
        openRecipes(app)

        let banner = app.descendants(matching: .any)["recipes-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "the tab opens on its banner")
        XCTAssertTrue(banner.label.contains("of 4 recipes"),
                      "it counts against all four recipes, not just the ready ones: \(banner.label)")
        XCTAssertTrue(banner.label.contains("is ready"),
                      "and names the recipe that is: \(banner.label)")
        XCTAssertFalse(banner.label.contains("couldn't be assessed"),
                       "with no line of what was left out: \(banner.label)")
    }

    /// The tile is the only way to a recipe's ingredients and to Cook this.
    @MainActor
    func testATileOpensItsRecipe() throws {
        let app = launchWithData()
        openRecipes(app)

        tile("Jollof-ish rice", in: app).tap()

        XCTAssertTrue(app.staticTexts["recipe-title"].waitForExistence(timeout: 5),
                      "the tile pushes the recipe's page")
        XCTAssertEqual(app.staticTexts["recipe-title"].label, "Jollof-ish rice")

        for ingredient in ["Jasmine rice", "Tomato paste"] {
            let line = app.descendants(matching: .any)["ingredient-\(ingredient)"]
            XCTAssertTrue(line.exists, "every ingredient is listed: \(ingredient)")
        }

        let cook = app.buttons["Cook this"]
        XCTAssertTrue(cook.exists)
        XCTAssertTrue(cook.isEnabled, "a YES recipe can be cooked")

        // The sheet opens and closes again without writing anything.
        cook.tap()
        XCTAssertTrue(app.navigationBars["Jollof-ish rice"].waitForExistence(timeout: 5),
                      "Cook this opens the cook sheet")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(cook.waitForExistence(timeout: 5), "and Cancel returns to the page")
    }

    /// ADR 004's fourth state, end to end: a recipe whose amount nobody knows
    /// is not offered for cooking, and the page says why.
    @MainActor
    func testACannotTellRecipeCannotBeCooked() throws {
        let app = launchWithData()
        openRecipes(app)

        tile("Basmati side", in: app).tap()

        XCTAssertTrue(app.staticTexts["recipe-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ingredient-Basmati rice"].exists)

        let cook = app.buttons["Cook this"]
        XCTAssertTrue(cook.exists)
        XCTAssertFalse(cook.isEnabled, "an unknown amount is never cooked from")
        XCTAssertTrue(app.staticTexts["cook-blocked-reason"].exists, "and the page says why")
    }
}
