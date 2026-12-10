import Testing
import Foundation
import PantryCore

/// ADR 004's policy across several products of one food (ADR 013), as a
/// pure function first — every branch without a database.
@Suite("Ingredient verdicts across brands — ADR 013")
struct AcrossBrandsVerdictTests {

    private func grams(_ have: Double?, unknown: Int = 0) -> IngredientSource {
        IngredientSource(baseUnit: "g", have: have, unknownEvents: unknown)
    }

    @Test("two brands that are each too little are enough together")
    func sums() {
        #expect(Matcher.judgeAcross(need: 450, needUnit: "g",
                                    sources: [grams(300), grams(200)]).0 == .have)
        #expect(Matcher.judgeAcross(need: 600, needUnit: "g",
                                    sources: [grams(300), grams(200)]).0 == .short)
    }

    /// The rice you can vouch for is enough, whatever is in the other bag.
    @Test("known stock that covers the need is a yes, even beside an unknown brand")
    func knownCovers() {
        #expect(Matcher.judgeAcross(need: 400, needUnit: "g",
                                    sources: [grams(nil, unknown: 1), grams(500)]).0 == .have)
    }

    @Test("when known stock falls short, an unknown brand makes it can't tell")
    func unknownDecides() {
        let verdict = Matcher.judgeAcross(need: 600, needUnit: "g",
                                          sources: [grams(nil, unknown: 1), grams(500)])
        #expect(verdict.0 == .cannotTell)
        #expect(verdict.1 == "quantity unknown")
    }

    /// Nothing recorded is not the same as none in the kitchen.
    @Test("no product at all is can't tell, not a no")
    func notInPantry() {
        let verdict = Matcher.judgeAcross(need: 2, needUnit: "count", sources: [])
        #expect(verdict.0 == .cannotTell)
        #expect(verdict.1 == Matcher.notInPantry)
    }

    @Test("an approximate brand makes the answer a probably, in both directions")
    func approximate() {
        let wings = IngredientSource(baseUnit: "count", have: 4, unknownEvents: 0,
                                     gramsEach: 100, bridge: .reference)
        #expect(Matcher.judgeAcross(need: 500, needUnit: "g",
                                    sources: [grams(200), wings]).0 == .probably)
        #expect(Matcher.judgeAcross(need: 900, needUnit: "g",
                                    sources: [grams(200), wings]).0 == .probablyShort,
                "a firm no needs every source to be exact")
    }

    /// A density is not a piece weight; guessing one would be a confident
    /// wrong answer.
    @Test("millilitres against grams, with no density, is can't tell")
    func mlAgainstGrams() {
        #expect(Matcher.judgeAcross(need: 100, needUnit: "ml", sources: [grams(500)]).0 == .cannotTell)
    }
}

/// The same rules in a real database: capture two brands, write a recipe,
/// and ask the matcher and the cook plan.
@Suite("Recipes across brands — the matcher and the cook plan")
struct BrandMatchingTests {

    private struct Kitchen {
        let db: Database

        init(_ db: Database) throws {
            self.db = db
            try db.migrate()
        }

        /// Through capture, with no "Counts as" chosen — the CLI's path —
        /// so the suggestion is what links the brands.
        @discardableResult
        func buy(_ name: String, brand: String? = nil, grams: Double?,
                 expires: String? = nil) throws -> CaptureResult {
            try Capture(db: db).record(CaptureRequest(
                verbatim: name, name: name, brand: brand, baseUnit: "g",
                shelfLifeClass: "ambient_stable", quantity: grams,
                precision: grams == nil ? nil : "measured",
                expiresOn: expires, expiryKind: expires == nil ? nil : "best_before"))
        }

        func ingredientId(of product: Int64) throws -> Int64 {
            try #require(try Ingredients(db: db).ingredient(ofProduct: product)?.id)
        }

        func recipe(_ name: String, _ lines: [(Int64, Double, String)]) throws {
            let id = try db.run("INSERT INTO recipe (name, name_key, servings) VALUES (?, ?, 2)",
                                [.text(name), .text(NameKey.normalize(name))])
            for (ingredient, qty, unit) in lines {
                try db.run("""
                    INSERT INTO recipe_ingredient (recipe_id, ingredient_id, qty, unit)
                    VALUES (?, ?, ?, ?)
                    """, [.int(id), .int(ingredient), .double(qty), .text(unit)])
            }
        }

        func match(_ name: String) throws -> RecipeMatch {
            try #require(try Matcher(db: db).cookTonight().first { $0.recipe == name })
        }
    }

