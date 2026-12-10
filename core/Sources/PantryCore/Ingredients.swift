import Foundation

/// A food, as recipes and the "Counts as" row see it (ADR 013).
public struct IngredientChoice: Sendable, Equatable, Hashable, Identifiable {
    public let id: Int64
    public let name: String
    /// `NameKey.normalize(name)`, as stored.
    public let nameKey: String
    /// The unit a new recipe line should start in.
    public let defaultUnit: String?
    /// Whether any product of it has something left (or an amount nobody
    /// knows — unknown is not empty). Sorts the picker; decides nothing.
    public let inStock: Bool

    public init(id: Int64, name: String, nameKey: String? = nil,
                defaultUnit: String? = nil, inStock: Bool = false) {
        self.id = id
        self.name = name
        self.nameKey = nameKey ?? NameKey.normalize(name)
        self.defaultUnit = defaultUnit
        self.inStock = inStock
    }
}

/// Which ingredient a product or recipe line should point at: one that
/// exists, or a name to find-or-create.
public enum IngredientRef: Sendable, Equatable, Hashable {
    case existing(Int64)
    /// Found by key if the food is already known — typing "basmati rice"
    /// again reuses "Basmati rice" rather than making a second one.
    case named(String)
}

/// What the "Counts as" row should start with for a new product.
public enum IngredientSuggestion: Sendable, Equatable {
    /// The whole food name matches an ingredient you have: fill it in.
    case match(IngredientChoice)
    /// Only the end of the name matches: "Tilda Pure Basmati Rice" ends in
    /// "Basmati rice". Offered for a tap, **never applied on its own** —
    /// "Coconut Milk" ends in "Milk" too, and counting coconut milk as dairy
    /// milk would have cooking take from the wrong pack (ADR 013).
    case maybe(IngredientChoice, newName: String)
    /// Nothing matches: a new ingredient with this name.
    case new(String)

    /// What a capture records if nobody touches the row.
    public var defaultRef: IngredientRef {
        switch self {
        case .match(let choice):        .existing(choice.id)
        case .maybe(_, let newName):    .named(newName)
        case .new(let name):            .named(name)
        }
    }
}

public struct Ingredients {
    private let db: Database

    public init(db: Database) { self.db = db }

    public enum Invalid: Error, Equatable, CustomStringConvertible {
        case emptyName
        case nameTaken(existing: String)
        case noSuchIngredient(Int64)
        case noSuchProduct(Int64)

        public var description: String {
            switch self {
            case .emptyName:
                return "an ingredient needs a name"
            case .nameTaken(let existing):
                return "there is already an ingredient called '\(existing)'. " +
                       "Pick that one instead, or choose another name"
            case .noSuchIngredient(let id):
                return "no ingredient with id \(id)"
            case .noSuchProduct(let id):
                return "no product with id \(id)"
            }
        }
    }

    // MARK: - Suggesting, as a pure function

    /// The "Counts as" starting point for a product called `name`.
    ///
    /// The name is cleaned first — pack size off the end, brand off the
    /// front — and only a match of **all** of what is left fills the row in.
    /// "Tesco Basmati Rice 1kg" (brand Tesco) is "Basmati Rice", which is
    /// your "Basmati rice": a match. A match of just the end is a `.maybe`,
    /// the longest one winning, so "Pure Basmati Rice" offers "Basmati rice"
    /// rather than "Rice".
    public static func suggest(name: String, brands: [String],
                               among choices: [IngredientChoice]) -> IngredientSuggestion {
        let food = IngredientName.clean(name: name, brands: brands)
        let key = NameKey.normalize(food)
        guard !key.isEmpty else { return .new(food) }

        if let whole = choices.first(where: { $0.nameKey == key }) {
            return .match(whole)
        }

        let words: [Substring] = key.split(separator: " ")
        var best: (choice: IngredientChoice, length: Int)?
        for choice in choices {
            let theirs: [Substring] = choice.nameKey.split(separator: " ")
            guard theirs.count < words.count,
                  Array(words.suffix(theirs.count)) == theirs,
                  theirs.count > (best?.length ?? 0)
            else { continue }
            best = (choice, theirs.count)
        }
        if let best {
            return .maybe(best.choice, newName: food)
        }
        return .new(food)
    }

    // MARK: - Reading

