import SwiftUI
import PantryCore

/// Every recipe, and what can be cooked tonight without a store run.
///
/// The four-state answer from ADR 004 survives to the screen intact. That is
/// the whole point of the tab: a false "no" from an approximate bridge quietly
/// kills the feature, because you cook something else and the food rots
/// anyway. So each tile carries its verdict in its own colour, CANNOT TELL is
/// purple and asked as a question rather than painted as a failure, and the
/// banner's count always says what it left out.
///
/// Called RecipesTab rather than CookTab since the redesign: the tab is where
/// recipes live, and "what can I cook tonight" is the first question asked
/// of them rather than the only one.
struct RecipesTab: View {
    let store: PantryStore

    /// The editor is open for a new recipe.
    @State private var adding = false

    /// Two columns until the text is so large that a tile would be a few
    /// letters wide; then one, so a name never breaks mid-word.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            Group {
                if store.recipes.isEmpty {
                    empty
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.screenBackground)
            .navigationTitle("Recipes")
            // The page for a tile, built from its id each time it is shown
            // rather than from the RecipeMatch the tile held. After a cook
            // the store reloads, and a page holding the old match would go on
            // showing amounts that are no longer in the kitchen. The id, not
            // the name, because the page's Edit can rename the recipe.
            .navigationDestination(for: RecipeRoute.self) { route in
                RecipeDetailView(store: store, recipeId: route.id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New recipe", systemImage: "plus") { adding = true }
                        .accessibilityIdentifier("new-recipe")
                }
            }
            .sheet(isPresented: $adding) {
                RecipeEditor(store: store)
            }
        }
    }

    // MARK: - The tab

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banner

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(store.recipes, id: \.recipe) { match in
                        // A link with a value rather than a destination: the
                        // stack builds the page only when a tile is tapped,
                        // not one hidden page per tile on every redraw.
                        NavigationLink(value: RecipeRoute(id: match.recipeId)) {
                            RecipeTile(match: match, ingredients: match.facts)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("recipe-\(match.recipe)")
                    }
                }

                Text("Tap a recipe to see every ingredient.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private var banner: some View {
        let banner = RecipesBanner(matches: store.recipes)
        return SummaryCard(
            label: "Without a store run",
            headline: banner.headline,
            tint: .accentColor,
            symbol: "fork.knife"
        ) {
            // The recipe the count is about, so the answer can be acted on
            // without opening anything. Nothing after it: the banner is a
            // summary, and the tiles below say why the rest aren't ready.
            Text(banner.readyLine)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
        .accessibilityIdentifier("recipes-banner")
    }

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    /// As plain as the app's other empty screens: what is missing, and the
    /// one thing to do about it.
    private var empty: some View {
        ContentUnavailableView {
            Label {
                Text("No recipes yet")
            } icon: {
                IconTile(symbol: "fork.knife", tint: Theme.accent, size: 72)
            }
        } actions: {
            Button("Add a recipe") { adding = true }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("add-first-recipe")
        }
    }
}

/// Which recipe page to push. Its own type rather than a bare Int64, so a
/// `navigationDestination(for: Int64.self)` added anywhere else in this
/// stack can never catch a recipe's tap by accident.
struct RecipeRoute: Hashable {
    let id: Int64
}

// MARK: - One tile

/// A recipe in the grid: its icon in the verdict's colour, its name, the
/// verdict, and one line saying why.
///
/// The icon is tinted by the verdict rather than by the food, as the pantry's
/// tiles are, so the grid reads as a set of answers at a glance: green to
/// cook, orange to check, purple to find out, grey for the shop.
///
/// A recipe you can cook that would use up food due soon (ADR 014) says so
/// twice: an orange "Use soon" badge across from the icon, and the food and
/// when it's due in place of the reason. Option B of the two wireframed, the
/// owner's pick: a badge is seen from across the grid, where a line of text
/// has to be read.
struct RecipeTile: View {
    let match: RecipeMatch
    let ingredients: [IngredientFacts]

