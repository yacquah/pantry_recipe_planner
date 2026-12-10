import Foundation

/// How much is in one lot, and how trustworthy that number is.
public struct LotBalance: Sendable {
    public let lotId: Int64
    public let productId: Int64
    public let productName: String
    public let baseUnit: String?
    public let balance: Double?
    public let unknownEvents: Int
    public let effectiveDate: String?
}

/// One lot's contribution to a planned draw.
public struct Draw: Sendable {
    public let lotId: Int64
    public let productId: Int64
    public let productName: String
    public let amount: Double        // positive: how much leaves the lot
    public let unit: String
    public let precision: String

    public init(
        lotId: Int64, productId: Int64, productName: String,
        amount: Double, unit: String, precision: String
    ) {
        self.lotId = lotId
        self.productId = productId
        self.productName = productName
        self.amount = amount
        self.unit = unit
        self.precision = precision
    }

    /// The same draw with a different amount, and the precision that a
    /// human-supplied number earns.
    ///
    /// ADR 003: a recipe amount is a *default*, not a decision. One tap
    /// accepts it and it stays `derived`; typing a real number makes it
    /// `measured`, because somebody looked. Overwriting the amount without
    /// upgrading the precision would lose the fact that they did.
    /// The same draw, recorded as a number somebody gave rather than one
    /// worked out — for an amount typed on the cook sheet.
    public func measured() -> Draw {
        Draw(lotId: lotId, productId: productId, productName: productName,
             amount: amount, unit: unit, precision: "measured")
    }

    public func amended(to newAmount: Double) -> Draw {
        Draw(lotId: lotId, productId: productId, productName: productName,
             amount: newAmount, unit: unit,
             precision: newAmount == amount ? precision : "measured")
    }
}

/// One ingredient of a planned cook: how much of it, and which packs.
public struct PlannedIngredient: Sendable, Identifiable {
    public var id: Int64 { ingredientId }
    public let ingredientId: Int64
    public let name: String
    /// What will be recorded, in the recipe's unit: the recipe's amount
    /// scaled to the servings and rounded, or what the person typed. This is
    /// the number the cook sheet shows — the same one the ledger gets.
    public let amount: Double
    public let unit: String
    /// The recipe's amount at these servings, before anything was typed.
    public let suggested: Double
    /// A number somebody typed, recorded as measured rather than derived.
    public let overridden: Bool
    /// Typed as 0: left out this time. Nothing is drawn, nothing is short.
    public let skipped: Bool
    /// The packs it comes from, first-expiring first.
    public let draws: [Draw]

    public init(ingredientId: Int64, name: String, amount: Double, unit: String,
                suggested: Double, overridden: Bool = false, skipped: Bool = false,
                draws: [Draw] = []) {
        self.ingredientId = ingredientId
        self.name = name
        self.amount = amount
        self.unit = unit
        self.suggested = suggested
        self.overridden = overridden
        self.skipped = skipped
        self.draws = draws
    }
}

/// What cooking a recipe would do, before anything is written.
public struct CookPlan: Sendable, Identifiable {
    /// The recipe it plans, which is what identifies it — you cannot be
    /// part-way through cooking the same recipe twice at once.
    public var id: Int64 { recipeId }

    public let recipeId: Int64
    public let recipeName: String
    /// Every pack drawn on, across every ingredient — what `execute` writes.
    public let draws: [Draw]
    public let problems: [String]
    /// The same draws, grouped by ingredient, for the cook sheet.
    public let ingredients: [PlannedIngredient]
    /// How many this plan cooks for, and how many the recipe is written for.
    public let servings: Int
    public let recipeServings: Int

    public init(recipeId: Int64, recipeName: String, draws: [Draw], problems: [String],
                ingredients: [PlannedIngredient] = [], servings: Int = 1, recipeServings: Int = 1) {
        self.recipeId = recipeId
        self.recipeName = recipeName
        self.draws = draws
        self.problems = problems
        self.ingredients = ingredients
        self.servings = servings
        self.recipeServings = recipeServings
    }

    public var isSatisfiable: Bool { problems.isEmpty }

