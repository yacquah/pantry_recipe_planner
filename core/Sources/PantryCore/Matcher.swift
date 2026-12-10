import Foundation

/// Where a count-to-mass conversion came from. This decides whether an answer
/// may be stated confidently — not how comfortable the margin looks (ADR 004).
public enum BridgeSource: String, Sendable {
    /// Weighed on this lot. The per-piece figure is an average, but the total
    /// it reconstructs is exact, because the total is what went on the scale.
    case measured
    /// Printed on the packaging with no spread (min == max). Exact both ways.
    case printed
    /// A reference average for the food in general. Genuinely approximate.
    case reference

    /// Aggregating up over the same set that was weighed is lossless.
    /// Dividing down to a single piece is not — see `judge`.
    var isExactWhenAggregating: Bool {
        self == .measured || self == .printed
    }
}

public enum IngredientStatus: String, Sendable {
    case have
    case short
    case probably
    case probablyShort
    case cannotTell
}

public struct IngredientCheck: Sendable {
    /// The ingredient's name (ADR 013), not any one product's.
    public let ingredient: String
    public let ingredientId: Int64
    public let needQty: Double
    public let needUnit: String
    /// How much there is, in `haveUnit`. Summed across every product of the
    /// ingredient when they share a unit; otherwise converted into the
    /// recipe's unit. Nil when nothing about it is recorded.
    public let haveQty: Double?
    /// The unit `haveQty` is in — no longer guessed by the app from names.
    public let haveUnit: String?
    public let status: IngredientStatus
    /// Present only when something could not be determined.
    public let reason: String?
}

/// One product's stock of an ingredient, as the matcher weighs it.
public struct IngredientSource: Sendable, Equatable {
    public let baseUnit: String?
    public let have: Double?
    public let unknownEvents: Int
    public let gramsEach: Double?
    public let bridge: BridgeSource?

    public init(baseUnit: String?, have: Double?, unknownEvents: Int,
                gramsEach: Double? = nil, bridge: BridgeSource? = nil) {
        self.baseUnit = baseUnit
        self.have = have
        self.unknownEvents = unknownEvents
        self.gramsEach = gramsEach
        self.bridge = bridge
    }
}

public enum Verdict: String, Sendable {
    case yes = "YES"
    case no = "NO"
    case probably = "PROBABLY - CHECK"
    case cannotTell = "CANNOT TELL"
}

public struct RecipeMatch: Sendable {
    public let recipeId: Int64
    public let recipe: String
    public let servings: Int
    /// The method and the staples nobody tracks; nil when there are none.
    public let notes: String?
    public let verdict: Verdict
    public let decidedBy: String
    public let ingredients: [IngredientCheck]
    /// The soonest-due food this recipe would use up, if any is due within
    /// the Use soon window (ADR 014).
    public let usesSoon: UsesSoon?

    public var excluded: Int {
        ingredients.filter { $0.status == .cannotTell }.count
    }
}

/// Food a recipe would use that is due soon: the soonest one, named, and
/// how many more of its ingredients are due too ("spinach +1").
public struct UsesSoon: Sendable, Equatable {
    public let ingredient: String
    /// The effective expiry date, YYYY-MM-DD.
    public let date: String
    public let others: Int

    public init(ingredient: String, date: String, others: Int = 0) {
        self.ingredient = ingredient
        self.date = date
        self.others = others
    }
}

/// Answers "what can I cook tonight without a store run?"
///
/// Note the division of labour, which differs from the expiry chain on
/// purpose. The expiry chain lives in a SQL view because three consumers —
/// the list, the notification job, FEFO ordering — must agree exactly, and a
/// view is the only way to guarantee they cannot drift.
///
/// The verdict rules below have one consumer and encode policy that will
/// change as ADR 004 is refined, so they live in Swift where they can be
/// unit-tested as pure functions with no database in the way. SQL fetches
/// facts; Swift decides what they mean.
public struct Matcher {
    private let db: Database

    public init(db: Database) { self.db = db }

    // MARK: - The policy, as a pure function

    /// Decides one ingredient held by one product. No I/O, so every branch
    /// is directly testable.
    ///
    /// Public because it is the readable statement of ADR 004's policy: any
    /// caller that needs to explain *why* a recipe got its verdict — the
    /// checks, and eventually the app's UI — should ask this rather than
    /// reimplement it. Since ADR 013 it is the one-brand case of
    /// `judgeAcross`, so the two cannot drift apart.
    public static func judge(
        need: Double,
        needUnit: String,
        baseUnit: String?,
        have: Double?,
        unknownEvents: Int,
        gramsEach: Double?,
        bridge: BridgeSource?
    ) -> (IngredientStatus, String?) {
        judgeAcross(need: need, needUnit: needUnit, sources: [
            IngredientSource(baseUnit: baseUnit, have: have, unknownEvents: unknownEvents,
                             gramsEach: gramsEach, bridge: bridge),
        ])
    }

