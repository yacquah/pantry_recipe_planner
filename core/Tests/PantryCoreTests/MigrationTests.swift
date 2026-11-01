import Testing
import Foundation
import PantryCore

/// The only checks that touch a database. Everything in the matcher and alert
/// suites is a pure function; migrations are not, because the whole point is
/// what they do to a file that already exists.
@Suite("Migrations — schema versioning")
struct MigrationTests {

    @Test("versions run 1...n with no gaps and no duplicates")
    func versionsAreContiguous() throws {
        let latest = try Migrations.latestVersion()
        #expect(latest >= 1, "at least one migration ships with the app")

        // A gap would mean a migration was written and never committed.
        #expect(try Migrations.all().map(\.version) == Array(1...latest))
    }

    @Test("a fresh database applies every migration and ends at the latest")
    func freshDatabase() throws {
        let latest = try Migrations.latestVersion()
        try withTemporaryDatabase { db in
            #expect(try db.schemaVersion == 0, "a brand new database reads version 0")

            let applied = try db.migrate()
            #expect(applied.count == latest)
            #expect(try db.schemaVersion == latest)

            // Prove the schema is real, not just the version number.
            #expect(try db.query(
                "SELECT name FROM sqlite_master WHERE type='table' AND name='pantry_event'"
            ).count == 1, "the ledger table exists afterwards")
        }
    }

    /// The property the whole mechanism rests on. Without it, every app launch
    /// would re-run every migration.
    @Test("migrating an up-to-date database is a no-op")
    func reMigratingDoesNothing() throws {
        let latest = try Migrations.latestVersion()
        try withTemporaryDatabase { db in
            try db.migrate()
            #expect(try db.migrate().count == 0)
            #expect(try db.schemaVersion == latest, "and leaves the version untouched")
        }
    }

    /// The bug that made executeScript necessary, pinned so it cannot come
    /// back. run() goes through sqlite3_prepare_v2, which compiles only the
    /// FIRST statement and silently discards the rest — a migration run through
    /// it would create one table and report success.
    @Test("run() stops after one statement; executeScript() does not")
    func multiStatementHandling() throws {
        try withTemporaryDatabase { db in
            try db.migrate()

            func tableExists(_ name: String) throws -> Int {
                Int(try db.query(
                    "SELECT COUNT(*) AS n FROM sqlite_master WHERE type='table' AND name = ?",
                    [.text(name)]
                ).first?.int("n") ?? 0)
            }

            try db.run("CREATE TABLE probe_a(x); CREATE TABLE probe_b(x);")
            #expect(try tableExists("probe_a") == 1, "run() executes the first statement")
            #expect(try tableExists("probe_b") == 0,
                    "run() silently ignores the rest — the exact bug executeScript fixes")

            try db.executeScript("CREATE TABLE probe_c(x); CREATE TABLE probe_d(x);")
            #expect(try tableExists("probe_c") + tableExists("probe_d") == 2,
                    "executeScript runs every statement in the script")
        }
    }

    /// A database written by a NEWER build must be refused rather than guessed
    /// at — this build cannot know what that version changed.
    @Test("a database newer than the app is refused, not opened")
    func refusesFutureSchema() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try db.executeScript("PRAGMA user_version = 9999")
            #expect(throws: (any Error).self) {
                _ = try db.migrate()
            }
        }
    }
}

/// Migration 005: shelf life by class is part of every database, not part of
/// the starter pantry. These pin the bug it fixed — a user who never imports
/// the starter data used to get no estimated expiry for anything undated.
@Suite("Shelf life — reference data that ships with the schema")
struct ShelfLifeReferenceTests {

    /// Every row, keyed "class/state". A dictionary of optionals, because the
    /// three ambient_stable rows are NULL and that NULL is a value: "expiry
    /// does not apply", which is not the same fact as zero or as unknown.
    private func shelfLife(_ db: Database) throws -> [String: Int64?] {
        var table: [String: Int64?] = [:]
        for row in try db.query("SELECT shelf_life_class, state, days FROM shelf_life_by_class") {
            let key = "\(row.string("shelf_life_class") ?? "?")/\(row.string("state") ?? "?")"
            // `.some(...)` because assigning a plain nil to a dictionary
            // REMOVES the key. A NULL row has to be stored as present-and-nil.
            table[key] = .some(row.int("days"))
        }
        return table
    }

    @Test("a freshly migrated database has all nine rows, with no import")
    func presentAfterMigrating() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let table = try shelfLife(db)

            #expect(table.count == 9, "three classes × three states")
            #expect(table["perishable/sealed"] == .some(3))
            #expect(table["perishable/opened"] == .some(2))
            #expect(table["perishable/frozen"] == .some(270))
            #expect(table["stable_until_opened/sealed"] == .some(730))
            #expect(table["stable_until_opened/opened"] == .some(7))
            #expect(table["stable_until_opened/frozen"] == .some(180))

            // Present, and NULL. `.some(nil)` is "the row exists and says not
            // applicable"; a missing key would read back as plain nil and fail.
            for state in ["sealed", "opened", "frozen"] {
                #expect(table["ambient_stable/\(state)"] == .some(nil),
                        "ambient_stable/\(state) is NOT APPLICABLE, stored as NULL")
            }
        }
    }

    /// The starter file used to insert these rows itself. After 005 a second
    /// insert would hit the primary key, so it must have stopped doing so.
    @Test("the starter pantry still imports on top of a migrated database")
    func starterStillLoads() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try StarterData.load(into: db)

            #expect(try db.query("SELECT COUNT(*) AS n FROM product").first?.int("n") == 11)
            #expect(try shelfLife(db).count == 9, "and the reference rows are not doubled")
        }
    }

    /// The user the migration exists for: an empty pantry, never seeded, and a
    /// tub of yoghurt with no date written down. Before 005 this came back
    /// 'unknown' with no date, so it could never produce a reminder.
    @Test("an undated perishable gets an estimated date without the starter import")
    func derivedExpiryWithoutImport() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            let captured = try Capture(db: db).record(CaptureRequest(
                verbatim: "greek yoghurt",
                name: "Greek yoghurt",
                baseUnit: "g",
                shelfLifeClass: "perishable",
                quantity: 500
            ))

            let item = try #require(
                try Expiry(db: db).all().first { $0.lotId == Int(captured.lotId) })
            #expect(item.source == "derived_sealed",
                    "estimated from the class, and labelled as an estimate (ADR 001)")
            #expect(item.shelfLifeDays == 3)

            // The expected date is worked out here in Swift rather than by
            // asking SQLite, so the check does not just repeat the view's own
            // arithmetic back to it. UTC throughout: these are calendar days,
            // and a time zone would only add a way to be off by one.
            let acquired = try #require(
                try db.query("SELECT acquired_on FROM lot WHERE id = ?",
                             [.int(captured.lotId)]).first?.string("acquired_on"))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
            let start = try #require(formatter.date(from: acquired))
            let expected = try #require(calendar.date(byAdding: .day, value: 3, to: start))
            #expect(item.effectiveDate == formatter.string(from: expected))

            // And it is the kind of item that interrupts somebody — the
            // reminder an empty table used to make impossible.
            #expect(item.shouldPush)
        }
    }
}