    @Test("a second brand links by itself, and the two are counted together")
    func twoBrandsOneIngredient() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let tilda = try kitchen.buy("Tilda Basmati Rice", brand: "Tilda", grams: 300)
            let tesco = try kitchen.buy("Tesco Basmati Rice 1kg", brand: "Tesco", grams: 200)
            let rice = try kitchen.ingredientId(of: tilda.productId)
            #expect(try kitchen.ingredientId(of: tesco.productId) == rice,
                    "\"Basmati Rice\" matches whole, so the scan fills it in")

            try kitchen.recipe("Rice side", [(rice, 450, "g")])
            let match = try kitchen.match("Rice side")
            #expect(match.verdict == .yes, "neither bag alone is enough; both are")
            let line = try #require(match.ingredients.first)
            #expect(line.ingredient == "Basmati Rice")
            #expect(line.haveQty == 500)
            #expect(line.haveUnit == "g")
        }
    }

    @Test("an ingredient nobody has bought yet is can't tell, not a no")
    func notInPantry() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let plantain = try db.run(
                "INSERT INTO ingredient (name, name_key) VALUES ('Plantain', 'plantain')")
            try kitchen.recipe("Kelewele", [(plantain, 2, "count")])
            let match = try kitchen.match("Kelewele")
            #expect(match.verdict == .cannotTell)
            let line = try #require(match.ingredients.first)
            #expect(line.reason == Matcher.notInPantry)
            #expect(line.haveQty == nil)

            // Buying some links it up by name, with nothing else to do.
            try Capture(db: db).record(CaptureRequest(
                verbatim: "plantain", name: "plantain", baseUnit: "count",
                shelfLifeClass: "perishable", quantity: 3, precision: "measured"))
            #expect(try kitchen.match("Kelewele").verdict == .yes)
        }
    }

    @Test("the cook plan takes from whichever bag expires first, across brands")
    func fefoAcrossBrands() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let later = try kitchen.buy("Tilda Basmati Rice", brand: "Tilda", grams: 300,
                                        expires: "2027-06-30")
            let sooner = try kitchen.buy("Tesco Basmati Rice", brand: "Tesco", grams: 200,
                                         expires: "2027-01-31")
            try kitchen.recipe("Rice side", [(try kitchen.ingredientId(of: later.productId), 250, "g")])

            let plan = try Consumption(db: db).planCook(recipeNamed: "Rice side")
            #expect(plan.problems.isEmpty, "\(plan.problems)")
            #expect(plan.draws.map(\.lotId) == [sooner.lotId, later.lotId])
            #expect(plan.draws.map(\.amount) == [200, 50])
        }
    }

    /// The matcher said yes on the known bag, so the plan must be able to
    /// cook it without touching the bag nobody has measured.
    @Test("a brand with an unknown amount is passed over when the known one is enough")
    func unknownBrandSkipped() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let unknown = try kitchen.buy("Tesco Basmati Rice", brand: "Tesco", grams: nil,
                                          expires: "2027-01-31")
            let known = try kitchen.buy("Tilda Basmati Rice", brand: "Tilda", grams: 500,
                                        expires: "2027-06-30")
            let rice = try kitchen.ingredientId(of: known.productId)
            #expect(try kitchen.ingredientId(of: unknown.productId) == rice)
            try kitchen.recipe("Rice side", [(rice, 400, "g")])

            #expect(try kitchen.match("Rice side").verdict == .yes)
            let plan = try Consumption(db: db).planCook(recipeNamed: "Rice side")
            #expect(plan.problems.isEmpty, "\(plan.problems)")
            #expect(plan.draws.map(\.lotId) == [known.lotId])

            // Asking for more than the known bag holds names the unknown one.
            try kitchen.recipe("Rice feast", [(rice, 900, "g")])
            #expect(try kitchen.match("Rice feast").verdict == .cannotTell)
            let short = try Consumption(db: db).planCook(recipeNamed: "Rice feast")
            #expect(short.problems.count == 1)
            #expect(short.problems.first?.contains("unknown quantity") == true)
        }
    }

    @Test("a recipe for food not in the pantry cannot be planned, and says why")
    func planNotInPantry() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let plantain = try db.run(
                "INSERT INTO ingredient (name, name_key) VALUES ('Plantain', 'plantain')")
            try kitchen.recipe("Kelewele", [(plantain, 2, "count")])
            let plan = try Consumption(db: db).planCook(recipeNamed: "Kelewele")
            #expect(plan.problems == ["Plantain: not in your pantry"])
            #expect(plan.draws.isEmpty)
        }
    }

    /// Re-linking is how a wrong "Counts as" is fixed: the recipe stops
    /// counting that pack at once.
    @Test("moving a product to another ingredient moves it out of the recipe")
    func relinking() throws {
        try withTemporaryDatabase { db in
            let kitchen = try Kitchen(db)
            let milk = try kitchen.buy("Milk", grams: 1000)
            let coconut = try kitchen.buy("Coconut Milk", grams: 400)
            let milkId = try kitchen.ingredientId(of: milk.productId)
            #expect(try kitchen.ingredientId(of: coconut.productId) != milkId,
                    "a partial match is never applied by itself")

            try Ingredients(db: db).link(productId: coconut.productId, to: .existing(milkId))
            try kitchen.recipe("Pancakes", [(milkId, 1300, "g")])
            #expect(try kitchen.match("Pancakes").verdict == .yes)

            try Ingredients(db: db).link(productId: coconut.productId, to: .named("Coconut milk"))
            #expect(try kitchen.match("Pancakes").verdict == .no)
        }
    }
}