    /// The same plan with one lot's amount changed.
    ///
    /// Public so a screen can offer the editable default ADR 003 requires. The
    /// problems are carried over untouched: they describe whether the recipe
    /// can be made at all, and letting an edit clear them would turn "you do
    /// not have this" into "you do" by typing.
    public func amending(lotId: Int64, to amount: Double) -> CookPlan {
        CookPlan(
            recipeId: recipeId,
            recipeName: recipeName,
            draws: draws.map { $0.lotId == lotId ? $0.amended(to: amount) : $0 },
            problems: problems,
            ingredients: ingredients,
            servings: servings,
            recipeServings: recipeServings
        )
    }
}

/// The write path: everything that removes food from the ledger.
///
/// Split into plan and execute on purpose. A plan can be shown, checked, and
/// tested without touching the database, which is what makes `--dry-run`
/// trivial rather than a second code path that drifts.
public struct Consumption {
    private let db: Database

    public init(db: Database) { self.db = db }

    public enum Failure: Error, CustomStringConvertible {
        case noSuchLot(Int64)
        case noSuchRecipe(String)
        case notSatisfiable(recipe: String, problems: [String])
        case cannotConvert(product: String, from: String, to: String)
        case stockChanged(recipe: String)

        public var description: String {
            switch self {
            case .noSuchLot(let id):
                return "no lot with id \(id)"
            case .noSuchRecipe(let name):
                return "no recipe called '\(name)'"
            case .notSatisfiable(let recipe, let problems):
                return "cannot cook '\(recipe)':\n  - " + problems.joined(separator: "\n  - ")
            case .stockChanged:
                return "Your pantry changed while this was open, so nothing was " +
                       "recorded. Check the amounts and cook it again."
            case .cannotConvert(let product, let from, let to):
                return "\(product): no way to convert \(from) into \(to) — no piece weight recorded"
            }
        }
    }

    // MARK: - Reading

    /// Lots holding a product, in FEFO order: first expired, first out.
    ///
    /// Undated lots sort last, because a known deadline outranks an unknown
    /// one (ADR 001). Cooking should burn down the thing that dies soonest.
    public func lots(forProduct productId: Int64) throws -> [LotBalance] {
        try db.query("""
            SELECT b.lot_id, b.product_id, p.canonical_name, p.base_unit,
                   b.balance, b.unknown_events, x.effective_date
              FROM v_lot_balance b
              JOIN product p       ON p.id = b.product_id
              LEFT JOIN v_lot_expiry x ON x.lot_id = b.lot_id
             WHERE b.product_id = ?
             ORDER BY (x.effective_date IS NULL), x.effective_date, b.lot_id
            """, [.int(productId)]
        ).map {
            LotBalance(
                lotId: $0.int("lot_id") ?? 0,
                productId: $0.int("product_id") ?? 0,
                productName: $0.string("canonical_name") ?? "?",
                baseUnit: $0.string("base_unit"),
                balance: $0.double("balance"),
                unknownEvents: Int($0.int("unknown_events") ?? 0),
                effectiveDate: $0.string("effective_date")
            )
        }
    }

    public func balance(ofLot lotId: Int64) throws -> LotBalance {
        let rows = try db.query("""
            SELECT b.lot_id, b.product_id, p.canonical_name, p.base_unit,
                   b.balance, b.unknown_events, NULL AS effective_date
              FROM v_lot_balance b
              JOIN product p ON p.id = b.product_id
             WHERE b.lot_id = ?
            """, [.int(lotId)])

        guard let row = rows.first else { throw Failure.noSuchLot(lotId) }
        return LotBalance(
            lotId: row.int("lot_id") ?? lotId,
            productId: row.int("product_id") ?? 0,
            productName: row.string("canonical_name") ?? "?",
            baseUnit: row.string("base_unit"),
            balance: row.double("balance"),
            unknownEvents: Int(row.int("unknown_events") ?? 0),
            effectiveDate: nil
        )
    }

    // MARK: - Converting a recipe requirement into base units

    /// How much of a product a recipe needs, expressed in that product's own
    /// base unit, plus how well the resulting number is known.
    ///
    /// Pure, so every branch is checkable without a database.
    public static func requirement(
        recipeQuantity: Double,
        recipeUnit: String,
        baseUnit: String,
        gramsEach: Double?
    ) -> (amount: Double, precision: String)? {

        if recipeUnit == baseUnit {
            // Counting is exact; measuring out 400 g of rice from a bag is not.
            return (recipeQuantity, baseUnit == "count" ? "measured" : "derived")
        }

        guard let gramsEach, gramsEach > 0 else { return nil }

        if recipeUnit == "g", baseUnit == "count" {
            // You cannot take 2.016 wings. Round to whole pieces, and never
            // to zero — needing a little still means taking one.
            let pieces = (recipeQuantity / gramsEach).rounded()
            return (max(1, pieces), "derived")
        }

        if recipeUnit == "count", baseUnit == "g" {
            return (recipeQuantity * gramsEach, "derived")
        }

        return nil
    }

