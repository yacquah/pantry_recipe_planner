import Testing
import Foundation
// @testable for one thing only: StarterData.script(), so the starter file can
// be loaded into a database from before migration 006 — something the public
// `load` cannot do, because it also fills in places, a column that database
// does not have yet.
@testable import PantryCore

/// The rule that recommends a place. Pure, so every case is checked here
/// without a database, including the ones no real pantry has yet.
@Suite("Storage location — the recommendation")
struct LocationRecommendationTests {

    private func recommend(_ shelfLifeClass: String?, opened: Bool = false,
                           frozen: Bool = false) -> LocationRecommendation {
        LocationRecommendation.recommended(
            shelfLifeClass: shelfLifeClass, isOpened: opened, isFrozen: frozen)
    }

    @Test("frozen goes in the freezer, whatever its class — and is never a fallback")
    func frozen() {
        for shelfLifeClass in [nil, "ambient_stable", "stable_until_opened", "perishable"] {
            for opened in [false, true] {
                #expect(recommend(shelfLifeClass, opened: opened, frozen: true)
                        == LocationRecommendation(location: .freezer, isFallback: false),
                        "\(shelfLifeClass ?? "unknown"), opened \(opened)")
            }
        }
    }

    @Test("perishable goes in the fridge, opened or not")
    func perishable() {
        #expect(recommend("perishable") == LocationRecommendation(location: .fridge, isFallback: false))
        #expect(recommend("perishable", opened: true)
                == LocationRecommendation(location: .fridge, isFallback: false))
    }

    /// The salsa case: a jar that sat in the cupboard until it was opened.
    @Test("keeps until opened: the cupboard while sealed, the fridge once opened")
    func stableUntilOpened() {
        #expect(recommend("stable_until_opened")
                == LocationRecommendation(location: .cupboard, isFallback: false))
        #expect(recommend("stable_until_opened", opened: true)
                == LocationRecommendation(location: .fridge, isFallback: false))
    }

    /// Opened jasmine rice is still rice. Opening matters only to a class
    /// whose shelf life opening changes.
    @Test("doesn't really expire stays in the cupboard, even opened")
    func ambientStable() {
        #expect(recommend("ambient_stable")
                == LocationRecommendation(location: .cupboard, isFallback: false))
        #expect(recommend("ambient_stable", opened: true)
                == LocationRecommendation(location: .cupboard, isFallback: false))
    }

    /// "Not sure yet" gets the cupboard, and says it was a fallback, so the
    /// form can ask for Keeps instead of presenting a guess as a reason.
    @Test("an unknown class falls back to the cupboard, flagged as a fallback")
    func unknownClass() {
        #expect(recommend(nil) == LocationRecommendation(location: .cupboard, isFallback: true))
        #expect(recommend(nil, opened: true)
                == LocationRecommendation(location: .cupboard, isFallback: true))
        #expect(recommend("forever").isFallback, "a value the schema would refuse is not known either")
    }

    @Test("the three places, in reading order, with their words")
    func places() {
        #expect(StorageLocation.allCases == [.fridge, .freezer, .cupboard])
        #expect(StorageLocation.allCases.map(\.label) == ["Fridge", "Freezer", "Cupboard"])
        #expect(StorageLocation(rawValue: "garage") == nil)
    }
}

/// Migration 006 on a phone that already holds food. The owner's phone was at
/// version 5 with the starter pantry and real captures in it, so that is what
/// these build before migrating.
@Suite("Migration 006 — where the food already in the kitchen is kept")
struct StorageMigrationTests {

    /// Applies migrations up to `version` and stops, the way an older build
    /// would have left the file.
    private func migrate(_ db: Database, upTo version: Int) throws {
        for migration in try Migrations.all() where migration.version <= version {
            try db.transaction {
                try db.executeScript(migration.sql)
                try db.executeScript("PRAGMA user_version = \(migration.version)")
            }
        }
    }

    private func place(_ db: Database, lot: Int64) throws -> String? {
        try db.query("SELECT stored_in FROM lot WHERE id = ?", [.int(lot)]).first?.string("stored_in")
    }

