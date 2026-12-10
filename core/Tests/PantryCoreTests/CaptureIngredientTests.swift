import Testing
import Foundation
import PantryCore

/// Every way a product comes into being gives it an ingredient (ADR 013).
/// The trigger behind this turns a forgotten path into a failure here, not a
/// product no recipe can ever find.
@Suite("Capture — every product gets its food")
struct CaptureIngredientTests {

    private func request(_ name: String, brand: String? = nil,
                         ingredient: IngredientRef? = nil) -> CaptureRequest {
        CaptureRequest(verbatim: name, name: name, brand: brand, baseUnit: "g",
                       shelfLifeClass: "ambient_stable", quantity: 250,
                       precision: "measured", ingredient: ingredient)
    }

    private func food(_ db: Database, _ product: Int64) throws -> String? {
        try Ingredients(db: db).ingredient(ofProduct: product)?.name
    }

    @Test("a product inserted without an ingredient is refused by the database")
    func rawInsertRefused() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            #expect(throws: (any Error).self) {
                try db.run("INSERT INTO product (canonical_name) VALUES ('Orphan')")
            }
            let id = try db.insertTestProduct("Rice")
            #expect(throws: (any Error).self) {
                try db.run("UPDATE product SET ingredient_id = NULL WHERE id = ?", [.int(id)])
            }
        }
    }

    @Test("with nothing chosen, a new product gets the cleaned-up food name")
    func defaultIsCleanedName() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let result = try Capture(db: db).record(request("Tesco Plantain Chips 150g", brand: "Tesco"))
            #expect(try food(db, result.productId) == "Plantain Chips")
        }
    }

    @Test("the \"Counts as\" choice is what a new product is linked to")
    func explicitChoice() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let rice = try Capture(db: db).record(request("Basmati rice")).productId
            let riceId = try #require(try Ingredients(db: db).ingredient(ofProduct: rice)?.id)

            let tilda = try Capture(db: db).record(
                request("Tilda Pure Basmati Rice", brand: "Tilda", ingredient: .existing(riceId)))
            #expect(try food(db, tilda.productId) == "Basmati rice")

            let named = try Capture(db: db).record(request("Sona masoori", ingredient: .named("Rice")))
            #expect(try food(db, named.productId) == "Rice")
        }
    }

    /// Changing what a product counts as is the edit sheet's job (ADR 011),
    /// where it is deliberate — not a side effect of buying it again.
    @Test("buying a known product again keeps its ingredient, whatever the form said")
    func reusedKeepsLink() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let first = try Capture(db: db).record(request("Clover honey", brand: "Clover"))
            let before = try food(db, first.productId)
            let again = try Capture(db: db).record(
                request("Clover honey", brand: "Clover", ingredient: .named("Syrup")))
            #expect(again.reusedProduct)
            #expect(again.productId == first.productId)
            #expect(try food(db, again.productId) == before)
        }
    }

    /// The same NameKey the edit sheet's clash check uses, so the two can
    /// never disagree about whether a name is taken.
    @Test("a name typed in other capitals or accents finds the same product")
    func nameLookupUsesTheKey() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let first = try Capture(db: db).record(request("Crème fraîche", brand: "Président"))
            let again = try Capture(db: db).record(request("creme  FRAICHE", brand: "president"))
            #expect(again.reusedProduct)
            #expect(again.productId == first.productId)
        }
    }

    @Test("the starter pantry's products all arrive with ingredients")
    func starterLinked() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try StarterData.load(into: db)
            let unlinked = try db.query("SELECT COUNT(*) AS n FROM product WHERE ingredient_id IS NULL")
                .first?.int("n")
            #expect(unlinked == 0)
            let rows = try db.query("SELECT name, name_key FROM ingredient")
            for row in rows {
                let name = try #require(row.string("name"))
                #expect(row.string("name_key") == NameKey.normalize(name),
                        "the file's stored key for \(name) must be the one NameKey computes")
            }
        }
    }
}
