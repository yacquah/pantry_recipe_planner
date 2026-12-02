import Foundation
import PantryCore

/// The words on the three Today cards: a headline that answers the card's
/// question, and the line under it that says what the answer left out.
///
/// That second line is not decoration. Modelling rule 4 says every total
/// states its exclusions, so a card that says "1 item running low" must also
/// say how many items it could not rank. Each function here is pure — the
/// store's data and the day in, a sentence out — so every case is tested
/// without a simulator or a calendar that keeps moving.
enum TodaySummary {

    // MARK: Use soon

    /// "2 to use by Thursday": how many, and the last day the card covers.
    ///
    /// The day named is the latest date among the items, so "by Thursday"
    /// is true of every one of them. Counted in days on the phone's calendar,
    /// the same way the badges count, so the card and the tiles under it
    /// never disagree about whether something goes today.
    ///
    /// Takes the report's items rather than the report, because the items
    /// can be built in a test and the report cannot (PantryCore gives it no
    /// public initialiser).
    ///
    /// - Parameter window: How far ahead the report looked. The store asks
    ///   for three days (`PantryStore.reload`); passed in so the empty case
    ///   says the number it was actually given.
    static func useSoonHeadline(
        _ items: [ExpiryItem], window: Int = 3, today: Date,
        calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let count = items.count
        guard count > 0 else { return "Nothing to use in the next \(window) days" }

        let days = items.compactMap { daysFrom(today, to: $0.effectiveDate, calendar: calendar) }
        guard let latest = days.max() else { return "\(count) to use soon" }

        switch latest {
        // Every one is already past. "Past its date", never "expired": most
        // of these are best-befores, and calling good food expired is how a
        // waste-reducing app causes waste (ADR 001).
        case ..<0: return count == 1 ? "1 past its date" : "\(count) past their date"
        case 0:    return "\(count) to use today"
        case 1:    return "\(count) to use by tomorrow"
        default:
            let day = calendar.date(byAdding: .day, value: latest,
                                    to: calendar.startOfDay(for: today)) ?? today
            var style = Date.FormatStyle.dateTime.weekday(.wide)
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            return "\(count) to use by \(day.formatted(style.locale(locale)))"
        }
    }

    /// "12 items · 2 don't expire · 1 couldn't be assessed" — the report's
    /// `lotsTotal`, `notApplicable` and `excludedUnknown`.
    static func useSoonExclusions(total: Int, notApplicable: Int, unknown: Int) -> String {
        [
            plural(total, "item", "items"),
            "\(notApplicable) " + (notApplicable == 1 ? "doesn't expire" : "don't expire"),
            "\(unknown) couldn't be assessed",
        ].joined(separator: " · ")
    }

    /// One line under an item on the card: the date and where it came from,
    /// never a bare date (ADR 001). "use by 3 Dec · from label",
    /// "around 4 Dec · estimated".
    static func useSoonDetail(_ item: ExpiryItem) -> String {
        ItemWording.dateWithProvenance(
            item.effectiveDate, source: item.source, kind: item.kind,
            monthOnly: item.isMonthPrecision)
    }

    // MARK: Running low

    /// How many lots are below the low line.
    ///
    /// Counted here rather than read off `store.runningLow`, because that
    /// list is capped at three for display and a card saying "3" when there
    /// are five would be a confident wrong number. The line is the same one
    /// the store and the bars use, `Inventory.lowThreshold`, and lots whose
    /// amount is unknown are never counted as low: an unknown is not a level.
    static func runningLowCount(_ stock: [InventoryItem]) -> Int {
        stock.filter { item in
            item.remainingFraction.map { $0 < Inventory.lowThreshold } ?? false
        }.count
    }

    /// Lots that could not be put on the scale at all.
    static func notRanked(_ stock: [InventoryItem]) -> Int {
        stock.filter { $0.remainingFraction == nil }.count
    }

    /// "1 item", or "Nothing low" — which is the right answer to a full
    /// cupboard, not a gap to fill with the three emptiest things in it.
    static func runningLowHeadline(_ stock: [InventoryItem]) -> String {
        let count = runningLowCount(stock)
        return count == 0 ? "Nothing low" : plural(count, "item", "items")
    }

    /// "1 not ranked · quantity unknown", or how many were checked when
    /// nothing was left out.
    static func runningLowExclusions(_ stock: [InventoryItem]) -> String {
        let unranked = notRanked(stock)
        return unranked == 0
            ? "All \(stock.count) checked"
            : "\(unranked) not ranked · quantity unknown"
    }

    /// "1020 of 3400 g": how far through the lot is, in its own unit.
    /// Nil when either end is unknown — such a lot is never on this card.
    static func amountOfTotal(_ item: InventoryItem) -> String? {
        guard let balance = item.balance, let total = item.capturedTotal else { return nil }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        let unit = item.baseUnit.map { " \($0)" } ?? ""
        return "\(balance.formatted(style)) of \(total.formatted(style))\(unit)"
    }

    // MARK: Cook tonight

    // These take the recipes' verdicts rather than the recipes, for the same
    // reason as the Use soon headline: a verdict can be written in a test,
    // and a RecipeMatch cannot be built outside PantryCore.

    /// "1 of 4 ready". Only a yes counts as ready: a "probably" is the
    /// matcher saying check first (ADR 004), not a promise.
    static func cookHeadline(_ verdicts: [Verdict]) -> String {
        guard !verdicts.isEmpty else { return "No recipes yet" }
        let ready = verdicts.filter { $0 == .yes }.count
        return "\(ready) of \(verdicts.count) ready"
    }

    /// "1 probably · 1 can't tell · 1 short": the recipes the headline did
    /// not count as ready, by why. Nil when every recipe is ready, because
    /// then nothing was left out.
    static func cookExclusions(_ verdicts: [Verdict]) -> String? {
        let parts = [
            (Verdict.probably, "probably"),
            (Verdict.cannotTell, "can't tell"),
            (Verdict.no, "short"),
        ].compactMap { verdict, words -> String? in
            let count = verdicts.filter { $0 == verdict }.count
            return count == 0 ? nil : "\(count) \(words)"
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Helpers

    static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    /// Days from today to a stored civil date ("YYYY-MM-DD"), on the given
    /// calendar. Nil for anything that is not that shape.
    ///
    /// The stored date has no time and no zone, so it is placed on the
    /// phone's calendar as the start of that day and compared with the start
    /// of today; `Calendar` counts the days between, clock changes included.
    static func daysFrom(_ today: Date, to text: String, calendar: Calendar) -> Int? {
        let pieces = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 3,
              let day = calendar.date(from: DateComponents(
                  year: pieces[0], month: pieces[1], day: pieces[2])) else { return nil }
        return calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: day)).day
    }
}
