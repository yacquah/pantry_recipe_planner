import Testing
import Foundation
import PantryCore
@testable import Pantry

/// The "Counts as" row's rules (ADR 013): follow the suggestion until a pick,
/// offer a partial match without applying it, and save what was shown.
@Suite("Counts as — what the row shows and saves")
struct CountsAsTests {

    private let rice = IngredientChoice(id: 1, name: "Basmati rice", inStock: true)
    private let milk = IngredientChoice(id: 2, name: "Milk")

    @Test("a whole match is filled in and saved as that food")
    func match() {
        let row = CountsAs()
        let shown = row.shown(.match(rice), among: [rice, milk])
        #expect(shown == .init(name: "Basmati rice", isNew: false, offer: nil, selectedId: 1))
        #expect(row.ref(.match(rice)) == .existing(1))
    }

    /// Coconut milk is not milk: the offer is a chip, and leaving it alone
    /// saves a new food.
    @Test("a partial match is offered, and untouched it saves a new food")
    func partial() {
        var row = CountsAs()
        let suggestion = IngredientSuggestion.maybe(milk, newName: "Coconut Milk")
        #expect(row.shown(suggestion, among: [milk])
                == .init(name: "Coconut Milk", isNew: true, offer: milk, selectedId: nil))
        #expect(row.ref(suggestion) == .named("Coconut Milk"))

        row.pick(.existing(milk.id), name: milk.name)
        #expect(row.shown(suggestion, among: [milk])
                == .init(name: "Milk", isNew: false, offer: nil, selectedId: 2),
                "tapping the chip is a pick, and the chip goes")
        #expect(row.ref(suggestion) == .existing(2))
    }

    @Test("a pick wins over whatever the name suggests next")
    func pickWins() {
        var row = CountsAs()
        row.pick(.named("Plantain"), name: "Plantain")
        #expect(row.ref(.match(rice)) == .named("Plantain"))
        #expect(row.shown(.match(rice), among: [rice]).isNew)
    }

    @Test("a typed name that is already a food shows as that food")
    func typedExisting() {
        var row = CountsAs()
        row.pick(.named("basmati RICE"), name: "basmati RICE")
        let shown = row.shown(.new(""), among: [rice])
        #expect(shown.name == "Basmati rice")
        #expect(shown.isNew == false)
        #expect(shown.selectedId == 1)
    }

    @Test("with no name yet there is nothing to call new")
    func empty() {
        #expect(CountsAs().shown(.new(""), among: []).isNew == false)
    }
}

@Suite("Ingredient search — either way round")
struct IngredientSearchTests {

    private let foods = [
        IngredientChoice(id: 1, name: "Basmati rice"),
        IngredientChoice(id: 2, name: "Tomato"),
        IngredientChoice(id: 3, name: "Hummus"),
    ]

    @Test("a part of the name finds it, and so does a plural")
    func filter() {
        #expect(IngredientSearch.filter(foods, query: "rice").map(\.id) == [1])
        #expect(IngredientSearch.filter(foods, query: "tomatoes").map(\.id) == [2],
                "\"tomatoes\" finds Tomato without anything stripping plurals")
        #expect(IngredientSearch.filter(foods, query: " HUMMUS ").map(\.id) == [3])
        #expect(IngredientSearch.filter(foods, query: "").count == 3)
    }

    @Test("a new food is offered unless it is already one")
    func newName() {
        #expect(IngredientSearch.newName("Plantain", among: foods) == "Plantain")
        #expect(IngredientSearch.newName("  tomato ", among: foods) == nil)
        #expect(IngredientSearch.newName("   ", among: foods) == nil)
        #expect(IngredientSearch.newName(String(repeating: "a", count: 120), among: foods)?.count
                == IngredientSearch.maxNameLength)
    }
}

/// The store's side: suggestions from what is in the pantry, and links that
/// change what recipes count.
@MainActor
@Suite("PantryStore — ingredients")
struct PantryStoreIngredientTests {

    private func withStore(_ body: (PantryStore) throws -> Void) rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ingredients-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PantryStore(databaseURL: url, schedulesNotifications: false)
        store.start()
        try body(store)
    }

    private func add(_ store: PantryStore, _ name: String, brand: String? = nil,
                     ingredient: IngredientRef? = nil) {
        #expect(store.capture(CaptureRequest(
            verbatim: name, name: name, brand: brand, baseUnit: "g",
            shelfLifeClass: "ambient_stable", quantity: 500, precision: "measured",
            ingredient: ingredient)))
    }

    @Test("a second brand is suggested as the food the first one made")
    func suggestion() {
        withStore { store in
            add(store, "Tilda Basmati Rice", brand: "Tilda")
            #expect(store.ingredients.map(\.name) == ["Basmati Rice"])
            guard case .match(let found) = store.suggestIngredient(
                name: "Tesco Basmati Rice 1kg", brands: ["Tesco"]) else {
                Issue.record("expected a whole match")
                return
            }
            #expect(found.name == "Basmati Rice")
        }
    }

    @Test("re-linking and renaming go through, and a taken name is refused")
    func linkAndRename() throws {
        try withStore { store in
            add(store, "Coconut Milk")
            add(store, "Milk")
            let coconut = try #require(store.stock.first { $0.name == "Coconut Milk" })
            #expect(store.ingredient(ofProduct: coconut.productId)?.name == "Coconut Milk")

            let milk = try #require(store.ingredients.first { $0.name == "Milk" })
            #expect(store.linkProduct(coconut.productId, to: .existing(milk.id)))
            #expect(store.ingredient(ofProduct: coconut.productId)?.id == milk.id)
            #expect(store.ingredients.count == 1, "nothing uses Coconut Milk any more")

            #expect(store.renameIngredient(milk.id, to: "Dairy milk"))
            #expect(store.ingredients.map(\.name) == ["Dairy milk"])

            add(store, "Oat milk")
            #expect(store.renameIngredient(milk.id, to: "oat MILK") == false)
            #expect(store.errorMessage?.contains("already an ingredient called 'Oat milk'") == true)
            store.dismissError()
        }
    }
}
