import Testing
import Foundation
import SQLite3
import PantryCore

/// The one definition of "the same name" (ADR 013). Pinned to a fixed table:
/// keys are stored, so a change here — even one an iOS update makes to
/// Foundation's folding — would quietly split one food into two.
@Suite("NameKey — when two names say the same thing")
struct NameKeyTests {

    @Test("golden table: case, accents, compatibility forms and spaces",
          arguments: [
            ("Jalapeño", "jalapeno"),
            ("  Basmati   Rice ", "basmati rice"),
            ("Crème Fraîche", "creme fraiche"),
            ("ﬁsh sauce", "fish sauce"),               // the "fi" ligature
            ("ＲＩＣＥ", "rice"),                        // full-width letters
            ("ISTANBUL", "istanbul"),                  // never a dotless ı
            ("Oats 'n honey bars", "oats 'n honey bars"),
          ])
    func golden(name: String, key: String) {
        #expect(NameKey.normalize(name) == key)
    }

    /// "Tomatoes" → "tomato" looks harmless until "hummus" becomes "hummu".
    /// The picker's two-way search covers plurals instead.
    @Test("plurals are left alone", arguments: ["hummus", "couscous", "asparagus", "tomatoes"])
    func noPluralStripping(word: String) {
        #expect(NameKey.normalize(word) == word)
    }

    @Test("the rules are at version 1; changing them needs a re-keying migration")
    func version() {
        #expect(NameKey.version == 1)
    }