    @Test("every lot in the starter pantry is given its recommended place")
    func backfillsTheStarterPantry() throws {
        try withTemporaryDatabase { db in
            try migrate(db, upTo: 5)
            try db.transaction { try db.executeScript(try StarterData.script()) }

            // Two lots the starter pantry has no example of: a sealed
            // perishable, and an opened jar that keeps until opened.
            try db.executeScript("""
                INSERT INTO product (id, canonical_name, base_unit, shelf_life_class)
                VALUES (12, 'Greek yoghurt', 'g', 'perishable'),
                       (13, 'Salsa', 'g', 'stable_until_opened');
                INSERT INTO lot (id, product_id, acquired_on, is_opened, opened_on, is_frozen)
                VALUES (12, 12, '2026-11-28', 0, NULL, 0),
                       (13, 13, '2026-11-01', 1, '2026-11-24', 0);
                """)

            let applied = try db.migrate()
            #expect(applied.map(\.version) == [6], "only the new migration runs")

            #expect(try place(db, lot: 11) == "freezer", "the wings are frozen")
            #expect(try place(db, lot: 1) == "cupboard",
                    "the jasmine rice is open, but rice doesn't really expire")
            #expect(try place(db, lot: 12) == "fridge", "a perishable")
            #expect(try place(db, lot: 13) == "fridge", "opened, and it keeps until opened")
            #expect(try place(db, lot: 5) == "cupboard", "sealed tomato paste")
            #expect(try place(db, lot: 2) == "cupboard",
                    "Cheerios: nobody said whether it is open, and NULL is not yes")
            #expect(try place(db, lot: 6) == "cupboard",
                    "the Lipton box: no class, so the fallback")

            let unplaced = try db.query("SELECT COUNT(*) AS n FROM lot WHERE stored_in IS NULL")
                .first?.int("n")
            #expect(unplaced == 0, "no lot is left without a place")
        }
    }

    @Test("the column refuses a place that is not one of the three")
    func checkConstraint() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try StarterData.load(into: db)
            #expect(throws: (any Error).self) {
                try db.run("UPDATE lot SET stored_in = 'garage' WHERE id = 1")
            }
        }
    }

    /// The starter file says nothing about places — the notebook never did —
    /// so a fresh import gets them from the same rule the migration used.
    @Test("a fresh starter import places every lot by the same rule")
    func freshImportPlacesEveryLot() throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try StarterData.load(into: db)

            let items = try Inventory(db: db).all()
            #expect(items.count == 11)
            #expect(items.allSatisfy { $0.location != nil })
            #expect(items.first { $0.lotId == 11 }?.location == .freezer)
            #expect(items.filter { $0.location == .cupboard }.count == 10)
        }
    }
}

/// Places at capture, and the corrections that move a lot or change its
/// state. Items go in through Capture, as on the phone.
@Suite("Storage location — capture and corrections")
struct StorageCorrectionTests {

