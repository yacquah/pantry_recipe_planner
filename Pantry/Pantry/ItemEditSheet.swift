import SwiftUI
import PantryCore

/// Correcting what was recorded about an item: the facts, never the events.
///
/// Name, brand, Keeps and unit belong to the product, so a change here
/// changes every purchase of it. The label date belongs to this lot alone.
/// Nothing on this sheet touches the ledger — how much there is, and what
/// happened to it, are put right by a recount, which is a new entry rather
/// than an edit (ADR 003).
struct ItemEditSheet: View {
    let store: PantryStore
    let detail: LotDetail

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var brand: String
    /// Nil is "Not sure yet", as on the capture forms.
    @State private var shelfLifeClass: String?
    /// Only ever edited when it starts as nil; see the unit section.
    @State private var baseUnit: String?
    @State private var hasDate: Bool
    @State private var expiresOn: Date
    @State private var expiryKind: String
    @State private var refusal: String?
    /// Products already using the new name under another brand, while the
    /// "keep both?" question is up. Empty means no question.
    @State private var lookalikes: [String] = []
    /// What it counts as (ADR 013). Starts as the food it counts as now;
    /// a pick here re-links the product when the sheet saves.
    @State private var countsAs = CountsAs()
    private let currentIngredient: IngredientChoice?

    /// Starts from the item exactly as stored, so that "has anything
    /// changed" is a comparison with the database rather than with a guess.
    init(store: PantryStore, detail: LotDetail) {
        self.store = store
        self.detail = detail
        let item = detail.item
        _name = State(initialValue: item.name)
        _brand = State(initialValue: item.brand ?? "")
        _shelfLifeClass = State(initialValue: item.shelfLifeClass)
        _baseUnit = State(initialValue: item.baseUnit)
        _hasDate = State(initialValue: detail.expiresOn != nil)
        _expiresOn = State(initialValue:
            detail.expiresOn.flatMap { CaptureSheet.iso.date(from: $0) } ?? Date())
        _expiryKind = State(initialValue: detail.expiryKind ?? "best_before")
        currentIngredient = store.ingredient(ofProduct: item.productId)
    }

