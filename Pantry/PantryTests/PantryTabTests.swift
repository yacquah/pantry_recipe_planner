import Testing
import Foundation
import PantryCore
@testable import Pantry

/// A pantry row with only what a test cares about. Defaults describe a
/// perishable lot in the fridge, half full, with a label date.
private func lot(
    _ name: String, id: Int64 = 1, brand: String? = nil,
    balance: Double? = 50, total: Double? = 100, unit: String? = "g",
    date: String? = "2026-12-10", source: String? = "label", kind: String? = "use_by",
    shelfLife: String? = "perishable", place: String? = "fridge",
    opened: Bool? = false, frozen: Bool? = false
) -> InventoryItem {
    InventoryItem(
        lotId: id, productId: id, name: name, brand: brand, baseUnit: unit,
        balance: balance, unknownEvents: 0, capturedTotal: total,
        effectiveDate: date, expirySource: source, shelfLifeClass: shelfLife,
        expiryKind: kind, storedIn: place, isOpened: opened, isFrozen: frozen)
}

/// The grid's arithmetic: what each chip shows and counts, what a search
/// finds, and the two orders.
@MainActor
@Suite("Pantry grid — chips, search and order")
struct PantryGridTests {

    private let stock = [
        lot("Milk", id: 1, place: "fridge"),
        lot("Chicken wings", id: 2, place: "freezer"),
        lot("Honey", id: 3, brand: "Clover", place: "cupboard"),
        lot("Rice", id: 4, place: "cupboard"),
        // Written before places were recorded.
        lot("Old jar", id: 5, place: nil),
    ]

    @Test("each place chip counts the lots kept there, and All counts every lot")
    func chipCounts() {
        #expect(PantryGrid.count(stock, on: .all) == 5)
        #expect(PantryGrid.count(stock, on: .place(.fridge)) == 1)
        #expect(PantryGrid.count(stock, on: .place(.freezer)) == 1)
        #expect(PantryGrid.count(stock, on: .place(.cupboard)) == 2)
    }

    /// Rule 4: the places add up to All, less exactly the lots with no
    /// place — which is the number the screen says it left out.
    @Test("a lot with no place recorded is in All and in no place, and is counted as left out")
    func unplaced() {
        let places = StorageLocation.allCases.map { PantryGrid.count(stock, on: .place($0)) }
        #expect(PantryGrid.unplaced(stock) == 1)
        #expect(places.reduce(0, +) + PantryGrid.unplaced(stock) == PantryGrid.count(stock, on: .all))
        #expect(!PantryShelf.place(.cupboard).contains(stock[4]),
                "not recorded is never read as the cupboard")
    }

    @Test("the need-a-look pill shows exactly the lots with a question")
    func needsALook() {
        let flagged = [
            lot("Basmati rice", id: 10, balance: nil, total: nil),   // amount never recorded
            lot("Lipton box", id: 11, unit: nil),                    // no unit
            lot("Mystery", id: 12, shelfLife: nil),                   // how it keeps isn't set
        ]
        let all = stock + flagged
        #expect(PantryGrid.count(all, on: .needsALook) == 3)
        #expect(all.filter(PantryShelf.needsALook.contains).map(\.lotId) == [10, 11, 12])
    }

    @Test("search matches the name or the brand, ignoring capitals and accents")
    func search() {
        let crème = lot("Crème fraîche", id: 20)
        #expect(PantryGrid.matches(stock[2], query: "CLOVER"), "found by its brand")
        #expect(PantryGrid.matches(stock[2], query: "hon"))
        #expect(PantryGrid.matches(crème, query: "creme"))
        #expect(!PantryGrid.matches(stock[0], query: "honey"))
        #expect(PantryGrid.matches(stock[0], query: "   "), "an empty search finds everything")
    }

    @Test("a search looks through the whole pantry, whichever chip is chosen")
    func searchIgnoresShelf() {
        let found = PantryGrid.visible(stock, shelf: .place(.freezer), query: "honey", sort: .alphabetical)
        #expect(found.map(\.name) == ["Honey"])
        let shelf = PantryGrid.visible(stock, shelf: .place(.freezer), query: "", sort: .alphabetical)
        #expect(shelf.map(\.name) == ["Chicken wings"])
    }

    @Test("A–Z sorts the way Finder does, so 2 comes before 10")
    func alphabetical() {
        let items = [lot("Item 10", id: 1), lot("item 2", id: 2), lot("Apple", id: 3)]
        #expect(PantryGrid.sorted(items, by: .alphabetical).map(\.name) == ["Apple", "item 2", "Item 10"])
    }

    /// The same order the store and FEFO use: a known deadline outranks an
    /// unknown one, so undated lots go last, by name.
    @Test("soonest first puts dated lots in date order and undated ones last")
    func soonest() {
        let items = [
            lot("Rice", id: 1, date: nil, source: "not_applicable"),
            lot("Yogurt", id: 2, date: "2026-12-09"),
            lot("Basmati", id: 3, date: nil, source: "unknown"),
            lot("Milk", id: 4, date: "2026-12-03"),
            lot("Cream", id: 5, date: "2026-12-03"),
        ]
        #expect(PantryGrid.sorted(items, by: .soonest).map(\.name)
                == ["Cream", "Milk", "Yogurt", "Basmati", "Rice"])
    }
}

