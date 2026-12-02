import Foundation

/// Putting right what was recorded wrongly, as distinct from recording that
/// something happened.
///
/// That distinction is the whole design (ADR 011). "It's Clover, not Lipton",
/// "it keeps until opened", "the label actually says 3 May" are corrections:
/// the old value was simply wrong, nothing happened in the kitchen, and the
/// row is fixed where it stands. Food moving — eaten, binned, recounted — is
/// an event, appended to the ledger and never edited (ADR 003). Nothing in
/// here edits or deletes a ledger row.
///
/// Opening and freezing sit between the two. They change what a lot *is*
/// rather than how much of it there is, so a whole lot is updated in place.
/// But opening one can out of ten is food moving from one lot to another,
/// and that is written to the ledger as a pair of TRANSFER events (ADR 007).
public struct Corrections {
    private let db: Database

    public init(db: Database) { self.db = db }

    // The values the schema's CHECK constraints accept, checked here first so
    // a refusal is a sentence rather than "CHECK constraint failed".
    static let units: Set<String> = ["g", "ml", "count"]
    static let shelfLifeClasses: Set<String> = ["ambient_stable", "stable_until_opened", "perishable"]
    static let expiryKinds: Set<String> = ["use_by", "best_before", "sell_by"]
    static let datePrecisions: Set<String> = ["day", "month"]

    /// Equatable for the same reason as Capture.Invalid: a check should say
    /// WHICH refusal it expected, because one that passes on the wrong error
    /// is checking nothing.
    public enum Invalid: Error, Equatable, CustomStringConvertible {
        case noSuchProduct(Int64)
        case noSuchLot(Int64)
        case emptyName
        case nameTaken(existing: String)
        case unknownShelfLifeClass(String)
        case unknownUnit(String)
        case unitAlreadySet(current: String)
        case notADate(String)
        case unknownExpiryKind(String)
        case unknownDatePrecision(String)
        case quantityNotPositive
        case splitNeedsKnownBalance
        case alreadyOpened
        case alreadyFrozen
        case unknownLocation(String)

        public var description: String {
            switch self {
            case .noSuchProduct(let id):
                return "no product with id \(id)"
            case .noSuchLot(let id):
                return "no lot with id \(id)"
            case .emptyName:
                return "a product needs a name — it is the one thing nothing in " +
                       "the pantry can go without (ADR 002)"
            case .nameTaken(let existing):
                return "there is already a product called \(existing). Two products " +
                       "with the same name and brand would be one food counted " +
                       "twice, so choose another name or brand"
            case .unknownShelfLifeClass(let value):
                return "'\(value)' is not a shelf-life class: expected " +
                       "ambient_stable, stable_until_opened or perishable"
            case .unknownUnit(let value):
                return "'\(value)' is not a unit: expected g, ml or count"
            case .unitAlreadySet(let current):
                return "the unit is already \(current) and cannot be changed. " +
                       "Amounts in the ledger carry no unit of their own, so " +
                       "changing it would not convert anything — 500 g would " +
                       "simply become 500 ml"
            case .notADate(let text):
                return "'\(text)' is not a date on the calendar: expected YYYY-MM-DD"
            case .unknownExpiryKind(let value):
                return "'\(value)' is not a kind of date: expected use_by, " +
                       "best_before or sell_by"
            case .unknownDatePrecision(let value):
                return "'\(value)' is not a date precision: expected day or month"
            case .quantityNotPositive:
                return "the amount has to be more than nothing — leave it out " +
                       "to mean the whole lot"
            case .splitNeedsKnownBalance:
                return "how much is left isn't known, so there is no telling " +
                       "whether that is part of the lot or all of it. Mark the " +
                       "whole lot, or recount it first"
            case .alreadyOpened:
                return "it is already marked opened. Everything in a lot shares " +
                       "one open state (ADR 007), so there is no sealed part to " +
                       "split off"
            case .alreadyFrozen:
                return "it is already marked frozen. Everything in a lot shares " +
                       "one state (ADR 007), so there is no unfrozen part to " +
                       "split off"
            case .unknownLocation(let value):
                return "'\(value)' is not a place food is kept: expected fridge, " +
                       "freezer or cupboard"
            }
        }
    }

    // MARK: - The product

