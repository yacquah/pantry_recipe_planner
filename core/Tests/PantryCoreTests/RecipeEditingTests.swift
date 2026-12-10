import Testing
import Foundation
import PantryCore

/// A kitchen for recipe tests: products bought through capture, so they
/// get their ingredients the way the app's do.
private struct Kitchen {
    let db: Database

    init(_ db: Database) throws {
        self.db = db
        try db.migrate()
    }

    @discardableResult
    func buy(_ name: String, unit: String = "g", qty: Double?,
             expires: String? = nil, kind: String = "best_before") throws -> CaptureResult {
        try Capture(db: db).record(CaptureRequest(
            verbatim: name, name: name, baseUnit: unit, shelfLifeClass: "ambient_stable",
            quantity: qty, precision: qty == nil ? nil : "measured",
            expiresOn: expires, expiryKind: expires == nil ? nil : kind))
    }

    func food(_ product: Int64) throws -> Int64 {
        try #require(try Ingredients(db: db).ingredient(ofProduct: product)?.id)
    }

    func line(_ name: String, _ qty: Double?, _ unit: String = "g",
              food: Int64? = nil) -> RecipeDraft.Line {
        RecipeDraft.Line(ingredient: food.map { .existing($0) } ?? .named(name),
                         name: name, qty: qty, unit: unit)
    }

    func count(_ sql: String) throws -> Int64 {
        try db.query(sql).first?.int("n") ?? -1
    }

    func match(_ name: String) throws -> RecipeMatch? {
        try Matcher(db: db).cookTonight().first { $0.recipe == name }
    }
}