/// The Today cards' words: each headline, and the line that says what it
/// left out.
@MainActor
@Suite("Today cards — headlines and what they left out")
struct TodaySummaryTests {

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private let british = Locale(identifier: "en_GB")

    /// Tuesday 1 December 2026, mid-morning.
    private var tuesday: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
    }

    private func dated(_ date: String, id: Int = 1) -> ExpiryItem {
        ExpiryItem(lotId: id, item: "Food \(id)", effectiveDate: date, isMonthPrecision: false,
                   source: "label", kind: "use_by", daysLeft: 0,
                   shelfLifeClass: "perishable", shelfLifeDays: 5)
    }

    private func headline(_ dates: [String]) -> String {
        TodaySummary.useSoonHeadline(
            dates.enumerated().map { dated($1, id: $0) },
            today: tuesday, calendar: calendar, locale: british)
    }

    @Test("names the last day the card covers, so the day is true of every item")
    func byWeekday() {
        #expect(headline(["2026-12-02", "2026-12-03"]) == "2 to use by Thursday")
    }

    @Test("today, tomorrow and already past are said in words")
    func nearDays() {
        #expect(headline(["2026-12-01"]) == "1 to use today")
        #expect(headline(["2026-12-01", "2026-12-02"]) == "2 to use by tomorrow")
        #expect(headline(["2026-11-20"]) == "1 past its date")
        #expect(headline(["2026-11-20", "2026-11-30"]) == "2 past their date")
    }

    /// The card shows an icon and a few words instead of a headline; the
    /// function answers with the same words in case anything asks it.
    @Test("nothing coming up is said in a few words")
    func nothing() {
        #expect(headline([]) == "Nothing due soon")
        #expect(headline([]) == TodaySummary.useSoonEmpty)
    }

    /// The day the clocks go back in Los Angeles is 25 hours long. Counting
    /// hours would make the 2nd look one day away.
    @Test("days are counted on the calendar, across a clock change")
    func acrossClockChange() {
        let saturday = calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23))!
        #expect(TodaySummary.daysFrom(saturday, to: "2026-11-02", calendar: calendar) == 2)
        #expect(TodaySummary.daysFrom(saturday, to: "not a date", calendar: calendar) == nil)
    }

    /// The card shows three; the rest are one short line, not a sentence.
    @Test("the Use soon card says how many more, briefly, and only when there are more")
    func more() {
        #expect(TodaySummary.more(2) == "+2 more")
        #expect(TodaySummary.more(0) == nil)
        #expect(TodaySummary.more(-1) == nil, "fewer than three shown is not 'more'")
    }

    /// Basmati's amount was never recorded. It must not be counted as low —
    /// an unknown is not a level — and the card says nothing about it: the
    /// "need a look" pill under the cards is where it is counted.
    @Test("an unknown amount is never counted as low")
    func runningLow() {
        let stock = [
            lot("Tomato paste", id: 1, balance: 20, total: 100),   // 20% — low
            lot("Rice", id: 2, balance: 90, total: 100),           // 90% — fine
            lot("Basmati", id: 3, balance: nil, total: nil),       // unknown
        ]
        #expect(TodaySummary.runningLowCount(stock) == 1)
        #expect(TodaySummary.runningLowHeadline(stock) == "1 item")
    }

    /// The emptiest three things in a full cupboard are not running low.
    @Test("a full cupboard has nothing low, said in two words")
    func fullCupboard() {
        let stock = [lot("Rice", id: 1, balance: 90), lot("Honey", id: 2, balance: 60)]
        #expect(TodaySummary.runningLowCount(stock) == 0)
        #expect(TodaySummary.runningLowHeadline(stock) == "Nothing low")
        #expect(TodaySummary.runningLowEmpty == "Nothing low")
    }

    @Test("the low line is the store's own, so the card and the bars agree")
    func lowLine() {
        let threshold = Inventory.lowThreshold
        let justUnder = lot("A", id: 1, balance: (threshold - 0.01) * 100, total: 100)
        let atLine = lot("B", id: 2, balance: threshold * 100, total: 100)
        #expect(TodaySummary.runningLowCount([justUnder, atLine]) == 1)
    }

    @Test("how far through a lot is, in its own unit — or nothing when unknown")
    func amountOfTotal() {
        #expect(TodaySummary.amountOfTotal(lot("Paste", balance: 1020, total: 3400)) == "1,020 of 3,400 g"
                || TodaySummary.amountOfTotal(lot("Paste", balance: 1020, total: 3400)) == "1020 of 3400 g")
        #expect(TodaySummary.amountOfTotal(lot("Basmati", balance: nil, total: nil)) == nil)
    }

    /// ADR 004: only a yes is ready. "Probably" is check first.
    @Test("Cook tonight counts only a yes as ready; the 'of 4' says the rest")
    func cookTonight() {
        let verdicts: [Verdict] = [.yes, .probably, .cannotTell, .no]
        #expect(TodaySummary.cookHeadline(verdicts) == "1 of 4 ready")
        #expect(TodaySummary.cookHeadline([]) == "No recipes yet")
    }

    /// The card's empty state: a few words for "none is a yes" and for "there
    /// are no recipes", and nothing at all when a recipe is ready to show.
    @Test("Cook tonight with nothing ready says so in two or three words")
    func cookEmpty() {
        #expect(TodaySummary.cookEmpty([.yes, .no]) == nil, "a ready recipe is shown instead")
        #expect(TodaySummary.cookEmpty([.probably, .cannotTell, .no]) == "Nothing ready",
                "a probably is not ready (ADR 004)")
        #expect(TodaySummary.cookEmpty([]) == "No recipes yet")
    }
}

