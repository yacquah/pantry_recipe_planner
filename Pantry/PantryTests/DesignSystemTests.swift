import Testing
import Foundation
import UIKit
import SwiftUI
import PantryCore
@testable import Pantry

/// The badge on every tile. Pure, so each rule is checked against a fixed
/// day rather than whatever today happens to be.
@MainActor
@Suite("Expiry badge — when it goes, in a few characters")
struct ExpiryBadgeTests {

    /// A calendar in a zone with daylight saving, so a test that only passes
    /// in UTC would fail here.
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func badge(
        _ date: String?, source: String? = "label", kind: String? = "best_before",
        attention: Bool = false, today: Date? = nil
    ) -> ExpiryBadge {
        ExpiryBadge(effectiveDate: date, expirySource: source, expiryKind: kind,
                    needsAttention: attention, today: today ?? day(2026, 12, 1),
                    calendar: calendar)
    }

    // MARK: What cannot be answered

    @Test("no date that can be worked out is a question, never a guess")
    func unknown() {
        #expect(badge(nil, source: "unknown", kind: nil) == ExpiryBadge(text: "?", tone: .question))
        #expect(badge(nil, source: nil, kind: nil) == ExpiryBadge(text: "?", tone: .question))
    }

    /// Basmati rice: the class says it doesn't expire, but its amount was
    /// never recorded. With no date to show, the badge is where the grid
    /// asks.
    @Test("an item that needs attention and has no date is a question")
    func attentionWithoutDate() {
        #expect(badge(nil, source: "not_applicable", kind: nil, attention: true).tone == .question)
    }

    /// The Lipton box: unknown in every way but its label date. The date can
    /// still be stated, so it is.
    @Test("an item that needs attention but has a date shows the date")
    func attentionWithDate() {
        #expect(badge("2026-12-03", attention: true) == ExpiryBadge(text: "2 days", tone: .urgent))
    }

    @Test("a source that promises a date, with none that can be read, is a question")
    func unreadableDate() {
        #expect(badge(nil).tone == .question)
        #expect(badge("soon").tone == .question)
    }

    @Test("doesn't expire reads 'keeps', in grey")
    func keeps() {
        #expect(badge(nil, source: "not_applicable", kind: nil) == ExpiryBadge(text: "keeps", tone: .keeps))
    }

    // MARK: Days

    @Test("today, and the next three days, are urgent")
    func urgentDays() {
        #expect(badge("2026-12-01") == ExpiryBadge(text: "today", tone: .urgent))
        #expect(badge("2026-12-02") == ExpiryBadge(text: "1 day", tone: .urgent))
        #expect(badge("2026-12-04") == ExpiryBadge(text: "3 days", tone: .urgent))
    }

    @Test("four to fourteen days are soon")
    func soonDays() {
        #expect(badge("2026-12-05") == ExpiryBadge(text: "4 days", tone: .soon))
        #expect(badge("2026-12-15") == ExpiryBadge(text: "14 days", tone: .soon))
    }

    /// Late at night and early in the morning are the same day. The count is
    /// of calendar days on the phone, not of 24-hour stretches.
    @Test("the time of day does not move the count")
    func timeOfDay() {
        #expect(badge("2026-12-02", today: day(2026, 12, 1, hour: 23)).text == "1 day")
        #expect(badge("2026-12-02", today: day(2026, 12, 1, hour: 0)).text == "1 day")
    }

    /// 8 March 2026 is when the clocks go forward in Los Angeles, so that
    /// day is 23 hours long. Counting in hours would lose it.
    @Test("a clock change does not make a day count twice or vanish")
    func daylightSaving() {
        #expect(badge("2026-03-09", today: day(2026, 3, 7)).text == "2 days")
        #expect(badge("2026-11-02", today: day(2026, 10, 31)).text == "2 days")
    }

    // MARK: Past its date