    // MARK: - Cooking

    /// Plans the active recipe with this name, at its own servings — the
    /// CLI's way in.
    public func planCook(recipeNamed name: String) throws -> CookPlan {
        let rows = try db.query(
            "SELECT id FROM recipe WHERE name = ? AND archived_at IS NULL", [.text(name)])
        guard let id = rows.first?.int("id") else { throw Failure.noSuchRecipe(name) }
        return try planCook(recipeId: id)
    }

    /// Amounts as the cook sheet shows them and the ledger records them:
    /// whole units, half up, and never below one (ADR 014). A third of
    /// 1,000 g is 333 g, 1.5 eggs is 2, and 0.4 g of saffron is 1 g — a
    /// recipe that asks for a little still takes something.
    public static func rounded(_ amount: Double) -> Double {
        max(1, amount.rounded(.toNearestOrAwayFromZero))
    }

    /// What cooking a recipe would take off the shelf.
    ///
    /// - `servings`: how many it's cooked for; nil is the recipe's own.
    ///   Every amount scales by servings ÷ the recipe's, then is `rounded`.
    /// - `overrides`: amounts the person typed, by ingredient id, in the
    ///   recipe's unit — "used different amounts". A typed number that
    ///   differs from the suggestion is recorded as measured (ADR 003); a 0
    ///   means that ingredient was left out, and is neither drawn nor short.
    public func planCook(recipeId: Int64, servings: Int? = nil,
                         overrides: [Int64: Double] = [:]) throws -> CookPlan {
        guard let recipe = try db.query(
            "SELECT id, name, servings FROM recipe WHERE id = ?", [.int(recipeId)]).first,
              let name = recipe.string("name")
        else { throw Failure.noSuchRecipe("#\(recipeId)") }

        let recipeServings = max(1, Int(recipe.int("servings") ?? 1))
        let cooking = max(1, servings ?? recipeServings)
        let factor = Double(cooking) / Double(recipeServings)

        // A line asks for an ingredient (ADR 013), and any product of it can
        // supply it — whichever bag expires first, whatever its brand.
        let lines = try db.query("""
            SELECT ri.ingredient_id, i.name AS ingredient, ri.qty, ri.unit
              FROM recipe_ingredient ri
              JOIN ingredient i ON i.id = ri.ingredient_id
             WHERE ri.recipe_id = ?
             ORDER BY i.name, i.id
            """, [.int(recipeId)])

        var planned: [PlannedIngredient] = []
        var problems: [String] = []

        for line in lines {
            let ingredientId = line.int("ingredient_id") ?? 0
            let ingredient = line.string("ingredient") ?? "?"
            let recipeUnit = line.string("unit") ?? "?"
            let suggested = Self.rounded((line.double("qty") ?? 0) * factor)

            let typed = overrides[ingredientId]
            if let typed, typed <= 0 {
                planned.append(PlannedIngredient(
                    ingredientId: ingredientId, name: ingredient, amount: 0, unit: recipeUnit,
                    suggested: suggested, overridden: true, skipped: true))
                continue
            }
            let overridden = typed.map { abs($0 - suggested) > 1e-9 } ?? false
            let wanted = overridden ? typed! : suggested

            let (draws, lineProblems) = try drawDown(
                ingredientId: ingredientId, ingredient: ingredient,
                quantity: wanted, unit: recipeUnit)
            let recorded = overridden ? draws.map { $0.measured() } : draws
            planned.append(PlannedIngredient(
                ingredientId: ingredientId, name: ingredient, amount: wanted, unit: recipeUnit,
                suggested: suggested, overridden: overridden, draws: recorded))
            problems.append(contentsOf: lineProblems)
        }

        return CookPlan(recipeId: recipeId, recipeName: name,
                        draws: planned.flatMap(\.draws), problems: problems,
                        ingredients: planned, servings: cooking, recipeServings: recipeServings)
    }