private func day(_ offset: Int) -> String {
    let date = Calendar(identifier: .gregorian).date(byAdding: .day, value: offset, to: Date())!
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

@Suite("Recipes — written, changed and deleted in the app (ADR 014)")
struct RecipeEditingTests {

    @Test("a recipe is created with its lines, and a new food is made on the way")
    func create() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let rice = try kitchen.buy("Jasmine rice", qty: 2_000)
            let id = try Recipes(db: db).create(RecipeDraft(
                name: "  Jollof rice ", servings: 4, notes: "Lid on.",
                lines: [kitchen.line("Jasmine rice", 400, food: try kitchen.food(rice.productId)),
                        kitchen.line("Plantain", 2, "count")]))

            let draft = try Recipes(db: db).draft(id)
            #expect(draft.name == "Jollof rice", "trimmed")
            #expect(draft.servings == 4)
            #expect(draft.notes == "Lid on.")
            #expect(draft.lines.map(\.name) == ["Jasmine rice", "Plantain"])
            #expect(try Ingredients(db: db).choices().contains { $0.name == "Plantain" },
                    "a typed food becomes an ingredient the picker offers")

            let match = try #require(try kitchen.match("Jollof rice"))
            #expect(match.recipeId == id)
            #expect(match.servings == 4)
            #expect(match.notes == "Lid on.")
            #expect(match.verdict == .cannotTell, "plantain is not in the pantry")
        }
    }

    @Test("an update replaces the lines and leaves cooking history alone")
    func update() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let rice = try kitchen.buy("Rice", qty: 2_000)
            let recipes = Recipes(db: db)
            let id = try recipes.create(RecipeDraft(name: "Rice", lines: [kitchen.line("Rice", 300)]))
            try Consumption(db: db).execute(try Consumption(db: db).planCook(recipeId: id))
            let cooked = try kitchen.count("SELECT COUNT(*) AS n FROM pantry_event WHERE reason = 'COOK'")

            var draft = try recipes.draft(id)
            draft.name = "Plain rice"
            draft.lines[0].qty = 150
            try recipes.update(id, to: draft)

            #expect(try recipes.draft(id).lines.first?.qty == 150)
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM pantry_event WHERE reason = 'COOK'") == cooked)
            let history = try #require(try Inventory(db: db).detail(lotId: rice.lotId))
            #expect(history.history.contains { $0.recipeName == "Plain rice" },
                    "the history names the recipe as it is called now")
        }
    }

    /// One behaviour, cooked or not: hidden, never erased (ADR 014).
    @Test("delete hides the recipe and frees its name")
    func deleteHides() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Rice", qty: 2_000)
            let recipes = Recipes(db: db)
            let first = try recipes.create(RecipeDraft(name: "Rice", lines: [kitchen.line("Rice", 300)]))
            try recipes.delete(first)

            #expect(try kitchen.match("Rice") == nil, "a deleted recipe is never matched")
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM recipe") == 1, "but it is kept")
            #expect(throws: Recipes.Invalid.noSuchRecipe(first)) { try recipes.draft(first) }

            let second = try recipes.create(RecipeDraft(name: "rice", lines: [kitchen.line("Rice", 200)]))
            #expect(second != first, "the name is free again, for a new recipe")
            #expect(throws: Recipes.Invalid.noSuchRecipe(first)) { try recipes.delete(first) }
        }
    }

    @Test("every problem is said in words, before anything is saved",
          arguments: [
            (RecipeDraft(name: " ", lines: []), Recipes.Invalid.emptyName),
            (RecipeDraft(name: String(repeating: "a", count: 81),
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: 1, unit: "g")]),
             .nameTooLong),
            (RecipeDraft(name: "Soup", servings: 0,
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: 1, unit: "g")]),
             .servingsOutOfRange),
            (RecipeDraft(name: "Soup", lines: []), .noIngredients),
            (RecipeDraft(name: "Soup",
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: 0, unit: "g")]),
             .amountNotPositive("Rice")),
            (RecipeDraft(name: "Soup",
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: nil, unit: "g")]),
             .amountNotPositive("Rice")),
            (RecipeDraft(name: "Soup",
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: 1, unit: "cup")]),
             .unknownUnit("cup")),
            (RecipeDraft(name: "Soup",
                         lines: [.init(ingredient: .named("Rice"), name: "Rice", qty: 1, unit: "g"),
                                 .init(ingredient: .named("rice"), name: "rice", qty: 2, unit: "g")]),
             .sameIngredientTwice("rice")),
          ])
    func problems(draft: RecipeDraft, expected: Recipes.Invalid) throws {
        #expect(draft.problems.first == expected)
        #expect(!expected.description.isEmpty)
        try withTemporaryDatabase { db in
            try db.migrate()
            #expect(throws: expected) { try Recipes(db: db).create(draft) }
        }
    }

    @Test("a name already in use is refused, in any capitals")
    func nameTaken() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Rice", qty: 2_000)
            let recipes = Recipes(db: db)
            try recipes.create(RecipeDraft(name: "Jollof rice", lines: [kitchen.line("Rice", 300)]))
            #expect(throws: Recipes.Invalid.nameTaken("Jollof rice")) {
                try recipes.create(RecipeDraft(name: "JOLLOF  rice", lines: [kitchen.line("Rice", 1)]))
            }
        }
    }

    /// The friendly checks are not the guarantee: SQL that skipped them is
    /// still refused.
    @Test("the database itself refuses a second active name and a doubled line")
    func databaseRefuses() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let rice = try kitchen.buy("Rice", qty: 2_000)
            let id = try Recipes(db: db).create(RecipeDraft(name: "Rice", lines: [kitchen.line("Rice", 300)]))
            #expect(throws: (any Error).self) {
                try db.run("INSERT INTO recipe (name, name_key, servings) VALUES ('RICE', 'rice', 2)")
            }
            #expect(throws: (any Error).self) {
                try db.run("INSERT INTO recipe_ingredient (recipe_id, ingredient_id, qty, unit) VALUES (?, ?, 1, 'g')",
                           [.int(id), .int(try kitchen.food(rice.productId))])
            }
            #expect(throws: (any Error).self) {
                try db.run("INSERT INTO recipe (name, name_key, servings) VALUES ('Soup', 'soup', 0)")
            }
        }
    }

    @Test("a write that fails part-way leaves nothing behind")
    func atomic() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Rice", qty: 2_000)
            let before = try kitchen.count("SELECT COUNT(*) AS n FROM ingredient")
            // The second line names a food that doesn't exist, after the
            // first has already created "Plantain".
            #expect(throws: Ingredients.Invalid.noSuchIngredient(9_999)) {
                try Recipes(db: db).create(RecipeDraft(name: "Kelewele", lines: [
                    kitchen.line("Plantain", 2, "count"),
                    RecipeDraft.Line(ingredient: .existing(9_999), name: "Ghost", qty: 1, unit: "g"),
                ]))
            }
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM recipe") == 0)
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM recipe_ingredient") == 0)
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM ingredient") == before,
                    "not even the food the first line created")
        }
    }

    @Test("a food used only by a deleted recipe drops off the picker")
    func pickerForgetsDeleted() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let id = try Recipes(db: db).create(RecipeDraft(name: "Kelewele",
                                                            lines: [kitchen.line("Plantian", 2, "count")]))
            #expect(try Ingredients(db: db).choices().map(\.name) == ["Plantian"])
            try Recipes(db: db).delete(id)
            #expect(try Ingredients(db: db).choices().isEmpty)
        }
    }
}

