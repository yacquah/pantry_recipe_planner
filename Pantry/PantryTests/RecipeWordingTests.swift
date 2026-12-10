import Testing
import Foundation
import PantryCore
@testable import Pantry

/// What the Recipes tab says, checked without a simulator.
///
/// The verdicts themselves are PantryCore's and tested there. These check the
/// sentences built on top of them — that a total always names what it left
/// out, that an unknown amount is never printed as a number, and that each
/// of the four verdicts gets its own kind of reason.
@MainActor
@Suite("Recipe wording")
struct RecipeWordingTests {

    /// Amounts here stay under a thousand, so no test depends on whether the
    /// simulator's locale writes a thousands separator.
    private func ingredient(
        _ name: String, need: Double = 100, unit: String = "g",
        have: Double? = 500, haveUnit: String? = "g",
        _ status: IngredientStatus, reason: String? = nil
    ) -> IngredientFacts {
        IngredientFacts(name: name, needQty: need, needUnit: unit, haveQty: have,
                        haveUnit: haveUnit, status: status, reason: reason)
    }

    // MARK: Amounts

    @Test("an unknown amount reads 'have unknown', never 'have 0'")
    func unknownIsNotZero() {
        let rice = ingredient("Basmati rice", need: 250, have: nil, .cannotTell,
                              reason: "quantity unknown")
        #expect(RecipeWording.comparison(rice) == "need 250 g · have unknown")
    }

    @Test("a known amount carries its own unit, which need not be the recipe's")
    func haveInItsOwnUnit() {
        let wings = ingredient("Chicken wing pieces", need: 200, have: 10, haveUnit: "count", .have)
        #expect(RecipeWording.comparison(wings) == "need 200 g · have 10 count")
    }

    @Test("with no unit on record, the bare number, as before the redesign")
    func noUnitOnRecord() {
        let rice = ingredient("Rice", need: 400, have: 900, haveUnit: nil, .have)
        #expect(RecipeWording.comparison(rice) == "need 400 g · have 900")
    }

    /// The coupling `amountIsUnknown` relies on, checked against the matcher
    /// itself. When one lot of two has no amount, SQL's SUM still returns
    /// the other's, so a number arrives — and it must not be shown as if it
    /// were the total.
    @Test("a partial sum the matcher calls unknown is shown as unknown")
    func partialSumIsUnknown() {
        let (status, reason) = Matcher.judge(need: 250, needUnit: "g", baseUnit: "g",
                                             have: 100, unknownEvents: 1,
                                             gramsEach: nil, bridge: nil)
        let rice = ingredient("Basmati rice", need: 250, have: 100, status, reason: reason)
        #expect(rice.amountIsUnknown)
        #expect(RecipeWording.comparison(rice) == "need 250 g · have unknown")
    }

    @Test("an amount that is known but cannot be compared is still shown")
    func knownButIncomparable() {
        let (status, reason) = Matcher.judge(need: 200, needUnit: "g", baseUnit: "count",
                                             have: 10, unknownEvents: 0,
                                             gramsEach: nil, bridge: nil)
        let wings = ingredient("Chicken wing pieces", need: 200, have: 10, haveUnit: "count",
                               status, reason: reason)
        #expect(status == .cannotTell)
        #expect(wings.amountIsUnknown == false)
        #expect(RecipeWording.comparison(wings) == "need 200 g · have 10 count")
    }

    // MARK: One reason per verdict

    @Test("YES gives the tally")
    func yesReason() {
        let line = RecipeWording.reason(verdict: .yes, ingredients: [
            ingredient("Jasmine rice", .have), ingredient("Tomato paste", .have),
        ])
        #expect(line == "2 of 2 confirmed")
    }

    @Test("PROBABLY names the estimate, a likely shortfall first")
    func probablyReason() {
        let enough = RecipeWording.reason(verdict: .probably, ingredients: [
            ingredient("Eggs", .have), ingredient("Spinach", .probably),
        ])
        #expect(enough == "Spinach estimated — probably enough")

        let short = RecipeWording.reason(verdict: .probably, ingredients: [
            ingredient("Spinach", .probably), ingredient("Wings", .probablyShort),
        ])
        #expect(short == "Wings estimated — may be short")
    }

    @Test("NOT ENOUGH names what is short, with both amounts")
    func shortReason() {
        let line = RecipeWording.reason(verdict: .no, ingredients: [
            ingredient("Rice", .have),
            ingredient("Tomato paste", need: 4, unit: "count", have: 2, haveUnit: "count", .short),
        ])
        #expect(line == "Tomato paste: need 4 count · have 2 count")
    }

    @Test("CAN'T TELL is asked as a question, with the unknown left unknown")
    func cannotTellReason() {
        let line = RecipeWording.reason(verdict: .cannotTell, ingredients: [
            ingredient("Olive oil", need: 30, unit: "ml", have: nil, haveUnit: nil,
                       .cannotTell, reason: "quantity unknown"),
        ])
        #expect(line == "Enough Olive oil? Need 30 ml · have unknown")
    }

