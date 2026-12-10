import Foundation
import PantryCore

/// When an item goes, in the fewest characters that stay honest: "2 days",
/// "~3 mo", "today", "keeps", "?". What a tile has room for.
///
/// A pure value worked out from the facts PantryCore already gives — the
/// date the app goes by, where that date came from, the kind of date on the
/// label, and whether something about the lot is unknown — with today passed
/// in, so every case can be checked without waiting for a calendar.
///
/// It drops the provenance a full row spells out ("worked out from opened"),
/// but never contradicts it. Three rules carry over:
///
/// - **An estimate says so.** A date the app worked out rather than read off
///   a label gets a leading "~" (ADR 001: a derived date must never pass for
///   a printed one).
/// - **A best-before never says expired.** Past it, the badge says "past" in
///   orange; only a past use-by, a safety date, is red. Telling people good
///   food has expired is how a waste-reducing app causes waste.
/// - **Unknown is a question, not a guess.** No date that can be stated
///   gives "?" in purple, never a made-up number.
struct ExpiryBadge: Equatable {
    let text: String
    let tone: StatusTone

    /// The badge for a lot.
    ///
    /// - Parameters:
    ///   - effectiveDate: The date the app goes by, "YYYY-MM-DD", or nil.
    ///   - expirySource: `label`, `derived_sealed`/`_opened`/`_frozen`,
    ///     `not_applicable` or `unknown`, as `v_lot_expiry` reports it.
    ///   - expiryKind: `use_by`, `best_before` or `sell_by` for a label date.
    ///   - needsAttention: Whether the lot has an open question
    ///     (`InventoryItem.needsAttention`).
    ///   - today: The day to count from. Injected, so tests can fix it.
    ///   - calendar: Whose "today" that is. The phone's, outside tests.
    init(
        effectiveDate: String?, expirySource: String?, expiryKind: String?,
        needsAttention: Bool, today: Date, calendar: Calendar = .current
    ) {
        // Nothing can be said: the chain found no date, or there is an open
        // question and no date to show in spite of it. A lot that doesn't
        // expire but whose amount nobody recorded is still a question — the
        // badge is where the pantry grid shows that something needs asking.
        guard let source = expirySource, source != "unknown",
              !(needsAttention && effectiveDate == nil) else {
            self.init(text: "?", tone: .question)
            return
        }
        if source == "not_applicable" {
            self.init(text: "keeps", tone: .keeps)
            return
        }
        // A source that promises a date, with none that can be read, is a
        // question too. Better "?" than a badge that invents one.
        guard let date = effectiveDate,
              let days = Self.days(from: today, to: date, calendar: calendar) else {
            self.init(text: "?", tone: .question)
            return
        }

        let estimate = source == "label" ? "" : "~"
        switch days {
        case ..<0:
            // A use-by is about safety; anything else past its date is about
            // quality, and is "past", not "expired", in orange (ADR 001).
            self.init(text: estimate + "past", tone: expiryKind == "use_by" ? .urgent : .soon)
        case 0:
            self.init(text: estimate + "today", tone: .urgent)
        case 1...3:
            self.init(text: estimate + (days == 1 ? "1 day" : "\(days) days"), tone: .urgent)
        case 4...14:
            self.init(text: estimate + "\(days) days", tone: .soon)
        default:
            let months = Self.wholeMonths(from: today, to: date, calendar: calendar) ?? 1
            self.init(text: estimate + "\(max(months, 1)) mo", tone: .later)
        }
    }

    /// The badge for a pantry row.
    init(_ item: InventoryItem, today: Date = .now) {
        self.init(effectiveDate: item.effectiveDate, expirySource: item.expirySource,
                  expiryKind: item.expiryKind, needsAttention: item.needsAttention,
                  today: today)
    }

    init(text: String, tone: StatusTone) {
        self.text = text
        self.tone = tone
    }

    /// What VoiceOver reads. "~2 days" spoken aloud is "tilde two days",
    /// which says nothing, so the words are written out.
    var accessibilityLabel: String {
        if text == "?" { return "Expiry unknown" }
        if text == "keeps" { return "Doesn't expire" }

        let estimated = text.hasPrefix("~")
        let plain = estimated ? String(text.dropFirst()) : text
        let words: String
        switch plain {
        case "past":  words = "past its date"
        case "today": words = "goes today"
        case "1 mo":  words = "1 month left"
        default:      words = plain.replacingOccurrences(of: " mo", with: " months") + " left"
        }
        return estimated ? "About \(words), estimated" : words
    }

    // MARK: Counting days

    // The stored date is a civil date — a day on a calendar, with no time and
    // no zone. Today is an instant, so it is first turned into the day it is
    // on the phone's calendar. Both are then counted in UTC, where every day
    // is 24 hours long, so a clock change can never make a day count twice.

    /// Days from today to a stored date, counted as above. Internal rather
    /// than private so the Recipes tab's "due soon" line counts days the
    /// same way the badges do.
    static func days(from today: Date, to date: String, calendar: Calendar) -> Int? {
        guard let start = civilDay(today, calendar: calendar),
              let end = civilDay(date) else { return nil }
        return utc.dateComponents([.day], from: start, to: end).day
    }

    /// Whole months from today to the date: a month counts once the same day
    /// of the month is reached. 1 December to 14 February is two months; to
    /// 31 January it is one; and 31 January to 28 February is none yet,
    /// because the 31st has not come round — the badge then shows its
    /// minimum of one month. Rounding down keeps "2 mo" from ever meaning
    /// less than two months.
    private static func wholeMonths(from today: Date, to date: String, calendar: Calendar) -> Int? {
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        guard let end = parts(date), let year = now.year, let month = now.month,
              let day = now.day else { return nil }
        let months = (end.year - year) * 12 + (end.month - month)
        return end.day < day ? months - 1 : months
    }

    private static func civilDay(_ instant: Date, calendar: Calendar) -> Date? {
        let day = calendar.dateComponents([.year, .month, .day], from: instant)
        return utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day))
    }

    private static func civilDay(_ text: String) -> Date? {
        guard let p = parts(text) else { return nil }
        return utc.date(from: DateComponents(year: p.year, month: p.month, day: p.day))
    }

    /// "2027-02-14" as numbers, or nil for anything that is not that shape.
    /// Only the first ten characters are read, so a timestamp works too.
    private static func parts(_ text: String) -> (year: Int, month: Int, day: Int)? {
        let pieces = text.prefix(10).split(separator: "-")
        guard pieces.count == 3, let year = Int(pieces[0]), let month = Int(pieces[1]),
              let day = Int(pieces[2]), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        return (year, month, day)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}