    /// The functions exist only on connections the app opened. A schema that
    /// called one would break the sqlite3 shell, DB Browser and any backup
    /// tool, so nothing stored in the schema may mention them.
    @Test("no table, index, trigger or view calls name_key() or ingredient_name()")
    func schemaNeverCallsTheFunctions() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try StarterData.load(into: db)
            let mentions = try db.query("""
                SELECT name FROM sqlite_master
                 WHERE sql LIKE '%name_key(%' OR sql LIKE '%ingredient_name(%'
                """).compactMap { $0.string("name") }
            #expect(mentions.isEmpty, "schema objects calling an app-only function: \(mentions)")
        }
    }

    /// The proof of the test above: a connection that has never heard of the
    /// functions can still read the views and write the tables.
    @Test("a plain SQLite connection, with no app functions, can use the file")
    func plainConnectionWorks() throws {
        let path = NSTemporaryDirectory() + "pantry-plain-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let db = try Database(path: path)
            try db.migrate()
            try StarterData.load(into: db)
        }

        var handle: OpaquePointer?
        #expect(sqlite3_open(path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let script = """
            PRAGMA foreign_keys = ON;
            INSERT INTO ingredient (name, name_key) VALUES ('Plain', 'plain');
            INSERT INTO product (canonical_name, ingredient_id) VALUES ('Plain', last_insert_rowid());
            SELECT COUNT(*) FROM v_lot_expiry;
            SELECT COUNT(*) FROM v_lot_balance;
            """
        var error: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, script, nil, nil, &error)
        let message = error.map { String(cString: $0) } ?? ""
        sqlite3_free(error)
        #expect(code == SQLITE_OK, "\(message)")
    }
}

/// A product's name, turned into the food's name (ADR 013).
@Suite("IngredientName — the food inside a product name")
struct IngredientNameTests {

    @Test("pack sizes come off the end, and only real ones",
          arguments: [
            ("Basmati Rice 1kg", "Basmati Rice"),
            ("Basmati Rice 500 g", "Basmati Rice"),
            ("Baked Beans 4 x 400g", "Baked Beans"),
            ("Basmati Rice (1kg)", "Basmati Rice"),
            ("Sparkling Water x4", "Sparkling Water"),
            ("Yoghurt 6 pack", "Yoghurt"),
            ("Heinz 57", "Heinz 57"),                  // a name, not a size
            ("Vitamin B12", "Vitamin B12"),
            ("1kg", "1kg"),                            // never emptied
          ])
    func sizes(name: String, food: String) {
        #expect(IngredientName.clean(name: name) == food)
    }

    @Test("a leading brand comes off, longest of the brands first")
    func brands() {
        #expect(IngredientName.clean(name: "Tesco Basmati Rice", brands: ["Tesco"]) == "Basmati Rice")
        #expect(IngredientName.clean(name: "Tesco Basmati Rice 1kg", brands: ["Tesco"]) == "Basmati Rice")
        #expect(IngredientName.clean(name: "Tesco Finest Basmati Rice",
                                     brands: ["Tesco", "Tesco Finest"]) == "Basmati Rice",
                "Open Food Facts lists brands; the more specific one wins")
        #expect(IngredientName.clean(name: "Tesco - Basmati Rice", brands: ["tesco"]) == "Basmati Rice",
                "the dash belonged to the brand, and case doesn't matter")
    }

    @Test("with no brand known, only the size comes off")
    func noBrand() {
        #expect(IngredientName.clean(name: "Tesco Basmati Rice 1kg") == "Tesco Basmati Rice")
    }

    /// "Nutella" by Nutella: the brand *is* the food's name.
    @Test("a name that is only its brand keeps it",
          arguments: [("Nutella 400g", "Nutella"), ("Weetabix", "Weetabix"), ("Marmite", "Marmite")])
    func brandOnly(name: String, brand: String) {
        #expect(IngredientName.clean(name: name, brands: [brand]) == brand)
    }
}

/// Where "Counts as" starts (ADR 013).
@Suite("Ingredient suggestions — fill in only what is certain")
struct IngredientSuggestionTests {

    private let mine = [
        IngredientChoice(id: 1, name: "Basmati rice"),
        IngredientChoice(id: 2, name: "Rice"),
        IngredientChoice(id: 3, name: "Milk"),
        IngredientChoice(id: 4, name: "Butter"),
        IngredientChoice(id: 5, name: "Potato"),
        IngredientChoice(id: 6, name: "Bread"),
        IngredientChoice(id: 7, name: "Baked beans"),
    ]

    @Test("the whole food name matches: filled in",
          arguments: [
            ("Tesco Basmati Rice", ["Tesco"]),
            ("Tesco Basmati Rice 1kg", ["Tesco"]),
            ("Tesco Finest Basmati Rice", ["Tesco", "Tesco Finest"]),
            ("basmati rice", []),
          ])
    func wholeMatch(name: String, brands: [String]) {
        #expect(Ingredients.suggest(name: name, brands: brands, among: mine)
                == .match(mine[0]))
    }

    @Test("pack sizes don't block a match")
    func sizesDontBlock() {
        #expect(Ingredients.suggest(name: "Heinz Baked Beans 4 x 400g", brands: ["Heinz"],
                                    among: mine) == .match(mine[6]))
    }

    /// The longest tail wins: "Basmati rice" over "Rice".
    @Test("only the end matches: offered, never applied")
    func partialIsOnlyOffered() {
        let suggestion = Ingredients.suggest(name: "Tilda Pure Basmati Rice", brands: ["Tilda"],
                                             among: mine)
        #expect(suggestion == .maybe(mine[0], newName: "Pure Basmati Rice"))
        #expect(suggestion.defaultRef == .named("Pure Basmati Rice"),
                "untouched, the row makes a new ingredient")
    }

    /// The table from the review: a wrong link is worse than no link,
    /// because cooking would then take from the wrong pack.
    @Test("compound foods are never linked to their last word",
          arguments: [
            ("Coconut Milk", "Milk"),
            ("Peanut Butter", "Butter"),
            ("Sweet Potato", "Potato"),
            ("Almond Milk", "Milk"),
            ("Garlic Bread", "Bread"),
          ])
    func compoundFoods(name: String, lastWord: String) {
        let suggestion = Ingredients.suggest(name: name, brands: [], among: mine)
        guard case .maybe(let offered, let newName) = suggestion else {
            Issue.record("\(name) should be offered, not \(suggestion)")
            return
        }
        #expect(offered.name == lastWord)
        #expect(suggestion.defaultRef == .named(newName))
        #expect(newName == name)
    }

    @Test("nothing matches: a new ingredient, brand and size dropped")
    func nothing() {
        #expect(Ingredients.suggest(name: "Tesco Plantain Chips 150g", brands: ["Tesco"],
                                    among: mine) == .new("Plantain Chips"))
    }
}

/// Ingredients in a real database: the derived list, linking, renaming.
@Suite("Ingredients — linking and renaming")
struct IngredientStoreTests {

    private func capture(_ db: Database, _ name: String, brand: String? = nil,
                         grams: Double? = 500, ingredient: IngredientRef? = nil) throws -> Int64 {
        try Capture(db: db).record(CaptureRequest(
            verbatim: name, name: name, brand: brand, baseUnit: "g",
            shelfLifeClass: "ambient_stable", quantity: grams,
            precision: grams == nil ? nil : "measured", ingredient: ingredient
        )).productId
    }

    private func ingredientName(_ db: Database, product: Int64) throws -> String? {
        try Ingredients(db: db).ingredient(ofProduct: product)?.name
    }

    @Test("a typo replaced drops off the list, and typing it again reuses the row")
    func typoLifecycle() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let ingredients = Ingredients(db: db)
            let tomato = try capture(db, "Tomatoes", ingredient: .named("Tomatoe"))
            let typoId = try #require(try ingredients.ingredient(ofProduct: tomato)?.id)

            try ingredients.link(productId: tomato, to: .named("Tomato"))
            #expect(try !ingredients.choices().contains { $0.id == typoId },
                    "nothing uses the typo, so the picker no longer offers it")

            try ingredients.link(productId: tomato, to: .named("tomatoe"))
            #expect(try ingredients.ingredient(ofProduct: tomato)?.id == typoId,
                    "the same name again finds the old row rather than making a second")
        }
    }

    @Test("in-stock ingredients come first")
    func inStockFirst() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            _ = try capture(db, "Apricots")
            _ = try capture(db, "Zucchini")
            // Eat every apricot, so only the name is left.
            let lot = try #require(try db.query(
                "SELECT l.id FROM lot l JOIN product p ON p.id = l.product_id WHERE p.canonical_name = 'Apricots'"
            ).first?.int("id"))
            _ = try Consumption(db: db).consume(lotId: lot, quantity: 500)
            let choices = try Ingredients(db: db).choices()
            #expect(choices.map(\.name) == ["Zucchini", "Apricots"],
                    "alphabetical would put Apricots first; stock comes before the alphabet")
            #expect(choices.map(\.inStock) == [true, false])
        }
    }

    @Test("rename changes the name everywhere, and refuses one already taken")
    func rename() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let ingredients = Ingredients(db: db)
            let tilda = try capture(db, "Tilda Pure Basmati Rice", brand: "Tilda")
            _ = try capture(db, "Jasmine rice")
            let id = try #require(try ingredients.ingredient(ofProduct: tilda)?.id)
            #expect(try ingredientName(db, product: tilda) == "Pure Basmati Rice")

            try ingredients.rename(id, to: "Basmati rice")
            #expect(try ingredientName(db, product: tilda) == "Basmati rice")

            try ingredients.rename(id, to: "basmati RICE")
            #expect(try ingredientName(db, product: tilda) == "basmati RICE",
                    "a change of capitals is a rename of itself, not a clash")

            #expect(throws: Ingredients.Invalid.nameTaken(existing: "Jasmine rice")) {
                try ingredients.rename(id, to: "jasmine  rice")
            }
            #expect(throws: Ingredients.Invalid.emptyName) {
                try ingredients.rename(id, to: "   ")
            }
        }
    }

    /// The bug round one of the review was about: with names joined as
    /// strings, renaming an item rewired recipes. Now the link is an id.
    @Test("renaming a product leaves its ingredient, and so its recipes, alone")
    func productRenameIsSafe() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let rice = try capture(db, "Basmati rice")
            let before = try ingredientName(db, product: rice)
            try Corrections(db: db).updateProduct(
                id: rice, name: "Fancy rice", brand: nil,
                shelfLifeClass: "ambient_stable", baseUnit: "g")
            #expect(try ingredientName(db, product: rice) == before)
        }
    }
}
