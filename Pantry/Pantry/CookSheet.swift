import SwiftUI
import PantryCore

/// What cooking this would take off the ledger, shown before it happens.
///
/// ADR 003 is explicit that the recipe amount is a default and never a silent
/// decrement: one tap accepts it, and saying what really went in is easy. So
/// the sheet asks two things. How many it was cooked for, because a recipe
/// written for two is cooked for three as often as not; and whether it went
/// by the recipe, because the ledger should get the rice that went in the
/// pot, not the rice the recipe hoped for.
///
/// The sheet never works an amount out itself. Every number on it comes from
/// a plan the engine made: change the servings or type an amount and it asks
/// `PantryStore.plan` again, and shows what comes back. Planning is a read of
/// the local database, so asking on every keystroke costs nothing, and it
/// means what the sheet shows is exactly what "Cook it" records — scaled,
/// rounded, and, for a typed number, marked measured rather than derived,
/// all decided in one place that the tests already hold to.
///
/// Measured lines are typed, because 400 g of rice out of a bag is a guess
/// until somebody weighs it. Counted lines get a stepper instead: you did
/// not use 2.4 noodle packs, and a keyboard would offer to record that you
/// did.
struct CookSheet: View {
    let store: PantryStore

    @Environment(\.dismiss) private var dismiss

    /// The plan on screen: the one handed in, until the first change asks
    /// for another. Never edited here, only replaced.
    @State private var plan: CookPlan
    @State private var servings: Int
    @State private var mode: CookMode = .byTheRecipe

    /// What was typed, by ingredient id — only for lines somebody changed.
    /// Absent means "what the plan says is fine", which is what lets an
    /// untouched line keep following the servings while a typed one stays
    /// put: "What you used" is an amount, not a proportion.
    @State private var typed: [Int64: String] = [:]
    /// The line being typed in. The decimal pad has no return key, so
    /// without a Done above it the keyboard could only be dragged away —
    /// and on a sheet, a drag down is as likely to take the sheet with it.
    @FocusState private var focus: Int64?

    /// Something to say above everything else: the pantry moved under the
    /// sheet, or a plan couldn't be made.
    @State private var notice: String?
    /// Whether the plan on screen is out of date because asking again
    /// failed. It no longer matches what the sheet says, so it isn't cooked.
    @State private var isStale = false
    @State private var failure: String?

