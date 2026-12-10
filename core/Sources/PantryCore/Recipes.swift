import Foundation

/// A recipe as the editor holds it: everything a person types, before it is
/// saved (ADR 014).
public struct RecipeDraft: Sendable, Equatable {

    /// One ingredient line. `ingredient` is the food — one you have, or a
    /// name to find or create — and `name` is how the row shows it.
    public struct Line: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var ingredient: IngredientRef
        public var name: String
        /// Nil while the field is empty or unreadable.
        public var qty: Double?
        public var unit: String

        public init(id: UUID = UUID(), ingredient: IngredientRef, name: String,
                    qty: Double?, unit: String) {
            self.id = id
            self.ingredient = ingredient
            self.name = name
            self.qty = qty
            self.unit = unit
        }
    }

    public var name: String
    public var servings: Int
    public var notes: String
    public var lines: [Line]

    public init(name: String = "", servings: Int = 2, notes: String = "", lines: [Line] = []) {
        self.name = name
        self.servings = servings
        self.notes = notes
        self.lines = lines
    }

    public static let maxNameLength = 80
    public static let maxNotesLength = 5_000
    public static let servingsRange = 1...99
    public static let units = ["g", "ml", "count"]

    /// What stops this draft being saved, in the order a person would fix
    /// it, as the sentences the editor shows. Empty means it can be saved.
    ///
    /// The same rules `Recipes` enforces, and the database behind it: this
    /// is the friendly layer, so Save can say why it is off before anything
    /// is attempted. A name already taken needs the database, so it is
    /// checked on saving rather than here.
    public var problems: [Recipes.Invalid] {
        var found: [Recipes.Invalid] = []
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { found.append(.emptyName) }
        if trimmed.count > Self.maxNameLength { found.append(.nameTooLong) }
        if !Self.servingsRange.contains(servings) { found.append(.servingsOutOfRange) }
        if lines.isEmpty { found.append(.noIngredients) }

        var seen: Set<String> = []
        for line in lines {
            if line.qty == nil || line.qty! <= 0 || !line.qty!.isFinite {
                found.append(.amountNotPositive(line.name))
            }
            if !Self.units.contains(line.unit) { found.append(.unknownUnit(line.unit)) }
            let key = NameKey.normalize(line.name)
            if !key.isEmpty, !seen.insert(key).inserted {
                found.append(.sameIngredientTwice(line.name))
            }
        }
        if notes.count > Self.maxNotesLength { found.append(.notesTooLong) }
        return found
    }
}

/// Writing recipes: create, change, and delete — which hides (ADR 014).
///
/// Every write is one transaction: a recipe and its lines, and any food
/// typed for the first time, arrive together or not at all. The database
/// backs up every rule here — one active recipe per name, one line per
/// food — so a path that skipped this file would still be refused.
public struct Recipes {
    private let db: Database

    public init(db: Database) { self.db = db }

    public enum Invalid: Error, Equatable, CustomStringConvertible {
        case emptyName
        case nameTooLong
        case nameTaken(String)
        case servingsOutOfRange
        case noIngredients
        case amountNotPositive(String)
        case unknownUnit(String)
        case sameIngredientTwice(String)
        case notesTooLong
        case noSuchRecipe(Int64)

        public var description: String {
            switch self {
            case .emptyName:
                return "Give the recipe a name."
            case .nameTooLong:
                return "Keep the name to \(RecipeDraft.maxNameLength) characters."
            case .nameTaken(let existing):
                return "There's already a recipe called \(existing)."
            case .servingsOutOfRange:
                return "Servings go from \(RecipeDraft.servingsRange.lowerBound) to \(RecipeDraft.servingsRange.upperBound)."
            case .noIngredients:
                return "Add at least one ingredient."
            case .amountNotPositive(let name):
                return "Say how much \(name.isEmpty ? "of each ingredient" : name) it needs."
            case .unknownUnit(let unit):
                return "'\(unit)' isn't a unit: use g, ml or count."
            case .sameIngredientTwice(let name):
                return "\(name) is in the list twice."
            case .notesTooLong:
                return "Keep the notes to \(RecipeDraft.maxNotesLength) characters."
            case .noSuchRecipe:
                return "That recipe isn't here any more."
            }
        }
    }

    // MARK: - Writing

    /// Saves a new recipe and returns its id.
    @discardableResult
    public func create(_ draft: RecipeDraft) throws -> Int64 {
        if let problem = draft.problems.first { throw problem }
        return try db.transaction {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            try refuseTakenName(name, excluding: nil)
            let id = try db.run("""
                INSERT INTO recipe (name, name_key, servings, notes) VALUES (?, ?, ?, ?)
                """,
                [.text(name), .text(NameKey.normalize(name)), .int(Int64(draft.servings)),
                 Self.notes(draft)])
            try insertLines(draft.lines, recipe: id)
            return id
        }
    }

