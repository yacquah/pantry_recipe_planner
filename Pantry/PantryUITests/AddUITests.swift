import XCTest

/// The Stored in question on the manual form, driven the way a person would.
///
/// The rules behind it — what is suggested for which Keeps, and that a tap
/// sticks — are checked in milliseconds by `StoredInTests`. What only a
/// running app can show is the wiring: that the chips are on the form, that
/// the picker really moves them, that a tapped chip really stays, and that
/// Save puts the item where the Add tab can show it.
final class AddUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches with the starter inventory present, as `PantryUITests` does.
    ///
    /// Not for these tests' sake but for the ones that run after them. The
    /// simulator keeps its data between tests, `PantryUITests` imports the
    /// starter pantry only while the pantry is empty, and its tests go
    /// looking for Honey. If these ran first and saved an item into an empty
    /// pantry, the import would never be offered and Honey would never come
    /// — three failures in another file, caused here. Importing first means
    /// the order the suites run in cannot matter.
    @MainActor
    private func launchWithData() -> XCUIApplication {
        // Upright, whatever the last test left. The launch test runs once
        // per orientation and can leave the simulator on its side, and in
        // landscape the Stored in chips sit below the fold, where a tap
        // lands on nothing — a failure that looks like a dead button.
        XCUIDevice.shared.orientation = .portrait

        let app = XCUIApplication()
        app.launch()

        let importButton = app.buttons["Import starter inventory"]
        guard importButton.waitForExistence(timeout: 3) else { return app }
        // Tapped until it goes, for the reason PantryUITests gives: a tap
        // that lands while a fresh launch is still settling does nothing.
        for _ in 0..<3 {
            importButton.tap()
            if importButton.waitForNonExistence(timeout: 5) { break }
        }
        return app
    }

    /// The Add tab's manual form, open.
    @MainActor
    private func openManualForm() -> XCUIApplication {
        let app = launchWithData()

        app.tabBars.buttons["Add"].tap()
        app.buttons["Enter by hand"].tap()
        XCTAssertTrue(app.navigationBars["Enter by hand"].waitForExistence(timeout: 5))
        return app
    }

    /// One of the three Stored in chips: "fridge", "freezer" or "cupboard".
    @MainActor
    private func chip(_ place: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["stored-in-\(place)"]
    }

    /// Whether a chip carries the "Recommended" label. It is the chip's
    /// accessibility value, which is also what VoiceOver reads after the name.
    @MainActor
    private func isRecommended(_ chip: XCUIElement) -> Bool {
        (chip.value as? String) == "Recommended"
    }

    /// Chooses an answer to Keeps, and waits for the suggestion to move to
    /// `place` — which is how the test knows the choice took.
    ///
    /// Checked rather than assumed, as in `PantryUITests`: on a loaded
    /// simulator a tap on a menu item can land while the menu is still
    /// opening, close it, and choose nothing. One more go before failing.
    @MainActor
    private func chooseKeeps(_ option: String, in app: XCUIApplication, recommending place: String) {
        let target = chip(place, in: app)
        for attempt in 1...2 {
            app.buttons["capture-keeps"].tap()
            let choice = app.buttons[option]
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "the Keeps menu offers \(option)")
            choice.tap()
            // A fresh expectation each time: one can only be waited on once.
            let moved = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "Recommended"), object: target)
            if XCTWaiter.wait(for: [moved], timeout: 5) == .completed { return }
            XCTAssertLessThan(attempt, 2, "choosing \(option) should recommend the \(place)")
        }
    }

    // MARK: Tests

    /// The manual form starts on "Doesn't really expire", which belongs in
    /// the cupboard; Perishable belongs in the fridge. Nobody has tapped a
    /// place, so the selection goes where the suggestion goes.
    @MainActor
    func testStoredInIsRecommendedAndFollowsKeeps() throws {
        let app = openManualForm()

        let cupboard = chip("cupboard", in: app)
        let fridge = chip("fridge", in: app)
        XCTAssertTrue(cupboard.waitForExistence(timeout: 5), "the form asks where it is stored")
        XCTAssertTrue(chip("freezer", in: app).exists)
        XCTAssertTrue(fridge.exists)

        XCTAssertTrue(isRecommended(cupboard), "the cupboard is recommended to begin with")
        XCTAssertTrue(cupboard.isSelected, "and preselected")
        XCTAssertFalse(isRecommended(fridge))

        chooseKeeps("Perishable", in: app, recommending: "fridge")
        XCTAssertTrue(fridge.isSelected, "the selection follows the suggestion")
        XCTAssertFalse(isRecommended(cupboard))
        XCTAssertFalse(cupboard.isSelected)
    }

    /// Frozen peas: perishable, so the fridge is suggested, but they go in
    /// the freezer. Changing Keeps afterwards moves the suggestion, not them.
    @MainActor
    func testAChosenPlaceStaysWhenKeepsChanges() throws {
        let app = openManualForm()

        chooseKeeps("Perishable", in: app, recommending: "fridge")

        let freezer = chip("freezer", in: app)
        freezer.tap()
        XCTAssertTrue(freezer.isSelected, "a tap chooses the freezer")

        chooseKeeps("Doesn't really expire", in: app, recommending: "cupboard")
        XCTAssertTrue(freezer.isSelected, "the person's choice sticks")
        XCTAssertFalse(chip("cupboard", in: app).isSelected,
                       "the suggestion moved, but only its label did")
    }

    /// The end of the road: Save closes the form and the item is the first
    /// thing under Recently added, filed where it was put.
    @MainActor
    func testSavingByHandShowsUnderRecentlyAdded() throws {
        let app = openManualForm()
        // Unique per run: the simulator keeps its data between runs, and an
        // item from last time must not pass for this one.
        let name = "UI test peas \(Int.random(in: 1000...9999))"

        // Chips first, while the keyboard is still down and cannot cover them.
        let freezer = chip("freezer", in: app)
        XCTAssertTrue(freezer.waitForExistence(timeout: 5))
        freezer.tap()
        XCTAssertTrue(freezer.isSelected)

        let field = app.textFields["Name"]
        field.tap()
        field.typeText(name)

        let save = app.buttons["Save"]
        XCTAssertTrue(save.isEnabled, "a name is all a capture needs")
        save.tap()

        XCTAssertTrue(app.navigationBars["Add"].waitForExistence(timeout: 5),
                      "the form closes once the item has landed")

        let recent = app.descendants(matching: .any)["recently-added"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5), "the Add tab lists what was added")
        let row = recent.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(name) is under Recently added")
        XCTAssertTrue(row.label.contains("Freezer"), "and says where it went: \(row.label)")
    }

    /// "Counts as" (ADR 013), with the starter pantry's foods to match
    /// against: a whole match fills in, a partial one is only offered, and
    /// the offer applies when tapped. The rules are `CountsAsTests`; this is
    /// the wiring — that the row follows the name as it is typed.
    @MainActor
    func testCountsAsFillsAWholeMatchAndOnlyOffersAPartialOne() throws {
        let app = openManualForm()
        let name = app.textFields["Name"]
        name.tap()
        name.typeText("Tomato Paste 400g")

        // Found by identifier among every element rather than as a button:
        // the row folds its label, badge and value into one element, and a
        // Form decides for itself what kind of element that reports as.
        let row = app.descendants(matching: .any)["counts-as"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Tomato paste",
                       "the size comes off, and what is left is a food you have")
        XCTAssertFalse(app.descendants(matching: .any)["counts-as-offer"].exists)

        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        name.typeText("Smoked Honey")
        XCTAssertEqual(row.value as? String, "new food, Smoked Honey",
                       "smoked honey isn't assumed to be honey")
        let offer = app.descendants(matching: .any)["counts-as-offer"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5), "but honey is offered")
        XCTAssertTrue(offer.label.contains("Honey?"), offer.label)

        offer.tap()
        XCTAssertEqual(row.value as? String, "Honey", "a tap is what links it")
        XCTAssertFalse(offer.exists)
    }
}