    // MARK: Tally

    @Test("the tally counts only exact yeses as confirmed and names the rest")
    func tally() {
        let line = RecipeWording.tally([
            ingredient("A", .have), ingredient("B", .probably), ingredient("C", .probablyShort),
            ingredient("D", .short), ingredient("E", have: nil, .cannotTell),
        ])
        #expect(line == "1 of 5 confirmed · 2 estimated · 1 short · 1 couldn't be assessed")
        #expect(RecipeWording.tally([]) == "No ingredients recorded")
    }

    // MARK: Cook this

    @Test("only CAN'T TELL switches Cook this off, and it says why")
    func cookBlocked() {
        let rice = ingredient("Basmati rice", have: nil, .cannotTell, reason: "quantity unknown")
        #expect(RecipeWording.cookBlockedReason(verdict: .cannotTell, ingredients: [rice])
                == "A cook can't be recorded against a guess — Basmati rice: quantity unknown.")

        // Short is still offered: the cook sheet lists what is missing and
        // saves nothing, which is an answer in itself.
        for verdict in [Verdict.yes, .probably, .no] {
            #expect(RecipeWording.cookBlockedReason(verdict: verdict, ingredients: [rice]) == nil)
        }
    }

    // MARK: Not in your pantry (ADR 013)

    /// Nothing recorded is not none in the kitchen: a question, never "0".
    @Test("a food nobody has bought is asked about, not called short")
    func notInPantry() {
        let plantain = ingredient("Plantain", need: 2, unit: "count", have: nil, haveUnit: nil,
                                  .cannotTell, reason: Matcher.notInPantry)
        #expect(plantain.isNotInPantry)
        #expect(RecipeWording.comparison(plantain) == "need 2 count · not in your pantry")
        #expect(RecipeWording.reason(verdict: .cannotTell, ingredients: [plantain])
                == "Any Plantain? It isn't in your pantry yet")
        #expect(RecipeWording.cookBlockedReason(verdict: .cannotTell, ingredients: [plantain])
                == "Add some Plantain to your pantry first — there's no record of any.")
    }

    /// The app recognises the phrase by comparing it with PantryCore's, so
    /// the two are pinned together here: the matcher's own answer for an
    /// ingredient with no products must be the one the wording looks for.
    @Test("the wording recognises the matcher's own reason")
    func notInPantryPhrase() {
        let (status, reason) = Matcher.judgeAcross(need: 1, needUnit: "count", sources: [])
        let facts = IngredientFacts(name: "Plantain", needQty: 1, needUnit: "count",
                                    haveQty: nil, haveUnit: nil, status: status, reason: reason)
        #expect(facts.isNotInPantry)
    }
}

@MainActor
@Suite("Recipes banner")
struct RecipesBannerTests {

    private func entry(_ name: String, _ verdict: Verdict) -> RecipesBanner.Entry {
        RecipesBanner.Entry(name: name, verdict: verdict)
    }

    /// The banner is a summary: how many are ready, and which. The rest are
    /// counted by "of 4" and explained by their own tiles.
    @Test("the signed-off example: a count and the ready recipe, nothing more")
    func wireframe() {
        let banner = RecipesBanner([
            entry("Chicken & rice traybake", .yes),
            entry("Spinach omelette", .probably),
            entry("Honey garlic chicken", .cannotTell),
            entry("Tomato soup", .no),
        ])
        #expect(banner.headline == "1 of 4 recipes ready")
        #expect(banner.readyLine == "Chicken & rice traybake is ready")
    }

    @Test("every recipe ready is counted as such")
    func allReady() {
        let banner = RecipesBanner([entry("A", .yes), entry("B", .yes)])
        #expect(banner.headline == "2 of 2 recipes ready")
        #expect(banner.readyLine == "A is ready")
    }

    @Test("nothing ready is said in two words")
    func nothingReady() {
        let banner = RecipesBanner([entry("Soup", .no), entry("Side", .cannotTell)])
        #expect(banner.headline == "0 of 2 recipes ready")
        #expect(banner.readyLine == "Nothing ready")
    }

    /// ADR 004: an estimate may only ever say "probably". A flat "nothing
    /// ready" over a PROBABLY would be the false no the matcher exists to
    /// avoid.
    @Test("a PROBABLY is never reported as nothing ready")
    func probablyIsNotNothing() {
        let banner = RecipesBanner([entry("Omelette", .probably), entry("Soup", .no)])
        #expect(banner.readyLine == "Nothing confirmed — Omelette probably is")
    }

    @Test("one recipe is a recipe, not recipes")
    func singular() {
        #expect(RecipesBanner([entry("A", .yes)]).headline == "1 of 1 recipe ready")
    }
}

