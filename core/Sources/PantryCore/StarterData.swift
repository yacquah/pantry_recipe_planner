import Foundation

/// The hand-collected starting inventory — eleven real items, captured from a
/// notebook on 2026-08-02.
///
/// Not test fixtures and not invented sample data: it is the actual pantry the
/// whole schema was designed against, including the rows that make it awkward
/// (a Lipton box nobody can identify, a bag of basmati whose size was never
/// recorded). Loading it gives a new database something true to show.
///
/// Bundled with the library for the same reason the migrations are: an app in
/// a sandbox cannot read the repository it was built from.
public enum StarterData {

    public enum Failure: Error, CustomStringConvertible {
        case notBundled
        case alreadyPopulated(products: Int)

        public var description: String {
            switch self {
            case .notBundled:
                return "starter inventory is missing from the package bundle"
            case .alreadyPopulated(let count):
                return "database already holds \(count) product(s) — refusing to import on top"
            }
        }
    }

    /// Imports the starter inventory into an empty database.
    ///
    /// Refuses if anything is already there. Importing on top would duplicate
    /// products and, worse, append a second set of CAPTURE events — silently
    /// doubling quantities in a ledger where the sums are the truth.
    public static func load(into db: Database, force: Bool = false) throws {
        if !force {
            let existing = try db.query("SELECT COUNT(*) AS n FROM product")
                .first?.int("n") ?? 0
            if existing > 0 {
                throw Failure.alreadyPopulated(products: Int(existing))
            }
        }

        // One transaction: eleven products, their lots, the opening ledger
        // entries, the raw captures and the recipes either all arrive or none
        // do. A half-imported pantry would be worse than an empty one.
        let sql = try script()
        try db.transaction {
            try db.executeScript(sql)
            try placeUnplacedLots(in: db)
        }
    }

    /// The starter file's SQL, as bundled.
    ///
    /// Internal rather than private so a test can load the file into a
    /// database from before migration 006 — the state the owner's phone was
    /// in — and check what the migration does to it.
    static func script() throws -> String {
        guard let url = Bundle.module.url(
            forResource: "starter_pantry", withExtension: "sql", subdirectory: "StarterData"
        ) else {
            throw Failure.notBundled
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Gives every imported lot the place capture would have recommended for
    /// it (ADR 012).
    ///
    /// The file itself says nothing about where anything is kept, and that is
    /// deliberate: the notebook it was transcribed from never recorded it,
    /// and the file describes the notebook. So the place is worked out here,
    /// by the same rule capture uses when nobody chooses, rather than written
    /// into the file as if somebody had. It also keeps the file loadable into
    /// a database from before migration 006, which the tests rely on.
    private static func placeUnplacedLots(in db: Database) throws {
        let lots = try db.query("""
            SELECT l.id, l.is_opened, l.is_frozen, p.shelf_life_class
              FROM lot l JOIN product p ON p.id = l.product_id
             WHERE l.stored_in IS NULL
            """)
        for lot in lots {
            guard let id = lot.int("id") else { continue }
            let place = LocationRecommendation.recommended(
                shelfLifeClass: lot.string("shelf_life_class"),
                isOpened: lot.int("is_opened") == 1,
                isFrozen: lot.int("is_frozen") == 1
            ).location
            try db.run("UPDATE lot SET stored_in = ? WHERE id = ?",
                       [.text(place.rawValue), .int(id)])
        }
    }
}
