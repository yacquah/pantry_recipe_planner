import Foundation

/// One lot as the pantry screen needs to show it: what it is, how much is
/// left, how far through it you are, and whether any of that is guesswork.
///
/// Deliberately a superset of what one screen needs. Every field is something
/// the database already knows; the alternative is a view that queries three
/// times and stitches the answers together, which is where drift starts.
public struct InventoryItem: Sendable, Identifiable {
    public var id: Int64 { lotId }

    public let lotId: Int64
    public let productId: Int64
    public let name: String
    public let brand: String?
    public let baseUnit: String?

    /// What is left. **NULL means unknown, never zero** (rule 3). Basmati rice
    /// is the live case: a real bag with a real amount nobody wrote down.
    public let balance: Double?

    /// How many events counted toward that balance had no amount. Any number
    /// above zero means `balance` is a floor, not a total — an aggregate
    /// reports its own exclusions (rule 4).
    public let unknownEvents: Int

    /// Everything ever added to this lot, before anything was taken out —
    /// what it was captured with, or what moved into it when it was split off
    /// another lot. The denominator for "how far through it am I", and NULL
    /// for the same reason `balance` is.
    public let capturedTotal: Double?

    public let effectiveDate: String?
    public let expirySource: String?
    public let shelfLifeClass: String?

    /// The kind of date on the label — use_by, best_before or sell_by — or
    /// NULL when there is no label date. Carried on the row because a badge
    /// needs it: a past use-by and a past best-before are different news
    /// (ADR 001), and the list should not need a second read to tell them
    /// apart.
    public let expiryKind: String?

    /// Where the lot is kept: fridge, freezer or cupboard (ADR 012). NULL
    /// only for a lot written by a build older than migration 006 — read it
    /// as "not recorded", never as the cupboard. `location` is the typed
    /// form.
    public let storedIn: String?

    /// Optional booleans, because the schema's are: NULL is "nobody said",
    /// which is not the same claim as "no" (seed row 11 might have been
    /// fresh or frozen, and for a while nobody knew).
    public let isOpened: Bool?
    public let isFrozen: Bool?

    /// `storedIn` as a place, or nil when none is recorded.
    public var location: StorageLocation? {
        storedIn.flatMap(StorageLocation.init(rawValue:))
    }

    /// Public so the app's tests and previews can build an item without a
    /// database, as with ExpiryItem. The four newest fields default to nil
    /// and sit last, so a call written before they existed still compiles.
    public init(
        lotId: Int64, productId: Int64, name: String, brand: String?, baseUnit: String?,
        balance: Double?, unknownEvents: Int, capturedTotal: Double?,
        effectiveDate: String?, expirySource: String?, shelfLifeClass: String?,
        expiryKind: String? = nil, storedIn: String? = nil,
        isOpened: Bool? = nil, isFrozen: Bool? = nil
    ) {
        self.lotId = lotId
        self.productId = productId
        self.name = name
        self.brand = brand
        self.baseUnit = baseUnit
        self.balance = balance
        self.unknownEvents = unknownEvents
        self.capturedTotal = capturedTotal
        self.effectiveDate = effectiveDate
        self.expirySource = expirySource
        self.shelfLifeClass = shelfLifeClass
        self.expiryKind = expiryKind
        self.storedIn = storedIn
        self.isOpened = isOpened
        self.isFrozen = isFrozen
    }

    /// How much of the lot is left, 0...1, or NULL when either end of the
    /// division is unknown.
    ///
    /// Not clamped upward by accident: a recount can legitimately observe more
    /// than was captured — you find the second bag at the back of the cupboard
    /// — and reporting 1.0 there would hide a real discrepancy the ledger went
    /// to some trouble to keep.
    public var remainingFraction: Double? {
        guard let balance, let capturedTotal, capturedTotal > 0 else { return nil }
        return balance / capturedTotal
    }

    /// Something about this lot cannot be stated, and a person could fix it.
    ///
    /// This is the "resolution task" ADR 001 separates from an alert: nothing
    /// here is urgent, but each one is a question the app cannot answer about
    /// food that is sitting in the kitchen right now.
    ///
    /// An unknown class counts even when a label date makes the expiry
    /// answerable. The date says when; the class says whether anybody gets
    /// told — `ExpiryItem.shouldPush` needs `perishable` or a use-by — so a
    /// chicken breast with a best-before and no class would sit in the
    /// fridge with its reminder silently off, flagged by nothing.
    public var needsAttention: Bool {
        balance == nil || unknownEvents > 0 || expirySource == "unknown" || baseUnit == nil
            || shelfLifeClass == nil
    }