    /// Decides one ingredient across every product of it — every brand on
    /// the shelf (ADR 013), still under ADR 004's rules:
    ///
    /// - Stock known **exactly** that covers the need is a yes, even if
    ///   another brand's amount is unknown: the rice you can vouch for is
    ///   enough, whatever is in the other bag.
    /// - Exact plus **approximate** stock (through a reference piece weight)
    ///   that covers it is a probably.
    /// - Otherwise anything unknown, or unconvertible, makes it can't tell.
    ///   ml against grams with no density lands here: a density is not a
    ///   piece weight, and guessing one would be a confident wrong answer.
    /// - Otherwise it is not enough — but a firm "short" still needs every
    ///   source to be exact; any approximation makes it a "probably short".
    /// - No sources at all is can't tell, "not in your pantry". Nothing
    ///   recorded is not the same as none in the kitchen.
    ///
    /// A source is a product, not a lot, on purpose. An unknown "ate some"
    /// in a lot makes the product's known total an *upper* bound, not a
    /// floor, so one unknown poisons that product's number (modelling rule
    /// 4) — but never another product's.
    public static func judgeAcross(
        need: Double,
        needUnit: String,
        sources: [IngredientSource]
    ) -> (IngredientStatus, String?) {
        guard !sources.isEmpty else { return (.cannotTell, Self.notInPantry) }

        var exact = 0.0
        var approximate = 0.0
        var anyApproximate = false
        var firstUnknown: String?

        for source in sources {
            switch contribution(of: source, toward: needUnit) {
            case .exact(let amount):
                exact += amount
            case .approximate(let amount):
                approximate += amount
                anyApproximate = true
            case .unknown(let reason):
                firstUnknown = firstUnknown ?? reason
            }
        }

        if exact >= need { return (.have, nil) }
        if anyApproximate, exact + approximate >= need { return (.probably, nil) }
        if let firstUnknown { return (.cannotTell, firstUnknown) }
        if anyApproximate { return (.probablyShort, nil) }
        return (.short, nil)
    }

    /// The reason given when no product of an ingredient has ever been
    /// recorded. The app words it; a test pins the two together.
    public static let notInPantry = "not in your pantry"

    enum Contribution: Equatable {
        case exact(Double)
        case approximate(Double)
        case unknown(String)
    }

    /// What one product's stock is worth, in the recipe's unit.
    static func contribution(of source: IngredientSource, toward needUnit: String) -> Contribution {
        // The quantity itself is unknown — no comparison is possible, and
        // treating NULL as zero here would produce a confident "no" from an
        // absence of data.
        guard let have = source.have, source.unknownEvents == 0 else {
            return .unknown("quantity unknown")
        }
        guard let baseUnit = source.baseUnit else {
            return .unknown("no base unit recorded")
        }

        // Same unit on both sides: exact, no bridge involved.
        if needUnit == baseUnit { return .exact(have) }

        guard let gramsEach = source.gramsEach, let bridge = source.bridge else {
            return .unknown("needs \(needUnit), stored as \(baseUnit), no piece weight")
        }

        // Counting up into grams. Exact when the total was measured or printed.
        if needUnit == "g", baseUnit == "count" {
            let total = have * gramsEach
            return bridge.isExactWhenAggregating ? .exact(total) : .approximate(total)
        }

        // Dividing grams down into pieces. Always approximate, even from a
        // measured average: knowing ten wings weigh 992 g says nothing certain
        // about any individual wing.
        if needUnit == "count", baseUnit == "g" {
            return .approximate(have / gramsEach)
        }

        return .unknown("cannot convert \(baseUnit) to \(needUnit)")
    }

    /// Combines ingredient statuses into one answer for the recipe.
    ///
    /// A firm "no" requires an exact comparison. An approximate bridge may
    /// only ever produce "probably — check", in either direction: a false no
    /// quietly kills the feature, because you cook something else and the food
    /// rots anyway.
    public static func combine(_ statuses: [IngredientStatus]) -> Verdict {
        if statuses.contains(.short)      { return .no }
        if statuses.contains(.cannotTell) { return .cannotTell }
        if statuses.contains(where: { $0 == .probably || $0 == .probablyShort }) {
            return .probably
        }
        return .yes
    }

    // MARK: - Fetching the facts

