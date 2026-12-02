import Foundation
import PantryCore

// Everything the Recipes tab *says*, as plain functions from facts to text.
//
// The same split as ExpiryBadge: the views decide how a line looks, this file
// decides what it reads, and because nothing here touches SwiftUI or the
// database every sentence is checked in RecipeWordingTests. A screen that
// words its own numbers inline is how "have unknown" quietly becomes
// "have 0" one day.

/// One ingredient, as the recipe screens word it.
///
/// Why not use PantryCore's `IngredientCheck` directly? Two reasons. It has
/// no public initialiser, so a test could only get one out of a real
/// database — and the starter pantry never produces a "probably" or a
/// "short", so those sentences would go untested. And it carries the amount
/// on hand without its unit: the matcher compares in whatever unit the food
/// is stored in, so "need 200 g · have 10" is really "have 10 count". The
/// unit is filled in from the pantry's own rows (`baseUnits`).
struct IngredientFacts: Equatable {
    let name: String
    let needQty: Double
    let needUnit: String
    /// In the unit the food is stored in, which need not be `needUnit`.
    let haveQty: Double?
    /// That unit, when the pantry could say. Nil prints the bare number,
    /// which is what the screen showed before the redesign.
    let haveUnit: String?
    let status: IngredientStatus
    /// PantryCore's explanation, present only when something could not be
    /// determined: "quantity unknown", "no base unit recorded", ...
    let reason: String?
}

extension IngredientFacts {

    /// In an extension so the memberwise initialiser above survives — Swift
    /// only writes one for a struct that declares no init of its own.
    init(_ check: IngredientCheck, haveUnit: String?) {
        self.init(name: check.ingredient, needQty: check.needQty, needUnit: check.needUnit,
                  haveQty: check.haveQty, haveUnit: haveUnit,
                  status: check.status, reason: check.reason)
    }

    /// Whether the amount on hand is itself unknown, as opposed to known but
    /// impossible to compare (stored as a count with no piece weight, say).
    ///
    /// Not just `haveQty == nil`. When one of two lots has an unknown amount,
    /// SQLite's SUM still adds up the other one, so a number arrives — but it
    /// is a floor, not a total, and the matcher says "quantity unknown". That
    /// exact phrase is `Matcher.judge`'s, and a test calls `judge` itself so
    /// the two cannot drift apart unnoticed.
    var amountIsUnknown: Bool {
        haveQty == nil || (status == .cannotTell && reason == "quantity unknown")
    }
}

enum RecipeWording {

    // MARK: - Amounts

    /// "400 g", "2 count", "1.5 kg"; the bare number when the unit is unknown.
    static func amount(_ quantity: Double, _ unit: String?) -> String {
        let number = quantity.formatted(.number.precision(.fractionLength(0...1)))
        guard let unit, !unit.isEmpty else { return number }
        return "\(number) \(unit)"
    }

    /// "need 400 g · have 5,275 g", or "· have unknown". Never "have 0" for
    /// an amount nobody knows: the distinction is the project (rule 3).
    static func comparison(_ ingredient: IngredientFacts) -> String {
        "need \(amount(ingredient.needQty, ingredient.needUnit)) · have \(have(ingredient))"
    }

    private static func have(_ ingredient: IngredientFacts) -> String {
        guard !ingredient.amountIsUnknown, let haveQty = ingredient.haveQty else {
            return "unknown"
        }
        return amount(haveQty, ingredient.haveUnit)
    }

    // MARK: - One recipe

    /// The one line under a recipe tile: why it got its verdict, naming the
    /// ingredient that decided it. Never a verdict on its own.
    static func reason(verdict: Verdict, ingredients: [IngredientFacts]) -> String {
        switch verdict {
        case .yes:
            return tally(ingredients)

        case .probably:
            // A likely shortfall is the more useful warning, so it is named
            // ahead of an ingredient that is merely estimated.
            if let hedged = ingredients.first(where: { $0.status == .probablyShort }) {
                return "\(hedged.name) estimated — may be short"
            }
            if let hedged = ingredients.first(where: { $0.status == .probably }) {
                return "\(hedged.name) estimated — probably enough"
            }
            return tally(ingredients)

        case .no:
            if let short = ingredients.first(where: { $0.status == .short }) {
                return "\(short.name): \(comparison(short))"
            }
            return tally(ingredients)

        case .cannotTell:
            // Asked as a question, because it is one: the app does not know,
            // and the person standing at the cupboard can find out.
            if let unknown = ingredients.first(where: { $0.status == .cannotTell }) {
                return "Enough \(unknown.name)? Need \(amount(unknown.needQty, unknown.needUnit))"
                    + " · have \(have(unknown))"
            }
            return tally(ingredients)
        }
    }