    /// Why it needs attention, in the words a person would use. NULL when it
    /// does not.
    ///
    /// One reason, the first that applies, in the order a person would have
    /// to fix them: a quantity cannot be recorded without a unit, and a
    /// missing class is often the reason no date can be worked out, so it
    /// comes last and is only named when nothing above it explains more.
    public var attentionReason: String? {
        if baseUnit == nil            { return "no unit recorded" }
        if balance == nil             { return "quantity never recorded" }
        if unknownEvents > 0          { return "\(unknownEvents) change(s) with no amount" }
        if expirySource == "unknown"  { return "no date, and none can be worked out" }
        if shelfLifeClass == nil      { return "how it keeps isn't set" }
        return nil
    }
}

/// Everything known about one lot, for the screen that shows a single item.
///
/// The list row's facts plus the ones only that screen needs: the lot's own
/// columns, the product's barcodes, and every ledger entry that touched it.
/// The row is carried whole rather than copied field by field, so the two
/// screens read quantity and expiry from one definition and cannot disagree.
public struct LotDetail: Sendable, Identifiable {
    public var id: Int64 { item.lotId }

    public let item: InventoryItem

    public let acquiredOn: String
    /// Only a date somebody read off the label (ADR 001). What the app worked
    /// out is `item.effectiveDate`, with its provenance in `item.expirySource`.
    public let expiresOn: String?
    public let expiresOnPrecision: String?
    public let openedOn: String?

    // The lot's state lives on the row now, because the list needs it too —
    // a tile's badge reads the kind of date, a filter reads the place. These
    // read through to it rather than holding a second copy, so the page and
    // the list cannot disagree about whether a lot is opened.
    public var expiryKind: String? { item.expiryKind }
    public var isOpened: Bool? { item.isOpened }
    public var isFrozen: Bool? { item.isFrozen }
    public var storedIn: String? { item.storedIn }

    public let unitsPerContainer: Int?
    public let sizePerUnit: Double?

    /// Every barcode the product has been scanned under, as normalised keys.
    public let barcodes: [String]

    /// The lot's ledger, oldest first. Read-only by nature: ledger rows are
    /// never edited (ADR 003), so a screen can show them and nothing else.
    public let history: [LedgerEntry]
}

/// One row of a lot's ledger, as it was written.
public struct LedgerEntry: Sendable, Identifiable {
    public let id: String
    public let reason: String         // CAPTURE | COOK | CONSUME | WASTE | ADJUSTMENT | TRANSFER
    /// Signed, in the product's base unit. NULL means the amount is unknown.
    public let delta: Double?
    public let precision: String?
    public let wasteReason: String?
    /// What a recount saw. Its delta can be NULL — there was no known total
    /// to correct — so this is the number that says what happened.
    public let observedQty: Double?
    /// Set on a COOK, so the history can say what the food went into.
    public let recipeName: String?
    public let occurredAt: String
}

/// Everything in the kitchen, with quantities.
///
/// The expiry chain answers "what is about to go bad" and the matcher answers
/// "what can I cook". Neither answers "what is actually in here and how much",
/// which is the question a pantry screen opens with.
public struct Inventory {
    private let db: Database

    public init(db: Database) { self.db = db }

    /// Every lot that still exists, soonest-expiring first.
    ///
    /// Undated lots sort last rather than first: a known deadline outranks an
    /// unknown one, the same ordering FEFO uses when drawing from lots.
    public func all() throws -> [InventoryItem] {
        try db.query(Self.itemQuery
                     + "\n ORDER BY (x.effective_date IS NULL), x.effective_date, p.canonical_name"
        ).map(Self.item)
    }

    /// One row per lot, shared by the list and the single-item screen.
    ///
    /// captured_total counts a lot's CAPTURE and any TRANSFER *into* it. A
    /// lot split off another one (ADR 007) has no CAPTURE of its own — what
    /// it started with is what moved in — and without the transfer its bar
    /// would have nothing to measure against. Only the positive half counts:
    /// the lot that gave up the opened can did start with it, and handing it
    /// on is progress through that purchase, the same as eating it would be.
    private static let itemQuery = """
        SELECT b.lot_id, b.product_id, p.canonical_name, p.brand, p.base_unit,
               p.shelf_life_class, b.balance, b.unknown_events,
               x.effective_date, x.expiry_source, x.expiry_kind,
               l.stored_in, l.is_opened, l.is_frozen,
               (SELECT SUM(e.delta_base_unit)
                  FROM pantry_event e
                 WHERE e.lot_id = b.lot_id
                   AND (e.reason = 'CAPTURE'
                        OR (e.reason = 'TRANSFER' AND e.delta_base_unit > 0))
               ) AS captured_total
          FROM v_lot_balance b
          JOIN product p            ON p.id = b.product_id
          JOIN lot l                ON l.id = b.lot_id
          LEFT JOIN v_lot_expiry x  ON x.lot_id = b.lot_id
        """