    var body: some View {
        NavigationStack {
            Form {
                preview

                if let refusal {
                    Section {
                        Label(refusal, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    TextField("Name", text: $name)
                    TextField("Brand (optional)", text: $brand)
                } header: {
                    Text("Product")
                } footer: {
                    Text("Name, brand, Keeps and unit belong to the product, so "
                         + "they change for every purchase of it. What was typed "
                         + "when it was added is kept either way.")
                }

                Section {
                    CountsAsRow(store: store, suggestion: currentSuggestion, countsAs: $countsAs)
                } footer: {
                    Text(CountsAsRow.footer + " Renaming the item doesn't change this.")
                }

                Section {
                    Picker("Keeps", selection: $shelfLifeClass) {
                        Text("Not sure yet").tag(String?.none)
                        ForEach(CaptureSheet.classes, id: \.0) { Text($0.1).tag(Optional($0.0)) }
                    }
                    .accessibilityIdentifier("edit-keeps")
                } footer: {
                    Text("This decides whether a missing date is a gap worth "
                         + "chasing or simply not applicable — and whether you "
                         + "are reminded at all.")
                }

                unitSection

                LabelDateSection(hasDate: $hasDate, expiresOn: $expiresOn,
                                 expiryKind: $expiryKind)

                if hasDate && detail.expiresOn != nil {
                    Section {
                        Button("Remove date", role: .destructive) { hasDate = false }
                    } footer: {
                        if detail.expiresOnPrecision == "month" {
                            Text("The label gives only a month. Picking a day "
                                 + "above records that day instead.")
                        }
                    }
                }
            }
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!(productChanged || dateChanged || ingredientChanged)
                                  || trimmedName.isEmpty)
                }
            }
            .alert("Keep both?", isPresented: askingAboutLookalikes) {
                Button("Keep both") { commit() }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("There's already \(lookalikes.joined(separator: " and ")). "
                     + "Saving keeps this as a separate item.")
            }
        }
    }

    /// The item as it will look once saved: its icon and name, updating as
    /// they are typed.
    ///
    /// The icon is worked out from the name every time it is drawn — nothing
    /// is stored (`ItemIcon`) — so renaming "Lipton box" to "Lipton tea" turns
    /// the plain box into a cup here first, which is a quick check that the
    /// new name says what it is.
    private var preview: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(ItemIcon(name: trimmedName, brand: trimmedBrand,
                                  shelfLifeClass: shelfLifeClass, baseUnit: baseUnit),
                         size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(trimmedName.isEmpty ? "No name yet" : trimmedName)
                        .font(.headline)
                        .foregroundStyle(trimmedName.isEmpty ? .secondary : .primary)
                    if let trimmedBrand {
                        Text(trimmedBrand)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private var askingAboutLookalikes: Binding<Bool> {
        Binding(get: { !lookalikes.isEmpty }, set: { if !$0 { lookalikes = [] } })
    }

    /// A unit can be chosen once, while there is none. After that it is
    /// shown, not offered: the ledger's amounts have no unit of their own,
    /// so "changing" grams to millilitres would relabel every one of them
    /// rather than convert it. Corrections refuses it either way; leaving the
    /// control out means nobody is offered a choice that will be refused.
    @ViewBuilder
    private var unitSection: some View {
        if let fixed = detail.item.baseUnit {
            Section {
                LabeledContent("Unit", value: fixed)
            } footer: {
                Text("The unit can't be changed once set: amounts already "
                     + "recorded don't carry a unit of their own, so 500 g "
                     + "would simply become 500 ml.")
            }
        } else {
            Section {
                Picker("Unit", selection: $baseUnit) {
                    Text("Not set").tag(String?.none)
                    ForEach(CaptureSheet.units, id: \.self) { Text($0).tag(Optional($0)) }
                }
            } footer: {
                Text("What amounts are counted in. Once set, it can't be changed.")
            }
        }
    }

    // MARK: What changed

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    /// An empty brand is no brand, as Corrections stores it.
    private var trimmedBrand: String? {
        let value = brand.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private var productChanged: Bool {
        let item = detail.item
        return identityChanged
            || shelfLifeClass != item.shelfLifeClass || baseUnit != item.baseUnit
    }

    /// The name or brand, the two facts another product could share.
    private var identityChanged: Bool {
        trimmedName != detail.item.name || trimmedBrand != detail.item.brand
    }

    /// The row starts on the food it counts as now, shown as a match.
    private var currentSuggestion: IngredientSuggestion {
        currentIngredient.map { .match($0) } ?? .new(trimmedName)
    }

    /// A pick that names a different food from the one it counts as now —
    /// picking the same food again, or typing its name, changes nothing.
    private var ingredientChanged: Bool {
        guard let picked = countsAs.picked else { return false }
        guard let currentIngredient else { return true }
        switch picked.ref {
        case .existing(let id): return id != currentIngredient.id
        case .named(let name): return NameKey.normalize(name) != currentIngredient.nameKey
        }
    }

    private var labelDate: String? {
        hasDate ? CaptureSheet.iso.string(from: expiresOn) : nil
    }

    private var dateChanged: Bool {
        labelDate != detail.expiresOn || (hasDate && expiryKind != detail.expiryKind)
    }

    /// A month-only label stays month-only if its day was left alone — only
    /// its kind changed, say. Picking a different day is a claim about the
    /// day, so it is recorded as one.
    private var precision: String {
        labelDate == detail.expiresOn ? (detail.expiresOnPrecision ?? "day") : "day"
    }

    // MARK: Saving

    /// Product first, then the date, each only if it changed.
    ///
    /// They are two writes because they are two different rows — the product
    /// and this lot. The product goes first because it is the one a person
    /// can get refused (a name already taken); a refusal there stops before
    /// the date is touched, so nothing is half-saved by surprise. The sheet
    /// closes only once everything it was asked to save has landed.
    ///
    /// One question can come first. A new name that another product already
    /// uses under a different brand is allowed — two brands of olive oil are
    /// two products — but it is usually the same food typed twice, so the
    /// person is asked before it is saved. Only when the name or brand
    /// actually changed: setting Keeps on one of two olive oils should not
    /// ask about the other every time.
    private func save() {
        if identityChanged {
            let others = store.sameNameElsewhere(
                name: trimmedName, brand: trimmedBrand, excluding: detail.item.productId)
            if !others.isEmpty {
                lookalikes = others
                return
            }
        }
        commit()
    }

    private func commit() {
        lookalikes = []
        if productChanged {
            let landed = store.updateProduct(
                id: detail.item.productId, name: trimmedName, brand: trimmedBrand,
                shelfLifeClass: shelfLifeClass, baseUnit: baseUnit)
            guard landed else { return refuse() }
        }
        if ingredientChanged, let picked = countsAs.picked {
            guard store.linkProduct(detail.item.productId, to: picked.ref) else { return refuse() }
        }
        if dateChanged {
            let landed: Bool
            if let labelDate {
                landed = store.setLabelDate(
                    lot: detail.id, date: labelDate, kind: expiryKind, precision: precision)
            } else {
                landed = store.clearLabelDate(lot: detail.id)
            }
            guard landed else { return refuse() }
        }
        dismiss()
    }

    /// Shows the store's sentence here, on the sheet, and clears it there —
    /// so "that name is taken" never reaches the pantry tab, which treats any
    /// error as a pantry that could not be opened.
    private func refuse() {
        refusal = store.errorMessage ?? "The pantry's database isn't open."
        store.dismissError()
    }
}
