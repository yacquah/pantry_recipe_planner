import Testing
import Foundation
import PantryCore

/// Fixing what was recorded wrongly, and opening or freezing what is there.
///
/// Every item here is put in through Capture rather than by hand-written SQL,
/// so it starts life exactly as one typed in on the phone does: sealed, not
/// frozen, with a CAPTURE event. What changes is then read back through
/// Inventory and Expiry — the same reads the screens use — because the point
/// of a correction is what the app says afterwards.
@Suite("Corrections — fixing facts, and opening or freezing a lot")
struct CorrectionsTests {

    private func withCorrections(_ body: (Database, Corrections, Capture) throws -> Void) throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try body(db, Corrections(db: db), Capture(db: db))
        }
    }

    @discardableResult
    private func capture(
        _ capture: Capture, _ name: String, brand: String? = nil,
        unit: String? = "g", keeps: String? = "stable_until_opened",
        quantity: Double? = 3400, expiresOn: String? = nil,
        units: Int? = nil, size: Double? = nil
    ) throws -> CaptureResult {
        try capture.record(CaptureRequest(
            verbatim: name, name: name, brand: brand, baseUnit: unit,
            shelfLifeClass: keeps, quantity: quantity,
            precision: quantity == nil ? nil : "derived",
            expiresOn: expiresOn, expiryKind: expiresOn == nil ? nil : "best_before",
            unitsPerContainer: units, sizePerUnit: size
        ))
    }

    private func product(_ db: Database, _ id: Int64) throws -> Row {
        try #require(try db.query("SELECT * FROM product WHERE id = ?", [.int(id)]).first)
    }

    private func lot(_ db: Database, _ id: Int64) throws -> Row {
        try #require(try db.query("SELECT * FROM lot WHERE id = ?", [.int(id)]).first)
    }

    private func expiry(_ db: Database, _ lotId: Int64) throws -> ExpiryItem {
        try #require(try Expiry(db: db).all().first { $0.lotId == Int(lotId) })
    }

    private func item(_ db: Database, _ lotId: Int64) throws -> InventoryItem {
        try #require(try Inventory(db: db).all().first { $0.lotId == lotId })
    }

    private func count(_ db: Database, _ table: String) throws -> Int64 {
        // Interpolated, not bound: SQL cannot take a table name as a
        // parameter. Safe because every caller passes a literal.
        try db.query("SELECT COUNT(*) AS n FROM \(table)").first?.int("n") ?? -1
    }

    /// The day `days` from `start`, worked out by SQLite — the same date
    /// arithmetic v_lot_expiry does, so the check cannot disagree with the
    /// view about a month boundary.
    private func day(_ db: Database, _ start: String, plus days: Int) throws -> String? {
        try db.query("SELECT date(?, ?) AS d", [.text(start), .text("+\(days) days")])
            .first?.string("d")
    }

    // MARK: - The product

    @Test("a product can be renamed and rebranded")
    func rename() throws {
        try withCorrections { db, corrections, capture in
            let honey = try self.capture(capture, "Clover Honey", brand: "Lipton")

            try corrections.updateProduct(
                id: honey.productId, name: "  Honey ", brand: "Clover",
                shelfLifeClass: "ambient_stable", baseUnit: "g")

            let row = try product(db, honey.productId)
            #expect(row.string("canonical_name") == "Honey", "trimmed, as a typed name should be")
            #expect(row.string("brand") == "Clover")

            // An empty brand is no brand, stored as NULL rather than ''.
            try corrections.updateProduct(
                id: honey.productId, name: "Honey", brand: " ",
                shelfLifeClass: "ambient_stable", baseUnit: "g")
            #expect(try product(db, honey.productId).string("brand") == nil)

            // What was typed at capture is untouched, whatever the product is
            // called now.
            #expect(try db.query("SELECT verbatim FROM raw_capture").first?
                .string("verbatim") == "Clover Honey")
        }
    }

    /// Two products with one name and brand would be the same food counted
    /// twice. The unique index would refuse it anyway; the check exists so
    /// the refusal says which product is in the way.
    @Test("renaming onto another product's name and brand is refused, and nothing is written")
    func nameTaken() throws {
        try withCorrections { db, corrections, capture in
            try self.capture(capture, "Honey", brand: "Clover")
            let other = try self.capture(capture, "Syrup", brand: "Clover")

            #expect(throws: Corrections.Invalid.nameTaken(existing: "'Honey' (Clover)")) {
                try corrections.updateProduct(
                    id: other.productId, name: "Honey", brand: "Clover",
                    shelfLifeClass: "ambient_stable", baseUnit: "g")
            }
            let row = try product(db, other.productId)
            #expect(row.string("canonical_name") == "Syrup")
            #expect(row.string("shelf_life_class") == "stable_until_opened",
                    "the class in the same call was not written either")

            // The same name with a different brand is a different product.
            try corrections.updateProduct(
                id: other.productId, name: "Honey", brand: "Rowse",
                shelfLifeClass: "ambient_stable", baseUnit: "g")
            #expect(try product(db, other.productId).string("canonical_name") == "Honey")

            // And a product may keep its own name — it is not in its own way.
            try corrections.updateProduct(
                id: other.productId, name: "Honey", brand: "Rowse",
                shelfLifeClass: "perishable", baseUnit: "g")
        }
    }

    /// Found on a real phone: "indomie instant noodles" was renamed in beside
    /// "Indomie instant noodles", and the exact-match check let it through. A
    /// person reads those as one name, so the check now does too.
    @Test("a name that differs only in capitals or spaces is the same name")
    func nameTakenIgnoringCase() throws {
        try withCorrections { db, corrections, capture in
            try self.capture(capture, "Clover Honey", brand: "Good & Gather")
            let other = try self.capture(capture, "Syrup", brand: "Good & Gather")

            #expect(throws: Corrections.Invalid.nameTaken(existing: "'Clover Honey' (Good & Gather)")) {
                try corrections.updateProduct(
                    id: other.productId, name: "clover honey", brand: " good & gather ",
                    shelfLifeClass: "ambient_stable", baseUnit: "g")
            }
            #expect(try product(db, other.productId).string("canonical_name") == "Syrup")

            // A product can still change its own capitals.
            try corrections.updateProduct(
                id: other.productId, name: "SYRUP", brand: "Good & Gather",
                shelfLifeClass: "stable_until_opened", baseUnit: "g")
            #expect(try product(db, other.productId).string("canonical_name") == "SYRUP")
        }
    }

    /// Two brands of olive oil are two products, so a shared name is allowed
    /// — but asked about, because it is usually the same food typed twice.
    @Test("the same name under another brand, or none, is found for the 'keep both?' question")
    func sameNameElsewhere() throws {
        try withCorrections { _, corrections, capture in
            let branded = try self.capture(capture, "Clover Honey", brand: "Good & Gather")
            let plain = try self.capture(capture, "Jasmine rice")

            // Renaming the rice to the honey's name, with no brand: the honey
            // is found, described the way a refusal would describe it.
            #expect(try corrections.sameNameElsewhere(
                name: " clover HONEY", brand: nil, excluding: plain.productId)
                == ["'Clover Honey' (Good & Gather)"])

            // The same name AND brand is not a lookalike — it is a clash, and
            // updateProduct refuses it. And nothing is its own lookalike.
            #expect(try corrections.sameNameElsewhere(
                name: "Clover Honey", brand: "good & gather", excluding: plain.productId).isEmpty)
            #expect(try corrections.sameNameElsewhere(
                name: "Clover Honey", brand: "Rowse", excluding: branded.productId).isEmpty)

            // A name nobody else uses has nothing to ask about.
            #expect(try corrections.sameNameElsewhere(
                name: "Basmati", brand: nil, excluding: plain.productId).isEmpty)
        }
    }

    @Test("an empty name, an unknown class or unit, or an unknown product is refused")
    func refusals() throws {
        try withCorrections { db, corrections, capture in
            let rice = try self.capture(capture, "Rice")

            #expect(throws: Corrections.Invalid.emptyName) {
                try corrections.updateProduct(
                    id: rice.productId, name: "   ", brand: nil,
                    shelfLifeClass: nil, baseUnit: "g")
            }
            #expect(throws: Corrections.Invalid.unknownShelfLifeClass("forever")) {
                try corrections.updateProduct(
                    id: rice.productId, name: "Rice", brand: nil,
                    shelfLifeClass: "forever", baseUnit: "g")
            }
            #expect(throws: Corrections.Invalid.unknownUnit("kg")) {
                try corrections.updateProduct(
                    id: rice.productId, name: "Rice", brand: nil,
                    shelfLifeClass: nil, baseUnit: "kg")
            }
            #expect(throws: Corrections.Invalid.noSuchProduct(999)) {
                try corrections.updateProduct(
                    id: 999, name: "Rice", brand: nil, shelfLifeClass: nil, baseUnit: nil)
            }
            #expect(try product(db, rice.productId).string("shelf_life_class") == "stable_until_opened")
        }
    }

    /// The Lipton box: a unit nobody knew can be filled in once known. A unit
    /// that is known cannot be swapped, because the ledger's amounts have no
    /// unit of their own and would all be silently relabelled.
    @Test("a unit can be filled in from unknown, but never changed or removed")
    func unitOnlyFromUnknown() throws {
        try withCorrections { db, corrections, capture in
            let box = try self.capture(capture, "Lipton box", unit: nil, keeps: nil, quantity: nil)
            #expect(try product(db, box.productId).int("needs_review") == 1)

            try corrections.updateProduct(
                id: box.productId, name: "Lipton box", brand: nil,
                shelfLifeClass: nil, baseUnit: "count")
            let filled = try product(db, box.productId)
            #expect(filled.string("base_unit") == "count")
            #expect(filled.int("needs_review") == 1, "the class is still unknown")

            #expect(throws: Corrections.Invalid.unitAlreadySet(current: "count")) {
                try corrections.updateProduct(
                    id: box.productId, name: "Lipton box", brand: nil,
                    shelfLifeClass: nil, baseUnit: "g")
            }
            #expect(throws: Corrections.Invalid.unitAlreadySet(current: "count")) {
                try corrections.updateProduct(
                    id: box.productId, name: "Lipton box", brand: nil,
                    shelfLifeClass: nil, baseUnit: nil)
            }
            #expect(try product(db, box.productId).string("base_unit") == "count")
        }
    }

    /// The headline correction: "how it keeps" is what decides whether a
    /// missing date is a gap or not applicable, so setting it changes what
    /// the pantry can say about the food.
    @Test("setting how it keeps clears review and gives an undated lot an estimate")
    func classChangesExpiry() throws {
        try withCorrections { db, corrections, capture in
            let chicken = try self.capture(capture, "Chicken thighs", keeps: nil, quantity: 600)
            #expect(try product(db, chicken.productId).int("needs_review") == 1)
            #expect(try expiry(db, chicken.lotId).source == "unknown")

            try corrections.updateProduct(
                id: chicken.productId, name: "Chicken thighs", brand: nil,
                shelfLifeClass: "perishable", baseUnit: "g")

            #expect(try product(db, chicken.productId).int("needs_review") == 0)
            let after = try expiry(db, chicken.lotId)
            #expect(after.source == "derived_sealed")
            let acquired = try #require(try lot(db, chicken.lotId).string("acquired_on"))
            #expect(after.effectiveDate == (try day(db, acquired, plus: 3)),
                    "a sealed perishable keeps about three days (migration 005)")

            // And back to not sure: the estimate goes, and the flag returns.
            try corrections.updateProduct(
                id: chicken.productId, name: "Chicken thighs", brand: nil,
                shelfLifeClass: nil, baseUnit: "g")
            #expect(try product(db, chicken.productId).int("needs_review") == 1)
            #expect(try expiry(db, chicken.lotId).source == "unknown")
        }
    }

    /// The case the new attention reason exists for. A label date answers
    /// when, but not whether anyone is told: with no class, a best-before on
    /// food that is in fact perishable never interrupts anybody.
    @Test("setting how it keeps turns on a reminder the label date alone could not")
    func classChangesAlertPlan() throws {
        try withCorrections { db, corrections, capture in
            let inTenDays = Timestamp.day(Date().addingTimeInterval(10 * 86_400))
            let fish = try self.capture(capture, "Smoked salmon", keeps: nil,
                                        quantity: 200, expiresOn: inTenDays)

            #expect(ExpiryAlerts.plan(for: try Expiry(db: db).all()).isEmpty,
                    "a best-before on an unclassed item interrupts nobody")
            #expect(try item(db, fish.lotId).attentionReason == "how it keeps isn't set",
                    "so it is flagged instead of silently quiet")

            try corrections.updateProduct(
                id: fish.productId, name: "Smoked salmon", brand: nil,
                shelfLifeClass: "perishable", baseUnit: "g")

            let plan = ExpiryAlerts.plan(for: try Expiry(db: db).all())
            #expect(plan.map(\.lotId) == [Int(fish.lotId)])
            #expect(plan.first?.expiresOn == inTenDays, "still the label's date, not an estimate")
            #expect(try item(db, fish.lotId).needsAttention == false)
        }
    }

    // MARK: - The label date

    @Test("a label date can be set, replaced and removed")
    func labelDate() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            #expect(try expiry(db, paste.lotId).source == "derived_sealed")

            try corrections.setLabelDate(lotId: paste.lotId, date: "2028-09-07", kind: "best_before")
            var after = try expiry(db, paste.lotId)
            #expect(after.source == "label")
            #expect(after.effectiveDate == "2028-09-07")
            #expect(after.kind == "best_before")
            #expect(try lot(db, paste.lotId).string("expires_on_precision") == "day")

            try corrections.setLabelDate(
                lotId: paste.lotId, date: "2028-09-30", kind: "use_by", precision: "month")
            after = try expiry(db, paste.lotId)
            #expect(after.kind == "use_by")
            #expect(after.isMonthPrecision)

            try corrections.clearLabelDate(lotId: paste.lotId)
            let cleared = try lot(db, paste.lotId)
            #expect(cleared.string("expires_on") == nil)
            #expect(cleared.string("expiry_kind") == nil)
            #expect(cleared.string("expires_on_precision") == nil)
            #expect(try expiry(db, paste.lotId).source == "derived_sealed",
                    "back down ADR 001's chain to what can be worked out")
        }
    }

    @Test("a date that is not on the calendar, or a kind that does not exist, is refused")
    func labelDateRefusals() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")

            // SQLite would quietly read 30 February as 2 March.
            #expect(throws: Corrections.Invalid.notADate("2026-02-30")) {
                try corrections.setLabelDate(lotId: paste.lotId, date: "2026-02-30", kind: "use_by")
            }
            #expect(throws: Corrections.Invalid.notADate("7/9/28")) {
                try corrections.setLabelDate(lotId: paste.lotId, date: "7/9/28", kind: "use_by")
            }
            #expect(throws: Corrections.Invalid.unknownExpiryKind("expires")) {
                try corrections.setLabelDate(lotId: paste.lotId, date: "2028-09-07", kind: "expires")
            }
            #expect(throws: Corrections.Invalid.unknownDatePrecision("year")) {
                try corrections.setLabelDate(
                    lotId: paste.lotId, date: "2028-09-07", kind: "use_by", precision: "year")
            }
            #expect(throws: Corrections.Invalid.noSuchLot(999)) {
                try corrections.setLabelDate(lotId: 999, date: "2028-09-07", kind: "use_by")
            }
            #expect(try lot(db, paste.lotId).string("expires_on") == nil)
        }
    }

    // MARK: - Opening and freezing a whole lot

    @Test("opening a whole lot dates it from the day it was opened")
    func wholeLotOpened() throws {
        try withCorrections { db, corrections, capture in
            let cheerios = try self.capture(capture, "Cheerios", quantity: 425)

            let opened = try corrections.markOpened(lotId: cheerios.lotId, on: "2026-11-20")
            #expect(opened == cheerios.lotId, "the same lot, changed in place")

            let row = try lot(db, cheerios.lotId)
            #expect(row.int("is_opened") == 1)
            #expect(row.string("opened_on") == "2026-11-20")

            let after = try expiry(db, cheerios.lotId)
            #expect(after.source == "derived_opened")
            #expect(after.effectiveDate == "2026-11-27",
                    "a week once opened, for stable-until-opened (migration 005)")
            #expect(try count(db, "lot") == 1)
            #expect(try count(db, "pantry_event") == 1, "no events: nothing moved")
        }
    }

    @Test("freezing a whole lot gives it the frozen shelf life")
    func wholeLotFrozen() throws {
        try withCorrections { db, corrections, capture in
            let wings = try self.capture(capture, "Chicken wings", unit: "count",
                                         keeps: "perishable", quantity: 10)

            try corrections.markFrozen(lotId: wings.lotId)

            #expect(try lot(db, wings.lotId).int("is_frozen") == 1)
            let after = try expiry(db, wings.lotId)
            #expect(after.source == "derived_frozen")
            let acquired = try #require(try lot(db, wings.lotId).string("acquired_on"))
            #expect(after.effectiveDate == (try day(db, acquired, plus: 270)))
        }
    }

    /// Opening the last one, or a number that covers everything left, is the
    /// whole lot — splitting off all of it would leave an empty lot behind.
    @Test("an amount that covers everything left changes the whole lot")
    func amountCoveringEverything() throws {
        try withCorrections { db, corrections, capture in
            let honey = try self.capture(capture, "Honey", quantity: 340)
            let opened = try corrections.markOpened(lotId: honey.lotId, quantity: 340)

            #expect(opened == honey.lotId)
            #expect(try count(db, "lot") == 1)
            #expect(try count(db, "pantry_event WHERE reason = 'TRANSFER'") == 0)
        }
    }

    @Test("a mistaken opened or frozen can be undone")
    func undo() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste")
            try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20")
            try corrections.markFrozen(lotId: paste.lotId)
            #expect(try expiry(db, paste.lotId).source == "derived_frozen",
                    "frozen outranks opened")

            try corrections.clearFrozen(lotId: paste.lotId)
            #expect(try expiry(db, paste.lotId).source == "derived_opened")

            try corrections.clearOpened(lotId: paste.lotId)
            let row = try lot(db, paste.lotId)
            #expect(row.int("is_opened") == 0, "sealed — the person said so — not unknown")
            #expect(row.string("opened_on") == nil)
            #expect(row.int("is_frozen") == 0)
            #expect(try expiry(db, paste.lotId).source == "derived_sealed")
        }
    }

    // MARK: - Splitting a lot (ADR 007)

    /// Ten cans of tomato paste, one opened: the opened can has a week, the
    /// nine sealed ones about two years. That difference is why a lot splits.
    @Test("opening part of a lot moves it to a new lot with two TRANSFER events")
    func split() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste", quantity: 3400,
                                         units: 1, size: 340)

            let opened = try corrections.markOpened(
                lotId: paste.lotId, on: "2026-11-20", quantity: 340, deviceId: "test")
            #expect(opened != paste.lotId, "a new lot, not the old one changed")

            // The ledger: one pair, summing to zero, written as one movement.
            let transfers = try db.query("""
                SELECT lot_id, delta_base_unit, qty_precision, occurred_at, device_id
                  FROM pantry_event WHERE reason = 'TRANSFER' ORDER BY delta_base_unit
                """)
            #expect(transfers.count == 2)
            #expect(transfers.map { $0.int("lot_id") } == [paste.lotId, opened])
            #expect(transfers.map { $0.double("delta_base_unit") } == [-340, 340])
            #expect(transfers.allSatisfy { $0.string("qty_precision") == "estimated" },
                    "a share of grams is an estimate")
            #expect(transfers.allSatisfy { $0.string("device_id") == "test" })
            #expect(Set(transfers.map { $0.string("occurred_at") }).count == 1)

            // Quantity is conserved across the two lots.
            let sealed = try item(db, paste.lotId)
            let open = try item(db, opened)
            #expect(sealed.balance == 3060)
            #expect(open.balance == 340)
            #expect((sealed.balance ?? 0) + (open.balance ?? 0) == 3400)

            // The new lot starts full: what moved in is its starting amount.
            #expect(open.capturedTotal == 340)
            #expect(open.remainingFraction == 1)
            #expect(sealed.capturedTotal == 3400, "the original purchase is unchanged")

            // Same purchase and packaging; only the state differs.
            let old = try lot(db, paste.lotId)
            let new = try lot(db, opened)
            #expect(new.string("acquired_on") == old.string("acquired_on"))
            #expect(new.double("size_per_unit") == 340)
            #expect(new.int("is_opened") == 1)
            #expect(new.string("opened_on") == "2026-11-20")
            #expect(old.int("is_opened") == 0, "the rest stays sealed")

            #expect(try expiry(db, opened).source == "derived_opened")
            #expect(try expiry(db, opened).effectiveDate == "2026-11-27")
            #expect(try expiry(db, paste.lotId).source == "derived_sealed")
        }
    }

    @Test("freezing some of a counted lot splits it, and counting is measured")
    func splitFrozenCount() throws {
        try withCorrections { db, corrections, capture in
            let wings = try self.capture(capture, "Chicken wings", unit: "count",
                                         keeps: "perishable", quantity: 10,
                                         expiresOn: "2026-12-05")

            let frozen = try corrections.markFrozen(lotId: wings.lotId, quantity: 6)

            #expect(try item(db, wings.lotId).balance == 4)
            #expect(try item(db, frozen).balance == 6)
            #expect(try lot(db, frozen).int("is_frozen") == 1)
            #expect(try lot(db, frozen).string("expires_on") == "2026-12-05",
                    "the label travels with the food it was printed on")
            #expect(try lot(db, wings.lotId).int("is_frozen") == 0)
            let precisions = try db.query(
                "SELECT DISTINCT qty_precision FROM pantry_event WHERE reason = 'TRANSFER'"
            ).map { $0.string("qty_precision") }
            #expect(precisions == ["measured"], "six wings is a count, not an estimate")
        }
    }

    /// Basmati rice: "I opened one" cannot be told apart from "I opened all
    /// of it" when nobody knows how much there is.
    @Test("part of a lot of unknown size is refused; the whole lot is not")
    func splitNeedsKnownBalance() throws {
        try withCorrections { db, corrections, capture in
            let rice = try self.capture(capture, "Basmati rice", quantity: nil)

            #expect(throws: Corrections.Invalid.splitNeedsKnownBalance) {
                try corrections.markOpened(lotId: rice.lotId, quantity: 500)
            }
            #expect(try count(db, "lot") == 1, "nothing was written")
            #expect(try count(db, "pantry_event") == 1)

            #expect(try corrections.markOpened(lotId: rice.lotId) == rice.lotId)
            #expect(try lot(db, rice.lotId).int("is_opened") == 1)
        }
    }

    @Test("nothing, an already-opened lot or a missing lot cannot be split")
    func splitRefusals() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste", quantity: 3400)

            #expect(throws: Corrections.Invalid.quantityNotPositive) {
                try corrections.markOpened(lotId: paste.lotId, quantity: 0)
            }
            #expect(throws: Corrections.Invalid.quantityNotPositive) {
                try corrections.markFrozen(lotId: paste.lotId, quantity: -1)
            }
            #expect(throws: Corrections.Invalid.notADate("yesterday")) {
                try corrections.markOpened(lotId: paste.lotId, on: "yesterday")
            }
            #expect(throws: Corrections.Invalid.noSuchLot(999)) {
                try corrections.markFrozen(lotId: 999)
            }

            try corrections.markOpened(lotId: paste.lotId, on: "2026-11-20")
            #expect(throws: Corrections.Invalid.alreadyOpened) {
                try corrections.markOpened(lotId: paste.lotId, quantity: 340)
            }
            try corrections.markFrozen(lotId: paste.lotId)
            #expect(throws: Corrections.Invalid.alreadyFrozen) {
                try corrections.markFrozen(lotId: paste.lotId, quantity: 340)
            }
            #expect(try count(db, "lot") == 1)
            #expect(try count(db, "pantry_event WHERE reason = 'TRANSFER'") == 0)
        }
    }

    /// ADR 003: a correction never touches the ledger it is correcting around.
    @Test("no correction edits or deletes a ledger row")
    func ledgerUntouched() throws {
        try withCorrections { db, corrections, capture in
            let paste = try self.capture(capture, "Tomato paste", quantity: 3400)
            let before = try db.query("SELECT * FROM pantry_event ORDER BY id")
                .map { "\($0.string("id") ?? "") \($0.double("delta_base_unit") ?? -1)" }

            try corrections.updateProduct(
                id: paste.productId, name: "Tomato purée", brand: "Mutti",
                shelfLifeClass: "perishable", baseUnit: "g")
            try corrections.setLabelDate(lotId: paste.lotId, date: "2028-09-07", kind: "best_before")
            try corrections.clearLabelDate(lotId: paste.lotId)
            try corrections.markOpened(lotId: paste.lotId)
            try corrections.clearOpened(lotId: paste.lotId)

            let after = try db.query("SELECT * FROM pantry_event ORDER BY id")
                .map { "\($0.string("id") ?? "") \($0.double("delta_base_unit") ?? -1)" }
            #expect(after == before)
        }
    }
}