    /// Replaces a recipe's name, servings, notes and lines with the draft's.
    ///
    /// Cooking history is untouched: each COOK event already holds exactly
    /// what it took from each pack, so editing the recipe afterwards changes
    /// nothing that happened — only what happens next.
    public func update(_ id: Int64, to draft: RecipeDraft) throws {
        if let problem = draft.problems.first { throw problem }
        try db.transaction {
            guard try isActive(id) else { throw Invalid.noSuchRecipe(id) }
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            try refuseTakenName(name, excluding: id)
            try db.run("""
                UPDATE recipe SET name = ?, name_key = ?, servings = ?, notes = ? WHERE id = ?
                """,
                [.text(name), .text(NameKey.normalize(name)), .int(Int64(draft.servings)),
                 Self.notes(draft), .int(id)])
            try db.run("DELETE FROM recipe_ingredient WHERE recipe_id = ?", [.int(id)])
            try insertLines(draft.lines, recipe: id)
        }
    }

    /// Deletes a recipe, which hides it: never matched, never listed, but
    /// still the name the history gives for what was cooked from it. One
    /// behaviour for every recipe, cooked or not (ADR 014). The name is free
    /// to use again at once.
    public func delete(_ id: Int64) throws {
        try db.transaction {
            guard try isActive(id) else { throw Invalid.noSuchRecipe(id) }
            try db.run("UPDATE recipe SET archived_at = datetime('now') WHERE id = ?", [.int(id)])
        }
    }

    // MARK: - Reading

    /// A saved recipe, as the editor starts from it.
    public func draft(_ id: Int64) throws -> RecipeDraft {
        guard let recipe = try db.query("""
            SELECT name, servings, notes FROM recipe WHERE id = ? AND archived_at IS NULL
            """, [.int(id)]).first
        else { throw Invalid.noSuchRecipe(id) }

        let lines = try db.query("""
            SELECT ri.ingredient_id, i.name, ri.qty, ri.unit
              FROM recipe_ingredient ri
              JOIN ingredient i ON i.id = ri.ingredient_id
             WHERE ri.recipe_id = ?
             ORDER BY ri.rowid
            """, [.int(id)]).compactMap { row -> RecipeDraft.Line? in
                guard let ingredient = row.int("ingredient_id"), let name = row.string("name"),
                      let unit = row.string("unit") else { return nil }
                return RecipeDraft.Line(ingredient: .existing(ingredient), name: name,
                                        qty: row.double("qty"), unit: unit)
            }

        return RecipeDraft(name: recipe.string("name") ?? "",
                           servings: Int(recipe.int("servings") ?? 1),
                           notes: recipe.string("notes") ?? "",
                           lines: lines)
    }

    // MARK: - Helpers

    private func isActive(_ id: Int64) throws -> Bool {
        try db.query("SELECT 1 AS ok FROM recipe WHERE id = ? AND archived_at IS NULL",
                     [.int(id)]).first != nil
    }

    /// Asked first so the refusal can name the recipe in the way; the
    /// partial unique index would refuse it anyway, in SQLite's words.
    private func refuseTakenName(_ name: String, excluding id: Int64?) throws {
        if let clash = try db.query("""
            SELECT name FROM recipe
             WHERE name_key = ? AND archived_at IS NULL AND id IS NOT ?
            """, [.text(NameKey.normalize(name)), id.map { .int($0) } ?? .null]).first {
            throw Invalid.nameTaken(clash.string("name") ?? name)
        }
    }

    /// Resolves each line's food — creating any typed for the first time,
    /// inside the caller's transaction — and writes the lines. Two lines
    /// that turn out to be one food ("Rice" picked, "rice" typed) are
    /// refused here, with the primary key behind it.
    private func insertLines(_ lines: [RecipeDraft.Line], recipe id: Int64) throws {
        let ingredients = Ingredients(db: db)
        var used: Set<Int64> = []
        for line in lines {
            let ingredient = try ingredients.resolve(line.ingredient, defaultUnit: line.unit)
            guard used.insert(ingredient).inserted else {
                throw Invalid.sameIngredientTwice(line.name)
            }
            try db.run("""
                INSERT INTO recipe_ingredient (recipe_id, ingredient_id, qty, unit) VALUES (?, ?, ?, ?)
                """, [.int(id), .int(ingredient), .double(line.qty ?? 0), .text(line.unit)])
        }
    }

    /// Empty notes are no notes.
    private static func notes(_ draft: RecipeDraft) -> SQLValue {
        let text = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .null : .text(text)
    }
}
