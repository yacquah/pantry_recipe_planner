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
/// Why not use PantryCore's `IngredientCheck` directly? It has no public
/// initialiser, so a test could only get one out of a real database — and
/// the starter pantry never produces a "probably" or a "short", so those
/// sentences would go untested. The unit of the amount on hand now comes
/// with the check (`haveUnit`): the matcher compares in whatever unit the
/// food is stored in, so "need 200 g · have 10" is really "have 10 count",
/// and since ADR 013 it is the only one that knows which products it added.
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
    init(_ check: IngredientCheck) {
        self.init(name: check.ingredient, needQty: check.needQty, needUnit: check.needUnit,
                  haveQty: check.haveQty, haveUnit: check.haveUnit,
                  status: check.status, reason: check.reason)
    }

    /// No product of this food has ever been recorded (ADR 013). Can't tell,
    /// not "none": the app has no record, and the kitchen may still have some.
    var isNotInPantry: Bool {
        status == .cannotTell && reason == Matcher.notInPantry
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
        let need = "need \(amount(ingredient.needQty, ingredient.needUnit))"
        if ingredient.isNotInPantry { return "\(need) · \(Matcher.notInPantry)" }
        return "\(need) · have \(have(ingredient))"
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
                if unknown.isNotInPantry {
                    return "Any \(unknown.name)? It isn't in your pantry yet"
                }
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
        if unknown.isNotInPantry {
            return "Add some \(unknown.name) to your pantry first — there's no record of any."
        }
        return "A cook can't be recorded against a guess — "
            + "\(unknown.name): \(unknown.reason ?? "amount unknown")."
    }
}

// MARK: - Cooking for more or fewer, and food due soon (ADR 014)

extension RecipeWording {

    /// "Cooking for 3", over "Recipe serves 2", on the cook sheet.
    static func cookingFor(_ servings: Int) -> String { "Cooking for \(servings)" }
    static func recipeServes(_ servings: Int) -> String { "Recipe serves \(servings)" }

    /// The recipe page's ingredients heading: "Ingredients · serves 4".
    static func ingredientsHeading(servings: Int) -> String { "Ingredients · serves \(servings)" }

    /// The capsule on a tile whose recipe would use food due soon.
    static let useSoonBadge = "Use soon"

    /// The line under it: "Spinach · tomorrow", "Tomato paste +1 · 3 days",
    /// "Yoghurt · past its date". The name keeps its own capitals — lowering
    /// them would turn "CERELAC" and "Indomie" into something else.
    static func useSoonLine(_ soon: UsesSoon, today: Date = Date(),
                            calendar: Calendar = .current) -> String {
        let food = soon.others > 0 ? "\(soon.ingredient) +\(soon.others)" : soon.ingredient
        return "\(food) · \(due(soon.date, today: today, calendar: calendar))"
    }

    /// The same, as VoiceOver reads it: "Use soon: Spinach and 1 more, due
    /// tomorrow".
    static func useSoonSpoken(_ soon: UsesSoon, today: Date = Date(),
                              calendar: Calendar = .current) -> String {
        let more = soon.others > 0 ? " and \(soon.others) more" : ""
        let when = due(soon.date, today: today, calendar: calendar)
        let phrase = when == "past its date" ? "past its date" : "due \(when)"
        return "\(useSoonBadge): \(soon.ingredient)\(more), \(phrase)"
    }

    /// "today", "tomorrow", "3 days", or "past its date" — the window is
    /// three days, so nothing longer ever needs saying.
    static func due(_ date: String, today: Date = Date(), calendar: Calendar = .current) -> String {
        guard let days = ExpiryBadge.days(from: today, to: date, calendar: calendar) else { return "soon" }
        switch days {
        case ..<0: return "past its date"
        case 0:    return "today"
        case 1:    return "tomorrow"
        default:   return "\(days) days"
        }
    }
}

/// An amount typed on the cook sheet or the recipe editor.
///
/// Read the way the phone writes numbers: the decimal pad shows the region's
/// own separator, so in France or Germany "1,5" is one and a half. The old
/// cook sheet read text with `Double(_:)`, which knows only "." — "1,5" was
/// silently ignored and the recipe's amount recorded instead.
enum AmountText {

    /// Nil for empty, unreadable or negative text. 0 is a real answer —
    /// on the cook sheet it means "left it out".
    static func parse(_ text: String, locale: Locale = .current) -> Double? {
        var value = text.trimmingCharacters(in: .whitespaces)
        if let separator = locale.decimalSeparator, separator != "." {
            value = value.replacingOccurrences(of: separator, with: ".")
        }
        guard let number = Double(value), number.isFinite, number >= 0 else { return nil }
        return number
    }

    /// A number as the field should start with it, in the region's style,
    /// with no thousands separator to trip over when editing.
    static func format(_ value: Double, locale: Locale = .current) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(locale))
    }
}

extension RecipeMatch {

    /// This recipe's ingredients as the screens word them.
    var facts: [IngredientFacts] {
        ingredients.map(IngredientFacts.init)
    }
}

/// The banner at the top of the Recipes tab: how many recipes can be cooked
/// without a store run, and which one.
///
/// A summary, like the Today cards on the Pantry tab, so it carries no line
/// of what the count left out — Yaw's call on 2 December, for the same
/// minimal look. The rest is still said, just not here: "1 of 4" names the
/// total, and every tile under the banner wears its own verdict, the purple
/// "Can't tell" ones included. Don't put the exclusions line back.
struct RecipesBanner: Equatable {
    /// "1 of 4 recipes ready".
    let headline: String
    /// "Chicken & rice traybake is ready", or "Nothing ready".
    let readyLine: String

    struct Entry {
        let name: String
        let verdict: Verdict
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
            // The banner's own label already says "without a store run".
            readyLine = "Nothing ready"
        }
    }

    init(matches: [RecipeMatch]) {
        self.init(matches.map {
            Entry(name: $0.recipe, verdict: $0.verdict)
        })
    }
}
