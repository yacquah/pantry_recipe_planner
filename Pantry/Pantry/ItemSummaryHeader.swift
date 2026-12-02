import SwiftUI
import PantryCore

/// The item a sheet is about, at the top of it: its icon, its name, how much
/// is on hand and the bar.
///
/// The sheets that record something — Ate some, Threw it out, Recount, I
/// opened it, I froze it — open over the grid or the item page, which they
/// then cover. This keeps what they are about in sight, drawn the way the
/// tile drew it, so a sheet opened from the wrong tile is obvious before
/// anything is saved. Same rules as the tile: "unknown" and no bar when the
/// amount was never recorded.
struct ItemSummaryHeader: View {
    let item: InventoryItem

    var body: some View {
        HStack(spacing: 12) {
            IconTile(ItemIcon(item), size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.headline)
                HStack(spacing: 4) {
                    Text("On hand")
                        .foregroundStyle(.secondary)
                    QuantityText(item: item)
                }
                .font(.subheadline)
                RemainingBar(fraction: item.remainingFraction, height: 4)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