    /// Corrects what a product is: its name, its brand, how it keeps, and —
    /// once only — its unit.
    ///
    /// Every argument is the value the product should have afterwards, not a
    /// patch, and nil means unknown exactly as it does at capture. So a
    /// caller sends the whole product back, changed or not, and a class sent
    /// as nil really does go back to "not sure yet".
    ///
    /// Last write wins, and no history of the old values is kept. ADR 005
    /// calls identity edits cosmetic and recoverable, and they are: nothing
    /// derived from a name is stored anywhere else, and the words actually
    /// typed at capture are still in raw_capture.verbatim, which nothing here
    /// can reach.
    public func updateProduct(
        id: Int64, name: String, brand: String?, shelfLifeClass: String?, baseUnit: String?
    ) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty brand and no brand are one thing to uq_product_identity —
        // its brand_key is COALESCE(brand, '') — so they are stored as one
        // thing too, rather than two spellings of "none".
        let trimmedBrand = brand?.trimmingCharacters(in: .whitespacesAndNewlines)
        let brand = trimmedBrand?.isEmpty == false ? trimmedBrand : nil

        // Fail before writing anything, not halfway through.
        guard !name.isEmpty else { throw Invalid.emptyName }
        if let value = shelfLifeClass, !Self.shelfLifeClasses.contains(value) {
            throw Invalid.unknownShelfLifeClass(value)
        }
        if let value = baseUnit, !Self.units.contains(value) {
            throw Invalid.unknownUnit(value)
        }

        guard let current = try db.query(
            "SELECT base_unit FROM product WHERE id = ?", [.int(id)]
        ).first else {
            throw Invalid.noSuchProduct(id)
        }

        // The unit is the one fact that cannot be corrected once it is known.
        // pantry_event has no unit column: a delta is read in whatever unit
        // the product has at the moment it is read (001). Changing g to ml
        // would not convert a single number — it would relabel every amount
        // already in the ledger, silently. Going from unknown to known
        // relabels nothing that had a meaning: capture refuses an amount with
        // no unit, so a unitless product's ledger is unknowns.
        //
        // Sending nil for a unit that is set is refused too. Forgetting a unit
        // is a change like any other, and it would strand every amount
        // recorded under it.
        if let set = current.string("base_unit"), baseUnit != set {
            throw Invalid.unitAlreadySet(current: set)
        }

        // Asked first so the refusal can name the product in the way, rather
        // than surfacing as the unique index's own error.
        //
        // Stricter than the index, on purpose. uq_product_identity compares
        // exactly, so "indomie instant noodles" and "Indomie instant noodles"
        // are two products to it — and that is how a phone ended up holding
        // both, after a rename nobody meant as a second product. A person
        // reads those as one name, so the check does too: capitals and stray
        // spaces are ignored. (SQLite's lower() folds only A–Z; an accented
        // letter still has to match exactly. Good enough for a check whose
        // job is catching slips, with the index still behind it.)
        let clash = try db.query("""
            SELECT canonical_name, brand FROM product
             WHERE lower(trim(canonical_name)) = lower(?)
               AND lower(trim(COALESCE(brand, ''))) = lower(COALESCE(?, ''))
               AND id <> ?
            """,
            [.text(name), brand.map { SQLValue.text($0) } ?? .null, .int(id)]
        ).first
        if let clash {
            throw Invalid.nameTaken(existing: Self.describe(clash))
        }

