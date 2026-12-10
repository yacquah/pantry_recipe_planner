import SwiftUI
import PantryCore

/// One recipe's page: the answer, every ingredient's working, the method,
/// and the way to record cooking it. Edit, at the top, opens the recipe in
/// `RecipeEditor`.
///
/// The tile in the grid gives one reason; this gives all of them. It is
/// where "can I cook this?" turns into "I did", so the Cook this button
/// lives here rather than on the tile — a tap that writes to the ledger
/// should come after the working has been seen, not instead of it.
struct RecipeDetailView: View {
    let store: PantryStore
    let recipeId: Int64

    @Environment(\.dismiss) private var dismiss

    /// The plan being confirmed, if any. Held rather than recomputed on every
    /// body pass — planning reads the database.
    @State private var planning: CookPlan?
    /// The recipe open in the editor, if any.
    @State private var editing: EditingRecipe?
    /// Set by the editor once it has deleted this recipe. The page goes back
    /// to the tab once the editor has finished closing rather than while it
    /// is still sliding down: one transition at a time, sheet then page.
    @State private var deleted = false

    /// Looked up by id on every pass rather than handed over by the tile,
    /// so the page follows the store: after a cook or an edit, the amounts,
    /// the name and the verdict shown here are the new ones.
    private var match: RecipeMatch? {
        store.recipes.first { $0.recipeId == recipeId }
    }

    var body: some View {
        Group {
            if let match {
                page(match, ingredients: match.facts)
            } else if deleted {
                // Gone on purpose, and about to go back to the tab: nothing to
                // say in the moment the editor takes to slide away.
                Color.clear
            } else {
                // A page that silently showed nothing would look like a crash.
                ContentUnavailableView("Recipe not found", systemImage: "fork.knife",
                                       description: Text("It's no longer stored on this device."))
            }
        }
        .background {
            ZStack(alignment: .top) {
                Theme.screenBackground
                // A wash of the verdict's colour behind the header, as the
                // item page has of the food's: the answer is the first thing
                // the page says, before a word of it is read.
                LinearGradient(colors: [washColour.opacity(0.22), washColour.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 320)
            }
            .ignoresSafeArea()
        }
        // The header below shows the name large, beside its icon; the same
        // name again in the bar would say it twice. The back button still
        // says where it goes.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // The page ends with its own prominent button, and the floating tab
        // bar would sit right on top of it.
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            if match != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") {
                        // Read fresh from the database rather than rebuilt
                        // from the match, which holds the matcher's view of
                        // the recipe and not every line as it was typed.
                        if let draft = store.recipeDraft(recipeId) {
                            editing = EditingRecipe(id: recipeId, draft: draft)
                        }
                    }
                    .accessibilityIdentifier("edit-recipe")
                }
            }
        }
        .sheet(item: $planning) { plan in
            CookSheet(store: store, plan: plan)
        }
        .sheet(item: $editing, onDismiss: {
            if deleted { dismiss() }
        }) { editing in
            RecipeEditor(store: store, editing: editing.id, draft: editing.draft) {
                deleted = true
            }
        }
    }

    private var washColour: Color {
        match?.verdict.fill ?? .clear
    }

    // MARK: - The page

    private func page(_ match: RecipeMatch, ingredients: [IngredientFacts]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(match, ingredients: ingredients)

                TitledCard(title: RecipeWording.ingredientsHeading(servings: match.servings)) {
                    Text(RecipeWording.tally(ingredients))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("recipe-tally")

                    ForEach(Array(ingredients.enumerated()), id: \.offset) { index, ingredient in
                        if index > 0 { Divider().padding(.leading, 22) }
                        IngredientLine(ingredient, font: .subheadline)
                            .padding(.vertical, 3)
                    }
                }

                // Under the ingredients and apart from them: the notes are
                // never checked against the pantry, so they mustn't look like
                // more lines the verdict was worked out from.
                if let notes = match.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !notes.isEmpty {
                    TitledCard(title: "Method & notes") {
                        Text(notes)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("recipe-notes")
                    }
                }

                cookButton(match, ingredients: ingredients)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private func header(_ match: RecipeMatch, ingredients: [IngredientFacts]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                IconTile(symbol: RecipeIcon.symbol(for: match.recipe),
                         tint: match.verdict.fill, size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text(match.recipe)
                        .font(.title.bold())
                        .fontDesign(.rounded)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("recipe-title")
                    VerdictPill(verdict: match.verdict, solid: true)
                }
                Spacer(minLength: 0)
            }

            // The tile's one reason, kept here so the page opens with the
            // same answer the tap came from. Except when that reason is the
            // tally (a YES), which the ingredients card already starts with
            // — the same line twice, a few points apart, reads as a mistake.
            let reason = RecipeWording.reason(verdict: match.verdict, ingredients: ingredients)
            if reason != RecipeWording.tally(ingredients) {
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(match.verdict == .cannotTell
                                     ? AnyShapeStyle(StatusTone.question.color)
                                     : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    private func cookButton(_ match: RecipeMatch, ingredients: [IngredientFacts]) -> some View {
        let blocked = RecipeWording.cookBlockedReason(verdict: match.verdict,
                                                      ingredients: ingredients)
        return VStack(spacing: 8) {
            Button {
                planning = store.plan(recipeId: match.recipeId)
            } label: {
                Label("Cook this", systemImage: "frying.pan")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            // A recipe the matcher cannot vouch for is not offered for
            // cooking. Writing a cook off an unknown quantity would put a
            // confident number into the ledger on no evidence. Short is
            // still offered: the sheet says what is missing and saves
            // nothing, which is an answer in itself.
            .disabled(blocked != nil)

            if let blocked {
                Text(blocked)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("cook-blocked-reason")
            }
        }
        .padding(.top, 4)
    }
}

/// The recipe the editor is open on, as the one value `sheet(item:)` needs:
/// its id, and the draft read from the database when Edit was tapped.
private struct EditingRecipe: Identifiable {
    let id: Int64
    let draft: RecipeDraft
}

/// A titled card on the plain background: solid, not glass, as the item
/// page's fact cards are (see `GlassCard` for why glass is kept for colour).
/// Private to this page; if a second screen wants it, it belongs in
/// DesignSystem/.
private struct TitledCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardBackground()
        }
    }
}