    /// ADR 001: only a safety date is ever red once it has passed. A
    /// best-before past its date is "past", in orange, never "expired".
    @Test("a past use-by is red; a past best-before or sell-by is orange")
    func past() {
        #expect(badge("2026-11-30", kind: "use_by") == ExpiryBadge(text: "past", tone: .urgent))
        #expect(badge("2026-11-30", kind: "best_before") == ExpiryBadge(text: "past", tone: .soon))
        #expect(badge("2026-11-30", kind: "sell_by") == ExpiryBadge(text: "past", tone: .soon))
        #expect(badge("2026-11-30", source: "derived_sealed", kind: nil)
                == ExpiryBadge(text: "~past", tone: .soon))
        #expect(!badge("2025-01-01", kind: "best_before").text.contains("expired"))
    }

    // MARK: Months

    @Test("beyond two weeks it counts whole months, at least one")
    func months() {
        #expect(badge("2026-12-16") == ExpiryBadge(text: "1 mo", tone: .later),
                "fifteen days still says one month, never zero")
        #expect(badge("2027-01-01") == ExpiryBadge(text: "1 mo", tone: .later))
        #expect(badge("2027-02-14") == ExpiryBadge(text: "2 mo", tone: .later),
                "across a new year")
        #expect(badge("2028-09-07").text == "21 mo")
    }

    /// A month is counted once the same day of the month comes round, so the
    /// number never claims more time than there is.
    @Test("month boundaries round down, including short months")
    func monthBoundaries() {
        let jan31 = day(2027, 1, 31)
        #expect(badge("2027-02-28", today: jan31).text == "1 mo", "28 days: the minimum")
        #expect(badge("2027-03-30", today: jan31).text == "1 mo", "the 31st has not come round")
        #expect(badge("2027-03-31", today: jan31).text == "2 mo")
        #expect(badge("2026-12-31", today: day(2026, 11, 30)).text == "1 mo")
        #expect(badge("2027-02-28", today: day(2026, 11, 30)).text == "2 mo")
        #expect(badge("2028-02-29", today: day(2027, 2, 28)).text == "12 mo", "a leap day")
    }

    // MARK: Estimates

    /// ADR 001: a date the app worked out must never pass for one printed on
    /// the label.
    @Test("an estimated date carries a ~, a label date does not")
    func estimates() {
        #expect(badge("2026-12-03", source: "derived_opened", kind: nil).text == "~2 days")
        #expect(badge("2026-12-01", source: "derived_sealed", kind: nil).text == "~today")
        #expect(badge("2027-08-30", source: "derived_frozen", kind: nil).text == "~8 mo")
        #expect(badge("2026-12-03", source: "label").text == "2 days")
    }

    @Test("VoiceOver hears words, not symbols")
    func spoken() {
        #expect(badge(nil, source: "unknown", kind: nil).accessibilityLabel == "Expiry unknown")
        #expect(badge("2026-12-03", source: "derived_opened", kind: nil).accessibilityLabel
                == "About 2 days left, estimated")
        #expect(badge("2026-12-16").accessibilityLabel == "1 month left")
    }

    @Test("a pantry row gives the same badge as its parts")
    func fromItem() {
        let item = InventoryItem(
            lotId: 1, productId: 1, name: "Milk", brand: nil, baseUnit: "ml",
            balance: 1000, unknownEvents: 0, capturedTotal: 1000,
            effectiveDate: "2026-12-03", expirySource: "label", shelfLifeClass: "perishable",
            expiryKind: "use_by")
        let today = day(2026, 12, 1)
        #expect(ExpiryBadge(item, today: today)
                == ExpiryBadge(effectiveDate: "2026-12-03", expirySource: "label",
                               expiryKind: "use_by", needsAttention: false, today: today))
    }
}

@MainActor
@Suite("Item icons — a symbol for every product")
struct ItemIconTests {

    private func symbol(_ name: String, brand: String? = nil,
                        keeps: String? = nil, unit: String? = nil) -> String {
        ItemIcon(name: name, brand: brand, shelfLifeClass: keeps, baseUnit: unit).symbol
    }