        try db.transaction {
            try db.run("""
                UPDATE product
                   SET canonical_name = ?, brand = ?, shelf_life_class = ?, base_unit = ?
                 WHERE id = ?
                """,
                [
                    .text(name),
                    brand.map { SQLValue.text($0) } ?? .null,
                    shelfLifeClass.map { SQLValue.text($0) } ?? .null,
                    baseUnit.map { SQLValue.text($0) } ?? .null,
                    .int(id),
                ]
            )
            try db.refreshProductReview(id)
        }
    }

    /// Other products already using this name under a different brand, or
    /// none — described the same way a refusal would describe them.
    ///
    /// Not a clash: two brands of olive oil are two products, and the name is
    /// the same because the food is. But "Clover honey" with no brand beside
    /// "Clover Honey" by Good & Gather is far more often the same jar typed
    /// twice. So this is asked, not enforced — a screen uses it to say "there
    /// is already one of these; keep both?" before saving, and the person
    /// decides. Capitals and spaces are ignored, as in `updateProduct`.
    public func sameNameElsewhere(name: String, brand: String?, excluding id: Int64) throws -> [String] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let brand = brand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try db.query("""
            SELECT canonical_name, brand FROM product
             WHERE lower(trim(canonical_name)) = lower(?)
               AND lower(trim(COALESCE(brand, ''))) <> lower(?)
               AND id <> ?
             ORDER BY id
            """,
            [.text(name), .text(brand), .int(id)]
        ).map(Self.describe)
    }

    /// "'Honey' (Clover)", or "'Honey', with no brand" — enough to recognise
    /// the product that is in the way.
    private static func describe(_ row: Row) -> String {
        let name = "'\(row.string("canonical_name") ?? "?")'"
        guard let brand = row.string("brand") else { return name + ", with no brand" }
        return name + " (\(brand))"
    }

    // MARK: - The label date

    /// Records the date printed on the lot's label, replacing any there was.
    ///
    /// Only ever a date somebody read off the packaging. Estimates are worked
    /// out at read time by v_lot_expiry and never written here (ADR 001),
    /// which is why this takes a kind as well as a date: a use-by and a
    /// best-before imply opposite behaviour, and one without the other is the
    /// ambiguity the schema refuses to store.
    ///
    /// A month-precision date is passed already resolved to the boundary the
    /// schema describes — the last day of the month for a best-before, the
    /// first for a use-by — the same as at capture.
    public func setLabelDate(
        lotId: Int64, date: String, kind: String, precision: String = "day"
    ) throws {
        guard Self.expiryKinds.contains(kind) else { throw Invalid.unknownExpiryKind(kind) }
        guard Self.datePrecisions.contains(precision) else {
            throw Invalid.unknownDatePrecision(precision)
        }
        try requireDate(date)
        try requireLot(lotId)

        // One statement, so already all or nothing: SQLite runs every
        // statement inside a transaction of its own when none is open.
        try db.run("""
            UPDATE lot SET expires_on = ?, expiry_kind = ?, expires_on_precision = ?
             WHERE id = ?
            """,
            [.text(date), .text(kind), .text(precision), .int(lotId)]
        )
    }

    /// Takes the label date away: there was none, or it was misread.
    ///
    /// All three columns go together, because the schema allows a kind and a
    /// precision only beside a date. The lot falls back down ADR 001's chain
    /// to whatever can be worked out without one.
    public func clearLabelDate(lotId: Int64) throws {
        try requireLot(lotId)
        try db.run("""
            UPDATE lot SET expires_on = NULL, expiry_kind = NULL, expires_on_precision = NULL
             WHERE id = ?
            """,
            [.int(lotId)]
        )
    }

    // MARK: - Opening and freezing

    /// What a lot can be changed into. Thawing is not here on purpose: a
    /// thawed lot has its own short shelf life, and the shelf-life tables
    /// have no state to describe it yet.
    private enum NewState {
        case opened(on: String)
        case frozen
    }

    /// Records that the lot, or `quantity` of it, was opened on `day`.
    ///
    /// Without a quantity, or with one that covers everything left, the
    /// whole lot changes state. Less than that splits it (ADR 007): what was
    /// opened moves to a new lot that is opened, and the rest stays as it
    /// was. Returns the lot that is now opened — the same one, or the new one.
    @discardableResult
    public func markOpened(
        lotId: Int64, on day: String = Timestamp.day(),
        quantity: Double? = nil, deviceId: String = "cli"
    ) throws -> Int64 {
        try requireDate(day)
        return try change(lotId: lotId, to: .opened(on: day), quantity: quantity, deviceId: deviceId)
    }

    /// Records that the lot, or `quantity` of it, went into the freezer.
    /// Splits exactly as `markOpened` does, and returns the lot now frozen —
    /// which is now also kept in the freezer (ADR 012).
    @discardableResult
    public func markFrozen(
        lotId: Int64, quantity: Double? = nil, deviceId: String = "cli"
    ) throws -> Int64 {
        try change(lotId: lotId, to: .frozen, quantity: quantity, deviceId: deviceId)
    }

    /// Undoes "opened" that was tapped by mistake, for the whole lot.
    ///
    /// Sets the lot sealed rather than back to unknown: the person has just
    /// said it is not open, which is a fact, not an absence of one. A lot
    /// that was split off stays its own lot — joining it back up would be
    /// another transfer, and a sealed lot beside a sealed lot is harmless.
    public func clearOpened(lotId: Int64) throws {
        try requireLot(lotId)
        try db.run("UPDATE lot SET is_opened = 0, opened_on = NULL WHERE id = ?", [.int(lotId)])
    }

    /// Undoes "frozen" that was tapped by mistake, for the whole lot.
    ///
    /// The lot also leaves the freezer, since a lot that is not frozen
    /// cannot be in it (see `setStoredIn`). It goes where it would be
    /// recommended now — an opened jar that keeps until opened to the fridge,
    /// a sealed one to the cupboard — because where it was before it was
    /// frozen was never recorded, and inventing that would be a guess.
    public func clearFrozen(lotId: Int64) throws {
        guard let lot = try db.query("""
            SELECT l.is_opened, p.shelf_life_class
              FROM lot l JOIN product p ON p.id = l.product_id
             WHERE l.id = ?
            """, [.int(lotId)]
        ).first else {
            throw Invalid.noSuchLot(lotId)
        }
        let place = LocationRecommendation.recommended(
            shelfLifeClass: lot.string("shelf_life_class"),
            isOpened: lot.int("is_opened") == 1,
            isFrozen: false
        ).location
        try db.run("UPDATE lot SET is_frozen = 0, stored_in = ? WHERE id = ?",
                   [.text(place.rawValue), .int(lotId)])
    }

    // MARK: - Where it is kept

    /// Records that the whole lot is now kept in `location` (ADR 012).
    ///
    /// A correction rather than an event: nothing about how much food there
    /// is changes, so nothing is written to the ledger. Moving part of a lot
    /// is not offered — a lot is one place, the same way it is one open
    /// state (ADR 007), and "two of the ten cans are in the fridge" would
    /// need a split this does not make.
    ///
    /// The freezer is the one place that is also a state. Freezing changes
    /// how long food keeps (ADR 001), so moving a lot into the freezer marks
    /// it frozen, and moving it anywhere else marks it not frozen: a lot can
    /// never be "in the freezer" while its date is worked out as if it were
    /// in the fridge, or the reverse. Thawed food has its own, shorter shelf
    /// life, and there is still no state for it (ADR 011) — so a lot taken
    /// out of the freezer is simply not frozen again, and dated as such.
    ///
    /// The person has just said where the lot is, so an is_frozen that was
    /// NULL ("nobody said") becomes a known 0 or 1 here, the same way
    /// undoing "opened" records sealed rather than unknown.
    public func setStoredIn(lotId: Int64, location: String) throws {
        guard let place = StorageLocation(rawValue: location) else {
            throw Invalid.unknownLocation(location)
        }
        try requireLot(lotId)
        // One statement, so the place and the frozen flag change together or
        // not at all.
        try db.run("UPDATE lot SET stored_in = ?, is_frozen = ? WHERE id = ?",
                   [.text(place.rawValue), .int(place == .freezer ? 1 : 0), .int(lotId)])
    }

    private func change(
        lotId: Int64, to state: NewState, quantity: Double?, deviceId: String
    ) throws -> Int64 {
        if let quantity, quantity <= 0 { throw Invalid.quantityNotPositive }

        guard let lot = try db.query("""
            SELECT l.product_id, l.is_opened, l.is_frozen, p.base_unit, p.shelf_life_class,
                   b.balance, b.unknown_events
              FROM lot l
              JOIN product p       ON p.id = l.product_id
              JOIN v_lot_balance b ON b.lot_id = l.id
             WHERE l.id = ?
            """, [.int(lotId)]
        ).first, let productId = lot.int("product_id") else {
            throw Invalid.noSuchLot(lotId)
        }

        // Part of a lot needs a lot whose total is known. A balance with
        // unknown changes in it is a guess, and "is 1 can all of it or part
        // of it?" cannot be answered against a guess — so it is treated as
        // unknown here, and only the whole lot can change.
        let balance = lot.int("unknown_events") == 0 ? lot.double("balance") : nil
        guard let quantity else {
            try apply(state, to: lotId)
            return lotId
        }
        guard let balance else { throw Invalid.splitNeedsKnownBalance }
        if quantity >= balance {
            try apply(state, to: lotId)
            return lotId
        }

        switch state {
        case .opened: if lot.int("is_opened") == 1 { throw Invalid.alreadyOpened }
        case .frozen: if lot.int("is_frozen") == 1 { throw Invalid.alreadyFrozen }
        }

        // Counting is exact; a share of a bag is an estimate. The same rule
        // Consumption uses for a recipe's amounts.
        let precision = lot.string("base_unit") == "count" ? "measured" : "estimated"
        // One instant for both halves, so the pair reads as the single
        // movement it is.
        let now = Timestamp.instant()

        // Four writes, all or none. A new lot with no transfer into it would
        // hold nothing; a transfer out with no new lot would be food that
        // vanished — and both would be lies the ledger then sums forever.
        return try db.transaction {
            // The new lot is a copy of the old one: the same purchase, the
            // same label, the same packaging, the same place. Only its state
            // differs, and that is applied below by exactly the statement
            // that changes a whole lot, so the two paths cannot disagree
            // about what "opened" means. Notes stay with the original, and
            // needs_review starts clear, because this lot's amount is known
            // by construction: the transfer below states it.
            let newLot = try db.run("""
                INSERT INTO lot
                    (product_id, acquired_on, expires_on, expiry_kind, expires_on_precision,
                     is_opened, opened_on, is_frozen, container_type, units_per_container,
                     size_per_unit, measured_piece_weight_g, stored_in)
                SELECT product_id, acquired_on, expires_on, expiry_kind, expires_on_precision,
                       is_opened, opened_on, is_frozen, container_type, units_per_container,
                       size_per_unit, measured_piece_weight_g, stored_in
                  FROM lot WHERE id = ?
                """,
                [.int(lotId)]
            )
            try apply(state, to: newLot)

            // Where the part split off goes (ADR 012). Frozen, it went into
            // the freezer — `apply` has already moved it there. Opened, a
            // jar that keeps until opened has stopped keeping in the
            // cupboard, so it goes in the fridge; that is the one case where
            // opening something changes where it belongs. Anything else
            // stays where the rest of the lot is. A frozen lot opened stays
            // in the freezer: the place can never disagree with the state.
            //
            // Only the new lot moves. Opening a whole lot leaves it where the
            // person put it, because they chose that place and have not said
            // it changed; a lot split off has no place of its own until now.
            if case .opened = state,
               lot.int("is_frozen") != 1,
               lot.string("shelf_life_class") == "stable_until_opened" {
                try db.run("UPDATE lot SET stored_in = ? WHERE id = ?",
                           [.text(StorageLocation.fridge.rawValue), .int(newLot)])
            }

            // The pair sums to zero, so the food in the house is unchanged,
            // and each lot's balance is still nothing but the sum of its own
            // events (ADR 003). The composite foreign key on pantry_event
            // checks that both lots belong to the same product.
            for (side, delta) in [(lotId, -quantity), (newLot, quantity)] {
                try db.run("""
                    INSERT INTO pantry_event
                        (id, lot_id, product_id, delta_base_unit, reason,
                         qty_precision, occurred_at, device_id)
                    VALUES (?, ?, ?, ?, 'TRANSFER', ?, ?, ?)
                    """,
                    [
                        .text(UUIDv7.generate()),
                        .int(side),
                        .int(productId),
                        .double(delta),
                        .text(precision),
                        .text(now),
                        .text(deviceId),
                    ]
                )
            }
            return newLot
        }
    }

    /// The state change itself, for a whole lot or for a new one split off.
    ///
    /// Opening leaves the frozen flag alone and freezing leaves the open one
    /// alone. A frozen bag that is opened is still frozen, and v_lot_expiry's
    /// order — frozen before opened — already says which of the two governs.
    ///
    /// Freezing also puts the lot in the freezer, in the same statement, for
    /// the reason `setStoredIn` gives: the place and the frozen state are one
    /// fact and are never written apart.
    private func apply(_ state: NewState, to lotId: Int64) throws {
        switch state {
        case .opened(let day):
            try db.run("UPDATE lot SET is_opened = 1, opened_on = ? WHERE id = ?",
                       [.text(day), .int(lotId)])
        case .frozen:
            try db.run("UPDATE lot SET is_frozen = 1, stored_in = ? WHERE id = ?",
                       [.text(StorageLocation.freezer.rawValue), .int(lotId)])
        }
    }

    // MARK: - Checks

    private func requireLot(_ id: Int64) throws {
        guard try db.query("SELECT id FROM lot WHERE id = ?", [.int(id)]).first != nil else {
            throw Invalid.noSuchLot(id)
        }
    }

    /// Asked of SQLite rather than Foundation, so the calendar that approves
    /// a date is the one v_lot_expiry will do its arithmetic with.
    ///
    /// date() returns NULL for text it cannot read, and rolls an impossible
    /// day over into the next month — '2026-02-30' comes back as
    /// '2026-03-02'. So a date is real exactly when it survives the round
    /// trip unchanged, and that one comparison checks both the shape and the
    /// calendar.
    private func requireDate(_ text: String) throws {
        let real = try db.query("SELECT date(?) IS ? AS ok", [.text(text), .text(text)])
            .first?.int("ok") == 1
        if !real { throw Invalid.notADate(text) }
    }
}

extension Database {

    /// Recomputes a product's needs_review flag from what it now knows.
    ///
    /// The flag means the unit or the class is unknown (ADR 002) — the row is
    /// usable, and visibly incomplete. One definition, used by every path
    /// that can fill one of them in, so a product that has been completed
    /// cannot go on claiming it needs review.
    func refreshProductReview(_ productId: Int64) throws {
        try run("""
            UPDATE product
               SET needs_review = (base_unit IS NULL OR shelf_life_class IS NULL)
             WHERE id = ?
            """,
            [.int(productId)]
        )
    }
}
