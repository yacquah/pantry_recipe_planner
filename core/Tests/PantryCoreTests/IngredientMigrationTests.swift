import Testing
import Foundation
import PantryCore

/// Migration 007 on a database as the previous build left it — the starter
/// pantry in its v6 shape, plus the awkward rows real data can hold — and
/// the backup the runner now takes before any migration.
@Suite("Migration 007 — ingredients for a pantry that already exists")
struct IngredientMigrationTests {

    /// A folder of its own for each test: the database and its backups.
    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pantry-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    /// A v6 database holding the starter pantry and the edge cases.
    private func populatedV6(at folder: URL) throws -> Database {
        let db = try Database(path: folder.appendingPathComponent("pantry.sqlite").path)
        try db.migrate(through: 6)
        try db.transaction { try db.executeScript(try fixtureSQL("starter_pantry_v6")) }
        try db.executeScript("""
            INSERT INTO product (id, canonical_name, brand, base_unit) VALUES
              -- Two brands of the starter's "Basmati rice" (product 7), one
              -- with its pack size in the name. All three are one food.
              (12, 'Tesco Basmati Rice 1kg', 'Tesco', 'g'),
              (13, 'Tilda Basmati Rice',     'Tilda', 'g'),
              -- One name, spelled two ways.
              (14, 'Crème fraîche', NULL, 'g'),
              (15, 'creme  FRAICHE', 'Yeo', 'g'),
              -- One food, stored in two units: most say count.
              (16, 'Eggs', NULL,   'g'),
              (17, 'eggs', 'Happy', 'count'),
              (18, 'EGGS', 'Clarence', 'count'),
              -- A name with nothing in it.
              (19, '   ', NULL, NULL);

            INSERT INTO recipe (id, name, servings) VALUES
              (5, 'Rice two ways', 2),
              (6, 'Rice, mixed units', 2);
            INSERT INTO recipe_ingredient (recipe_id, product_id, qty, unit) VALUES
              -- Same unit: one amount once the brands are one food.
              (5,  7, 100, 'g'),
              (5, 12, 150, 'g'),
              -- Different units cannot be added: the earliest line stays.
              (6, 12, 200, 'g'),
              (6, 13,   2, 'count');
            """)
        return db
    }

    private func balances(_ db: Database) throws -> [String] {
        try db.query("SELECT lot_id, balance, unknown_events FROM v_lot_balance ORDER BY lot_id")
            .map { "\($0.int("lot_id") ?? 0):\($0.double("balance").map { "\($0)" } ?? "nil"):\($0.int("unknown_events") ?? 0)" }
    }

    private func cooks(_ db: Database) throws -> [String] {
        try db.query("SELECT id, recipe_id, delta_base_unit FROM pantry_event WHERE reason = 'COOK' ORDER BY id")
            .map { "\($0.string("id") ?? ""):\($0.int("recipe_id") ?? 0):\($0.double("delta_base_unit") ?? 0)" }
    }