    private func withPantry(_ body: (Database, Corrections, Capture) throws -> Void) throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try body(db, Corrections(db: db), Capture(db: db))
        }
    }

    @discardableResult
    private func capture(
        _ capture: Capture, _ name: String, keeps: String? = "stable_until_opened",
        unit: String = "g", quantity: Double = 3400, storedIn: String? = nil
    ) throws -> CaptureResult {
        try capture.record(CaptureRequest(
            verbatim: name, name: name, baseUnit: unit, shelfLifeClass: keeps,
            quantity: quantity, precision: "derived", storedIn: storedIn
        ))
    }

    private func item(_ db: Database, _ lotId: Int64) throws -> InventoryItem {
        try #require(try Inventory(db: db).all().first { $0.lotId == lotId })
    }

    private func count(_ db: Database, _ table: String) throws -> Int64 {
        // Interpolated, not bound: SQL cannot take a table name as a
        // parameter. Safe because every caller passes a literal.
        try db.query("SELECT COUNT(*) AS n FROM \(table)").first?.int("n") ?? -1
    }

    // MARK: Capture

    @Test("with no choice, capture stores the recommendation for the class")
    func captureDefaults() throws {
        try withPantry { db, _, capture in
            let milk = try self.capture(capture, "Milk", keeps: "perishable", unit: "ml", quantity: 1000)
            let paste = try self.capture(capture, "Tomato paste")
            let rice = try self.capture(capture, "Jasmine rice", keeps: "ambient_stable")
            let mystery = try self.capture(capture, "Mystery jar", keeps: nil)

            #expect(try item(db, milk.lotId).location == .fridge)
            #expect(try item(db, paste.lotId).location == .cupboard, "sealed, so not yet the fridge")
            #expect(try item(db, rice.lotId).location == .cupboard)
            #expect(try item(db, mystery.lotId).location == .cupboard, "the fallback")
            #expect(try item(db, milk.lotId).isFrozen == false)
        }
    }

    /// A reused product keeps its own class, so that class decides the place,
    /// not whatever this capture happened to say.
    @Test("a reused product's own class decides the default")
    func captureUsesReusedProductClass() throws {
        try withPantry { db, _, capture in
            try self.capture(capture, "Chicken thighs", keeps: "perishable", quantity: 600)
            let again = try self.capture(capture, "Chicken thighs", keeps: "ambient_stable", quantity: 600)
            #expect(again.reusedProduct)
            #expect(try item(db, again.lotId).location == .fridge)
        }
    }

    @Test("an explicit choice is stored, and the freezer means frozen")
    func captureExplicitChoice() throws {
        try withPantry { db, _, capture in
            let paste = try self.capture(capture, "Tomato paste", storedIn: "fridge")
            #expect(try item(db, paste.lotId).location == .fridge)
            #expect(try item(db, paste.lotId).isFrozen == false)

            let peas = try self.capture(capture, "Frozen peas", keeps: "perishable", storedIn: "freezer")
            let frozen = try item(db, peas.lotId)
            #expect(frozen.location == .freezer)
            #expect(frozen.isFrozen == true, "the place and the state are one fact")
            #expect(frozen.expirySource == "derived_frozen",
                    "dated from the frozen shelf life, not a fridge's three days")
        }
    }

    @Test("an unknown place is refused at capture, and nothing is written")
    func captureRefusesUnknownPlace() throws {
        try withPantry { db, _, capture in
            #expect(throws: Capture.Invalid.unknownLocation("garage")) {
                try self.capture(capture, "Paint", storedIn: "garage")
            }
            // Read into constants first. A closure whose only `try`s sit
            // inside #expect is inferred as non-throwing before the macro
            // expands, and the expanded `try` is then refused.
            let captures = try count(db, "raw_capture")
            let lots = try count(db, "lot")
            #expect(captures == 0)
            #expect(lots == 0)
        }
    }

    // MARK: Moving a lot

    @Test("moving a lot into the freezer freezes it; taking it out unfreezes it")
    func freezerMeansFrozen() throws {
        try withPantry { db, corrections, capture in
            let wings = try self.capture(capture, "Chicken wings", keeps: "perishable",
                                         unit: "count", quantity: 10)
            #expect(try item(db, wings.lotId).expirySource == "derived_sealed")

            try corrections.setStoredIn(lotId: wings.lotId, location: "freezer")
            var after = try item(db, wings.lotId)
            #expect(after.location == .freezer)
            #expect(after.isFrozen == true)
            #expect(after.expirySource == "derived_frozen")

            try corrections.setStoredIn(lotId: wings.lotId, location: "fridge")
            after = try item(db, wings.lotId)
            #expect(after.location == .fridge)
            #expect(after.isFrozen == false, "out of the freezer is not frozen")
            #expect(after.expirySource == "derived_sealed")
        }
    }

    @Test("moving between the fridge and the cupboard changes only the place")
    func fridgeAndCupboard() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            try corrections.setStoredIn(lotId: paste.lotId, location: "fridge")
            let moved = try item(db, paste.lotId)
            #expect(moved.location == .fridge)
            #expect(moved.isFrozen == false)
            #expect(moved.expirySource == "derived_sealed")
            #expect(try count(db, "pantry_event") == 1, "a move is a correction, not an event")
        }
    }

    @Test("an unknown place or a missing lot is refused")
    func setStoredInRefusals() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            #expect(throws: Corrections.Invalid.unknownLocation("Freezer")) {
                try corrections.setStoredIn(lotId: paste.lotId, location: "Freezer")
            }
            #expect(throws: Corrections.Invalid.noSuchLot(999)) {
                try corrections.setStoredIn(lotId: 999, location: "fridge")
            }
            #expect(try item(db, paste.lotId).location == .cupboard)
        }
    }

    // MARK: Freezing and splitting

    @Test("freezing a whole lot moves it to the freezer; undoing it moves it back by the rule")
    func markAndClearFrozen() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            try corrections.markFrozen(lotId: paste.lotId)
            #expect(try item(db, paste.lotId).location == .freezer)

            try corrections.clearFrozen(lotId: paste.lotId)
            #expect(try item(db, paste.lotId).location == .cupboard, "sealed, so the cupboard")

            // Opened and then frozen: out of the freezer it is an opened jar
            // that keeps until opened, which belongs in the fridge.
            try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20")
            try corrections.markFrozen(lotId: paste.lotId)
            try corrections.clearFrozen(lotId: paste.lotId)
            let thawed = try item(db, paste.lotId)
            #expect(thawed.location == .fridge)
            #expect(thawed.isFrozen == false)
        }
    }

    @Test("opening a whole lot leaves it where the person put it")
    func wholeLotOpenedStaysPut() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste", quantity: 340)
            try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20")
            #expect(try item(db, paste.lotId).location == .cupboard)
        }
    }

    @Test("part of a lot frozen goes to the freezer; the rest stays put")
    func splitFrozen() throws {
        try withPantry { db, corrections, capture in
            let wings = try self.capture(capture, "Chicken wings", keeps: "perishable",
                                         unit: "count", quantity: 10)
            let frozen = try corrections.markFrozen(lotId: wings.lotId, quantity: 6)
            #expect(try item(db, frozen).location == .freezer)
            #expect(try item(db, wings.lotId).location == .fridge)
        }
    }

    @Test("one can opened from ten that keep until opened goes to the fridge")
    func splitOpenedStableUntilOpened() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            let opened = try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20", quantity: 340)
            #expect(try item(db, opened).location == .fridge)
            #expect(try item(db, paste.lotId).location == .cupboard, "the sealed nine stay put")
        }
    }

    @Test("otherwise the part split off stays where the lot is")
    func splitOpenedCopiesPlace() throws {
        try withPantry { db, corrections, capture in
            // A perishable in the fridge, a dry good in the cupboard, and a
            // jar the person keeps in the fridge although it is sealed.
            let yoghurt = try self.capture(capture, "Yoghurt pots", keeps: "perishable",
                                           unit: "count", quantity: 4)
            let noodles = try self.capture(capture, "Noodles", keeps: "ambient_stable",
                                           unit: "count", quantity: 10)
            let pesto = try self.capture(capture, "Pesto", unit: "count", quantity: 3,
                                         storedIn: "fridge")

            let a = try corrections.markOpened(lotId: yoghurt.lotId, on: "2026-11-20", quantity: 1)
            let b = try corrections.markOpened(lotId: noodles.lotId, on: "2026-11-20", quantity: 1)
            let c = try corrections.markOpened(lotId: pesto.lotId, on: "2026-11-20", quantity: 1)
            #expect(try item(db, a).location == .fridge)
            #expect(try item(db, b).location == .cupboard)
            #expect(try item(db, c).location == .fridge)
        }
    }

    /// The place can never disagree with the state, so a frozen jar opened
    /// stays in the freezer even though opened jars of it belong in the fridge.
    @Test("part of a frozen lot opened stays in the freezer")
    func splitOpenedFromFrozen() throws {
        try withPantry { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste", storedIn: "freezer")
            let opened = try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20", quantity: 340)
            let row = try item(db, opened)
            #expect(row.location == .freezer)
            #expect(row.isFrozen == true)
        }
    }

    // MARK: Reading it back

    @Test("the list row and the item page carry the place, the state and the kind of date")
    func inventoryExposesState() throws {
        try withPantry { db, corrections, capture in
            let paste = try capture.record(CaptureRequest(
                verbatim: "Tomato paste", name: "Tomato paste", baseUnit: "g",
                shelfLifeClass: "stable_until_opened", quantity: 340, precision: "derived",
                expiresOn: "2028-09-07", expiryKind: "best_before"))
            try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20")

            let row = try item(db, paste.lotId)
            #expect(row.storedIn == "cupboard")
            #expect(row.isOpened == true)
            #expect(row.isFrozen == false)
            #expect(row.expiryKind == "best_before")

            let detail = try #require(try Inventory(db: db).detail(lotId: paste.lotId))
            #expect(detail.item.storedIn == "cupboard")
            #expect(detail.storedIn == "cupboard")
            #expect(detail.isOpened == true)
            #expect(detail.openedOn == "2026-11-20")
            #expect(detail.expiryKind == "best_before")
        }
    }

    /// NULL on the booleans means nobody said, and the row has to keep that
    /// apart from "no" — seed row 11 is why.
    @Test("an unrecorded open state reads back as unknown, not as no")
    func unknownStateStaysUnknown() throws {
        try withPantry { db, _, _ in
            try StarterData.load(into: db)
            let cheerios = try item(db, 2)
            #expect(cheerios.isOpened == nil)
            #expect(cheerios.isFrozen == false)
        }
    }
}
