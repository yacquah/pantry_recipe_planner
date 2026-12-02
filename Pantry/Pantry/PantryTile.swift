import SwiftUI
import PantryCore

/// One lot in the pantry grid: its icon, its name, how much is left, the
/// bar, and one badge saying when it goes.
///
/// One badge, and no provenance line. A tile is for spotting the three
/// things in forty that need doing, so it carries only the signal; where a
/// date came from, and everything else, is on the item page the tile opens.
/// Two rules still hold at this size: an unknown amount says "unknown" with
/// no bar (rule 3), and an estimated date carries its "~" (`ExpiryBadge`).
///
/// A flagged lot with no date already shows the purple "?" badge. One whose
/// date is known keeps the date — a deadline is the more urgent news — and
/// gets a small purple question mark by its name instead, so ADR 002's flag
/// is never hidden behind a date.
struct PantryTile: View {
    let item: InventoryItem
    var today: Date = .now

    private var badge: ExpiryBadge { ExpiryBadge(item, today: today) }

    /// Flagged, but the badge is busy saying when it goes.
    private var flaggedBesideDate: Bool {
        item.needsAttention && badge.tone != .question
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                IconTile(ItemIcon(item), size: 40)
                Spacer(minLength: 4)
                Badge(badge)
            }
            Spacer(minLength: 10)
            // Two lines, because real names are long — "Hot cocoa mix,
            // double chocolate" cut to one line is just "Hot cocoa mix, d…".
            // The space above takes up the slack, so a one-line name sits
            // just above its amount as it would anyway.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if flaggedBesideDate {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(StatusTone.question.color)
                }
            }
            QuantityText(item: item)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            RemainingBar(fraction: item.remainingFraction, height: 4)
                .padding(.top, 8)
        }
        .padding(14)
        // A floor tall enough for a two-line name, so every tile in a row is
        // the same height. A floor, not a fixed height: at the larger text
        // sizes the tile grows rather than clipping its own name.
        .frame(maxWidth: .infinity, minHeight: 158, alignment: .topLeading)
        .cardBackground(cornerRadius: Theme.Radius.tile)
        .contentShape(.rect(cornerRadius: Theme.Radius.tile, style: .continuous))
    }

    /// What VoiceOver says after the name: "340 g, keeps, needs a look".
    var accessibilitySummary: String {
        let amount = item.balance.map { balance in
            "\(balance.formatted(.number.precision(.fractionLength(0...1)))) \(item.baseUnit ?? "")"
        }
        var parts = [amount ?? "amount unknown", badge.accessibilityLabel]
        if item.needsAttention {
            parts.append("needs a look: \(item.attentionReason ?? "")")
        }
        return parts.joined(separator: ", ")
    }
}