    /// Every ingredient something still uses — a product, or a line of a
    /// recipe that hasn't been deleted — with the ones in stock first. A
    /// typo in a deleted recipe therefore drops off too.
    ///
    /// Derived rather than cleaned up: an ingredient nothing points at any
    /// more (a typo, replaced) simply stops appearing, and no code has to
    /// remember to delete it. Rows are never deleted at all; typing the same
    /// name again finds the old row by its key instead of making a new one.
    public func choices() throws -> [IngredientChoice] {
        try db.query("""
            SELECT i.id, i.name, i.name_key, i.default_unit,
                   EXISTS (SELECT 1
                             FROM product p
                             JOIN v_lot_balance b ON b.product_id = p.id
                            WHERE p.ingredient_id = i.id
                              AND (b.balance IS NULL OR b.balance > 0
                                   OR b.unknown_events > 0)) AS in_stock
              FROM ingredient i
             WHERE EXISTS (SELECT 1 FROM product p WHERE p.ingredient_id = i.id)
                OR EXISTS (SELECT 1 FROM recipe_ingredient ri
                             JOIN recipe r ON r.id = ri.recipe_id
                            WHERE ri.ingredient_id = i.id AND r.archived_at IS NULL)
             ORDER BY in_stock DESC, i.name COLLATE NOCASE, i.id
            """).compactMap(Self.choice)
    }

    /// The suggestion for a product about to be captured.
    public func suggest(name: String, brands: [String]) throws -> IngredientSuggestion {
        Self.suggest(name: name, brands: brands, among: try choices())
    }

    /// The ingredient a product belongs to.
    public func ingredient(ofProduct productId: Int64) throws -> IngredientChoice? {
        try db.query("""
            SELECT i.id, i.name, i.name_key, i.default_unit, 0 AS in_stock
              FROM product p JOIN ingredient i ON i.id = p.ingredient_id
             WHERE p.id = ?
            """, [.int(productId)]).first.flatMap(Self.choice)
    }

    // MARK: - Writing

    /// Points a product at a different ingredient — the edit sheet's
    /// "Counts as". Recipes asking for the old one stop counting it, and
    /// those asking for the new one start; nothing in the ledger changes.
    public func link(productId: Int64, to ref: IngredientRef) throws {
        try db.transaction {
            let exists = try db.query("SELECT id, base_unit FROM product WHERE id = ?",
                                      [.int(productId)]).first
            guard let exists else { throw Invalid.noSuchProduct(productId) }
            let id = try resolve(ref, defaultUnit: exists.string("base_unit"))
            try db.run("UPDATE product SET ingredient_id = ? WHERE id = ?",
                       [.int(id), .int(productId)])
        }
    }

    /// Renames an ingredient everywhere at once — every recipe line and every
    /// product linked to it — which is how "Pure Basmati Rice" becomes
    /// "Basmati rice" after the first scan.
    ///
    /// Refuses a name another ingredient already has. Two ingredients with
    /// one name would be a merge, and merging is deliberately not offered yet
    /// (ADR 013): for now, re-link the products and the old one drops away.
    public func rename(_ id: Int64, to newName: String) throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = NameKey.normalize(name)
        guard !key.isEmpty else { throw Invalid.emptyName }

        try db.transaction {
            guard try db.query("SELECT id FROM ingredient WHERE id = ?", [.int(id)]).first != nil
            else { throw Invalid.noSuchIngredient(id) }

            if let other = try db.query(
                "SELECT name FROM ingredient WHERE name_key = ? AND id <> ?",
                [.text(key), .int(id)]
            ).first {
                throw Invalid.nameTaken(existing: other.string("name") ?? name)
            }
            try db.run("UPDATE ingredient SET name = ?, name_key = ? WHERE id = ?",
                       [.text(name), .text(key), .int(id)])
        }
    }

    /// The id a reference stands for, creating the ingredient if it is a
    /// name nobody has used before. Runs inside the caller's transaction —
    /// a capture creates its ingredient and its product together or not at
    /// all — so it opens none of its own.
    func resolve(_ ref: IngredientRef, defaultUnit: String?) throws -> Int64 {
        switch ref {
        case .existing(let id):
            guard try db.query("SELECT id FROM ingredient WHERE id = ?", [.int(id)]).first != nil
            else { throw Invalid.noSuchIngredient(id) }
            return id

        case .named(let raw):
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = NameKey.normalize(name)
            guard !key.isEmpty else { throw Invalid.emptyName }
            if let found = try db.query("SELECT id FROM ingredient WHERE name_key = ?",
                                        [.text(key)]).first?.int("id") {
                return found
            }
            return try db.run(
                "INSERT INTO ingredient (name, name_key, default_unit) VALUES (?, ?, ?)",
                [.text(name), .text(key), defaultUnit.map { SQLValue.text($0) } ?? .null]
            )
        }
    }

    private static func choice(_ row: Row) -> IngredientChoice? {
        guard let id = row.int("id"), let name = row.string("name") else { return nil }
        return IngredientChoice(id: id, name: name, nameKey: row.string("name_key"),
                                defaultUnit: row.string("default_unit"),
                                inStock: row.int("in_stock") == 1)
    }
}
