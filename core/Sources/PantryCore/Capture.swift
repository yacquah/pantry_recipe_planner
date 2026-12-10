import Foundation

/// Everything a capture can carry. Almost all of it is optional, because
/// ADR 002 makes identity the only hard requirement — an item whose unit,
/// class and quantity are all unknown must still be recordable, or the app
/// cannot represent "a Lipton box".
public struct CaptureRequest: Sendable {
    public var verbatim: String
    public var name: String
    public var brand: String?
    public var baseUnit: String?         // g | ml | count
    public var shelfLifeClass: String?   // ambient_stable | stable_until_opened | perishable
    public var quantity: Double?
    public var precision: String?        // measured | derived | estimated
    public var expiresOn: String?        // YYYY-MM-DD
    public var expiryKind: String?       // use_by | best_before | sell_by
    public var expiryPrecision: String?  // day | month
    public var containerType: String?
    public var deviceId: String

    // --- Barcode capture. All nil for an item typed in by hand. ---

    /// The code exactly as the camera read it, or as somebody typed it in.
    /// It is part of what was captured, like `verbatim`, so it lands in the
    /// raw layer untouched and can never be edited afterwards.
    public var scannedBarcode: String?

    /// The same code normalised into the form products are looked up by.
    ///
    /// The caller normalises; capture only stores the result. That keeps the
    /// write path ignorant of check digits and symbologies — it needs to know
    /// that two scans name the same product, not how that was worked out.
    public var barcodeKey: String?

    public var lookupStatus: String?     // resolved | unresolvable | pending

    /// The lookup service's response, as the JSON text it arrived as.
    ///
    /// Untrusted, so capture stores it in the raw layer's payload and reads
    /// nothing back out of it. Canonical rows are built only from the fields
    /// above, which is where a caller puts what the user actually accepted —
    /// ADR 005: a lookup proposes, it never writes.
    public var lookupPayload: String?

    /// Packaging shape for the lot: 5 packs to a bag, 85 g to a pack. These
    /// are not a quantity. How much is on hand is only ever the ledger
    /// (ADR 003), which is why they are stored on the lot and not summed.
    public var unitsPerContainer: Int?
    public var sizePerUnit: Double?

    /// Where the lot is going: fridge, freezer or cupboard (ADR 012).
    ///
    /// The add form asks, with a recommendation preselected, and sends what
    /// the person settled on. Nil means nobody chose — the CLI, an older
    /// caller — and capture stores the recommendation for the product's
    /// class instead, so a lot written by this build is never without a
    /// place. Choosing the freezer also records the lot as frozen, because
    /// the place and the frozen state are one fact (see `Corrections`).
    public var storedIn: String?         // fridge | freezer | cupboard

    /// The food this is (ADR 013): what the "Counts as" row settled on.
    ///
    /// Used only when the capture creates a product — a product already on
    /// file keeps the ingredient it has, and changing that is the edit
    /// sheet's job, as with its unit (ADR 011). Nil means nobody chose, and
    /// capture applies the suggestion's default: an exact match if there is
    /// one, otherwise a new ingredient named after the cleaned-up product
    /// name. Never a partial match — see `IngredientSuggestion.maybe`.
    public var ingredient: IngredientRef?

    /// Every new parameter defaults to nil and sits after the old ones, so
    /// every call written before barcodes — or storage locations — existed
    /// compiles unchanged.
    public init(
        verbatim: String,
        name: String,
        brand: String? = nil,
        baseUnit: String? = nil,
        shelfLifeClass: String? = nil,
        quantity: Double? = nil,
        precision: String? = nil,
        expiresOn: String? = nil,
        expiryKind: String? = nil,
        expiryPrecision: String? = nil,
        containerType: String? = nil,
        deviceId: String = "cli",
        scannedBarcode: String? = nil,
        barcodeKey: String? = nil,
        lookupStatus: String? = nil,
        lookupPayload: String? = nil,
        unitsPerContainer: Int? = nil,
        sizePerUnit: Double? = nil,
        storedIn: String? = nil,
        ingredient: IngredientRef? = nil
    ) {
        self.verbatim = verbatim
        self.name = name
        self.brand = brand
        self.baseUnit = baseUnit
        self.shelfLifeClass = shelfLifeClass
        self.quantity = quantity
        self.precision = precision
        self.expiresOn = expiresOn
        self.expiryKind = expiryKind
        self.expiryPrecision = expiryPrecision
        self.containerType = containerType
        self.deviceId = deviceId
        self.scannedBarcode = scannedBarcode
        self.barcodeKey = barcodeKey
        self.lookupStatus = lookupStatus
        self.lookupPayload = lookupPayload
        self.unitsPerContainer = unitsPerContainer
        self.sizePerUnit = sizePerUnit
        self.storedIn = storedIn
        self.ingredient = ingredient
    }
}