    public func cookTonight() throws -> [RecipeMatch] {
        // One row per (recipe line, product of its ingredient): every brand
        // of the food the line asks for (ADR 013). A line whose ingredient
        // has no product at all still comes back, once, with NULLs — that
        // is "not in your pantry", and it has to be said, not dropped.
        //
        // Balance and bridge both come from views, not from sums and CASE
        // expressions written here. ADR 005 says an ADJUSTMENT is a
        // checkpoint that supersedes earlier events, and a caller doing its
        // own SUM cannot know that. Any consumer that reimplements a shared
        // rule eventually disagrees with the others.
        let rows = try db.query("""
            WITH on_hand AS (
              SELECT product_id,
                     SUM(balance)        AS qty,
                     SUM(unknown_events) AS unknown_events
                FROM v_lot_balance
               GROUP BY product_id
            )
            SELECT r.id AS recipe_id, r.name AS recipe, r.servings, r.notes,
                   i.id AS ingredient_id, i.name AS ingredient,
                   ri.qty AS need_qty, ri.unit AS need_unit,
                   p.id AS product_id, p.base_unit,
                   oh.product_id AS stocked,
                   oh.qty AS have_qty,
                   COALESCE(oh.unknown_events, 0) AS unknown_events,
                   w.grams_each,
                   w.source AS bridge_source
              FROM recipe_ingredient ri
              JOIN recipe     r ON r.id = ri.recipe_id
              JOIN ingredient i ON i.id = ri.ingredient_id
              LEFT JOIN product p       ON p.ingredient_id = ri.ingredient_id
              LEFT JOIN on_hand oh      ON oh.product_id = p.id
              LEFT JOIN v_piece_weight w ON w.product_id = p.id
             WHERE r.archived_at IS NULL
             ORDER BY r.name, i.name, i.id, p.id
            """)

        struct Line {
            let ingredientId: Int64
            let ingredient: String
            let needQty: Double
            let needUnit: String
            var sources: [IngredientSource] = []
        }

        struct Header {
            let id: Int64
            let servings: Int
            let notes: String?
        }

        var linesByRecipe: [String: [Line]] = [:]
        var headers: [String: Header] = [:]
        var order: [String] = []

        for row in rows {
            guard let recipe = row.string("recipe"),
                  let ingredientId = row.int("ingredient_id"),
                  let ingredient = row.string("ingredient"),
                  let needQty = row.double("need_qty"),
                  let needUnit = row.string("need_unit") else { continue }

            if linesByRecipe[recipe] == nil {
                order.append(recipe)
                headers[recipe] = Header(id: row.int("recipe_id") ?? 0,
                                         servings: Int(row.int("servings") ?? 1),
                                         notes: row.string("notes"))
            }
            var lines = linesByRecipe[recipe, default: []]
            if lines.last?.ingredientId != ingredientId {
                lines.append(Line(ingredientId: ingredientId, ingredient: ingredient,
                                  needQty: needQty, needUnit: needUnit))
            }
            // A product with no lots has never been in the kitchen, so it is
            // not a source; only products with stock on record are.
            if row.int("stocked") != nil {
                lines[lines.count - 1].sources.append(IngredientSource(
                    baseUnit: row.string("base_unit"),
                    have: row.double("have_qty"),
                    unknownEvents: Int(row.int("unknown_events") ?? 0),
                    gramsEach: row.double("grams_each"),
                    bridge: row.string("bridge_source").flatMap(BridgeSource.init(rawValue:))
                ))
            }
            linesByRecipe[recipe] = lines
        }

        var byRecipe: [String: [IngredientCheck]] = [:]
        for (recipe, lines) in linesByRecipe {
            byRecipe[recipe] = lines.map { line in
                let (status, reason) = Matcher.judgeAcross(
                    need: line.needQty, needUnit: line.needUnit, sources: line.sources)
                let (haveQty, haveUnit) = Self.onHand(line.sources, needUnit: line.needUnit)
                return IngredientCheck(
                    ingredient: line.ingredient,
                    ingredientId: line.ingredientId,
                    needQty: line.needQty,
                    needUnit: line.needUnit,
                    haveQty: haveQty,
                    haveUnit: haveUnit,
                    status: status,
                    reason: reason
                )
            }
        }

        let dueSoon = try usesSoon()

        let matches = order.map { recipe in
            let checks = byRecipe[recipe] ?? []
            let header = headers[recipe]
            let verdict = Matcher.combine(checks.map(\.status))

            // Never just a verdict: name the ingredient that decided it.
            let decidedBy: String
            if let blocker = checks.first(where: { $0.status == .short }) {
                decidedBy = "\(blocker.ingredient) (short)"
            } else if let unknown = checks.first(where: { $0.status == .cannotTell }) {
                decidedBy = "\(unknown.ingredient) (\(unknown.reason ?? "unknown"))"
            } else if let hedged = checks.first(where: {
                $0.status == .probably || $0.status == .probablyShort
            }) {
                decidedBy = "\(hedged.ingredient) (via an approximate piece weight)"
            } else {
                decidedBy = "all ingredients confirmed"
            }

            return RecipeMatch(
                recipeId: header?.id ?? 0,
                recipe: recipe,
                servings: header?.servings ?? 1,
                notes: header?.notes,
                verdict: verdict,
                decidedBy: decidedBy,
                ingredients: checks,
                usesSoon: header.flatMap { dueSoon[$0.id] }
            )
        }
        return Self.ordered(matches)
    }