/// How the item page says a date and a question.
@MainActor
@Suite("Item page — dates and questions")
struct ItemWordingTests {

    /// ADR 001: a date the app worked out must never pass for one printed
    /// on the pack.
    @Test("a date always says where it came from")
    func provenance() {
        let label = ItemWording.dateWithProvenance(
            "2027-02-14", source: "label", kind: "best_before", monthOnly: false)
        #expect(label.hasPrefix("best before "))
        #expect(label.hasSuffix(" · from label"))

        let opened = ItemWording.dateWithProvenance(
            "2026-12-04", source: "derived_opened", kind: nil, monthOnly: false)
        #expect(opened.hasPrefix("around "), "an estimate says so before the date")
        #expect(opened.hasSuffix("estimated since opening"))

        #expect(ItemWording.dateWithProvenance(nil, source: "not_applicable", kind: nil,
                                               monthOnly: false) == "Doesn't expire")
    }

    @Test("no date is asked about, never left blank or made up")
    func unknownDate() {
        let answer = ItemWording.dateWithProvenance(nil, source: "unknown", kind: nil, monthOnly: false)
        #expect(answer.hasSuffix("?"))
    }

    /// The banner's question and the reason printed under it come from two
    /// places — the question here, the reason in PantryCore. This holds them
    /// together: a lot has a question exactly when it has a reason.
    @Test("every flagged lot has a question, and only flagged lots do")
    func questionsFollowReasons() {
        let lots = [
            lot("Fine"),
            lot("No unit", unit: nil),
            lot("No amount", balance: nil, total: nil),
            lot("No date", date: nil, source: "unknown"),
            lot("No class", shelfLife: nil),
            lot("No unit or amount", balance: nil, unit: nil),
        ]
        for item in lots {
            #expect((ItemWording.attentionQuestion(item) == nil) == (item.attentionReason == nil),
                    "\(item.name)")
        }
        #expect(ItemWording.attentionQuestion(lots[5]) == "What is it counted in?",
                "a unit is asked about first, as the reason is")
    }

    @Test("the label's kind of date in words")
    func kindWords() {
        #expect(ItemWording.kindWords("use_by") == "use by")
        #expect(ItemWording.kindWords("best_before") == "best before")
        #expect(ItemWording.kindWords("sell_by") == "sell by")
        #expect(ItemWording.kindWords(nil) == "dated")
    }
}