public struct CaptureResult: Sendable {
    public let rawId: String
    public let productId: Int64
    public let lotId: Int64
    public let eventId: String
    public let reusedProduct: Bool
}

/// What the database already knows about a barcode, for filling in the
/// capture form before the user has typed anything.
///
/// Everything here is a suggestion for the form, not a decision. Capture
/// records whatever the request finally carries, never this.
public struct KnownProduct: Sendable {
    public let id: Int64
    public let name: String
    public let brand: String?
    public let baseUnit: String?
    public let shelfLifeClass: String?
    /// From the most recently acquired lot of this product, and nil when that
    /// lot did not record its packaging — never a guess from somewhere else.
    public let lastSizePerUnit: Double?
    public let lastUnitsPerContainer: Int?
    /// What it counts as (ADR 013). Shown on a repeat scan, never changed by
    /// one — that is the item page's job.
    public let ingredientName: String?

    /// Public for the same reason as ExpiryItem's: a memberwise initialiser is
    /// internal however public the properties are, and the app's tests need to
    /// build one without a database behind it.
    public init(
        id: Int64, name: String, brand: String?, baseUnit: String?,
        shelfLifeClass: String?, lastSizePerUnit: Double?, lastUnitsPerContainer: Int?,
        ingredientName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.baseUnit = baseUnit
        self.shelfLifeClass = shelfLifeClass
        self.lastSizePerUnit = lastSizePerUnit
        self.lastUnitsPerContainer = lastUnitsPerContainer
        self.ingredientName = ingredientName
    }
}

/// The write path: untrusted input in, canonical rows out.
public struct Capture {
    private let db: Database

    public init(db: Database) { self.db = db }

    /// The lookup outcomes a caller may report. 'not_applicable' is missing on
    /// purpose: it is what capture records when there is no barcode at all,
    /// and is not something a caller holding a barcode can honestly claim.
    static let lookupStatuses: Set<String> = ["resolved", "unresolvable", "pending"]

    /// Equatable so a check can say WHICH refusal it expected, not merely
    /// that something threw — a test that passes on the wrong error is
    /// checking nothing. Swift writes the == itself, associated value included.
    public enum Invalid: Error, Equatable, CustomStringConvertible {
        case quantityWithoutUnit
        case expiryWithoutKind
        case lookupWithoutBarcode
        case unknownLookupStatus(String)
        case lookupPayloadNotJSON
        case unknownLocation(String)

        public var description: String {
            switch self {
            case .quantityWithoutUnit:
                return "a quantity needs a base unit — 500 of what?"
            case .expiryWithoutKind:
                return "a date needs its kind (use_by / best_before / sell_by): " +
                       "a safety date and a quality date imply opposite behaviour"
            case .lookupWithoutBarcode:
                return "a barcode key, lookup status or lookup payload needs the " +
                       "scanned barcode it came from — the raw record has to keep " +
                       "the code that was actually read"
            case .unknownLookupStatus(let status):
                return "'\(status)' is not a lookup status: expected resolved, " +
                       "unresolvable or pending"
            case .lookupPayloadNotJSON:
                return "the lookup payload is not valid JSON — pass the response " +
                       "exactly as it arrived, or leave it out"
            case .unknownLocation(let value):
                return "'\(value)' is not a place food is kept: expected fridge, " +
                       "freezer or cupboard"
            }
        }
    }

