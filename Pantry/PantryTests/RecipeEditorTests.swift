import Testing
import Foundation
import PantryCore
@testable import Pantry

/// The recipe editor's own rules: what a pick from the picker adds, when a
/// food is "New", and which tiles wear the Use soon badge.
///
/// What may be saved is PantryCore's (`RecipeDraft.problems`, tested there);
/// these are the few decisions the screen makes for itself, checked without
/// a simulator.
@MainActor
@Suite("Recipe editor — adding foods, and the Use soon badge")
struct RecipeEditorTests {

    private let rice = IngredientChoice(id: 1, name: "Jasmine rice", defaultUnit: "g", inStock: true)
    private let wings = IngredientChoice(id: 11, name: "Chicken wing pieces", defaultUnit: "count")
    private let lipton = IngredientChoice(id: 6, name: "Lipton box")
    private var choices: [IngredientChoice] { [rice, wings, lipton] }

    // MARK: Adding

    @Test("a picked food is added in its own unit, with the amount left to type")
    func addsInItsOwnUnit() throws {
        var draft = RecipeDraft(name: "Wings")
        let added = draft.add(.existing(11), name: "Chicken wing pieces", among: choices)
        #expect(added)
        let line = try #require(draft.lines.first)
        #expect(line.ingredient == .existing(11))
        #expect(line.unit == "count")
        #expect(line.qty == nil)
        #expect(draft.problems.first == .amountNotPositive("Chicken wing pieces"),
                "so Save stays off, and says why, until an amount is typed")
    }

    @Test("a food with no unit of its own, or a new one, starts in grams")
    func startsInGrams() {
        var draft = RecipeDraft()
        draft.add(.existing(6), name: "Lipton box", among: choices)
        draft.add(.named("Plantain"), name: "Plantain", among: choices)
        #expect(draft.lines.map(\.unit) == ["g", "g"])
    }

    @Test("a unit the editor doesn't offer is not carried over")
    func unknownUnit() {
        let odd = IngredientChoice(id: 20, name: "Stock cubes", defaultUnit: "cube")
        #expect(RecipeDraft.startingUnit(for: .existing(20), name: "Stock cubes",
                                         among: [odd]) == "g")
    }

    @Test("picking a food already in the list adds nothing")
    func noSecondLine() {
        var draft = RecipeDraft()
        draft.add(.existing(1), name: "Jasmine rice", among: choices)
        let picked = draft.add(.existing(1), name: "Jasmine rice", among: choices)
        let typed = draft.add(.named("jasmine RICE"), name: "jasmine RICE", among: choices)
        #expect(!picked)
        #expect(!typed, "the same food typed is the same food")
        #expect(draft.lines.count == 1)

        let plantain = draft.add(.named("Plantain"), name: "Plantain", among: choices)
        let again = draft.add(.named("plantain"), name: "plantain", among: choices)
        #expect(plantain)
        #expect(!again)
        #expect(draft.lines.count == 2)
    }

    // MARK: New

    @Test("a food is New only while nothing has its name")
    func isNew() {
        let plantain = RecipeDraft.Line(ingredient: .named("Plantain"), name: "Plantain",
                                        qty: 2, unit: "count")
        #expect(plantain.isNew(among: choices))

        let typedRice = RecipeDraft.Line(ingredient: .named("jasmine  Rice"), name: "jasmine  Rice",
                                         qty: 400, unit: "g")
        #expect(!typedRice.isNew(among: choices), "compared by name key, not spelling")

        let picked = RecipeDraft.Line(ingredient: .existing(1), name: "Jasmine rice",
                                      qty: 400, unit: "g")
        #expect(!picked.isNew(among: choices))
    }

    // MARK: Use soon

    @Test("only a recipe you can cook wears the Use soon badge",
          arguments: [(Verdict.yes, true), (.probably, true), (.no, false), (.cannotTell, false)])
    func useSoonBadge(verdict: Verdict, shown: Bool) {
        let soon = UsesSoon(ingredient: "Spinach", date: "2026-12-11")
        #expect((RecipeTile.useSoon(verdict: verdict, usesSoon: soon) != nil) == shown)
        #expect(RecipeTile.useSoon(verdict: verdict, usesSoon: nil) == nil)
    }
}