    var body: some View {
        let soon = Self.useSoon(verdict: match.verdict, usesSoon: match.usesSoon)

        VStack(alignment: .leading, spacing: 8) {
            // The badge shares the icon's row rather than taking one of its
            // own, so a tile with one is the same height as a tile without.
            HStack(alignment: .top, spacing: 6) {
                IconTile(symbol: RecipeIcon.symbol(for: match.recipe),
                         tint: match.verdict.fill, size: 42)
                Spacer(minLength: 0)
                if soon != nil {
                    useSoonBadge
                }
            }

            // Room for two lines whether or not the name needs them, so the
            // pills in a row line up across both tiles.
            Text(match.recipe)
                .font(.headline)
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)

            VerdictPill(verdict: match.verdict, solid: true)

            Spacer(minLength: 2)

            if let soon {
                Text(RecipeWording.useSoonLine(soon))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StatusTone.soon.color)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    // The badge is hidden from VoiceOver, so this line says
                    // it all: "Use soon: Spinach, due tomorrow".
                    .accessibilityLabel(RecipeWording.useSoonSpoken(soon))
            } else {
                Text(RecipeWording.reason(verdict: match.verdict, ingredients: ingredients))
                    .font(.caption)
                    // A question is purple wherever it appears; every other
                    // reason is plain working, so it stays out of the way.
                    .foregroundStyle(match.verdict == .cannotTell
                                     ? AnyShapeStyle(StatusTone.question.color)
                                     : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
        .cardBackground(cornerRadius: Theme.Radius.tile)
        // The whole tile is the target, gaps included — without this only
        // the drawn text and icon would answer a tap.
        .contentShape(.rect(cornerRadius: Theme.Radius.tile, style: .continuous))
        // One stop for VoiceOver: "Jollof-ish rice, Yes, 2 of 2 confirmed",
        // or "…, Yes, Use soon: Tomato paste and 1 more, due 3 days".
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows every ingredient")
    }

    /// Solid orange, which means "soon" everywhere in the app
    /// (`StatusTone.soon`): this is the recipe that food is waiting for.
    private var useSoonBadge: some View {
        Label(RecipeWording.useSoonBadge, systemImage: "clock.fill")
            .font(.caption2.bold())
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(StatusTone.soon.color, in: .capsule)
            .fixedSize()
            .accessibilityHidden(true)
    }

    /// The food due soon that the tile should mention, if any.
    ///
    /// Only on a recipe that can be cooked — a yes or a probably. Telling
    /// someone to use up the spinach in a stew they're short for, or can't
    /// tell about, sends them to the cupboard for nothing. The matcher's
    /// order draws the same line (`Matcher.ordered`).
    static func useSoon(verdict: Verdict, usesSoon: UsesSoon?) -> UsesSoon? {
        verdict == .yes || verdict == .probably ? usesSoon : nil
    }
}

// MARK: - The verdict, drawn

extension Verdict {

    var displayName: String {
        switch self {
        case .yes:        "Yes"
        case .probably:   "Probably"
        case .no:         "Not enough"
        case .cannotTell: "Can't tell"
        }
    }

    var symbol: String {
        switch self {
        case .yes:        "checkmark.circle.fill"
        case .probably:   "checkmark.circle"
        case .no:         "xmark.circle"
        case .cannotTell: "questionmark.circle"
        }
    }

    /// For text and symbols. "Not enough" is the secondary text colour: it
    /// is a plain answer, not an alarm, and red is kept for what is urgent.
    var tint: Color {
        switch self {
        case .yes:        .green
        case .probably:   .orange
        case .no:         .secondary
        case .cannotTell: .purple
        }
    }