    /// Everything about one lot, or nil if there is no such lot.
    ///
    /// Four small reads rather than one wide join: the barcodes and the
    /// history are lists, and joining lists onto a row multiplies it.
    public func detail(lotId: Int64) throws -> LotDetail? {
        guard let item = try db.query(Self.itemQuery + "\n WHERE b.lot_id = ?", [.int(lotId)])
            .first.map(Self.item) else { return nil }

        guard let lot = try db.query("""
            SELECT acquired_on, expires_on, expires_on_precision, opened_on,
                   units_per_container, size_per_unit
              FROM lot WHERE id = ?
            """, [.int(lotId)]).first else { return nil }

        let barcodes = try db.query(
            "SELECT barcode FROM product_barcode WHERE product_id = ? ORDER BY barcode",
            [.int(item.productId)]
        ).compactMap { $0.string("barcode") }

        // Ordered by when it happened, then by id: UUIDv7s sort by creation
        // time, so two entries in the same second still come out in the
        // order they were written.
        let history = try db.query("""
            SELECT e.id, e.reason, e.delta_base_unit, e.qty_precision, e.waste_reason,
                   e.observed_qty, e.occurred_at, r.name AS recipe_name
              FROM pantry_event e
              LEFT JOIN recipe r ON r.id = e.recipe_id
             WHERE e.lot_id = ?
             ORDER BY e.occurred_at, e.id
            """, [.int(lotId)]
        ).map { row in
            LedgerEntry(
                id: row.string("id") ?? "",
                reason: row.string("reason") ?? "?",
                delta: row.double("delta_base_unit"),
                precision: row.string("qty_precision"),
                wasteReason: row.string("waste_reason"),
                observedQty: row.double("observed_qty"),
                recipeName: row.string("recipe_name"),
                occurredAt: row.string("occurred_at") ?? ""
            )
        }

        return LotDetail(
            item: item,
            acquiredOn: lot.string("acquired_on") ?? "",
            expiresOn: lot.string("expires_on"),
            expiresOnPrecision: lot.string("expires_on_precision"),
            openedOn: lot.string("opened_on"),
            unitsPerContainer: lot.int("units_per_container").map { Int($0) },
            // NUMERIC affinity hands a whole number back as an integer;
            // double() accepts both.
            sizePerUnit: lot.double("size_per_unit"),
            barcodes: barcodes,
            history: history
        )
    }

    /// The lots with a question hanging over them, for the resolution list.
    ///
    /// Filtered in Swift rather than SQL on purpose: `needsAttention` is one
    /// rule with one definition, and duplicating it as a WHERE clause is how
    /// the list and the badge start disagreeing.
    public func needingAttention() throws -> [InventoryItem] {
        try all().filter(\.needsAttention)
    }

    /// Default threshold for "low": a third left.
    ///
    /// A heuristic, and openly one — like spec §5's lead time, it is a number
    /// to tune against a kitchen rather than a derived truth. The right answer
    /// would be a par level per product, which v1 does not ask anyone for.
    public static let lowThreshold = 0.35

    /// Lots that are genuinely running out.
    ///
    /// Takes a threshold rather than just the n lowest, because "the three
    /// emptiest things in a full cupboard" are not running low, and a screen
    /// that says they are is making a confident claim that is simply false.
    /// An empty result is the correct answer to a well-stocked kitchen.
    ///
    /// Lots whose remaining fraction cannot be computed are **excluded rather
    /// than sorted to one end** — a lot with an unknown quantity is not
    /// "full", and putting it anywhere on a scale of fullness would state
    /// something nobody knows. They appear under attention instead.
    public func runningLow(below threshold: Double = lowThreshold,
                           limit: Int = 5) throws -> [InventoryItem] {
        try all()
            .compactMap { item in item.remainingFraction.map { (item, $0) } }
            .filter { $0.1 < threshold }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    private static func item(_ row: Row) -> InventoryItem {
        InventoryItem(
            lotId: row.int("lot_id") ?? 0,
            productId: row.int("product_id") ?? 0,
            name: row.string("canonical_name") ?? "?",
            brand: row.string("brand"),
            baseUnit: row.string("base_unit"),
            balance: row.double("balance"),
            unknownEvents: Int(row.int("unknown_events") ?? 0),
            capturedTotal: row.double("captured_total"),
            effectiveDate: row.string("effective_date"),
            expirySource: row.string("expiry_source"),
            shelfLifeClass: row.string("shelf_life_class"),
            expiryKind: row.string("expiry_kind"),
            storedIn: row.string("stored_in"),
            // Not `== 1`, which would turn NULL into false — "nobody said"
            // into "no". map keeps the NULL a NULL.
            isOpened: row.int("is_opened").map { $0 != 0 },
            isFrozen: row.int("is_frozen").map { $0 != 0 }
        )
    }
}
