import Testing
import Foundation
import PantryCore

/// The write path, by hand and by barcode.
///
/// These read the rows back with SQL rather than through Inventory or Expiry,
/// because what is being checked is exactly what landed where — in particular
/// what the untrusted raw row says, which nothing downstream ever reads.
@Suite("Capture — the write path, typed and scanned")
struct CaptureTests {

    // The code as a scanner might report it, and the key a normaliser might
    // make of it. Deliberately different strings: capture must store each in
    // its own place and never confuse the two. Neither is a real product.
    private let scanned = "0 12345 67890 5"
    private let key = "00012345678905"

    /// A migrated, never-seeded database, and a Capture pointed at it.
    private func withCapture(_ body: (Database, Capture) throws -> Void) throws {
        try withTemporaryDatabase { db in
            try db.migrate()
            try body(db, Capture(db: db))
        }
    }

    /// A scanned jar of honey. Every barcode field is a parameter, so each
    /// test states only the part it is about.
    private func scan(
        name: String = "Clover honey",
        brand: String? = "Clover",
        status: String? = "resolved",
        payload: String? = nil,
        units: Int? = nil,
        size: Double? = nil,
        deviceId: String = "ios"
    ) -> CaptureRequest {
        CaptureRequest(
            verbatim: name,
            name: name,
            brand: brand,
            baseUnit: "g",
            shelfLifeClass: "ambient_stable",
            deviceId: deviceId,
            scannedBarcode: scanned,
            barcodeKey: key,
            lookupStatus: status,
            lookupPayload: payload,
            unitsPerContainer: units,
            sizePerUnit: size
        )
    }

    private func rawRow(_ db: Database, _ id: String) throws -> Row {
        try #require(try db.query("SELECT * FROM raw_capture WHERE id = ?", [.text(id)]).first)
    }

    private func count(_ db: Database, _ table: String) throws -> Int64 {
        // Interpolated, not bound: SQL cannot take a table name as a
        // parameter. Safe because every caller passes a literal.
        try db.query("SELECT COUNT(*) AS n FROM \(table)").first?.int("n") ?? -1
    }

    private func linkedProduct(_ db: Database, _ key: String) throws -> Int64? {
        try db.query("SELECT product_id FROM product_barcode WHERE barcode = ?",
                     [.text(key)]).first?.int("product_id")
    }

    // MARK: - Unchanged by barcodes

    /// The regression check for everything below: a capture typed by hand
    /// lands exactly as it did before barcodes existed.
    @Test("a hand-typed capture is untouched by any of the barcode work")
    func manualCaptureUnchanged() throws {
        try withCapture { db, capture in
            let rice = CaptureRequest(
                verbatim: "2.5 kg jasmine rice",
                name: "Jasmine rice",
                baseUnit: "g",
                shelfLifeClass: "ambient_stable",
                quantity: 2500,
                precision: "measured"
            )
            let first = try capture.record(rice)
            let raw = try rawRow(db, first.rawId)

            #expect(raw.string("source") == "manual")
            #expect(raw.string("barcode") == nil)
            #expect(raw.string("lookup_status") == "not_applicable")
            #expect(raw.string("lookup_at") == nil)
            #expect(raw.string("verbatim") == "2.5 kg jasmine rice")
            #expect(raw.int("lot_id") == first.lotId, "stamped with what it became")
            #expect(try count(db, "product_barcode") == 0, "no barcode, so nothing to link")

            let lot = try #require(try db.query(
                "SELECT units_per_container, size_per_unit FROM lot WHERE id = ?",
                [.int(first.lotId)]).first)
            #expect(lot.int("units_per_container") == nil)
            #expect(lot.double("size_per_unit") == nil)

