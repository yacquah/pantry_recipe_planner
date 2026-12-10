import SwiftUI
import PantryCore

/// Writing a recipe down, or changing one: its name, how many it serves,
/// what it needs, and how it's made (ADR 014).
///
/// One sheet for both, because a new recipe is only an edit that starts
/// empty. Every rule — a name, at least one ingredient, an amount for each,
/// no food twice — lives in PantryCore (`RecipeDraft.problems`) and is
/// enforced there again on saving. This sheet only shows the first one, as
/// a quiet line under the name, so a greyed-out Save always says why.
///
/// The ingredients are foods, not products (ADR 013): "Jasmine rice", never
/// "Tilda Jasmine Rice 5 kg", so any bag of it on the shelf counts. Salt,
/// oil and the spices nobody weighs go in the notes, which the matcher
/// never reads — a recipe that asked for "a pinch of salt" by the gram
/// would be "can't tell" for ever.
struct RecipeEditor: View {
    let store: PantryStore

    /// Nil while it is new. Set, the sheet edits that recipe and can delete it.
    private let recipeId: Int64?
    /// The name as saved, for the delete question: it is the saved recipe
    /// that gets deleted, whatever has been typed over it since.
    private let savedName: String
    /// What the sheet opened with, to tell whether anything has been typed.
    private let original: RecipeDraft
    /// Called once the recipe is gone, so the page it was opened from can
    /// close too rather than be left showing a recipe that isn't there.
    private let onDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: RecipeDraft
    /// Each amount as typed, by line. Kept as text, as the cook sheet keeps
    /// its amounts: turning "1," straight back into a number and printing it
    /// would eat the comma before the 5 could follow it.
    @State private var amounts: [UUID: String] = [:]
    @State private var refusal: String?
    @State private var picking = false
    @State private var confirmingDelete = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name, amount(UUID), notes
    }

    /// A new recipe: no name, serves 2, nothing in it yet.
    init(store: PantryStore) {
        self.store = store
        self.recipeId = nil
        self.savedName = ""
        self.original = RecipeDraft()
        self.onDeleted = {}
        _draft = State(initialValue: RecipeDraft())
    }

    /// A saved recipe, starting from exactly what is stored
    /// (`PantryStore.recipeDraft`).
    init(store: PantryStore, editing id: Int64, draft: RecipeDraft,
         onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.recipeId = id
        self.savedName = draft.name
        self.original = draft
        self.onDeleted = onDeleted
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let refusal {
                    Section {
                        Label(refusal, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("recipe-refusal")
                    }
                }

                nameSection
                ingredientsSection
                notesSection

                if recipeId != nil {
                    deleteSection
                }
            }
            .navigationTitle(recipeId == nil ? "New recipe" : "Edit recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("recipe-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .buttonStyle(.glassProminent)
                        .disabled(!draft.problems.isEmpty)
                        .accessibilityIdentifier("recipe-save")
                }
                // The decimal pad has no return key, and the notes need
                // theirs for new lines, so neither could put the keyboard
                // away by itself.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focus = nil }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("keyboard-done")
                }
            }
            .sheet(isPresented: $picking) {
                IngredientPicker(store: store, title: "Add ingredient") { ref, name in
                    draft.add(ref, name: name, among: store.ingredients)
                }
            }
        }
        .tint(Theme.accent)
        // A swipe down is easy to make by accident, and a recipe with its
        // method typed out is a lot to lose to one. Cancel still closes it.
        .interactiveDismissDisabled(draft != original)
    }

    // MARK: - Name and servings

    private var nameSection: some View {
        Section {
            TextField("Recipe name", text: $draft.name)
                .font(.title3.weight(.semibold))
                .focused($focus, equals: .name)
                .submitLabel(.done)
                .accessibilityIdentifier("recipe-name")

            Stepper("Serves \(draft.servings)", value: $draft.servings,
                    in: RecipeDraft.servingsRange)
                .accessibilityIdentifier("recipe-servings")
        } footer: {
            // Only the first: one sentence says what to do next, and a list
            // of five on an empty form reads as a telling-off.
            if let problem = draft.problems.first {
                Text(problem.description)
                    .accessibilityIdentifier("recipe-problem")
            }
        }
    }

    // MARK: - Ingredients

    private var ingredientsSection: some View {
        Section {
            ForEach(draft.lines) { line in
                row(line)
            }
            .onDelete { offsets in
                draft.lines.remove(atOffsets: offsets)
            }

            Button {
                focus = nil
                picking = true
            } label: {
                Label("Add ingredient", systemImage: "plus.circle.fill")
            }
            .accessibilityIdentifier("add-ingredient")
        } header: {
            Text("Ingredients")
        } footer: {
            Text("Swipe a row to remove it. Any brand of a food counts.")
        }
    }

    /// One line: the food, the amount it needs, and the unit.
    ///
    /// Built from the line's value with bindings looked up by id, rather than
    /// from `$draft.lines`: a row bound by position can outlive its line by a
    /// frame when it is swiped away, and read past the end of the array.
    private func row(_ line: RecipeDraft.Line) -> some View {
        HStack(spacing: 12) {
            // How the food keeps isn't known for a food nobody has bought, so
            // the name and the unit decide the icon, as on the cook sheet.
            IconTile(ItemIcon(name: line.name, shelfLifeClass: nil, baseUnit: line.unit),
                     size: 32)

            Text(line.name)
                .lineLimit(2)

            if line.isNew(among: store.ingredients) {
                NewFoodTag()
            }

            Spacer(minLength: 8)

            // Green on a tinted capsule, like the cook sheet's amounts: the
            // one thing on the row that is typed rather than chosen. Sized
            // to the number, so no placeholder: a field is as wide as its
            // prompt, and "Amount" would stretch every capsule to fit it.
            // Empty, the green capsule is the prompt, and the line under
            // the name says which food still needs an amount.
            TextField("Amount", text: amount(for: line), prompt: Text(""))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
                .fixedSize()
                .frame(minWidth: 32)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.accent.opacity(0.14), in: .capsule)
                .focused($focus, equals: .amount(line.id))
                .accessibilityLabel("\(line.name) amount")
                .accessibilityIdentifier("amount-\(line.name)")

            Menu {
                Picker("Unit", selection: unit(for: line)) {
                    ForEach(RecipeDraft.units, id: \.self) { Text($0) }
                }
            } label: {
                // Grey, as a plain label is: `.secondary` alone would be a
                // paler shade of the button's green.
                Text(line.unit)
                    .foregroundStyle(Color.secondary)
                    .fixedSize()
                    .frame(minWidth: 44, alignment: .leading)
            }
            // Borderless, so only the unit opens the menu. A row holding one
            // ordinary button hands it every tap on the row, and a tap on
            // the food's name would ask for a unit.
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .accessibilityLabel("\(line.name) unit")
            .accessibilityValue(line.unit)
            .accessibilityIdentifier("unit-\(line.name)")
        }
    }

    private func amount(for line: RecipeDraft.Line) -> Binding<String> {
        Binding(
            get: { amounts[line.id] ?? line.qty.map { AmountText.format($0) } ?? "" },
            set: { text in
                amounts[line.id] = text
                if let index = draft.lines.firstIndex(where: { $0.id == line.id }) {
                    // Read in the phone's own style, so "1,5" in France is
                    // one and a half rather than nothing.
                    draft.lines[index].qty = AmountText.parse(text)
                }
            }
        )
    }

    private func unit(for line: RecipeDraft.Line) -> Binding<String> {
        Binding(
            get: { draft.lines.first { $0.id == line.id }?.unit ?? line.unit },
            set: { unit in
                if let index = draft.lines.firstIndex(where: { $0.id == line.id }) {
                    draft.lines[index].unit = unit
                }
            }
        )
    }

    // MARK: - Notes

    private var notesSection: some View {
        Section {
            TextEditor(text: $draft.notes)
                .frame(minHeight: 110)
                .focused($focus, equals: .notes)
                .accessibilityLabel("Method and notes")
                .accessibilityIdentifier("recipe-notes")
        } header: {
            Text("Method & notes")
        } footer: {
            Text("Optional. Not checked against the pantry — a good place for salt, oil and spices.")
        }
    }

    // MARK: - Deleting

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                focus = nil
                confirmingDelete = true
            } label: {
                Text("Delete recipe")
                    .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("delete-recipe")
            // On the button rather than the form, so on a larger screen the
            // question points at what was tapped.
            .confirmationDialog("Delete \(savedName)?", isPresented: $confirmingDelete,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It's hidden from your recipes. Anything you've cooked from it "
                     + "keeps its name in the history.")
            }
        }
    }

    // MARK: - Saving

    /// Closes only once the recipe has landed. A refusal the draft couldn't
    /// see coming — another recipe already has the name — stays on the
    /// sheet with everything typed still in it.
    private func save() {
        if let recipeId {
            guard store.updateRecipe(recipeId, to: draft) else { return refuse() }
        } else {
            guard store.createRecipe(draft) != nil else { return refuse() }
        }
        dismiss()
    }

    private func delete() {
        guard let recipeId else { return }
        guard store.deleteRecipe(recipeId) else { return refuse() }
        // Told before the sheet goes, so the page underneath already knows
        // by the time the sheet has finished closing and it can follow.
        onDeleted()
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

/// "New" beside a food that saving will create, as on the "Counts as" row.
private struct NewFoodTag: View {
    var body: some View {
        Text("New")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(.tint)
            .background(Theme.accent.opacity(0.14), in: .capsule)
            .fixedSize()
            .accessibilityLabel("new food")
    }
}

// MARK: - The rules, as plain functions

extension RecipeDraft {

    /// Adds a food from the picker as a new line, in the unit that food is
    /// usually measured in and with no amount yet — the empty field is the
    /// prompt to type one. Returns false, and adds nothing, for a food the
    /// recipe already has: the picker cannot tell, and a second line would
    /// only be refused on saving.
    @discardableResult
    mutating func add(_ ref: IngredientRef, name: String,
                      among choices: [IngredientChoice]) -> Bool {
        guard !hasLine(for: ref, name: name) else { return false }
        lines.append(Line(ingredient: ref, name: name, qty: nil,
                          unit: Self.startingUnit(for: ref, name: name, among: choices)))
        return true
    }

    /// Whether a line already asks for this food, by id or by name —
    /// "jasmine rice" typed is the Jasmine rice already picked.
    func hasLine(for ref: IngredientRef, name: String) -> Bool {
        let key = NameKey.normalize(name)
        return lines.contains { line in
            line.ingredient == ref || (!key.isEmpty && NameKey.normalize(line.name) == key)
        }
    }

    /// The food's own unit when it has one the editor offers, and grams
    /// otherwise: most of what a recipe weighs out is weighed in grams.
    static func startingUnit(for ref: IngredientRef, name: String,
                             among choices: [IngredientChoice]) -> String {
        let choice: IngredientChoice? = switch ref {
        case .existing(let id): choices.first { $0.id == id }
        case .named(let typed): choices.first { $0.nameKey == NameKey.normalize(typed) }
        }
        if let unit = choice?.defaultUnit, units.contains(unit) { return unit }
        return "g"
    }
}

extension RecipeDraft.Line {

    /// Whether saving will create this food: nothing in the pantry or any
    /// other recipe has the name yet.
    func isNew(among choices: [IngredientChoice]) -> Bool {
        let key = NameKey.normalize(name)
        return !choices.contains { $0.nameKey == key }
    }
}