    /// Takes `quantity` of an ingredient, in the recipe's unit, from its
    /// packs, first-expiring first across every brand — and says what
    /// stands in the way if that can't be done.
    private func drawDown(ingredientId: Int64, ingredient: String,
                          quantity: Double, unit recipeUnit: String) throws -> ([Draw], [String]) {
        let lots = try supply(ofIngredient: ingredientId)

        // A product is drawn from only if every one of its lots has a known
        // amount and its unit can serve the recipe's — the same per-product
        // rule the matcher judges by, so a recipe it calls cookable can
        // always be planned. An unknown "ate some" makes a lot's number an
        // upper bound, not a floor, and drawing on it would put a confident
        // number into the ledger on no evidence.
        var unusable: [Int64: String] = [:]
        var unusableOrder: [Int64] = []
        for lot in lots where unusable[lot.productId] == nil {
            let problem: String?
            if lot.balance == nil || lot.unknownEvents > 0 {
                problem = "\(lot.productName): lot \(lot.lotId) has an unknown quantity"
            } else if lot.baseUnit == nil {
                problem = "\(lot.productName): no base unit recorded"
            } else if let base = lot.baseUnit, Self.requirement(
                recipeQuantity: 1, recipeUnit: recipeUnit,
                baseUnit: base, gramsEach: lot.gramsEach) == nil {
                problem = "\(lot.productName): needs \(recipeUnit), stored as \(base), no piece weight"
            } else {
                problem = nil
            }
            if let problem {
                unusable[lot.productId] = problem
                unusableOrder.append(lot.productId)
            }
        }

        // What is still needed is tracked in the recipe's unit, because
        // each product converts to it differently.
        var draws: [Draw] = []
        var remaining = quantity
        for lot in lots where unusable[lot.productId] == nil {
            if remaining <= 1e-9 { break }
            guard let available = lot.balance, let baseUnit = lot.baseUnit,
                  available > 0,
                  let need = Self.requirement(recipeQuantity: remaining, recipeUnit: recipeUnit,
                                              baseUnit: baseUnit, gramsEach: lot.gramsEach)
            else { continue }

            let take = min(available, need.amount)
            draws.append(Draw(
                lotId: lot.lotId, productId: lot.productId, productName: lot.productName,
                amount: take, unit: baseUnit, precision: need.precision))

            // This lot covered everything still needed — in its own unit,
            // rounding included — so the line is done. Converting back would
            // leave a sliver (2 wings are 198 g of 200 g) and take a third
            // wing for it.
            if take >= need.amount - 1e-9 {
                remaining = 0
            } else {
                remaining -= Self.inRecipeUnit(take, baseUnit: baseUnit,
                                               recipeUnit: recipeUnit, gramsEach: lot.gramsEach)
            }
        }

        guard remaining > 1e-9 else { return (draws, []) }
        if !unusableOrder.isEmpty {
            return (draws, unusableOrder.compactMap { unusable[$0] })
        }
        if lots.isEmpty {
            return (draws, ["\(ingredient): \(Matcher.notInPantry)"])
        }
        return (draws, [String(format: "%@: short by %g %@", ingredient, remaining, recipeUnit)])
    }

    /// One lot of an ingredient, with what converting it needs.
    struct SupplyLot {
        let lotId: Int64
        let productId: Int64
        let productName: String
        let baseUnit: String?
        let balance: Double?
        let unknownEvents: Int
        let gramsEach: Double?
    }

    /// Every lot of every product of an ingredient, in FEFO order across all
    /// of them — the first to expire is the first used, whatever the brand.
    func supply(ofIngredient ingredientId: Int64) throws -> [SupplyLot] {
        try db.query("""
            SELECT b.lot_id, b.product_id, p.canonical_name, p.base_unit,
                   b.balance, b.unknown_events, w.grams_each
              FROM v_lot_balance b
              JOIN product p             ON p.id = b.product_id
              LEFT JOIN v_lot_expiry x   ON x.lot_id = b.lot_id
              LEFT JOIN v_piece_weight w ON w.product_id = p.id
             WHERE p.ingredient_id = ?
             ORDER BY (x.effective_date IS NULL), x.effective_date, b.lot_id
            """, [.int(ingredientId)]
        ).map {
            SupplyLot(
                lotId: $0.int("lot_id") ?? 0,
                productId: $0.int("product_id") ?? 0,
                productName: $0.string("canonical_name") ?? "?",
                baseUnit: $0.string("base_unit"),
                balance: $0.double("balance"),
                unknownEvents: Int($0.int("unknown_events") ?? 0),
                gramsEach: $0.double("grams_each")
            )
        }
    }