    @Test("the wireframes' pictures: milk is a bottle, honey a hexagon, chicken a bird")
    func signature() {
        #expect(symbol("Milk") == "waterbottle.fill")
        #expect(symbol("Honey") == "hexagon.fill")
        #expect(symbol("Chicken thighs") == "bird.fill")
        #expect(symbol("Eggs") == "oval.portrait.fill")
        #expect(symbol("Spinach") == "leaf.fill")
        #expect(symbol("Olive oil") == "drop.fill")
        #expect(symbol("Hot sauce") == "flame.fill")
        #expect(symbol("Nutella") == "birthday.cake.fill")
    }

    /// The real pantry, awkward rows included.
    @Test("every starter item gets a picture of what it is")
    func starterPantry() {
        #expect(symbol("Jasmine rice") == "circles.hexagongrid.fill")
        #expect(symbol("Basmati rice") == "circles.hexagongrid.fill")
        #expect(symbol("Cheerios, cookies and creme") == "sun.horizon.fill",
                "cereal, not a cookie")
        #expect(symbol("Indomie instant noodles") == "water.waves")
        #expect(symbol("Tomato paste") == "cylinder.fill")
        #expect(symbol("UNRESOLVED - Lipton box") == "cup.and.saucer.fill", "Lipton is tea")
        #expect(symbol("Whey protein powder") == "dumbbell.fill")
        #expect(symbol("Crunchy Oats 'n Honey bars") == "rectangle.split.3x1.fill",
                "a bar, not oats and not honey")
        #expect(symbol("Hot cocoa mix, double chocolate") == "mug.fill",
                "cocoa before chocolate")
        #expect(symbol("Chicken wing pieces") == "bird.fill")
    }

    /// The table is read most specific first, and words are whole words.
    @Test("whole words, most specific first")
    func precedence() {
        #expect(symbol("Steak") == "frying.pan.fill", "not tea")
        #expect(symbol("Eggplant") == "carrot.fill", "not an egg")
        #expect(symbol("Graham crackers") == "popcorn.fill", "not ham")
        #expect(symbol("Peanut butter") == "birthday.cake.fill", "a spread, not butter")
        #expect(symbol("Butter") == "rectangle.fill")
        #expect(symbol("Cream cheese") == "triangle.fill", "cheese, not cream")
        #expect(symbol("Orange juice") == "waterbottle.fill")
        #expect(symbol("Potato chips") == "popcorn.fill", "a snack, not a vegetable")
        #expect(symbol("Egg noodles") == "water.waves")
        #expect(symbol("Barbecue sauce") == "drop.fill", "not a bar")
        #expect(symbol("Jalapeño peppers") == "flame.fill", "accents folded")
        #expect(symbol("Black beans") == "cylinder.fill")
        #expect(symbol("Greek yoghurt") == "cylinder.fill")
        #expect(symbol("Ground coffee") == "cup.and.heat.waves.fill")
        #expect(symbol("Sourdough bread") == "rectangle.roundedtop.fill")
    }

    @Test("a brand is tried when the name says nothing")
    func brand() {
        #expect(symbol("Spread", brand: "Nutella") == "birthday.cake.fill")
        #expect(symbol("Tomatoes", brand: "Lipton") == "cylinder.fill", "the name wins")
    }

    /// Nothing recognisable: a plain shape from how it keeps and what it is
    /// measured in, never a confident picture of the wrong food.
    @Test("unrecognised names fall back by class and unit")
    func fallbacks() {
        #expect(symbol("Hummus", keeps: "perishable", unit: "g") == "leaf.fill")
        #expect(symbol("Horchata", keeps: "perishable", unit: "ml") == "waterbottle.fill")
        #expect(symbol("Fish sauce thing", unit: "ml") == "fish.fill", "a keyword still wins")
        #expect(symbol("Vanilla extract", unit: "ml") == "drop.fill")
        #expect(symbol("Stock cubes", unit: "count") == "cylinder.fill")
        #expect(symbol("Dumplings", unit: "count") == "square.grid.2x2.fill")
        #expect(symbol("Pickles", keeps: "stable_until_opened", unit: "g") == "cylinder.fill")
        #expect(symbol("Lentil mix", keeps: "ambient_stable") == "cylinder.fill")
        #expect(symbol("Mystery", keeps: "ambient_stable", unit: "g") == "shippingbox.fill")
        #expect(symbol("Mystery") == "shippingbox.fill")
    }

    /// Purple means "the app can't answer this" and nothing else.
    @Test("no icon is ever purple")
    func neverPurple() {
        let tints = ItemIcon.rules.map(\.tint)
        #expect(!tints.contains(.purple))
        #expect(!tints.contains(.indigo))
    }
}

