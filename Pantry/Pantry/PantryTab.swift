import SwiftUI
import PantryCore

/// What is in the kitchen: today's three questions on top, then the whole
/// pantry as a grid of tiles you can cut by where things are kept.
///
/// The Today cards lead with expiry, because that is the question the app
/// was built to answer and the one the reminders are wired to; running low
/// and cooking sit beside it. Below them, "Your pantry" is every lot, by
/// place — fridge, freezer, cupboard (ADR 012) — or only the ones with a
/// question hanging over them (ADR 002).
///
/// Every tile opens its item's page. A long press offers what used to be the
/// swipes: eat, bin, recount, opened, frozen. Swipes went with the list; a
/// grid has nowhere to swipe, and a menu names each action instead of
/// hiding three behind a gesture nobody discovers.
struct PantryTab: View {
    let store: PantryStore

    /// The stack's pages, so the long-press menu's "Open item" can push one
    /// exactly as tapping the tile does.
    @State private var path: [ItemRoute] = []

    /// Which lot is being acted on, and how. One piece of state rather than a
    /// boolean per action, so two sheets can never both think they are open.
    @State private var pending: PendingAction?
    /// The same for opening and freezing, which ask a different question.
    @State private var changing: PendingChange?
    @State private var refusal: String?
    @State private var showingReminders = false

    @State private var shelf: PantryShelf = .all
    @State private var sort: PantrySort = .alphabetical
    @State private var query = ""
    @State private var searching = false

    /// The fresh green from the asset catalogue (see Theme.swift).
    private static let accent = Color("AccentColor")

    struct PendingAction: Identifiable {
        let item: InventoryItem
        let action: LedgerAction
        var id: String { "\(item.lotId).\(action.rawValue)" }
    }