/// The wording against the real starter pantry, through the store, so the
/// whole path — the matcher's rows, the units filled in from the pantry, the
/// sentences — is checked as the screen will see it.
@MainActor
@Suite("Recipes from the starter pantry")
struct StarterRecipesTests {

    private func withStarterStore(_ body: (PantryStore) throws -> Void) rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("recipes-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }

        // Notifications off, or the first scheduled alert asks for
        // permission and the test hangs.
        let store = PantryStore(databaseURL: url, schedulesNotifications: false)
        store.start()
        store.importStarterInventory()
        try body(store)
    }

    @Test("the banner over the starter pantry")
    func banner() {
        withStarterStore { store in
            let banner = RecipesBanner(matches: store.recipes)
            #expect(banner.headline == "3 of 4 recipes ready")
            // Not alphabetical any more: the Indomie's best-before (4 Sep
            // 2026) has passed, a quality date, so Noodle bowl uses food
            // that wants using and leads the ready recipes (ADR 014).
            #expect(banner.readyLine == "Noodle bowl is ready")
            #expect(store.recipes.first?.usesSoon?.ingredient == "Instant noodles")
        }
    }

    @Test("Basmati side is a question, and cannot be cooked")
    func basmati() throws {
        try withStarterStore { store in
            let match = try #require(store.recipes.first { $0.recipe == "Basmati side" })
            let facts = match.facts
            #expect(match.verdict == .cannotTell)
            #expect(RecipeWording.reason(verdict: match.verdict, ingredients: facts)
                    == "Enough Basmati rice? Need 250 g · have unknown")
            #expect(RecipeWording.cookBlockedReason(verdict: match.verdict, ingredients: facts) != nil)
        }
    }

    @Test("the wings are counted, so their amount says count")
    func wingsInTheirUnit() throws {
        try withStarterStore { store in
            let match = try #require(store.recipes.first { $0.recipe == "Noodle bowl" })
            let wings = try #require(match.facts.first { $0.name == "Chicken wings" })
            #expect(RecipeWording.comparison(wings) == "need 200 g · have 10 count")
        }
    }
}

/// The cook sheet's and the tiles' new words (ADR 014).
@Suite("Recipe wording — servings, food due soon, typed amounts")
struct RecipeEditingWordingTests {

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// 10 December 2026, midday UTC.
    private let today = Date(timeIntervalSince1970: 1_796_904_000)

    @Test("due soon is said in days, and a passed date plainly",
          arguments: [("2026-12-10", "today"), ("2026-12-11", "tomorrow"),
                      ("2026-12-13", "3 days"), ("2026-12-08", "past its date")])
    func due(date: String, words: String) {
        #expect(RecipeWording.due(date, today: today, calendar: utc) == words)
    }

    @Test("the tile's line names the food, with +N for the rest")
    func line() {
        let one = UsesSoon(ingredient: "Spinach", date: "2026-12-11")
        let two = UsesSoon(ingredient: "Tomato paste", date: "2026-12-13", others: 1)
        #expect(RecipeWording.useSoonLine(one, today: today, calendar: utc) == "Spinach · tomorrow")
        #expect(RecipeWording.useSoonLine(two, today: today, calendar: utc) == "Tomato paste +1 · 3 days")
        #expect(RecipeWording.useSoonSpoken(two, today: today, calendar: utc)
                == "Use soon: Tomato paste and 1 more, due 3 days")
        #expect(RecipeWording.useSoonSpoken(UsesSoon(ingredient: "Yoghurt", date: "2026-12-01"),
                                            today: today, calendar: utc)
                == "Use soon: Yoghurt, past its date")
    }

    @Test("servings read the way the cook sheet shows them")
    func servings() {
        #expect(RecipeWording.cookingFor(3) == "Cooking for 3")
        #expect(RecipeWording.recipeServes(2) == "Recipe serves 2")
        #expect(RecipeWording.ingredientsHeading(servings: 4) == "Ingredients · serves 4")
    }

    /// The bug this fixes: "1,5" typed in a comma region was thrown away.
    @Test("a typed amount is read in the phone's own style")
    func amounts() {
        let france = Locale(identifier: "fr_FR")
        let us = Locale(identifier: "en_US")
        #expect(AmountText.parse("1,5", locale: france) == 1.5)
        #expect(AmountText.parse("1.5", locale: us) == 1.5)
        #expect(AmountText.parse(" 550 ", locale: us) == 550)
        #expect(AmountText.parse("0", locale: us) == 0, "0 means left out, and is an answer")
        #expect(AmountText.parse("", locale: us) == nil)
        #expect(AmountText.parse("abc", locale: us) == nil)
        #expect(AmountText.parse("-2", locale: us) == nil)
        #expect(AmountText.format(1.5, locale: france) == "1,5")
        #expect(AmountText.format(1_000, locale: us) == "1000")
    }
}

