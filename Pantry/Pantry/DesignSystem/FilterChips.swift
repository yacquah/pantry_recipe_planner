import SwiftUI

/// One choice in a row of `FilterChips`: what it selects, what it says, and
/// how many things it would show.
struct FilterChip<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    /// How many items the chip would show. Nil leaves the number off — for a
    /// choice whose count is not known, a missing number is honest and a
    /// zero would not be (rule 3).
    var count: Int? = nil
    var symbol: String? = nil

    var id: Value { value }
}

/// A row of glass chips that choose one value: All, Fridge, Freezer,
/// Cupboard on the pantry; whatever a screen needs elsewhere.
///
/// Generic over what is selected, so the pantry can filter by an optional
/// place (nil for All) and another screen by an enum of its own, with the
/// same look. The selected chip is tinted with the accent; the others are
/// clear glass. Each chip is a real button with the selected trait, so
/// VoiceOver reads "Fridge, 3, selected".
///
/// The chips sit in one `GlassEffectContainer`, which is what lets neighbouring
/// glass shapes blend and morph as the selection moves, instead of each chip
/// being its own separate pane. Scrolls sideways when the chips outgrow the
/// screen — larger text sizes get there quickly.
struct FilterChips<Value: Hashable>: View {
    let chips: [FilterChip<Value>]
    @Binding var selection: Value

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        button(for: chip)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func button(for chip: FilterChip<Value>) -> some View {
        let selected = chip.value == selection
        return Button {
            selection = chip.value
        } label: {
            HStack(spacing: 4) {
                if let symbol = chip.symbol {
                    Image(systemName: symbol)
                }
                Text(chip.title)
                    .fontWeight(.semibold)
                if let count = chip.count {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8))
                                                  : AnyShapeStyle(.secondary))
                }
            }
            .font(.subheadline)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(selected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                     in: .capsule)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("filter-\(chip.title)")
    }
}

#Preview("Filter chips") {
    @Previewable @State var place: String? = nil
    FilterChips(
        chips: [
            FilterChip(value: nil, title: "All", count: 12),
            FilterChip(value: "fridge", title: "Fridge", count: 4, symbol: "refrigerator"),
            FilterChip(value: "freezer", title: "Freezer", count: 1, symbol: "snowflake"),
            FilterChip(value: "cupboard", title: "Cupboard", count: 7, symbol: "cabinet"),
        ],
        selection: $place
    )
    .padding()
}