@MainActor
@Suite("Recipe icons")
struct RecipeIconTests {

    @Test("the dish decides the symbol, most specific first")
    func recipes() {
        #expect(RecipeIcon.symbol(for: "Chicken & rice traybake") == "oven.fill")
        #expect(RecipeIcon.symbol(for: "Spinach omelette") == "frying.pan.fill")
        #expect(RecipeIcon.symbol(for: "Tomato soup") == "mug.fill")
        #expect(RecipeIcon.symbol(for: "Wings and rice") == "bird.fill")
        #expect(RecipeIcon.symbol(for: "Noodle bowl") == "water.waves")
        #expect(RecipeIcon.symbol(for: "Jollof-ish rice") == "cooktop.fill")
        #expect(RecipeIcon.symbol(for: "Basmati side") == "cooktop.fill")
    }

    @Test("a name with nothing to go on gets a knife and fork")
    func fallback() {
        #expect(RecipeIcon.symbol(for: "Grandma's special") == "fork.knife")
        #expect(RecipeIcon.symbol(for: "") == "fork.knife")
    }
}

/// A misspelt symbol name renders as nothing at all, silently. Every name
/// the design system can hand out is checked against the symbols this iOS
/// actually ships.
@MainActor
@Suite("SF Symbols — every name exists")
struct SymbolTests {

    @Test("every icon, place and card symbol exists in this iOS")
    func everySymbolExists() {
        let names = ItemIcon.allSymbols
            .union(RecipeIcon.allSymbols)
            .union(StorageLocation.allCases.map(\.symbol))
            .union(Theme.TodayCard.allCases.flatMap { [$0.symbol, $0.watermark] })
            .union(["questionmark"])
        let missing = names.filter { UIImage(systemName: $0) == nil }
        #expect(missing.isEmpty, "not in SF Symbols: \(missing.sorted())")
        #expect(names.count > 30, "and the list is the real one, not empty")
    }
}

@MainActor
@Suite("Storage location — how it is shown")
struct LocationDisplayTests {

    @Test("each place has its own symbol")
    func symbols() {
        #expect(StorageLocation.fridge.symbol == "refrigerator")
        #expect(StorageLocation.freezer.symbol == "snowflake")
        #expect(StorageLocation.cupboard.symbol == "cabinet")
    }

    /// The fallback gives no reason, because it has none; it says what
    /// would make the suggestion better.
    @Test("the form explains a recommendation, and asks for Keeps on a fallback")
    func explanations() {
        #expect(LocationRecommendation.explanation(
            shelfLifeClass: nil, isOpened: false, isFrozen: false)
            == "Set Keeps for a better suggestion.")
        #expect(LocationRecommendation.explanation(
            shelfLifeClass: "perishable", isOpened: false, isFrozen: false)
            == "Recommended because it's perishable — change it any time.")
        #expect(LocationRecommendation.explanation(
            shelfLifeClass: "stable_until_opened", isOpened: true, isFrozen: false)
            .contains("opened"))
        #expect(LocationRecommendation.explanation(
            shelfLifeClass: nil, isOpened: false, isFrozen: true)
            == "Recommended because it's frozen — change it any time.")
    }
}