    /// The order the Recipes tab shows (ADR 014).
    ///
    /// Recipes you can cook — yes or probably — that would use food due
    /// soon come first, soonest first: they are the ones that save food.
    /// Everything else follows by verdict, as before. A "can't tell" or a
    /// "not enough" never jumps the queue however soon its food is due,
    /// because the top of the list is a promise that you can cook it.
    public static func ordered(_ matches: [RecipeMatch]) -> [RecipeMatch] {
        func rank(_ verdict: Verdict) -> Int {
            switch verdict {
            case .yes: return 0
            case .probably: return 1
            case .cannotTell: return 2
            case .no: return 3
            }
        }
        func urgent(_ match: RecipeMatch) -> UsesSoon? {
            match.verdict == .yes || match.verdict == .probably ? match.usesSoon : nil
        }
        return matches.sorted { lhs, rhs in
            switch (urgent(lhs), urgent(rhs)) {
            case let (left?, right?) where left.date != right.date:
                return left.date < right.date
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                return rank(lhs.verdict) == rank(rhs.verdict)
                    ? lhs.recipe < rhs.recipe
                    : rank(lhs.verdict) < rank(rhs.verdict)
            }
        }
    }

    /// For each recipe, the soonest-due food it would use, from lots that
    /// still hold something and fall inside the Use soon card's window
    /// (`Expiry.useSoonDays`), so the card and the tiles agree on "soon".
    ///
    /// A date already past is only suggested when the label called it a
    /// best-before or sell-by — a quality date. Food past a use-by date, or
    /// past an estimated date nobody read off a label, is never suggested
    /// as something to cook: that is a safety call the app can't make.
    func usesSoon() throws -> [Int64: UsesSoon] {
        let rows = try db.query("""
            SELECT ri.recipe_id, i.name AS ingredient, MIN(x.effective_date) AS due
              FROM recipe_ingredient ri
              JOIN recipe r       ON r.id = ri.recipe_id
              JOIN ingredient i   ON i.id = ri.ingredient_id
              JOIN product p      ON p.ingredient_id = ri.ingredient_id
              JOIN v_lot_expiry x ON x.product_id = p.id
              JOIN v_lot_balance b ON b.lot_id = x.lot_id
             WHERE r.archived_at IS NULL
               AND x.effective_date IS NOT NULL
               AND x.effective_date <= date('now', '+' || ? || ' days')
               AND (x.effective_date >= date('now')
                    OR x.expiry_kind IN ('best_before', 'sell_by'))
               AND (b.balance IS NULL OR b.balance > 0 OR b.unknown_events > 0)
             GROUP BY ri.recipe_id, ri.ingredient_id
             ORDER BY ri.recipe_id, due, i.name
            """, [.int(Int64(Expiry.useSoonDays))])

        var found: [Int64: UsesSoon] = [:]
        var counts: [Int64: Int] = [:]
        for row in rows {
            guard let recipe = row.int("recipe_id"), let name = row.string("ingredient"),
                  let due = row.string("due") else { continue }
            counts[recipe, default: 0] += 1
            if found[recipe] == nil {
                found[recipe] = UsesSoon(ingredient: name, date: due)
            }
        }
        return found.reduce(into: [:]) { result, entry in
            result[entry.key] = UsesSoon(ingredient: entry.value.ingredient,
                                         date: entry.value.date,
                                         others: (counts[entry.key] ?? 1) - 1)
        }
    }

    /// The amount to show beside "need": every product's balance added up
    /// when they all share a unit — the usual case, one brand or several
    /// bags of the same food — and nil when nothing is recorded.
    ///
    /// When brands are stored in different units (one rice by the gram, one
    /// by the bag), their numbers cannot be added as they stand, so what can
    /// be converted is shown in the recipe's unit instead. The verdict never
    /// reads this; it is only the line's working.
    static func onHand(_ sources: [IngredientSource], needUnit: String) -> (Double?, String?) {
        guard !sources.isEmpty else { return (nil, nil) }
        let units = Set(sources.map(\.baseUnit))
        if units.count == 1, let unit = units.first {
            let amounts = sources.compactMap(\.have)
            return (amounts.isEmpty ? nil : amounts.reduce(0, +), unit)
        }
        var total = 0.0
        var any = false
        for source in sources {
            switch contribution(of: source, toward: needUnit) {
            case .exact(let amount), .approximate(let amount):
                total += amount
                any = true
            case .unknown:
                continue
            }
        }
        return (any ? total : nil, needUnit)
    }
}