/// The same rules against the real starter pantry, through the store.
@MainActor
@Suite("Pantry tab — against the starter inventory")
struct PantryTabStarterTests {

    private func withStarter(_ body: (PantryStore) throws -> Void) rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pantry-tab-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PantryStore(databaseURL: url, schedulesNotifications: false)
        store.start()
        store.importStarterInventory()
        try body(store)
    }

    /// The UI test leans on this: the frozen wings are the starter pantry's
    /// only freezer item.
    @Test("the frozen wings are the only thing in the starter freezer")
    func freezer() {
        withStarter { store in
            let freezer = PantryGrid.visible(store.stock, shelf: .place(.freezer), query: "",
                                             sort: .alphabetical)
            #expect(freezer.map(\.name) == ["Chicken wing pieces"])
        }
    }

    @Test("the chips account for every lot")
    func chipsAddUp() {
        withStarter { store in
            let places = StorageLocation.allCases.reduce(0) {
                $0 + PantryGrid.count(store.stock, on: .place($1))
            }
            #expect(places + PantryGrid.unplaced(store.stock) == store.stock.count)
            #expect(!store.stock.isEmpty)
        }
    }

    /// The card counts low lots itself (the store's list stops at three), so
    /// it must agree with the store wherever the store's list is complete.
    @Test("the Running low count agrees with the store's own list")
    func runningLowAgrees() {
        withStarter { store in
            if store.runningLow.count < 3 {
                #expect(TodaySummary.runningLowCount(store.stock) == store.runningLow.count)
            }
        }
    }

    @Test("the amount says what it is out of, and what state it is in")
    func quantityContext() throws {
        try withStarter { store in
            let wings = try #require(store.stock.first { $0.name == "Chicken wing pieces" })
            let honey = try #require(store.stock.first { $0.name == "Honey" })
            let wingsDetail = try #require(store.detail(lotId: wings.lotId))
            let honeyDetail = try #require(store.detail(lotId: honey.lotId))

            #expect(ItemWording.quantityContext(wingsDetail) == "of 10 · frozen",
                    "a count is not said twice")
            // Nobody recorded whether the honey is open: neither "opened"
            // nor "unopened" is claimed.
            #expect(ItemWording.quantityContext(honeyDetail) == "of 340 g")
            #expect(ItemWording.opened(honeyDetail) == nil)
        }
    }
}