    /// For anything filled — a solid pill, an icon tile. The same colours,
    /// except "Not enough" becomes a real grey: `.secondary` is a style that
    /// adapts to what is behind it, and as a fill it all but disappears.
    var fill: Color {
        switch self {
        case .no: Color(uiColor: .systemGray)
        default:  tint
        }
    }
}

/// The four-state verdict, with `cannotTell` visibly not a "no".
///
/// A refusal to answer is closer to a question than to a rejection, so it is
/// given the questioning treatment rather than the red one. Making it look
/// like failure is how a four-state answer quietly becomes three.
///
/// Solid on a tile and at the top of a recipe's page, where it is the answer
/// the screen is about; a pale tint (the default) anywhere it sits beside
/// other information.
struct VerdictPill: View {
    let verdict: Verdict
    var solid = false

    var body: some View {
        Label(verdict.displayName, systemImage: verdict.symbol)
            .font(.caption.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(solid ? AnyShapeStyle(.white) : AnyShapeStyle(verdict.tint))
            .background(solid ? verdict.fill : verdict.fill.opacity(0.16), in: .capsule)
            .fixedSize()
            // The symbol repeats the word; VoiceOver should say it once.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(verdict.displayName)
    }
}

// MARK: - One ingredient

/// One ingredient's comparison, showing its working: what the recipe needs,
/// what the pantry has, and a mark for how that came out.
///
/// On one line when it fits, and with the comparison under the name when it
/// does not — "Chicken wing pieces" beside "need 200 g · have 10 count" is
/// wider than a phone at the larger text sizes, and a truncated amount is
/// worse than a taller row.
struct IngredientLine: View {
    let facts: IngredientFacts
    var font: Font = .caption

    init(_ facts: IngredientFacts, font: Font = .caption) {
        self.facts = facts
        self.font = font
    }

    /// The call the old card used, kept so nothing that draws a check needs
    /// to know about `IngredientFacts`.
    init(check: IngredientCheck, font: Font = .caption) {
        self.init(IngredientFacts(check), font: font)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark
                    name
                    Spacer(minLength: 8)
                    comparison
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark
                    VStack(alignment: .leading, spacing: 2) {
                        name
                        comparison
                    }
                    Spacer(minLength: 0)
                }
            }

            // Why it could not be assessed, when the amount line does not
            // already say so: "have 10 count" is known, and the problem is
            // that nobody has weighed one.
            if facts.status == .cannotTell, !facts.amountIsUnknown, let reason = facts.reason {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(StatusTone.question.color)
                    .padding(.leading, markWidth + 8)
            }
        }
        // Read as one line, in words rather than symbols: "Basmati rice,
        // can't tell, need 250 g · have unknown".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(facts.name)
        .accessibilityValue("\(statusWords), \(RecipeWording.comparison(facts))")
        .accessibilityIdentifier("ingredient-\(facts.name)")
    }

    private let markWidth: CGFloat = 14

    private var mark: some View {
        Image(systemName: symbol)
            .font(font.weight(.bold))
            .imageScale(.small)
            .foregroundStyle(tint)
            .frame(width: markWidth)
    }

    private var name: some View {
        Text(facts.name)
            .font(font)
    }

    private var comparison: some View {
        Text(RecipeWording.comparison(facts))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(facts.status == .cannotTell
                             ? AnyShapeStyle(StatusTone.question.color)
                             : AnyShapeStyle(.secondary))
    }

    private var symbol: String {
        switch facts.status {
        case .have:          "checkmark"
        case .probably:      "checkmark"
        case .short:         "xmark"
        case .probablyShort: "exclamationmark"
        case .cannotTell:    "questionmark"
        }
    }

    private var tint: Color {
        switch facts.status {
        case .have:                     .green
        case .probably, .probablyShort: .orange
        case .short:                    .secondary
        case .cannotTell:               .purple
        }
    }

    private var statusWords: String {
        switch facts.status {
        case .have:          "enough"
        case .probably:      "probably enough"
        case .short:         "not enough"
        case .probablyShort: "probably short"
        case .cannotTell:    "can't tell"
        }
    }
}
