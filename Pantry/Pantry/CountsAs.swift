import SwiftUI
import PantryCore

/// The "Counts as" row's state: the suggestion, until the person picks.
///
/// Plain data, so the rules — what the row shows, what gets saved — are
/// checked by a test rather than by tapping. The suggestion itself is not
/// stored: it is worked out from the name each time the form is drawn, so
/// it follows the name being typed until a pick replaces it.
struct CountsAs: Equatable {

    struct Pick: Equatable {
        let ref: IngredientRef
        let name: String
    }

    /// What the person chose, in the picker or by tapping the offer. Nil
    /// follows the suggestion.
    private(set) var picked: Pick?

    mutating func pick(_ ref: IngredientRef, name: String) {
        picked = Pick(ref: ref, name: name)
    }

    /// What the row shows.
    struct Shown: Equatable {
        /// The food's name; "" when there is no name to suggest from yet.
        let name: String
        /// Saving will create this food.
        let isNew: Bool
        /// A partial match, offered for a tap and never applied by itself
        /// (ADR 013): "Coconut Milk" may end in "Milk", but it isn't milk.
        let offer: IngredientChoice?
        /// The food to tick in the picker.
        let selectedId: Int64?
    }

    func shown(_ suggestion: IngredientSuggestion, among choices: [IngredientChoice]) -> Shown {
        if let picked {
            switch picked.ref {
            case .existing(let id):
                return Shown(name: picked.name, isNew: false, offer: nil, selectedId: id)
            case .named(let name):
                let existing = choices.first { $0.nameKey == NameKey.normalize(name) }
                return Shown(name: existing?.name ?? name, isNew: existing == nil,
                             offer: nil, selectedId: existing?.id)
            }
        }
        switch suggestion {
        case .match(let choice):
            return Shown(name: choice.name, isNew: false, offer: nil, selectedId: choice.id)
        case .maybe(let choice, let newName):
            return Shown(name: newName, isNew: true, offer: choice, selectedId: nil)
        case .new(let name):
            return Shown(name: name, isNew: !name.isEmpty, offer: nil, selectedId: nil)
        }
    }

    /// What the capture records: the pick, or the suggestion's default —
    /// which for a partial match is the new food, not the offer.
    func ref(_ suggestion: IngredientSuggestion) -> IngredientRef {
        picked?.ref ?? suggestion.defaultRef
    }
}

/// One row: "Counts as  [New] Basmati Rice  ›", and under it, when only part
/// of the name matched, the food it might be as a chip to tap.
struct CountsAsRow: View {
    let store: PantryStore
    let suggestion: IngredientSuggestion
    @Binding var countsAs: CountsAs

    @State private var picking = false

    var body: some View {
        let shown = countsAs.shown(suggestion, among: store.ingredients)

        VStack(alignment: .leading, spacing: 8) {
            Button {
                picking = true
            } label: {
                HStack(spacing: 8) {
                    Text("Counts as")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if shown.isNew {
                        Text("New")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .foregroundStyle(.tint)
                            .background(Theme.accent.opacity(0.14), in: .capsule)
                    }
                    Text(shown.name.isEmpty ? "Same as the name" : shown.name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Counts as")
            .accessibilityValue(shown.isNew ? "new food, \(shown.name)" : shown.name)
            .accessibilityHint("Choose which food recipes count this as")
            .accessibilityIdentifier("counts-as")

            if let offer = shown.offer {
                Button {
                    countsAs.pick(.existing(offer.id), name: offer.name)
                } label: {
                    Label("\(offer.name)?", systemImage: "link")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityHint("Counts this as \(offer.name) instead of a new food")
                .accessibilityIdentifier("counts-as-offer")
            }
        }
        .sheet(isPresented: $picking) {
            IngredientPicker(store: store, selectedId: shown.selectedId) { ref, name in
                countsAs.pick(ref, name: name)
            }
        }
    }

    /// Said once, under the row, wherever it appears.
    static let footer = "Recipes count every item that counts as the same food, whatever the brand."
}
