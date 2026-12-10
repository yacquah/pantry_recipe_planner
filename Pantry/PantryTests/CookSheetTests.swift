import Testing
import Foundation
import PantryCore
@testable import Pantry

/// What the cook sheet decides, checked without a simulator.
///
/// The arithmetic — scaling, rounding, what a typed 0 does — is the
/// engine's and tested in PantryCore. These check the sheet's own few
/// rules: which typed text becomes an amount, when Cook it may write, and
/// what the note under the ingredients says.
@MainActor
@Suite("Cook sheet")
struct CookSheetTests {

    private let us = Locale(identifier: "en_US")
    private let france = Locale(identifier: "fr_FR")

    private func rice(amount: Double = 600, skipped: Bool = false,
                      drawn: Bool = true) -> PlannedIngredient {
        let draw = Draw(lotId: 1, productId: 1, productName: "Jasmine rice",
                        amount: amount, unit: "g", precision: "derived")
        return PlannedIngredient(ingredientId: 1, name: "Jasmine rice", amount: amount,
                                 unit: "g", suggested: 600, overridden: skipped,
                                 skipped: skipped, draws: drawn && !skipped ? [draw] : [])
    }

    private func plan(_ ingredients: [PlannedIngredient], problems: [String] = []) -> CookPlan {
        CookPlan(recipeId: 1, recipeName: "Jollof-ish rice",
                 draws: ingredients.flatMap(\.draws), problems: problems,
                 ingredients: ingredients, servings: 3, recipeServings: 2)
    }

    // MARK: Typed amounts

    @Test("typed text is read the way the phone writes numbers")
    func overridesReadTheRegion() {
        #expect(CookSheet.overrides(from: [1: "550"], locale: us) == [1: 550])
        #expect(CookSheet.overrides(from: [1: "1,5"], locale: france) == [1: 1.5],
                "the old sheet's Double(text) ignored this and recorded the recipe's amount")
    }

    @Test("0 is sent — it means left out — but unreadable text sends nothing")
    func overridesSkipWhatCannotBeRead() {
        let typed: [Int64: String] = [1: "0", 2: "", 3: "1.2.3", 4: "-5", 5: " 75 "]
        #expect(CookSheet.overrides(from: typed, locale: us) == [1: 0, 5: 75])
    }

    @Test("nothing typed, nothing overridden")
    func noOverrides() {
        #expect(CookSheet.overrides(from: [:], locale: us).isEmpty)
    }

    // MARK: Cook it

    @Test("a plan with draws and no problems can be cooked")
    func cookable() {
        #expect(CookSheet.canCook(plan([rice()])))
    }

    @Test("not with a problem, whatever it draws")
    func notWithAProblem() {
        #expect(!CookSheet.canCook(plan([rice()], problems: ["Tomato paste: short by 10 g"])))
    }

    @Test("not with everything left out: a cook of nothing is not a cook")
    func notWithNothingDrawn() {
        #expect(!CookSheet.canCook(plan([rice(amount: 0, skipped: true)])))
        #expect(!CookSheet.canCook(plan([])))
    }

    // MARK: Wording

    @Test("an amount reads as the number and its unit, or 'Left out'")
    func amounts() {
        #expect(CookSheet.amount(rice(amount: 600), locale: us) == "600 g")
        #expect(CookSheet.amount(rice(amount: 1_250), locale: us) == "1250 g",
                "no thousands separator, the same as the field it can turn into")
        #expect(CookSheet.amount(rice(amount: 0, skipped: true), locale: us) == "Left out")
    }

    @Test("by the recipe, at its own servings")
    func footerAtTheRecipesServings() {
        #expect(CookSheet.footer(mode: .byTheRecipe, servings: 2, recipeServings: 2)
                == "The recipe's amounts. Comes off whichever pack expires first.")
    }

    @Test("by the recipe, scaled, naming what it was scaled from")
    func footerScaled() {
        #expect(CookSheet.footer(mode: .byTheRecipe, servings: 3, recipeServings: 2)
                == "Scaled from the recipe's 2 servings. Comes off whichever pack expires first.")
        #expect(CookSheet.footer(mode: .byTheRecipe, servings: 2, recipeServings: 1)
                == "Scaled from the recipe's 1 serving. Comes off whichever pack expires first.")
    }

    @Test("different amounts says what 0 means, whatever the servings")
    func footerDifferentAmounts() {
        for servings in [2, 3] {
            #expect(CookSheet.footer(mode: .differentAmounts, servings: servings, recipeServings: 2)
                    == "Type what you actually used. 0 means you left it out.")
        }
    }

    @Test("the switch and the heading read as in the design")
    func modeWording() {
        #expect(CookMode.allCases.map(\.title) == ["Went by the recipe", "Used different amounts"])
        #expect(CookMode.byTheRecipe.header == "Use")
        #expect(CookMode.differentAmounts.header == "What you used")
    }
}