    struct PendingChange: Identifiable {
        let detail: LotDetail
        let change: ItemDetailView.StateChange
        var id: String { "\(detail.id).\(change.rawValue)" }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let message = store.errorMessage {
                    ProblemView(message: message)
                } else if store.isEmpty {
                    EmptyPantryView { store.importStarterInventory() }
                } else {
                    content
                }
            }
            .background(Theme.screenBackground)
            .navigationTitle("Pantry")
            .navigationSubtitle(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reminders",
                           systemImage: store.notificationsRefused ? "bell.slash" : "bell") {
                        showingReminders = true
                    }
                }
                DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
            }
            // The field stays out of sight until the magnifying glass asks
            // for it, as in the design: the pantry is browsed far more often
            // than it is searched. `.minimize` is what folds the field into
            // that button, and the default item above puts the button beside
            // the bell rather than at the bottom of the screen.
            .searchable(text: $query, isPresented: $searching,
                        placement: .toolbar, prompt: "Name or brand")
            .searchToolbarBehavior(.minimize)
            // Every tile pushes an ItemRoute, and this turns one into the
            // item's page. Attached here, outside the if/else above, so it
            // stays registered whatever the stack's root is showing — a
            // destination declared inside the grid would vanish with it.
            .navigationDestination(for: ItemRoute.self) { route in
                ItemDetailView(store: store, lotId: route.lotId)
            }
            .sheet(item: $pending) { pending in
                LedgerSheet(store: store, item: pending.item, action: pending.action)
            }
            .sheet(item: $changing) { pending in
                StateChangeSheet(store: store, detail: pending.detail, change: pending.change)
            }
            .sheet(isPresented: $showingReminders) {
                ReminderList(store: store)
            }
            .alert("Couldn't save", isPresented: showingRefusal, presenting: refusal) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
        // The accent green for every control on the tab, the pages it pushes
        // and the sheets it opens, as the design draws them. On the stack
        // itself, because a pushed page takes its environment from the stack,
        // not from the root view inside it. And the asset's colour itself,
        // not `Color.accentColor`: that one means "whatever UIKit's tint is
        // here", which iOS 26 leaves unset on bar buttons and glass (so they
        // draw in the label colour) and in long-press menus (so they draw
        // system blue).
        .tint(Self.accent)
    }

    /// While a search is open the Today cards step aside: the question is
    /// "where is it", and the answer is tiles.
    private var isSearching: Bool {
        searching || !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if isSearching {
                    Text(searchSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                } else {
                    today
                    pantryHeader
                        .padding(.top, 8)
                }
                grid
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: Today

    @ViewBuilder
    private var today: some View {
        if let report = store.expiringSoon {
            UseSoonCard(report: report, stock: store.stock)
        }
        // Equal heights: each card fills the row, and the row is only as tall
        // as the taller card needs.
        HStack(alignment: .top, spacing: 12) {
            RunningLowCard(stock: store.stock, lowest: store.runningLow.first)
            CookTonightCard(recipes: store.recipes)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Your pantry

    private var pantryHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("Your pantry")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                needALook
                Spacer(minLength: 4)
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(PantrySort.allCases) { Text($0.menuTitle).tag($0) }
                    }
                } label: {
                    Label(sort.title, systemImage: "arrow.up.arrow.down")
                        .font(.footnote.weight(.semibold))
                }
                .accessibilityLabel("Sort, \(sort.menuTitle)")
                .accessibilityIdentifier("sort")
            }

            FilterChips(chips: chips, selection: $shelf)

            // Rule 4: the three places add up to All, or the screen says
            // what is missing from them. Only lots from before places were
            // recorded can be, and each is a question.
            let unplaced = PantryGrid.unplaced(store.stock)
            if unplaced > 0 {
                Label("Where \(unplaced == 1 ? "is 1" : "are \(unplaced)") kept? "
                      + "No place recorded — counted under All only.",
                      systemImage: "questionmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(StatusTone.question.color)
            }
        }
    }

    private var chips: [FilterChip<PantryShelf>] {
        [FilterChip(value: .all, title: "All", count: store.stock.count)]
            + StorageLocation.allCases.map { place in
                FilterChip(value: .place(place), title: place.label,
                           count: PantryGrid.count(store.stock, on: .place(place)))
            }
    }

    /// ADR 002: a flag is surfaced, not just stored. The purple pill says how
    /// many lots have a question hanging over them, and shows just those —
    /// tapped again, everything comes back.
    @ViewBuilder
    private var needALook: some View {
        let count = PantryGrid.count(store.stock, on: .needsALook)
        if count > 0 {
            let selected = shelf == .needsALook
            Button {
                shelf = selected ? .all : .needsALook
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: selected ? "checkmark" : "questionmark")
                        .font(.caption2.weight(.heavy))
                    Text("\(count) need\(count == 1 ? "s" : "") a look")
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? .white : StatusTone.question.color)
                .background(selected ? StatusTone.question.color
                                     : StatusTone.question.color.opacity(0.15),
                            in: .capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("filter-need-a-look")
        }
    }

    private var visible: [InventoryItem] {
        PantryGrid.visible(store.stock, shelf: shelf, query: isSearching ? query : "", sort: sort)
    }

    private var searchSummary: String {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "Everything in the pantry, by name or brand" }
        let count = visible.count
        return count == 0 ? "Nothing called “\(trimmed)”"
                          : "\(TodaySummary.plural(count, "match", "matches")) for “\(trimmed)”"
    }

    @ViewBuilder
    private var grid: some View {
        let items = visible
        if items.isEmpty && !isSearching {
            Text(emptyShelf)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)],
                      spacing: 12) {
                ForEach(items) { item in
                    tile(item)
                }
            }
        }
    }

    private var emptyShelf: String {
        switch shelf {
        case .all:              "Nothing in the pantry."
        case .place(let place): "Nothing in the \(place.label.lowercased())."
        case .needsALook:       "Nothing needs a look."
        }
    }

    /// One tile: a link to the item, with the long-press menu.
    ///
    /// Read by VoiceOver as one button named after the food, with the amount
    /// and the badge as its value. A link is already one element; naming it
    /// replaces the run-together text of everything drawn inside it.
    private func tile(_ item: InventoryItem) -> some View {
        let tile = PantryTile(item: item)
        return NavigationLink(value: ItemRoute(lotId: item.lotId)) {
            tile
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview,
                      .rect(cornerRadius: Theme.Radius.tile, style: .continuous))
        .contextMenu { menu(for: item) }
        .accessibilityLabel(item.name)
        .accessibilityValue(tile.accessibilitySummary)
        .accessibilityIdentifier("tile-\(item.name)")
    }

    // MARK: The long-press menu

    /// Eat, bin and recount, on every lot — the gestures that close the loop,
    /// without which food goes into the ledger and never comes out. Then the
    /// two things that change how it keeps, and the way to its page.
    @ViewBuilder
    private func menu(for item: InventoryItem) -> some View {
        Section {
            ForEach(LedgerAction.allCases) { action in
                Button(action.title, systemImage: action.symbol,
                       role: action == .waste ? .destructive : nil) {
                    pending = PendingAction(item: item, action: action)
                }
            }
        }
        // Offered only when not already so: opening an opened jar again
        // would say nothing new. Undoing either is on the item's page.
        Section {
            if item.isOpened != true {
                Button("I opened it", systemImage: "lock.open") { change(item, .opened) }
            }
            if item.isFrozen != true {
                Button("I froze it", systemImage: "snowflake") { change(item, .frozen) }
            }
        }
        Section {
            Button("Open item", systemImage: "arrow.up.forward.app") {
                path.append(ItemRoute(lotId: item.lotId))
            }
        }
    }

    /// Opening or freezing from the menu asks exactly what the item page
    /// asks, with the same sheet — which needs the lot's full detail, read
    /// now rather than kept for every tile.
    ///
    /// Freezing one of something has no question to ask, so it happens at
    /// once, as the page's "I froze it" does.
    private func change(_ item: InventoryItem, _ change: ItemDetailView.StateChange) {
        guard let detail = store.detail(lotId: item.lotId) else {
            refuse()
            return
        }
        if change == .frozen && !detail.canSplit {
            if !store.markFrozen(lot: detail.id, quantity: nil) { refuse() }
        } else {
            changing = PendingChange(detail: detail, change: change)
        }
    }

    /// Shows why a change from the menu didn't land, and clears it from the
    /// store at once, so it never turns the grid into the "could not be
    /// opened" screen meant for a database that won't open.
    private func refuse() {
        refusal = store.errorMessage ?? "The pantry's database isn't open."
        store.dismissError()
    }

    private var showingRefusal: Binding<Bool> {
        Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
    }
}

// MARK: - The other two states

struct EmptyPantryView: View {
    let importStarter: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Nothing captured yet", systemImage: "basket")
        } description: {
            Text("Import the hand-collected inventory to see the app working "
                 + "against real data.")
        } actions: {
            Button("Import starter inventory", action: importStarter)
                .buttonStyle(.glassProminent)
        }
    }
}

struct ProblemView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("The pantry could not be opened", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        }
    }
}