    /// Records a capture and normalises it, all or nothing.
    ///
    /// The order matters and mirrors the architecture: the untrusted row lands
    /// first and is never edited afterwards, then normalisation derives the
    /// canonical rows, then the raw row is stamped with what it became.
    @discardableResult
    public func record(_ request: CaptureRequest) throws -> CaptureResult {
        // Fail before writing anything, not halfway through.
        if request.quantity != nil && request.baseUnit == nil {
            throw Invalid.quantityWithoutUnit
        }
        if request.expiresOn != nil && request.expiryKind == nil {
            throw Invalid.expiryWithoutKind
        }
        // Anything about a lookup needs the code that was looked up. The
        // schema already refuses a lookup status other than 'not_applicable'
        // on a row with no barcode; checking here as well turns a constraint
        // failure into a sentence somebody can act on. A key or a payload on
        // its own would be worse than refused — it would be silently stored,
        // linking a barcode to a product with no record of anyone scanning it.
        if request.scannedBarcode == nil
            && (request.lookupStatus != nil || request.barcodeKey != nil
                || request.lookupPayload != nil) {
            throw Invalid.lookupWithoutBarcode
        }
        if let status = request.lookupStatus, !Self.lookupStatuses.contains(status) {
            throw Invalid.unknownLookupStatus(status)
        }
        // Asked of SQLite rather than Foundation, so the parser that approves
        // the text is the same one that will read it inside the insert.
        if let payload = request.lookupPayload {
            let valid = try db.query("SELECT json_valid(?) AS ok", [.text(payload)])
                .first?.int("ok") == 1
            if !valid { throw Invalid.lookupPayloadNotJSON }
        }
        // The schema's CHECK would refuse it too, but halfway through the
        // transaction and in SQLite's words rather than ours.
        if let place = request.storedIn, StorageLocation(rawValue: place) == nil {
            throw Invalid.unknownLocation(place)
        }

        let now = Timestamp.instant()
        let today = Timestamp.day()
        let rawId = UUIDv7.generate()
        let eventId = UUIDv7.generate()

        // What the raw row says about the lookup. A barcode with no status
        // given is 'pending', not 'resolved' or 'unresolvable': nobody has
        // looked it up yet, and the honest record of that is the work queue
        // the partial index ix_raw_pending_lookup exists to serve.
        let hasBarcode = request.scannedBarcode != nil
        let lookupStatus = request.lookupStatus ?? (hasBarcode ? "pending" : "not_applicable")
        let lookedUp = lookupStatus == "resolved" || lookupStatus == "unresolvable"

        return try db.transaction {
            // 1. The untrusted row. Everything the user typed or scanned,
            //    unmodified. A BEFORE UPDATE trigger in the schema will refuse
            //    any later attempt to change these fields.
            //
            //    `payload` used to be hard-coded to {"entered_via":"cli"},
            //    which mislabelled every capture made on the phone. It now
            //    names the device that sent it, plus the lookup response.
            //    json() rather than a plain bound string, so the response is
            //    stored AS JSON — $.lookup.status is then a path a query can
            //    follow, instead of characters inside a quoted string.
            //    json(NULL) is NULL, which json_object writes as null.
            try db.run("""
                INSERT INTO raw_capture
                    (id, captured_at, device_id, source, barcode, verbatim, payload,
                     lookup_status, lookup_at)
                VALUES (?, ?, ?, ?, ?, ?,
                        json_object('entered_via', ?, 'lookup', json(?)),
                        ?, ?)
                """,
                [
                    .text(rawId),
                    .text(now),
                    .text(request.deviceId),
                    .text(hasBarcode ? "barcode" : "manual"),
                    request.scannedBarcode.map { SQLValue.text($0) } ?? .null,
                    .text(request.verbatim),
                    .text(request.deviceId),
                    request.lookupPayload.map { SQLValue.text($0) } ?? .null,
                    .text(lookupStatus),
                    // Only an attempt that came back with an answer has a
                    // time. A pending scan has not been looked up at all.
                    lookedUp ? .text(now) : .null,
                ]
            )

            // 2. Normalisation — find the product, or create it.
            //
            //    A barcode outranks a typed name. The code identifies one
            //    product exactly; a name is whatever somebody typed in a
            //    kitchen, and "Clover honey" today is "honey" next month. So
            //    a rescan reuses the product its barcode already points at,
            //    whatever name came with it. Nothing typed is lost by this:
            //    the new wording is kept in raw_capture.verbatim, and the
            //    product's name is left as it was rather than overwritten.
            //
            //    Only if the barcode is unknown does the old rule apply —
            //    same name and brand means the same product — and only if
            //    that fails too is a new product created.
            var foundId: Int64?
            if let key = request.barcodeKey {
                foundId = try db.query(
                    "SELECT product_id FROM product_barcode WHERE barcode = ?",
                    [.text(key)]
                ).first?.int("product_id")
            }
            //    "Same name" means what NameKey says it means (ADR 013), so
            //    "honey" typed today finds the "Honey" captured last month,
            //    and the edit screen's clash check agrees with this lookup.
            //    The product side is keyed by calling name_key() here, which
            //    scans the table: products have no stored key, and a few
            //    hundred rows do not justify one more column to keep in step
            //    on every rename. Oldest first if spelling once made two.
            if foundId == nil {
                foundId = try db.query("""
                    SELECT id FROM product
                     WHERE name_key(canonical_name) = ?
                       AND name_key(COALESCE(brand, '')) = ?
                     ORDER BY id
                     LIMIT 1
                    """,
                    [.text(NameKey.normalize(request.name)),
                     .text(NameKey.normalize(request.brand ?? ""))]
                ).first?.int("id")
            }

            let productId: Int64
            let reused: Bool
            if let found = foundId {
                productId = found
                reused = true

                // Reusing a product leaves it as it stands — with one
                // exception. A fact it never had can be filled in from this
                // capture: the Lipton box bought again by somebody who now
                // knows it holds tea bags. Only ever from unknown. A unit or
                // class already set is the product's, and a capture that
                // disagrees with it is a typing slip as often as it is a
                // correction, so changing one is the edit screen's job,
                // where it is deliberate (ADR 011).
                //
                // COALESCE keeps whatever is already there, which makes each
                // line a no-op on a product that has the fact. Same
                // transaction as the rest, so a capture that fails later
                // does not leave the product half-improved.
                if request.baseUnit != nil || request.shelfLifeClass != nil {
                    try db.run("""
                        UPDATE product
                           SET base_unit        = COALESCE(base_unit, ?),
                               shelf_life_class = COALESCE(shelf_life_class, ?)
                         WHERE id = ?
                        """,
                        [
                            request.baseUnit.map { SQLValue.text($0) } ?? .null,
                            request.shelfLifeClass.map { SQLValue.text($0) } ?? .null,
                            .int(found),
                        ]
                    )
                    try db.refreshProductReview(found)
                }
            } else {
                // needs_review is set when the unit or the class is unknown:
                // the row is usable, and it is also visibly incomplete.
                let incomplete = request.baseUnit == nil || request.shelfLifeClass == nil

                // Its food first, in this same transaction, so a capture
                // that fails later leaves no ingredient behind either.
                let ingredients = Ingredients(db: db)
                let ref = try request.ingredient ?? ingredients.suggest(
                    name: request.name, brands: [request.brand].compactMap { $0 }
                ).defaultRef
                let ingredientId = try ingredients.resolve(
                    Self.usable(ref, fallback: request.name), defaultUnit: request.baseUnit)

                productId = try db.run("""
                    INSERT INTO product
                        (canonical_name, brand, base_unit, shelf_life_class, needs_review,
                         ingredient_id)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .text(request.name),
                        request.brand.map { SQLValue.text($0) } ?? .null,
                        request.baseUnit.map { SQLValue.text($0) } ?? .null,
                        request.shelfLifeClass.map { SQLValue.text($0) } ?? .null,
                        .int(incomplete ? 1 : 0),
                        .int(ingredientId),
                    ]
                )
                reused = false
            }

            // Teach the database the barcode, so the next scan is found by it.
            // OR IGNORE covers the one case where the row already exists:
            // the key is what found this product just above, so it already
            // points here. A product may collect several barcodes — the same
            // honey in two bottle sizes — but a barcode names one product.
            if let key = request.barcodeKey {
                try db.run(
                    "INSERT OR IGNORE INTO product_barcode (barcode, product_id) VALUES (?, ?)",
                    [.text(key), .int(productId)]
                )
            }

            // Where it is going (ADR 012). The person's choice if there was
            // one; otherwise what the add form would have recommended. The
            // class is read back from the product rather than taken from the
            // request, because a reused product keeps its own class — the
            // lot will be judged by the class it actually has. A new lot is
            // sealed and not frozen, so those go in as false.
            let place: StorageLocation
            if let chosen = request.storedIn.flatMap(StorageLocation.init(rawValue:)) {
                place = chosen
            } else {
                let shelfLifeClass = try db.query(
                    "SELECT shelf_life_class FROM product WHERE id = ?", [.int(productId)]
                ).first?.string("shelf_life_class")
                place = LocationRecommendation.recommended(
                    shelfLifeClass: shelfLifeClass, isOpened: false, isFrozen: false
                ).location
            }

            // 3. The lot. Note what is absent: no quantity column. Quantity is
            //    the sum of the ledger (ADR 003), so it cannot be written here
            //    even by accident. Packaging shape is not quantity, so it is.
            //
            //    is_frozen follows the place. Food put straight into the
            //    freezer is frozen from the day it was bought, and its date
            //    is worked out from the frozen shelf life — a lot in the
            //    freezer with a fridge's three days would be the wrong date.
            let lotId = try db.run("""
                INSERT INTO lot
                    (product_id, acquired_on, expires_on, expiry_kind,
                     expires_on_precision, is_opened, is_frozen, container_type,
                     units_per_container, size_per_unit, needs_review, stored_in)
                VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .int(productId),
                    .text(today),
                    request.expiresOn.map { SQLValue.text($0) } ?? .null,
                    request.expiryKind.map { SQLValue.text($0) } ?? .null,
                    request.expiresOn == nil
                        ? .null
                        : .text(request.expiryPrecision ?? "day"),
                    .int(place == .freezer ? 1 : 0),
                    request.containerType.map { SQLValue.text($0) } ?? .null,
                    request.unitsPerContainer.map { SQLValue.int(Int64($0)) } ?? .null,
                    request.sizePerUnit.map { SQLValue.double($0) } ?? .null,
                    .int(request.quantity == nil ? 1 : 0),
                    .text(place.rawValue),
                ]
            )

            // 4. The opening entry in the ledger. A NULL delta is legal and
            //    means the amount is unknown; precision travels with it, since
            //    precision describes a number and there may not be one.
            try db.run("""
                INSERT INTO pantry_event
                    (id, lot_id, product_id, delta_base_unit, reason,
                     qty_precision, occurred_at, device_id)
                VALUES (?, ?, ?, ?, 'CAPTURE', ?, ?, ?)
                """,
                [
                    .text(eventId),
                    .int(lotId),
                    .int(productId),
                    request.quantity.map { SQLValue.double($0) } ?? .null,
                    request.quantity == nil
                        ? .null
                        : .text(request.precision ?? "estimated"),
                    .text(now),
                    .text(request.deviceId),
                ]
            )

            // 5. Stamp the raw row with what it became. This is an UPDATE, and
            //    it is allowed: it records what the system DID with the
            //    capture, not what was captured.
            try db.run("""
                UPDATE raw_capture
                   SET product_id = ?, lot_id = ?, normalised_at = ?
                 WHERE id = ?
                """,
                [.int(productId), .int(lotId), .text(now), .text(rawId)]
            )

            return CaptureResult(
                rawId: rawId,
                productId: productId,
                lotId: lotId,
                eventId: eventId,
                reusedProduct: reused
            )
        }
    }
}

