import SwiftUI
import PantryCore

/// The rules the picker's search follows, as plain functions a test can call.
enum IngredientSearch {

    /// The longest name a person can type for a new food. The database has
    /// no cap — names also arrive from barcode lookups — so the cap is here.
    static let maxNameLength = 80

    /// Foods matching what was typed, either way round: "rice" finds "Basmati
    /// rice", and "tomatoes" finds "Tomato". Plurals are left to this rather
    /// than stripped from the keys, because no rule strips "tomatoes" without
    /// also mangling "hummus" (ADR 013).
    static func filter(_ choices: [IngredientChoice], query: String) -> [IngredientChoice] {
        let key = NameKey.normalize(query)
        guard !key.isEmpty else { return choices }
        return choices.filter { $0.nameKey.contains(key) || key.contains($0.nameKey) }
    }

    /// The name to offer as a new food, or nil when the query is empty or
    /// already is one of the choices — offering "Add Rice" beside "Rice"
    /// would only make a second way to pick the same thing.
    static func newName(_ query: String, among choices: [IngredientChoice]) -> String? {
        let name = String(query.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxNameLength))
        let key = NameKey.normalize(name)
        guard !key.isEmpty, !choices.contains(where: { $0.nameKey == key }) else { return nil }
        return name
    }
}

/// Choosing a food: one you already have, or a new one by typing its name.
///
/// Shared by the "Counts as" row on every add and edit form, and later by
/// the recipe editor — one list of foods, picked the same way everywhere.
struct IngredientPicker: View {
    let store: PantryStore
    var title = "Counts as"
    /// Ticked in the list.
    var selectedId: Int64?
    let onPick: (IngredientRef, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var renaming: IngredientChoice?
    @State private var newName = ""
    @State private var refusal: String?

    private var shown: [IngredientChoice] {
        IngredientSearch.filter(store.ingredients, query: query)
    }

    var body: some View {
        NavigationStack {
            List {
                if let name = IngredientSearch.newName(query, among: store.ingredients) {
                    Section {
                        Button {
                            choose(.named(name), name)
                        } label: {
                            Label("Add \u{201C}\(name)\u{201D}", systemImage: "plus.circle.fill")
                        }
                        .accessibilityIdentifier("ingredient-add-new")
                    }
                }

                // Two groups rather than a caption on every row: in the
                // starter pantry everything is in stock, and "In stock"
                // eleven times over says nothing.
                let inStock = shown.filter(\.inStock)
                let others = shown.filter { !$0.inStock }
                if !inStock.isEmpty {
                    Section("In stock") {
                        ForEach(inStock) { row($0) }
                    }
                }
                if !others.isEmpty {
                    Section("Not in stock") {
                        ForEach(others) { row($0) }
                    }
                }
                if !shown.isEmpty {
                    Section {
                    } footer: {
                        Text("Swipe a food to rename it everywhere it's used.")
                    }
                }
            }
            .overlay {
                if store.ingredients.isEmpty && query.isEmpty {
                    ContentUnavailableView("No foods yet", systemImage: "basket",
                                           description: Text("Type a name to add one."))
                }
            }
            .searchable(text: $query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search or add a food")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Rename", isPresented: isRenaming, presenting: renaming) { choice in
                TextField("Name", text: $newName)
                Button("Rename") { rename(choice) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Every item and recipe using it changes too.")
            }
            .alert("Couldn't rename", isPresented: isRefused, presenting: refusal) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
        .tint(Theme.accent)
    }

    private func row(_ choice: IngredientChoice) -> some View {
        Button {
            choose(.existing(choice.id), choice.name)
        } label: {
            HStack(spacing: 12) {
                Text(choice.name)
                Spacer(minLength: 8)
                if choice.id == selectedId {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.accent)
                }
            }
            .contentShape(.rect)
        }
        // Plain, so a food reads as a food rather than as a green link —
        // the whole list is choices, and colouring every one says nothing.
        .buttonStyle(.plain)
        .accessibilityIdentifier("ingredient-\(choice.name)")
        .accessibilityAddTraits(choice.id == selectedId ? .isSelected : [])
        .swipeActions(edge: .trailing) {
            Button("Rename") {
                newName = choice.name
                renaming = choice
            }
            .tint(.indigo)
        }
    }

    private func choose(_ ref: IngredientRef, _ name: String) {
        onPick(ref, name)
        dismiss()
    }

    /// A refusal — a name another food already has — is shown here and
    /// cleared from the store, so it never reaches the pantry tab, which
    /// reads any error as a pantry that could not be opened.
    private func rename(_ choice: IngredientChoice) {
        let name = String(newName.prefix(IngredientSearch.maxNameLength))
        guard !store.renameIngredient(choice.id, to: name) else { return }
        refusal = store.errorMessage ?? "The pantry's database isn't open."
        store.dismissError()
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isRefused: Binding<Bool> {
        Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
    }
}
