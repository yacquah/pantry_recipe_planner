import Testing
import Foundation
import PantryCore

/// Migration 008 rebuilds `recipe`, which two tables point at — one of them
/// with ON DELETE CASCADE. With foreign keys on, dropping the old table would
/// have emptied every recipe's ingredient list; these tests are what would
/// have caught it (ADR 009, addendum 2).
@Suite("Migration 008 — rebuilding the recipe table")
struct RecipeMigrationTests {

    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pantry-008-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    /// The starter pantry as the phone held it before ingredients.
    private func v6(at folder: URL) throws -> Database {
        let db = try Database(path: folder.appendingPathComponent("pantry.sqlite").path)
        try db.migrate(through: 6)
        try db.transaction { try db.executeScript(try fixtureSQL("starter_pantry_v6")) }
        return db
    }

    private func rows(_ db: Database, _ sql: String) throws -> [String] {
        try db.query(sql).map { row in
            ["a", "b", "c", "d"].map { key in
                row.string(key) ?? row.double(key).map { "\($0)" } ?? "nil"
            }.joined(separator: "|")
        }
    }

    private let cooks = "SELECT id AS a, recipe_id AS b, delta_base_unit AS c FROM pantry_event WHERE reason = 'COOK' ORDER BY id"
    private let lines = "SELECT recipe_id AS a, ingredient_id AS b, qty AS c, unit AS d FROM recipe_ingredient ORDER BY recipe_id, ingredient_id"

    /// A tester jumping two versions runs both in one launch. 007 has to
    /// commit before 008 can turn foreign keys off — inside an open
    /// transaction the PRAGMA does nothing and the rebuild would cascade.
    @Test("from 006 to 008 in one launch: every line and every cook survives")
    func twoVersionsAtOnce() throws {
        try withFolder { folder in
            let db = try v6(at: folder)
            let cooksBefore = try rows(db, cooks)
            #expect(cooksBefore.count == 2)

            #expect(try db.migrate().map(\.version) == [7, 8])
            #expect(try db.schemaVersion == 8)
            #expect(try rows(db, cooks) == cooksBefore)
            #expect(try db.query("SELECT COUNT(*) AS n FROM recipe_ingredient").first?.int("n") == 7,
                    "the starter's seven lines, none cascaded away")
            #expect(try db.query("PRAGMA foreign_key_check").isEmpty)
            #expect(try db.query("PRAGMA foreign_keys").first?.int("foreign_keys") == 1,
                    "and the keys are back on afterwards")

            let names = try Matcher(db: db).cookTonight().map(\.recipe).sorted()
            #expect(names == ["Basmati side", "Jollof-ish rice", "Noodle bowl", "Wings and rice"])
        }
    }

    @Test("from 007: names cut, keyed, then de-duplicated; servings made usable")
    func awkwardRecipes() throws {
        try withFolder { folder in
            let db = try v6(at: folder)
            try db.migrate(through: 7)

            let long = String(repeating: "a", count: 85)
            try db.executeScript("""
                INSERT INTO recipe (id, name, servings) VALUES
                  (10, 'Rice Bowl', 2),
                  (11, 'rice  BOWL', 3),
                  (12, '\(long)x', NULL),
                  (13, '\(long)y', 150),
                  (14, '   ', 0);
                INSERT INTO recipe_ingredient (recipe_id, ingredient_id, qty, unit) VALUES
                  (10, 1, 100, 'g'), (11, 1, 200, 'g'), (12, 1, 1, 'g'), (13, 1, 2, 'g'), (14, 1, 3, 'g');
                """)
            let linesBefore = try rows(db, lines)
            let cooksBefore = try rows(db, cooks)

            #expect(try db.migrate().map(\.version) == [8])
            #expect(try rows(db, lines) == linesBefore, "every line kept, archived recipes' too")
            #expect(try rows(db, cooks) == cooksBefore)
            #expect(try db.query("PRAGMA foreign_key_check").isEmpty)

            func recipe(_ id: Int) throws -> Row {
                try #require(try db.query("SELECT * FROM recipe WHERE id = ?", [.int(Int64(id))]).first)
            }
            // Spelled two ways: the newest stays, the other is hidden.
            #expect(try recipe(10).string("archived_at") != nil)
            #expect(try recipe(11).string("archived_at") == nil)
            // Different only after character 80: one name once cut.
            #expect(try recipe(12).string("name")?.count == 80)
            #expect(try recipe(12).string("archived_at") != nil)
            #expect(try recipe(13).string("archived_at") == nil)
            // Servings that couldn't be divided by.
            #expect(try recipe(12).int("servings") == 1, "missing becomes 1")
            #expect(try recipe(13).int("servings") == 99, "clamped")
            #expect(try recipe(14).int("servings") == 1)
            #expect(try recipe(14).string("name") == "Untitled recipe")

            // And the recipe that arrived without servings scales from 1.
            let plan = try Consumption(db: db).planCook(recipeId: 13, servings: 198)
            #expect(plan.ingredients.first?.amount == 4, "2 g for 99, so 4 g for 198")
        }
    }
}