@Suite("Cooking for more or fewer (ADR 014)")
struct ServingsTests {

    @Test("amounts round half up, to whole units, and never below one",
          arguments: [(333.33, 333.0), (1.5, 2.0), (2.5, 3.0), (0.4, 1.0), (0.0001, 1.0), (400, 400)])
    func rounding(raw: Double, shown: Double) {
        #expect(Consumption.rounded(raw) == shown)
    }

    @Test("servings scale every line, and the sheet's number is the ledger's")
    func scaling() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Rice", qty: 2_000)
            try kitchen.buy("Eggs", unit: "count", qty: 12)
            let id = try Recipes(db: db).create(RecipeDraft(name: "Fried rice", servings: 3, lines: [
                kitchen.line("Rice", 1_000), kitchen.line("Eggs", 1, "count")]))

            let plan = try Consumption(db: db).planCook(recipeId: id, servings: 1)
            #expect(plan.servings == 1)
            #expect(plan.recipeServings == 3)
            let byName = Dictionary(uniqueKeysWithValues: plan.ingredients.map { ($0.name, $0) })
            #expect(byName["Rice"]?.amount == 333, "a third of 1,000 g")
            #expect(byName["Eggs"]?.amount == 1, "a third of an egg is still an egg")
            #expect(plan.draws.map(\.amount).sorted() == [1, 333], "recorded exactly as shown")

            let doubled = try Consumption(db: db).planCook(recipeId: id, servings: 6)
            #expect(doubled.ingredients.map(\.amount).sorted() == [2, 2_000])
        }
    }

    @Test("a typed amount is recorded as measured; 0 means it was left out")
    func overrides() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let rice = try kitchen.buy("Rice", qty: 2_000)
            try kitchen.buy("Peas", qty: 100)
            let riceFood = try kitchen.food(rice.productId)
            let id = try Recipes(db: db).create(RecipeDraft(name: "Rice and peas", servings: 2, lines: [
                kitchen.line("Rice", 400, food: riceFood), kitchen.line("Peas", 500)]))

            let plain = try Consumption(db: db).planCook(recipeId: id)
            #expect(!plain.isSatisfiable, "500 g of peas, and only 100 g in")

            let peas = try #require(plain.ingredients.first { $0.name == "Peas" })
            let edited = try Consumption(db: db).planCook(
                recipeId: id, overrides: [riceFood: 550, peas.ingredientId: 0])
            #expect(edited.isSatisfiable, "the peas were left out, so nothing is short")
            let riceLine = try #require(edited.ingredients.first { $0.name == "Rice" })
            #expect(riceLine.amount == 550)
            #expect(riceLine.suggested == 400)
            #expect(riceLine.overridden)
            #expect(riceLine.draws.allSatisfy { $0.precision == "measured" })
            #expect(edited.ingredients.first { $0.name == "Peas" }?.skipped == true)
            #expect(edited.draws.map(\.amount) == [550])

            let same = try Consumption(db: db).planCook(recipeId: id, overrides: [riceFood: 400])
            #expect(same.ingredients.first { $0.name == "Rice" }?.overridden == false,
                    "typing the suggestion back is not a measurement")
        }
    }

    /// The plan was made when the sheet opened. A cook recorded after the
    /// pack was eaten would take food that isn't there.
    @Test("a plan gone stale is refused whole, and nothing is written")
    func stockChanged() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let rice = try kitchen.buy("Rice", qty: 500)
            let id = try Recipes(db: db).create(RecipeDraft(name: "Rice", lines: [kitchen.line("Rice", 400)]))
            let plan = try Consumption(db: db).planCook(recipeId: id)
            _ = try Consumption(db: db).consume(lotId: rice.lotId, quantity: 300)

            let events = try kitchen.count("SELECT COUNT(*) AS n FROM pantry_event")
            #expect(throws: Consumption.Failure.self) { try Consumption(db: db).execute(plan) }
            #expect(try kitchen.count("SELECT COUNT(*) AS n FROM pantry_event") == events)
        }
    }
}