extension Capture {

    /// The product a barcode has been seen on before, or nil if it never has.
    ///
    /// Purely local, so it answers in a basement with no signal (ADR 005): a
    /// second jar of the same honey should not need the network to be
    /// recognised. The packaging comes from the most recently acquired lot —
    /// ties on the date broken by insertion order — because the last bag you
    /// bought is the best guess at the one in your hand. Both lot columns
    /// come from that one lot, so a size is never paired with a count from a
    /// different purchase.
    /// A reference that can actually be resolved. A suggestion made from a
    /// name that cleans to nothing ("1kg") has no food name to offer, so the
    /// product's own name stands in — an ingredient called "1kg" is better
    /// than a capture that fails.
    static func usable(_ ref: IngredientRef, fallback: String) -> IngredientRef {
        if case .named(let name) = ref,
           NameKey.normalize(name).isEmpty {
            return .named(fallback)
        }
        return ref
    }

    public func knownProduct(barcodeKey: String) throws -> KnownProduct? {
        // LEFT JOIN, so a product with no lots at all still comes back, with
        // its packaging unknown rather than the product missing.
        let row = try db.query("""
            SELECT p.id, p.canonical_name, p.brand, p.base_unit, p.shelf_life_class,
                   l.size_per_unit, l.units_per_container, i.name AS ingredient
              FROM product_barcode b
              JOIN product p ON p.id = b.product_id
              LEFT JOIN ingredient i ON i.id = p.ingredient_id
              LEFT JOIN lot l ON l.id = (
                    SELECT id FROM lot
                     WHERE product_id = p.id
                     ORDER BY acquired_on DESC, id DESC
                     LIMIT 1)
             WHERE b.barcode = ?
            """,
            [.text(barcodeKey)]
        ).first

        guard let row, let id = row.int("id"), let name = row.string("canonical_name") else {
            return nil
        }
        return KnownProduct(
            id: id,
            name: name,
            brand: row.string("brand"),
            baseUnit: row.string("base_unit"),
            shelfLifeClass: row.string("shelf_life_class"),
            // size_per_unit has NUMERIC affinity, so SQLite hands a whole
            // number like 340 back as an integer. double() accepts both.
            lastSizePerUnit: row.double("size_per_unit"),
            lastUnitsPerContainer: row.int("units_per_container").map { Int($0) },
            ingredientName: row.string("ingredient")
        )
    }
}