    private func ingredient(_ db: Database, product: Int64) throws -> Row {
        try #require(try db.query("""
            SELECT i.* FROM product p JOIN ingredient i ON i.id = p.ingredient_id WHERE p.id = ?
            """, [.int(product)]).first)
    }

    @Test("every product gets its food, and nothing in the ledger moves")
    func backfill() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            let balancesBefore = try balances(db)
            let cooksBefore = try cooks(db)
            #expect(cooksBefore.count == 2)

            let applied = try db.migrate(through: 7)
            #expect(applied.map(\.version) == [7])

            #expect(try balances(db) == balancesBefore, "no lot's balance changes")
            #expect(try cooks(db) == cooksBefore, "cooking history keeps its events and recipes")
            #expect(try db.query("SELECT COUNT(*) AS n FROM product WHERE ingredient_id IS NULL")
                        .first?.int("n") == 0)
            #expect(try db.query("PRAGMA foreign_key_check").isEmpty)

            // Brands and pack sizes merged into one food.
            let rice = try ingredient(db, product: 7)
            #expect(try ingredient(db, product: 12).int("id") == rice.int("id"))
            #expect(try ingredient(db, product: 13).int("id") == rice.int("id"))
            #expect(rice.string("name") == "Basmati Rice", "named after the newest product")

            // Spellings that only differ in accents, capitals and spaces.
            #expect(try ingredient(db, product: 14).int("id") == ingredient(db, product: 15).int("id"))

            // The unit most of a food's products are stored in.
            let eggs = try ingredient(db, product: 16)
            #expect(try ingredient(db, product: 18).int("id") == eggs.int("id"))
            #expect(eggs.string("default_unit") == "count")

            // A blank name doesn't take the migration down.
            #expect(try ingredient(db, product: 19).string("name") == "Unnamed item")
        }
    }

    @Test("recipe lines that become one food are merged, or the first is kept")
    func recipeLines() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            try db.migrate()

            func lines(_ recipe: Int64) throws -> [String] {
                try db.query("""
                    SELECT qty, unit FROM recipe_ingredient WHERE recipe_id = ? ORDER BY ingredient_id
                    """, [.int(recipe)]).map { "\($0.double("qty") ?? 0) \($0.string("unit") ?? "")" }
            }
            #expect(try lines(5) == ["250.0 g"], "100 g + 150 g of one food")
            #expect(try lines(6) == ["200.0 g"], "grams and a count cannot be added; the first stays")
            #expect(try db.query("SELECT COUNT(*) AS n FROM recipe_ingredient WHERE recipe_id <= 4")
                        .first?.int("n") == 7, "the starter's seven lines all survive")

            let names = try Matcher(db: db).cookTonight().map(\.recipe).sorted()
            #expect(names == ["Basmati side", "Jollof-ish rice", "Noodle bowl",
                              "Rice two ways", "Rice, mixed units", "Wings and rice"])
        }
    }

    // MARK: - The backup

    private func backups(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".bak.sqlite") }
            .sorted()
    }

    @Test("a copy of the old database is saved beside it first")
    func backupWritten() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            try db.migrate()
            #expect(try backups(in: folder) == ["pantry-v6.bak.sqlite"])

            let copy = try Database(path: folder.appendingPathComponent("pantry-v6.bak.sqlite").path)
            #expect(try copy.schemaVersion == 6)
            #expect(try copy.query("SELECT COUNT(*) AS n FROM product").first?.int("n") == 19)
        }
    }

    @Test("a leftover copy of the same version doesn't block a retry")
    func retryOverwrites() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            try Data("not a database".utf8)
                .write(to: folder.appendingPathComponent("pantry-v6.bak.sqlite"))
            try db.migrate()
            let copy = try Database(path: folder.appendingPathComponent("pantry-v6.bak.sqlite").path)
            #expect(try copy.schemaVersion == 6)
        }
    }

    @Test("only the newest two copies are kept")
    func retention() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            for old in [3, 4, 5] {
                try Data().write(to: folder.appendingPathComponent("pantry-v\(old).bak.sqlite"))
            }
            try db.migrate()
            #expect(try backups(in: folder) == ["pantry-v5.bak.sqlite", "pantry-v6.bak.sqlite"])
        }
    }

    @Test("if the copy can't be made, nothing is migrated")
    func failedBackupStops() throws {
        try withFolder { folder in
            let db = try populatedV6(at: folder)
            let nowhere = folder.appendingPathComponent("missing/deeper")
            #expect {
                try db.migrate(backupDirectory: nowhere)
            } throws: { error in
                guard case Migrations.Failure.backupFailed = error else { return false }
                return "\(error)".contains("low on storage")
            }
            #expect(try db.schemaVersion == 6, "the database is exactly as it was")
        }
    }

    @Test("a brand-new database has nothing to back up")
    func freshHasNoBackup() throws {
        try withFolder { folder in
            let db = try Database(path: folder.appendingPathComponent("pantry.sqlite").path)
            try db.migrate()
            #expect(try backups(in: folder).isEmpty)
        }
    }
}