@Suite("Recipes that use food due soon come first (ADR 014)")
struct UsesSoonTests {

    @Test("cookable recipes using food due soon lead, soonest first")
    func order() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Spinach", qty: 300, expires: day(1))
            try kitchen.buy("Tomatoes", qty: 500, expires: day(3))
            try kitchen.buy("Rice", qty: 2_000)
            let recipes = Recipes(db: db)
            try recipes.create(RecipeDraft(name: "A rice", lines: [kitchen.line("Rice", 100)]))
            try recipes.create(RecipeDraft(name: "B tomato rice",
                                           lines: [kitchen.line("Rice", 100), kitchen.line("Tomatoes", 100)]))
            try recipes.create(RecipeDraft(name: "C spinach stew",
                                           lines: [kitchen.line("Spinach", 100), kitchen.line("Tomatoes", 100)]))
            try recipes.create(RecipeDraft(name: "D spinach feast", lines: [kitchen.line("Spinach", 900)]))

            let matches = try Matcher(db: db).cookTonight()
            #expect(matches.map(\.recipe) == ["C spinach stew", "B tomato rice", "A rice", "D spinach feast"],
                    "a recipe that's short never jumps the queue, however soon its food is due")

            let stew = try #require(matches.first)
            #expect(stew.usesSoon == UsesSoon(ingredient: "Spinach", date: day(1), others: 1))
            #expect(matches[2].usesSoon == nil)
        }
    }

    /// A quality date that has passed is still food worth using; a safety
    /// date that has passed is not something the app should suggest cooking.
    @Test("past a best-before is suggested; past a use-by never is")
    func pastDates() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            try kitchen.buy("Yoghurt", qty: 500, expires: day(-1), kind: "best_before")
            try kitchen.buy("Chicken", qty: 500, expires: day(-1), kind: "use_by")
            let recipes = Recipes(db: db)
            try recipes.create(RecipeDraft(name: "Raita", lines: [kitchen.line("Yoghurt", 100)]))
            try recipes.create(RecipeDraft(name: "Roast", lines: [kitchen.line("Chicken", 100)]))

            #expect(try kitchen.match("Raita")?.usesSoon?.ingredient == "Yoghurt")
            #expect(try kitchen.match("Roast")?.usesSoon == nil)
        }
    }

    @Test("a pack already used up isn't due soon")
    func emptyPacks() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let spinach = try kitchen.buy("Spinach", qty: 300, expires: day(1))
            try kitchen.buy("Spinach", qty: 300, expires: day(20))
            _ = try Consumption(db: db).consume(lotId: spinach.lotId, quantity: 300)
            try Recipes(db: db).create(RecipeDraft(name: "Saag", lines: [kitchen.line("Spinach", 100)]))
            #expect(try kitchen.match("Saag")?.usesSoon == nil)
        }
    }
}