    /// An amount taken from a lot, said in the recipe's unit.
    static func inRecipeUnit(_ amount: Double, baseUnit: String, recipeUnit: String,
                             gramsEach: Double?) -> Double {
        if baseUnit == recipeUnit { return amount }
        guard let gramsEach, gramsEach > 0 else { return 0 }
        if baseUnit == "count", recipeUnit == "g" { return amount * gramsEach }
        if baseUnit == "g", recipeUnit == "count" { return amount / gramsEach }
        return 0
    }

    /// Writes a plan to the ledger. All of it, or none of it.
    @discardableResult
    public func execute(_ plan: CookPlan, force: Bool = false) throws -> [String] {
        guard plan.isSatisfiable || force else {
            throw Failure.notSatisfiable(recipe: plan.recipeName, problems: plan.problems)
        }

        let now = Timestamp.instant()
        var ids: [String] = []

        try db.transaction {
            // The plan was made when the sheet opened; anything may have
            // been eaten or recounted since. Checked again here, inside the
            // write, so a stale plan can never take more than a pack holds —
            // all of it or none, as ever.
            for draw in plan.draws {
                let current = try balance(ofLot: draw.lotId)
                guard let left = current.balance, current.unknownEvents == 0,
                      left + 1e-9 >= draw.amount else {
                    throw Failure.stockChanged(recipe: plan.recipeName)
                }
            }
            for draw in plan.draws {
                let id = UUIDv7.generate()
                try db.run("""
                    INSERT INTO pantry_event
                        (id, lot_id, product_id, delta_base_unit, reason,
                         qty_precision, recipe_id, occurred_at, device_id)
                    VALUES (?, ?, ?, ?, 'COOK', ?, ?, ?, 'cli')
                    """,
                    [.text(id), .int(draw.lotId), .int(draw.productId),
                     .double(-draw.amount), .text(draw.precision),
                     .int(plan.recipeId), .text(now)]
                )
                ids.append(id)
            }
        }
        return ids
    }

    // MARK: - The other ways food leaves

    @discardableResult
    public func waste(
        lotId: Int64, quantity: Double, reason: String, precision: String = "estimated"
    ) throws -> String {
        try single(lotId: lotId, delta: -quantity, reason: "WASTE",
                   wasteReason: reason, precision: precision)
    }

    @discardableResult
    public func consume(
        lotId: Int64, quantity: Double, precision: String = "estimated"
    ) throws -> String {
        try single(lotId: lotId, delta: -quantity, reason: "CONSUME",
                   wasteReason: nil, precision: precision)
    }

    /// A recount. Records what was actually observed, and becomes the
    /// checkpoint every later event is measured from (ADR 005).
    @discardableResult
    public func adjust(
        lotId: Int64, observed: Double, precision: String = "estimated"
    ) throws -> String {
        let current = try balance(ofLot: lotId)

        // The delta is the correction needed to reach what the eyes saw. When
        // the previous balance was unknown there is no correction to state —
        // NULL is honest, and the observation stands on its own.
        let delta: SQLValue = current.balance.map { .double(observed - $0) } ?? .null
        let precisionValue: SQLValue = current.balance == nil ? .null : .text(precision)

        let id = UUIDv7.generate()
        try db.run("""
            INSERT INTO pantry_event
                (id, lot_id, product_id, delta_base_unit, reason,
                 qty_precision, observed_qty, occurred_at, device_id)
            VALUES (?, ?, ?, ?, 'ADJUSTMENT', ?, ?, ?, 'cli')
            """,
            [.text(id), .int(lotId), .int(current.productId), delta,
             precisionValue, .double(observed), .text(Timestamp.instant())]
        )
        return id
    }

    private func single(
        lotId: Int64, delta: Double, reason: String,
        wasteReason: String?, precision: String
    ) throws -> String {
        let lot = try balance(ofLot: lotId)
        let id = UUIDv7.generate()
        try db.run("""
            INSERT INTO pantry_event
                (id, lot_id, product_id, delta_base_unit, reason,
                 waste_reason, qty_precision, occurred_at, device_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'cli')
            """,
            [.text(id), .int(lotId), .int(lot.productId), .double(delta),
             .text(reason), wasteReason.map { SQLValue.text($0) } ?? .null,
             .text(precision), .text(Timestamp.instant())]
        )
        return id
    }
}
