import XCTest

/// The recipe editor, driven the way a person would: write a recipe, open
/// it, change it, delete it (ADR 014).
///
/// The rules — what a pick adds, when a food is new, what may be saved —
/// are checked in milliseconds by `RecipeEditorTests` and by PantryCore's
/// own tests. What only a running app can show is the wiring: that + opens
/// the editor, the picker adds rows, Save puts a tile in the grid, the
/// page's Edit opens the same editor on the saved recipe, and a delete takes
/// the page back to the tab rather than leaving it on a recipe that's gone.
///
/// One test rather than four, because each step needs the one before it,
/// and it deletes what it made on the way out: the simulator keeps its data
/// between runs, and `RecipesUITests` counts four recipes.
final class RecipeEditorUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches with the starter inventory present, as `AddUITests` does —
    /// copied rather than shared, for the reason `RecipesUITests` gives.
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
        return app
    }

    /// Opens the picker from the editor and chooses a food: one already
    /// listed, or — with `new` — one typed into the search and added.
    ///
    /// A food from an earlier run that failed before deleting its recipe is
    /// still listed, so the Add row isn't offered; the food is picked from
    /// the list instead, which is the same food either way.
    @MainActor
    private func addIngredient(_ food: String, new: Bool = false, in app: XCUIApplication) {
        app.buttons["add-ingredient"].tap()
        XCTAssertTrue(app.navigationBars["Add ingredient"].waitForExistence(timeout: 5),
                      "Add ingredient opens the picker")

        if new {
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText(food)
            let add = app.buttons["ingredient-add-new"]
            if add.waitForExistence(timeout: 3) {
                XCTAssertTrue(add.label.contains(food), add.label)
                add.tap()
                return
            }
        }
        let row = app.buttons["ingredient-\(food)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the picker lists \(food)")
        row.tap()
    }

    /// Types an amount on a line, then puts the decimal pad away — it has no
    /// return key, so the editor's Done is the way.
    @MainActor
    private func typeAmount(_ amount: String, for food: String, in app: XCUIApplication) {
        let field = app.textFields["amount-\(food)"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the editor has a line for \(food)")
        field.tap()
        field.typeText(amount)
        let done = app.buttons["keyboard-done"]
        if done.waitForExistence(timeout: 2) { done.tap() }
    }

    /// A tile, scrolled until it is clear of the floating tab bar, as in
    /// `RecipesUITests`. Scrolled until it exists, too: the grid is lazy,
    /// and a recipe that can't be cooked sorts to the bottom.
    @MainActor
    private func tile(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tile = app.buttons["recipe-\(name)"]
        let tabBar = app.tabBars.firstMatch
        func clear() -> Bool {
            guard tile.exists, tile.isHittable else { return false }
            return !tabBar.exists || tile.frame.maxY <= tabBar.frame.minY
        }
        for _ in 0..<6 where !clear() {
            app.swipeUp()
        }
        XCTAssertTrue(tile.exists, "the grid should have a tile for \(name)")
        return tile
    }

    // MARK: The test

    @MainActor
    func testWritingOpeningEditingAndDeletingARecipe() throws {
        let app = launchWithData()
        app.tabBars.buttons["Recipes"].tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5))

        let banner = app.descendants(matching: .any)["recipes-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        let countBefore = banner.label

        // Unique per run: the simulator keeps its data, and a recipe from
        // last time must not pass for this one.
        let name = "UI test stew \(Int.random(in: 1000...9999))"

        // Writing it.
        app.buttons["new-recipe"].tap()
        XCTAssertTrue(app.navigationBars["New recipe"].waitForExistence(timeout: 5),
                      "+ opens the editor")
        let save = app.buttons["recipe-save"]
        XCTAssertFalse(save.isEnabled, "an empty recipe can't be saved")
        XCTAssertEqual(app.staticTexts["recipe-problem"].label, "Give the recipe a name.",
                       "and the editor says why")

        let nameField = app.textFields["recipe-name"]
        nameField.tap()
        nameField.typeText(name)

        addIngredient("Jasmine rice", in: app)
        XCTAssertFalse(save.isEnabled, "a line with no amount can't be saved")
        typeAmount("400", for: "Jasmine rice", in: app)

        addIngredient("Plantain", new: true, in: app)
        typeAmount("2", for: "Plantain", in: app)

        XCTAssertTrue(save.isEnabled, "a name and amounts are all it needs")
        save.tap()

        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5),
                      "the editor closes once the recipe has landed")
        XCTAssertNotEqual(banner.label, countBefore, "the banner counts one more recipe")

        // Opening it.
        tile(name, in: app).tap()
        let title = app.staticTexts["recipe-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "the tile opens the recipe's page")
        XCTAssertEqual(title.label, name)

        let plantain = app.descendants(matching: .any)["ingredient-Plantain"]
        XCTAssertTrue(plantain.exists, "the new food is listed")
        XCTAssertTrue((plantain.value as? String)?.contains("not in your pantry") == true,
                      "as not in the pantry, rather than as none: \(String(describing: plantain.value))")
        XCTAssertTrue(app.staticTexts["Ingredients · serves 2"].exists, "serving 2, the default")

        let edit = app.buttons["edit-recipe"]
        XCTAssertTrue(edit.exists, "the page offers Edit")

        // Changing it.
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit recipe"].waitForExistence(timeout: 5),
                      "Edit opens the same editor on the saved recipe")
        XCTAssertEqual(app.textFields["recipe-name"].value as? String, name)
        XCTAssertEqual(app.textFields["amount-Jasmine rice"].value as? String, "400")

        // SwiftUI gives each half of a stepper the stepper's identifier
        // with its direction on the end.
        app.buttons["recipe-servings-Increment"].tap()
        save.tap()
        XCTAssertTrue(app.staticTexts["Ingredients · serves 3"].waitForExistence(timeout: 5),
                      "the page follows the edit")

        // Deleting it.
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit recipe"].waitForExistence(timeout: 5))
        let delete = app.buttons["delete-recipe"]
        for _ in 0..<4 where !(delete.exists && delete.isHittable) {
            app.swipeUp()
        }
        delete.tap()

        let confirm = app.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "deleting asks first")
        confirm.tap()

        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 5),
                      "the page goes back to the tab by itself")
        XCTAssertFalse(app.staticTexts["Recipe not found"].exists)
        XCTAssertTrue(app.buttons["recipe-\(name)"].waitForNonExistence(timeout: 5),
                      "and the tile is gone")
        XCTAssertEqual(banner.label, countBefore, "the banner is back to its count")
    }
}