    init(store: PantryStore, plan: CookPlan) {
        self.store = store
        _plan = State(initialValue: plan)
        _servings = State(initialValue: plan.servings)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice {
                    Section {
                        Label(notice, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                            .foregroundStyle(.orange)
                    }
                }

                if !plan.isSatisfiable {
                    Section {
                        ForEach(plan.problems, id: \.self) { problem in
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    } header: {
                        Text("Can't cook this yet")
                    } footer: {
                        Text("Nothing will be written. Recording a cook that "
                             + "didn't happen would put the ledger further from "
                             + "the kitchen, not closer.")
                    }
                }

                Section {
                    Stepper(value: $servings, in: 1...99) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(RecipeWording.cookingFor(servings))
                            Text(RecipeWording.recipeServes(plan.recipeServings))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("cook-servings")

                    Picker("How it went", selection: $mode) {
                        ForEach(CookMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("cook-mode")
                }

                Section {
                    ForEach(plan.ingredients) { ingredient in
                        IngredientRow(
                            ingredient: ingredient,
                            mode: mode,
                            text: text(for: ingredient),
                            count: count(for: ingredient),
                            unreadable: isUnreadable(ingredient),
                            focus: $focus
                        )
                    }
                } header: {
                    Text(mode.header)
                } footer: {
                    Text(Self.footer(mode: mode, servings: plan.servings,
                                     recipeServings: plan.recipeServings))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(plan.recipeName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cook it", action: cookIt)
                        // Green, like Cook this on the page that opened the
                        // sheet: the same action, finished. Prominent glass
                        // takes the tint, and greys out by itself when the
                        // button is disabled.
                        .buttonStyle(.glassProminent)
                        .disabled(isStale || !Self.canCook(plan))
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focus = nil }
                }
            }
            .onChange(of: request) { replan() }
            .onChange(of: mode) {
                // Back to the recipe means back to the recipe: what was
                // typed goes, so switching again starts from the plan rather
                // than from numbers that no longer show.
                if mode == .byTheRecipe { typed = [:] }
            }
            .alert("Couldn't cook", isPresented: isFailing, presenting: failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
        // By name, not `.accentColor`: see Theme.accent for why iOS 26 needs it.
        .tint(Theme.accent)
    }

    // MARK: - Asking the engine

    /// Everything the plan depends on. Typed amounts count only while the
    /// sheet is in "Used different amounts", and only once they read as a
    /// number — a field half-way through being typed changes nothing.
    private var request: Request {
        Request(servings: servings,
                overrides: mode == .differentAmounts ? Self.overrides(from: typed) : [:])
    }

    private struct Request: Equatable {
        let servings: Int
        let overrides: [Int64: Double]
    }

    private func replan() {
        let request = self.request
        if let fresh = store.plan(recipeId: plan.recipeId, servings: request.servings,
                                  overrides: request.overrides) {
            plan = fresh
            isStale = false
            if notice == Self.couldNotPlan { notice = nil }
        } else {
            // Rare — the database would have to fail a read — but the old
            // plan is for other numbers than the ones on screen now, and
            // cooking it would record something nobody asked for.
            isStale = true
            notice = Self.couldNotPlan
        }
    }

    private func cookIt() {
        notice = nil
        switch store.cook(plan) {
        case .cooked:
            dismiss()
        case .stockChanged:
            // Nothing was written. The plan is from before something was
            // eaten or recounted, so show the one the pantry supports now
            // and let the person look again before the second try.
            replan()
            notice = Self.stockChangedNotice
        case .failed(let message):
            failure = message
        }
    }

    private var isFailing: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    // MARK: - The fields

    /// A typed line shows what was typed; an untouched one shows the plan's
    /// amount, so it follows the servings until somebody changes it.
    private func text(for ingredient: PlannedIngredient) -> Binding<String> {
        Binding(
            get: { typed[ingredient.ingredientId] ?? AmountText.format(ingredient.amount) },
            set: { typed[ingredient.ingredientId] = $0 }
        )
    }

    /// A counted line reads its value from the plan, which already holds the
    /// typed number — whole, because the stepper only makes whole ones.
    private func count(for ingredient: PlannedIngredient) -> Binding<Int> {
        Binding(
            get: { Int(ingredient.amount.rounded()) },
            set: { typed[ingredient.ingredientId] = AmountText.format(Double($0)) }
        )
    }

    /// Text in the field that isn't a number: the line falls back to the
    /// plan's amount, and the row has to say so rather than let "1.2.3"
    /// sit there looking like what will be recorded.
    private func isUnreadable(_ ingredient: PlannedIngredient) -> Bool {
        guard let text = typed[ingredient.ingredientId] else { return false }
        return !text.trimmingCharacters(in: .whitespaces).isEmpty
            && AmountText.parse(text) == nil
    }
}

// MARK: - What the sheet decides, as plain functions

/// Whether the cook went by the recipe, or somebody used what they used.
enum CookMode: Hashable, CaseIterable {
    case byTheRecipe
    case differentAmounts

    var title: String {
        switch self {
        case .byTheRecipe:      "Went by the recipe"
        case .differentAmounts: "Used different amounts"
        }
    }

    /// The ingredients' heading: an instruction while the recipe decides,
    /// a question once the person does.
    var header: String {
        switch self {
        case .byTheRecipe:      "Use"
        case .differentAmounts: "What you used"
        }
    }
}

extension CookSheet {

    static let stockChangedNotice =
        "Your pantry changed while this was open. Check the amounts and cook it again."

    static let couldNotPlan =
        "These amounts couldn't be worked out again. Close this and try once more."

    /// The amounts to send for what was typed. A field that doesn't read as
    /// a number sends nothing, so its line stays at the recipe's amount
    /// instead of turning into a guess about what was meant. 0 is sent: it
    /// is an answer — "left it out" — not a blank.
    static func overrides(from typed: [Int64: String],
                          locale: Locale = .current) -> [Int64: Double] {
        typed.compactMapValues { AmountText.parse($0, locale: locale) }
    }

    /// Whether "Cook it" can write anything. Not with a problem — see the
    /// section that lists them — and not with nothing to draw, which is
    /// what leaving every line out comes to: a cook of nothing is not a
    /// cook, and an empty event in the ledger would only say that one was.
    static func canCook(_ plan: CookPlan) -> Bool {
        plan.isSatisfiable && !plan.draws.isEmpty
    }

    /// "600 g", or "Left out" for a line typed as 0.
    static func amount(_ ingredient: PlannedIngredient, locale: Locale = .current) -> String {
        if ingredient.skipped { return "Left out" }
        return "\(AmountText.format(ingredient.amount, locale: locale)) \(ingredient.unit)"
    }

    /// The note under the ingredients. Going by the recipe, it also says
    /// where the food comes from: "whichever pack expires first" is a choice
    /// the app makes for the person, and they should be able to see it.
    static func footer(mode: CookMode, servings: Int, recipeServings: Int) -> String {
        switch mode {
        case .differentAmounts:
            return "Type what you actually used. 0 means you left it out."
        case .byTheRecipe where servings == recipeServings:
            return "The recipe's amounts. Comes off whichever pack expires first."
        case .byTheRecipe:
            let unit = recipeServings == 1 ? "serving" : "servings"
            return "Scaled from the recipe's \(recipeServings) \(unit). "
                + "Comes off whichever pack expires first."
        }
    }

    /// How VoiceOver says a unit after a name: "Jasmine rice, grams".
    static func spokenUnit(_ unit: String) -> String {
        switch unit {
        case "g":     "grams"
        case "ml":    "millilitres"
        case "count": "count"
        default:      unit
        }
    }
}

// MARK: - One ingredient

private struct IngredientRow: View {
    let ingredient: PlannedIngredient
    let mode: CookMode
    @Binding var text: String
    @Binding var count: Int
    let unreadable: Bool
    var focus: FocusState<Int64?>.Binding

    private var isCounted: Bool { ingredient.unit == "count" }

    var body: some View {
        switch mode {
        case .byTheRecipe:
            HStack(spacing: 12) {
                icon
                Text(ingredient.name)
                Spacer(minLength: 12)
                Text(CookSheet.amount(ingredient))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // One element: "Jasmine rice, 600 g".
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ingredient.name)
            .accessibilityValue(CookSheet.amount(ingredient))
            .accessibilityIdentifier("cook-amount-\(ingredient.name)")

        case .differentAmounts:
            HStack(spacing: 12) {
                icon
                name
                Spacer(minLength: 12)
                if isCounted { stepper } else { field }
            }
        }
    }

    /// The planned ingredient knows its name and unit but not how the food
    /// keeps, which is enough for ItemIcon: the name decides most icons, and
    /// the unit settles the rest.
    private var icon: some View {
        IconTile(ItemIcon(name: ingredient.name, shelfLifeClass: nil, baseUnit: ingredient.unit),
                 size: 34)
    }

    /// The name, and under it anything the field alone can't say. Hidden
    /// from VoiceOver: the field or stepper carries the name as its label,
    /// so the row is read once, as one thing.
    private var name: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ingredient.name)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }

    /// A counted line says "Left out" beside its stepper already.
    private var note: String? {
        if ingredient.skipped { return isCounted ? nil : "Left out" }
        if unreadable {
            return "Not a number, so \(CookSheet.amount(ingredient))"
        }
        return nil
    }

    /// Green on a tinted pill, so the one thing on the row that can be
    /// typed over doesn't pass for a label. The placeholder is the recipe's
    /// amount at these servings: an emptied field records that, and says so.
    private var field: some View {
        HStack(spacing: 6) {
            TextField(AmountText.format(ingredient.suggested), text: $text)
                .keyboardType(.decimalPad)
                .focused(focus, equals: ingredient.ingredientId)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundStyle(Theme.accent)
                .fixedSize()
                .frame(minWidth: 36, alignment: .trailing)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.accent.opacity(0.12), in: .capsule)
                .accessibilityLabel("\(ingredient.name), \(CookSheet.spokenUnit(ingredient.unit))")
                .accessibilityHint(note ?? "")
                .accessibilityIdentifier("cook-amount-\(ingredient.name)")
            Text(ingredient.unit)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    /// Whole numbers from 0 up: 0 leaves it out, like typing 0 does.
    private var stepper: some View {
        HStack(spacing: 8) {
            // On one line, always: a long name wraps instead, as in the
            // design, because "5 cou/nt" reads as nothing at all.
            Text(CookSheet.amount(ingredient))
                .monospacedDigit()
                .foregroundStyle(ingredient.skipped ? .secondary : .primary)
                .fixedSize()
                .accessibilityHidden(true)
            Stepper(value: $count, in: 0...999) {
                Text(ingredient.name)
            }
            .labelsHidden()
            .accessibilityValue(CookSheet.amount(ingredient))
            .accessibilityIdentifier("cook-amount-\(ingredient.name)")
        }
    }
}