            let event = try #require(try db.query(
                "SELECT delta_base_unit, qty_precision FROM pantry_event WHERE id = ?",
                [.text(first.eventId)]).first)
            #expect(event.double("delta_base_unit") == 2500)
            #expect(event.string("qty_precision") == "measured")

            // Same name, no brand: still the same product.
            let second = try capture.record(rice)
            #expect(first.reusedProduct == false)
            #expect(second.reusedProduct)
            #expect(second.productId == first.productId)
        }
    }

    // MARK: - Filling in a reused product

    private func product(_ db: Database, _ id: Int64) throws -> Row {
        try #require(try db.query(
            "SELECT base_unit, shelf_life_class, needs_review FROM product WHERE id = ?",
            [.int(id)]).first)
    }

    /// The Lipton box, bought again by somebody who has since looked inside.
    @Test("a reused product gains the unit and class it never had")
    func reusePromotesUnknowns() throws {
        try withCapture { db, capture in
            let first = try capture.record(CaptureRequest(
                verbatim: "a Lipton box", name: "Lipton box", brand: "Lipton"))
            #expect(try product(db, first.productId).int("needs_review") == 1)

            let second = try capture.record(CaptureRequest(
                verbatim: "Lipton tea, 20 bags", name: "Lipton box", brand: "Lipton",
                baseUnit: "count", shelfLifeClass: "ambient_stable",
                quantity: 20, precision: "measured"))

            #expect(second.reusedProduct)
            let row = try product(db, first.productId)
            #expect(row.string("base_unit") == "count")
            #expect(row.string("shelf_life_class") == "ambient_stable")
            #expect(row.int("needs_review") == 0, "complete now, so no longer asking")
        }
    }

    @Test("one fact can be filled in without the other")
    func reusePromotesOneFact() throws {
        try withCapture { db, capture in
            let first = try capture.record(scan())
            try db.run("UPDATE product SET shelf_life_class = NULL WHERE id = ?",
                       [.int(first.productId)])

            // Scanned again: found by its barcode, and this time somebody
            // said how it keeps.
            var again = scan()
            again.baseUnit = nil
            again.shelfLifeClass = "stable_until_opened"
            try capture.record(again)

            let row = try product(db, first.productId)
            #expect(row.string("base_unit") == "g", "left as it was")
            #expect(row.string("shelf_life_class") == "stable_until_opened")
            #expect(row.int("needs_review") == 0)
        }
    }

    /// A capture that disagrees with a known fact is as often a slip as a
    /// correction. Changing a known unit or class is the edit screen's job.
    @Test("a reused product's known unit and class are never overwritten")
    func reuseNeverOverwrites() throws {
        try withCapture { db, capture in
            let rice = CaptureRequest(
                verbatim: "rice", name: "Jasmine rice",
                baseUnit: "g", shelfLifeClass: "ambient_stable", quantity: 1000)
            let first = try capture.record(rice)

            var other = rice
            other.baseUnit = "ml"
            other.shelfLifeClass = "perishable"
            try capture.record(other)

            let row = try product(db, first.productId)
            #expect(row.string("base_unit") == "g")
            #expect(row.string("shelf_life_class") == "ambient_stable")
        }
    }

    /// Filling in the product is part of the capture, not a step before it:
    /// a capture that fails afterwards leaves the product exactly as it was.
    @Test("a capture that fails after reusing the product does not fill it in")
    func promotionRollsBack() throws {
        try withCapture { db, capture in
            let first = try capture.record(CaptureRequest(verbatim: "box", name: "Lipton box"))

            // 'week' is not a precision the lot table accepts, so the insert
            // that follows the product update fails.
            #expect(throws: (any Error).self) {
                try capture.record(CaptureRequest(
                    verbatim: "box", name: "Lipton box",
                    baseUnit: "count", shelfLifeClass: "ambient_stable",
                    expiresOn: "2027-04-30", expiryKind: "best_before",
                    expiryPrecision: "week"))
            }

            let row = try product(db, first.productId)
            #expect(row.string("base_unit") == nil)
            #expect(row.string("shelf_life_class") == nil)
            #expect(row.int("needs_review") == 1)
            #expect(try count(db, "lot") == 1)
        }
    }

    // MARK: - What a scan records

    @Test("a scan keeps the code verbatim and teaches the database its key")
    func scanRecordsBarcode() throws {
        try withCapture { db, capture in
            let result = try capture.record(scan())
            let raw = try rawRow(db, result.rawId)

            #expect(raw.string("source") == "barcode")
            #expect(raw.string("barcode") == scanned,
                    "exactly as read, spaces and all — the key is an interpretation of it")
            #expect(try linkedProduct(db, key) == result.productId,
                    "the normalised key is what products are found by")
        }
    }

    /// The case that decides the precedence. Somebody scans the honey they
    /// scanned last month and types its name differently this time.
    @Test("a rescan with a differently typed name reuses the product")
    func rescanReusesProduct() throws {
        try withCapture { db, capture in
            let first = try capture.record(scan(name: "Clover honey"))
            let again = try capture.record(scan(name: "honey"))

            #expect(again.reusedProduct)
            #expect(again.productId == first.productId)
            #expect(try count(db, "product") == 1, "one food, however it was typed")
            #expect(try count(db, "lot") == 2, "two purchases are two lots (ADR 007)")

            // Nothing typed was lost or overwritten: the product keeps its
            // name, and the new wording survives in the raw row.
            #expect(try db.query("SELECT canonical_name FROM product").first?
                .string("canonical_name") == "Clover honey")
            #expect(try rawRow(db, again.rawId).string("verbatim") == "honey")
        }
    }

    /// Honey typed in by hand last week, scanned for the first time today.
    @Test("an unknown barcode on a known name and brand is linked to that product")
    func scanLinksToHandEnteredProduct() throws {
        try withCapture { db, capture in
            let typed = try capture.record(CaptureRequest(
                verbatim: "jar of clover honey", name: "Clover honey", brand: "Clover"))
            #expect(try count(db, "product_barcode") == 0)

            let scannedJar = try capture.record(scan(name: "Clover honey", brand: "Clover"))
            #expect(scannedJar.reusedProduct)
            #expect(scannedJar.productId == typed.productId)
            #expect(try linkedProduct(db, key) == typed.productId,
                    "so the next scan finds it by barcode, whatever is typed")
        }
    }

    // MARK: - Lookup status

    /// The offline case from ADR 005. The scan happened; the lookup has not.
    @Test("a barcode with no lookup status is recorded as pending")
    func defaultsToPending() throws {
        try withCapture { db, capture in
            let result = try capture.record(scan(status: nil))
            let raw = try rawRow(db, result.rawId)

            #expect(raw.string("lookup_status") == "pending",
                    "not looked up, and the record says so")
            #expect(raw.string("lookup_at") == nil)
        }
    }

    @Test("a resolved lookup is timestamped; a pending one is not")
    func lookupTimestamp() throws {
        try withCapture { db, capture in
            let resolved = try rawRow(db, try capture.record(scan(status: "resolved")).rawId)
            let pending  = try rawRow(db, try capture.record(scan(status: "pending")).rawId)

            #expect(resolved.string("lookup_status") == "resolved")
            #expect(resolved.string("lookup_at") != nil)
            #expect(resolved.string("lookup_at") == resolved.string("captured_at"),
                    "looked up as part of this capture")
            #expect(pending.string("lookup_at") == nil, "no lookup has happened to time")
        }
    }

    /// Loose wings, seed row 11's situation: a code that the service has never
    /// heard of. The item still lands (ADR 002), and the failure is on record.
    @Test("an unresolvable lookup is recorded, and the capture still lands")
    func unresolvable() throws {
        try withCapture { db, capture in
            let result = try capture.record(scan(status: "unresolvable"))
            let raw = try rawRow(db, result.rawId)

            #expect(raw.string("lookup_status") == "unresolvable")
            #expect(raw.string("lookup_at") != nil, "an attempt was made, and when is known")
            #expect(raw.int("product_id") == result.productId)
        }
    }

    // MARK: - Payload

    @Test("the payload names the device, and keeps the lookup as queryable JSON")
    func payload() throws {
        try withCapture { db, capture in
            let response = #"{"status":1,"code":"00012345678905","product":{"product_name":"Honey"}}"#
            let scanned = try capture.record(scan(payload: response, deviceId: "ios"))
            let typed = try capture.record(CaptureRequest(
                verbatim: "rice", name: "Rice", deviceId: "cli"))

            func read(_ rawId: String, _ path: String) throws -> Row? {
                try db.query("""
                    SELECT json_extract(payload, ?) AS value, json_type(payload, ?) AS type
                      FROM raw_capture WHERE id = ?
                    """, [.text(path), .text(path), .text(rawId)]).first
            }

            // The bug this fixes: entered_via was 'cli' for every capture,
            // including ones made on the phone.
            #expect(try read(scanned.rawId, "$.entered_via")?.string("value") == "ios")
            #expect(try read(typed.rawId, "$.entered_via")?.string("value") == "cli")

            // Stored as JSON, not as a string that happens to contain JSON —
            // otherwise these paths would find nothing to follow.
            #expect(try read(scanned.rawId, "$.lookup")?.string("type") == "object")
            #expect(try read(scanned.rawId, "$.lookup.status")?.int("value") == 1)
            #expect(try read(scanned.rawId, "$.lookup.product.product_name")?
                .string("value") == "Honey")

            // No lookup is a JSON null: the key is there, with nothing in it.
            #expect(try read(typed.rawId, "$.lookup")?.string("type") == "null")
        }
    }

    // MARK: - Refusals

    /// Each of these would otherwise be a constraint failure partway through,
    /// or worse, a barcode linked to a product with no scan behind it.
    @Test("lookup details without a scanned barcode are refused, and nothing is written")
    func refusals() throws {
        try withCapture { db, capture in
            #expect(throws: Capture.Invalid.lookupWithoutBarcode) {
                try capture.record(CaptureRequest(
                    verbatim: "honey", name: "Honey", lookupStatus: "resolved"))
            }
            #expect(throws: Capture.Invalid.lookupWithoutBarcode) {
                try capture.record(CaptureRequest(
                    verbatim: "honey", name: "Honey", barcodeKey: key))
            }
            #expect(throws: Capture.Invalid.lookupWithoutBarcode) {
                try capture.record(CaptureRequest(
                    verbatim: "honey", name: "Honey", lookupPayload: "{}"))
            }
            #expect(throws: Capture.Invalid.unknownLookupStatus("found")) {
                try capture.record(scan(status: "found"))
            }
            // 'not_applicable' is capture's word for "no barcode at all", so a
            // caller holding a barcode cannot claim it.
            #expect(throws: Capture.Invalid.unknownLookupStatus("not_applicable")) {
                try capture.record(scan(status: "not_applicable"))
            }
            #expect(throws: Capture.Invalid.lookupPayloadNotJSON) {
                try capture.record(scan(payload: "<html>502 Bad Gateway</html>"))
            }

            for table in ["raw_capture", "product", "product_barcode", "lot", "pantry_event"] {
                // Counted first, then checked: inside #expect, a `try` next to
                // an interpolated message does not compile.
                let rows = try count(db, table)
                #expect(rows == 0, "\(table) is untouched")
            }
        }
    }

    // MARK: - Packaging and immutability

    @Test("packaging shape lands on the lot, and is not mistaken for a quantity")
    func lotPackaging() throws {
        try withCapture { db, capture in
            let result = try capture.record(scan(units: 5, size: 42.5))

            let lot = try #require(try db.query(
                "SELECT units_per_container, size_per_unit, needs_review FROM lot WHERE id = ?",
                [.int(result.lotId)]).first)
            #expect(lot.int("units_per_container") == 5)
            #expect(lot.double("size_per_unit") == 42.5)

            // Five pouches of 42.5 g says what a box looks like, not how many
            // boxes there are. No quantity was given, so none is invented.
            #expect(lot.int("needs_review") == 1)
            #expect(try db.query("SELECT delta_base_unit FROM pantry_event WHERE id = ?",
                                 [.text(result.eventId)]).first?.double("delta_base_unit") == nil)
        }
    }

    /// The scanned code is captured content, so the schema's trigger guards it
    /// like `verbatim`. Resolving the lookup later is a different matter: that
    /// records what the system did, and stays allowed.
    @Test("the scanned barcode cannot be edited, though its lookup can resolve")
    func barcodeIsImmutable() throws {
        try withCapture { db, capture in
            let result = try capture.record(scan(status: "pending"))

            #expect(throws: (any Error).self) {
                try db.run("UPDATE raw_capture SET barcode = ? WHERE id = ?",
                           [.text("tidied"), .text(result.rawId)])
            }
            #expect(try rawRow(db, result.rawId).string("barcode") == scanned)

            try db.run("UPDATE raw_capture SET lookup_status = 'resolved' WHERE id = ?",
                       [.text(result.rawId)])
            #expect(try rawRow(db, result.rawId).string("lookup_status") == "resolved")
        }
    }

    // MARK: - Recognising a barcode

    @Test("a known barcode returns its product and the latest lot's packaging")
    func knownProduct() throws {
        try withCapture { db, capture in
            let small = try capture.record(scan(units: 1, size: 340))
            let large = try capture.record(scan(units: 2, size: 680))

            let known = try #require(try capture.knownProduct(barcodeKey: key))
            #expect(known.id == small.productId)
            #expect(known.name == "Clover honey")
            #expect(known.brand == "Clover")
            #expect(known.baseUnit == "g")
            #expect(known.shelfLifeClass == "ambient_stable")
            #expect(known.lastSizePerUnit == 680, "both bought today: the later capture wins")
            #expect(known.lastUnitsPerContainer == 2, "from the same lot as the size")

            // Back-date the large jar: entered today, bought years ago. The
            // purchase date decides what "latest" means, not the order in
            // which things happened to be typed in.
            try db.run("UPDATE lot SET acquired_on = '2020-01-01' WHERE id = ?",
                       [.int(large.lotId)])
            let after = try #require(try capture.knownProduct(barcodeKey: key))
            #expect(after.lastSizePerUnit == 340)
            #expect(after.lastUnitsPerContainer == 1)
        }
    }

    @Test("an unseen barcode is nil, and unrecorded packaging is nil, not zero")
    func unknownProduct() throws {
        try withCapture { _, capture in
            #expect(try capture.knownProduct(barcodeKey: key) == nil, "never scanned")

            try capture.record(scan())    // no packaging given
            let known = try #require(try capture.knownProduct(barcodeKey: key))
            #expect(known.lastSizePerUnit == nil)
            #expect(known.lastUnitsPerContainer == nil)
            #expect(try capture.knownProduct(barcodeKey: "99999999999999") == nil)
        }
    }
}