    /// "2 of 3 confirmed · 1 couldn't be assessed". Confirmed means an exact
    /// comparison said yes; everything else is counted separately and named,
    /// because "not enough" and "can't tell" are different answers and folding
    /// them into one number would hide the question.
    static func tally(_ ingredients: [IngredientFacts]) -> String {
        guard !ingredients.isEmpty else { return "No ingredients recorded" }
        func count(_ statuses: IngredientStatus...) -> Int {
            ingredients.filter { statuses.contains($0.status) }.count
        }
        var parts = ["\(count(.have)) of \(ingredients.count) confirmed"]
        let estimated = count(.probably, .probablyShort)
        let short = count(.short)
        let unassessed = count(.cannotTell)
        if estimated > 0  { parts.append("\(estimated) estimated") }
        if short > 0      { parts.append("\(short) short") }
        if unassessed > 0 { parts.append("\(unassessed) couldn't be assessed") }
        return parts.joined(separator: " · ")
    }

    /// Why "Cook this" is switched off, or nil when it is not.
    ///
    /// Only CANNOT TELL is refused, exactly as before the redesign: a recipe
    /// that is short still opens the cook sheet, which lists what is missing
    /// and offers nothing to save. Recording a cook off an unknown amount
    /// would put a confident number into the ledger on no evidence.
    static func cookBlockedReason(verdict: Verdict, ingredients: [IngredientFacts]) -> String? {
        guard verdict == .cannotTell else { return nil }
        guard let unknown = ingredients.first(where: { $0.status == .cannotTell }) else {
            return "A cook can't be recorded against a guess."
        }
        return "A cook can't be recorded against a guess — "
            + "\(unknown.name): \(unknown.reason ?? "amount unknown")."
    }

    // MARK: - Units on hand

    /// Each product's stored unit, by name, from the pantry's rows — the
    /// unit `IngredientCheck.haveQty` is in.
    ///
    /// A name whose rows disagree is left out rather than guessed: two
    /// products may share a name under different brands, and printing the
    /// wrong unit is worse than printing none.
    static func baseUnits(_ rows: [(name: String, unit: String?)]) -> [String: String] {
        var units: [String: String] = [:]
        var conflicted: Set<String> = []
        for row in rows {
            guard let unit = row.unit else { continue }
            if let seen = units[row.name], seen != unit { conflicted.insert(row.name) }
            units[row.name] = unit
        }
        for name in conflicted { units[name] = nil }
        return units
    }
}

extension PantryStore {

    /// The unit each product is stored in, by name — the unit the matcher's
    /// "have" amounts are in. See `RecipeWording.baseUnits`.
    var recipeUnits: [String: String] {
        RecipeWording.baseUnits(stock.map { (name: $0.name, unit: $0.baseUnit) })
    }
}

extension RecipeMatch {

    /// This recipe's ingredients as the screens word them, with the unit
    /// each "have" amount is in filled in from the pantry.
    func facts(units: [String: String]) -> [IngredientFacts] {
        ingredients.map { IngredientFacts($0, haveUnit: units[$0.ingredient]) }
    }
}

/// The banner at the top of the Recipes tab: how many recipes can be cooked
/// without a store run, which one, and — every time — what the count left out.
struct RecipesBanner: Equatable {
    /// "1 of 4 recipes ready".
    let headline: String
    /// "Chicken & rice traybake is ready", or "Nothing ready without a store run".
    let readyLine: String
    /// "1 probably · 1 can't tell · 1 short · 1 ingredient couldn't be assessed".
    let exclusions: String

    struct Entry {
        let name: String
        let verdict: Verdict
        /// Ingredients the matcher could not assess (`RecipeMatch.excluded`).
        let unassessed: Int
    }

    /// In the matcher's order, which puts YES first and then by name, so the
    /// recipe the banner names is the first tile in the grid.
    init(_ entries: [Entry]) {
        func count(_ verdict: Verdict) -> Int { entries.filter { $0.verdict == verdict }.count }
        let ready = count(.yes)
        let total = entries.count
        headline = "\(ready) of \(total) recipe\(total == 1 ? "" : "s") ready"

        if let first = entries.first(where: { $0.verdict == .yes }) {
            readyLine = "\(first.name) is ready"
        } else if let maybe = entries.first(where: { $0.verdict == .probably }) {
            // Not "nothing ready": an estimate may only ever say "probably",
            // in either direction (ADR 004), and a flat no here would be the
            // false no that sends someone to the shop for food they have.
            readyLine = "Nothing confirmed — \(maybe.name) probably is"
        } else {
            readyLine = "Nothing ready without a store run"
        }

        // Modelling rule 4: an aggregate states what it left out. The
        // headline counts only YES, so every other verdict is named here, and
        // so are the ingredients nobody could assess.
        var parts: [String] = []
        if count(.probably) > 0   { parts.append("\(count(.probably)) probably") }
        if count(.cannotTell) > 0 { parts.append("\(count(.cannotTell)) can't tell") }
        if count(.no) > 0         { parts.append("\(count(.no)) short") }
        let unassessed = entries.reduce(0) { $0 + $1.unassessed }
        if unassessed > 0 {
            parts.append("\(unassessed) ingredient\(unassessed == 1 ? "" : "s") couldn't be assessed")
        } else {
            parts.append(parts.isEmpty ? "Every ingredient could be assessed"
                                       : "every ingredient could be assessed")
        }
        exclusions = parts.joined(separator: " · ")
    }

    init(matches: [RecipeMatch]) {
        self.init(matches.map {
            Entry(name: $0.recipe, verdict: $0.verdict, unassessed: $0.excluded)
        })
    }
}
