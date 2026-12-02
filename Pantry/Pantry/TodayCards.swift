import SwiftUI
import PantryCore

// The three coloured cards at the top of the pantry, each answering one of
// the day's questions: what to use up, what is running out, and what can be
// cooked. Their words come from `TodaySummary`, where they are tested; these
// views only lay them out.
//
// They are summaries, so each carries a headline and its items and nothing
// else — no line of what the answer left out. That was Yaw's call on
// 2 December, and the reason it is safe is just below the cards: the purple
// "need a look" pill counts everything the app couldn't place (see
// `TodaySummary`). When a card has nothing to say, it says so in a few words
// beside an icon, the same way on all three.

/// What to use up soonest: the big card.
struct UseSoonCard: View {
    let report: ExpiryReport
    /// The pantry's rows, for each dated item's icon and badge — the report's
    /// own rows don't say whether a lot has a question hanging over it.
    let stock: [InventoryItem]
    var today: Date = .now

    /// Enough to act on from the top of the screen. The rest are first in
    /// the grid under Soonest, and the card says how many.
    static let shown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(text: Theme.TodayCard.useSoon.title,
                        symbol: Theme.TodayCard.useSoon.symbol)
                    .foregroundStyle(.white.opacity(0.9))
                if !report.items.isEmpty {
                    Text(TodaySummary.useSoonHeadline(report.items, today: today))
                        .font(.title.bold())
                        .fontDesign(.rounded)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if report.items.isEmpty {
                CardEmptyState(symbol: "checkmark.seal.fill", text: TodaySummary.useSoonEmpty)
            } else {
                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        ForEach(report.items.prefix(Self.shown), id: \.lotId) { item in
                            // A link by value, not by destination: the row only
                            // says which lot, and the stack decides what to show.
                            NavigationLink(value: ItemRoute(lotId: Int64(item.lotId))) {
                                UseSoonRow(item: item, lot: lot(for: item), today: today)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let more = TodaySummary.more(report.items.count - Self.shown) {
                    Text(more)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { TodayCardBackground(card: .useSoon, watermarkSize: 150) }
        .clipShape(.rect(cornerRadius: Theme.Radius.hero, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func lot(for item: ExpiryItem) -> InventoryItem? {
        stock.first { $0.lotId == Int64(item.lotId) }
    }
}

/// One item on the Use soon card: icon, name, and the same badge its tile
/// wears. Where the date came from is on the item's page, one tap away; the
/// badge already marks an estimate with "~", which is the part that matters
/// at a glance.
private struct UseSoonRow: View {
    let item: ExpiryItem
    let lot: InventoryItem?
    let today: Date

    var body: some View {
        HStack(spacing: 12) {
            IconTile(icon, size: 36)
            Text(item.item)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 8)
            Badge(badge)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .glassEffect(.regular.interactive(),
                     in: .rect(cornerRadius: Theme.Radius.inset, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var icon: ItemIcon {
        if let lot { return ItemIcon(lot) }
        return ItemIcon(name: item.item, shelfLifeClass: item.shelfLifeClass, baseUnit: nil)
    }

    /// The tile's badge exactly, when the lot's row is to hand.
    private var badge: ExpiryBadge {
        if let lot { return ExpiryBadge(lot, today: today) }
        return ExpiryBadge(effectiveDate: item.effectiveDate, expirySource: item.source,
                           expiryKind: item.kind, needsAttention: false, today: today)
    }
}

/// What is running out: a count, and the emptiest lot with its bar.
struct RunningLowCard: View {
    let stock: [InventoryItem]
    /// The emptiest lot below the line, as the store ranks it — nil in a
    /// full cupboard, which is the right answer and is left empty.
    let lowest: InventoryItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: Theme.TodayCard.runningLow.title,
                    symbol: Theme.TodayCard.runningLow.symbol)
                .foregroundStyle(.white.opacity(0.9))
            if lowest != nil {
                Text(TodaySummary.runningLowHeadline(stock))
                    .font(.title2.bold())
                    .fontDesign(.rounded)
                    .foregroundStyle(.white)
            }
            Spacer(minLength: 2)
            if let lowest {
                NavigationLink(value: ItemRoute(lotId: lowest.lotId)) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lowest.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let amount = TodaySummary.amountOfTotal(lowest) {
                            Text(amount)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        RemainingBar(fraction: lowest.remainingFraction, height: 5)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .glassEffect(.regular.interactive(),
                                 in: .rect(cornerRadius: Theme.Radius.control, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
            } else {
                // A full cupboard is an answer, not a hole to fill with the
                // emptiest things in it — so it is said, briefly.
                CardEmptyState(symbol: "checkmark.circle.fill", text: TodaySummary.runningLowEmpty)
                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { TodayCardBackground(card: .runningLow) }
        .clipShape(.rect(cornerRadius: Theme.Radius.todayCard, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// What can be cooked: how many are ready, and the first that is.
///
/// Display only. Taking you to the Recipes tab would need the tab selection,
/// which lives in ContentView; until that is shared, the card answers the
/// question and the tab bar is one tap away.
struct CookTonightCard: View {
    let recipes: [RecipeMatch]

    private var firstReady: RecipeMatch? {
        recipes.first { $0.verdict == .yes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: Theme.TodayCard.cookTonight.title,
                    symbol: Theme.TodayCard.cookTonight.symbol)
                .foregroundStyle(.white.opacity(0.9))
            if let empty = TodaySummary.cookEmpty(recipes.map(\.verdict)) {
                Spacer(minLength: 2)
                // A cart when there are recipes but none is ready, because
                // that is what "nothing ready" means: a store run.
                CardEmptyState(symbol: recipes.isEmpty ? "fork.knife" : "cart", text: empty)
                Spacer(minLength: 0)
            } else {
                Text(TodaySummary.cookHeadline(recipes.map(\.verdict)))
                    .font(.title2.bold())
                    .fontDesign(.rounded)
                    .foregroundStyle(.white)
                Spacer(minLength: 2)
            }
            if let firstReady {
                HStack(spacing: 8) {
                    Image(systemName: RecipeIcon.symbol(for: firstReady.recipe))
                        .font(.subheadline)
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text(firstReady.recipe)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .glassEffect(.regular,
                             in: .rect(cornerRadius: Theme.Radius.control, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { TodayCardBackground(card: .cookTonight) }
        .clipShape(.rect(cornerRadius: Theme.Radius.todayCard, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// What a card shows when it has nothing to report: an icon and a few words,
/// laid out the same on all three cards so "nothing here" reads as one idea.
///
/// The icon is decoration — the words carry the meaning — so VoiceOver reads
/// only the words.
private struct CardEmptyState: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.title.weight(.semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.title3.bold())
                .fontDesign(.rounded)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
