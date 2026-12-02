import SwiftUI
import PantryCore

/// Where a pantry tile leads: one lot, by its id.
///
/// A tile pushes this rather than the lot itself, so what is pushed stays
/// true however the data changes underneath. The page reads the lot fresh
/// when it opens, instead of showing a copy taken when the tile was drawn.
struct ItemRoute: Hashable {
    let lotId: Int64
}

/// One item: what it is, how it keeps, what has happened to it, and what
/// can be put right.
///
/// Two kinds of change start here, and they are kept apart on purpose
/// (ADR 011). Correcting a fact — a misspelt name, a class nobody set, a
/// misread label — goes through Edit, because nothing happened in the
/// kitchen. Opening or freezing it did happen, so those are actions on the
/// page, beside the state they change. Where it is kept is a fact that is
/// put right in place, on its own row, because it is one tap to get wrong
/// and one tap to fix.
///
/// The page is a scroll of cards on the grouped background rather than a
/// List: the tiles it is opened from are cards, and the page reads as the
/// tile opened out — the same icon, the same badge, with the detail the tile
/// had no room for.
struct ItemDetailView: View {
    let store: PantryStore
    let lotId: Int64

    /// Read when the page appears and after every change it makes — not from
    /// `body`, which SwiftUI may run many times a frame. A database query per
    /// frame is what the store's stored properties exist to avoid.
    @State private var detail: LotDetail?
    @State private var hasRead = false

    @State private var editing = false
    @State private var recounting: InventoryItem?
    @State private var changing: StateChange?
    @State private var refusal: String?

    /// Whether the big name at the top has scrolled under the bar, so the
    /// bar can take over saying what this page is about.
    @State private var headerHidden = false

    /// The two things that can happen to a lot from this page.
    enum StateChange: String, Identifiable {
        case opened, frozen
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let detail {
                page(detail)
            } else if hasRead {
                ContentUnavailableView("This item couldn't be read",
                                       systemImage: "exclamationmark.triangle")
            }
        }
        .background { background }
        // The title is still set — it is what the back button's long-press
        // menu and VoiceOver call this page — but drawn only once the big
        // name in the header has scrolled away, so it is never said twice.
        .navigationTitle(detail?.item.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(detail?.item.name ?? "")
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(headerHidden ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: headerHidden)
                    .accessibilityHidden(!headerHidden)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editing = true }
                    .disabled(detail == nil)
            }
        }
        // A page about one thing: the tab bar would only cover the bottom of
        // its history. Back is how you leave.
        .toolbar(.hidden, for: .tabBar)
        .onAppear(perform: refresh)
        // Each sheet re-reads the lot when it closes, whatever happened on
        // it: a save changed the lot, and a cancel cost one cheap read.
        .sheet(isPresented: $editing, onDismiss: refresh) {
            if let detail {
                ItemEditSheet(store: store, detail: detail)
            }
        }
        .sheet(item: $recounting, onDismiss: refresh) { item in
            LedgerSheet(store: store, item: item, action: .recount)
        }
        .sheet(item: $changing, onDismiss: refresh) { change in
            if let detail {
                StateChangeSheet(store: store, detail: detail, change: change)
            }
        }
        .alert("Couldn't save", isPresented: showingRefusal, presenting: refusal) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private func refresh() {
        detail = store.detail(lotId: lotId)
        hasRead = true
    }

    /// The grouped background, washed at the top with the item's own colour
    /// — the honey page is faintly gold, the milk page faintly blue — so the
    /// page visibly belongs to the tile it came from.
    private var background: some View {
        ZStack(alignment: .top) {
            Theme.screenBackground
            if let item = detail?.item {
                LinearGradient(colors: [ItemIcon(item).tint.opacity(0.22),
                                        ItemIcon(item).tint.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 320)
            }
        }
        .ignoresSafeArea()
    }

    private func page(_ detail: LotDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(detail)

                if let reason = detail.item.attentionReason {
                    attention(reason, detail)
                }

                amount(detail)
                facts(detail)
                purchase(detail)
                stateButtons(detail)
                product(detail)
                history(detail)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // The header is about 70 points tall; past that it is under the bar.
            geometry.contentOffset.y + geometry.contentInsets.top > 70
        } action: { _, hidden in
            headerHidden = hidden
        }
    }

    // MARK: Header

    /// The icon, the name, and what it is: "Clover · 340 g package".
    private func header(_ detail: LotDetail) -> some View {
        HStack(spacing: 14) {
            IconTile(ItemIcon(detail.item), size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(detail.item.name)
                    .font(.title.bold())
                    .fontDesign(.rounded)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let line = ItemWording.packageLine(detail) {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    // MARK: Needs a look

    /// ADR 002's flag, surfaced where it can be fixed. Purple, and asked as a
    /// question: the app is short of a fact, nothing is wrong with the food.
    private func attention(_ reason: String, _ detail: LotDetail) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "questionmark.circle.fill")
                .font(.title2)
                .foregroundStyle(StatusTone.question.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ItemWording.attentionQuestion(detail.item) ?? "Needs a look")
                    .font(.subheadline.weight(.semibold))
                Text(reason.prefix(1).uppercased() + reason.dropFirst())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Fix") { fix(detail) }
                .buttonStyle(.glassProminent)
                .tint(StatusTone.question.color)
        }
        .padding(14)
        .glassEffect(.regular.tint(StatusTone.question.color.opacity(0.14)),
                     in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Where Fix goes depends on what is missing.
    ///
    /// A unit, a class or a date is a fact, so it is corrected on the edit
    /// sheet. An amount is not a fact about the item — it is how much is
    /// there now, which is a recount, and a recount goes in the ledger
    /// (ADR 003). A missing unit outranks a missing amount in
    /// `attentionReason`, so a recount is never offered for an amount there
    /// is no unit to state it in.
    private func fix(_ detail: LotDetail) {
        let item = detail.item
        if item.baseUnit != nil && (item.balance == nil || item.unknownEvents > 0) {
            recounting = item
        } else {
            editing = true
        }
    }

    // MARK: How much

    /// "510 g of 510 g · unopened", the bar, and the tile's badge.
    ///
    /// The bar is simply absent when the amount is unknown, and the amount
    /// says "unknown" rather than 0 (rule 3) — `QuantityText` and
    /// `RemainingBar` both see to that.
    private func amount(_ detail: LotDetail) -> some View {
        let item = detail.item
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                QuantityText(item: item)
                    .font(.title2.bold())
                    .fontDesign(.rounded)
                let context = ItemWording.quantityContext(detail)
                if !context.isEmpty {
                    Text(context)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Badge(ExpiryBadge(item))
            }
            RemainingBar(fraction: item.remainingFraction, height: 6)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    // MARK: The facts

    /// When it goes, how it keeps, and where it is.
    ///
    /// Never a bare date (ADR 001): the date always says where it came from,
    /// in the same words the Use soon card uses, so "estimated" means one
    /// thing everywhere.
    private func facts(_ detail: LotDetail) -> some View {
        let item = detail.item
        let source = item.expirySource ?? "unknown"
        let dateUnknown = source == "unknown"
            || ((item.effectiveDate ?? "").isEmpty && source != "not_applicable")
        return ItemCard {
            FactRow(symbol: "calendar", label: "Date") {
                Text(ItemWording.dateWithProvenance(
                    item.effectiveDate, source: source, kind: item.expiryKind,
                    monthOnly: source == "label" && detail.expiresOnPrecision == "month"))
                    .foregroundStyle(dateUnknown ? AnyShapeStyle(StatusTone.question.color)
                                                 : AnyShapeStyle(.primary))
            }
            FactDivider()
            FactRow(symbol: "leaf", label: "Keeps") {
                if item.shelfLifeClass == nil {
                    Text("How does it keep?")
                        .foregroundStyle(StatusTone.question.color)
                } else {
                    Text(CaptureSheet.classLabel(item.shelfLifeClass))
                }
            }
            .accessibilityIdentifier("fact-keeps")
            FactDivider()
            storedIn(detail)
        }
    }

    /// Where it is kept, with the one control on the page that changes a
    /// fact in place.
    ///
    /// A menu of the three places rather than a trip to Edit: moving the milk
    /// to the fridge door should cost one tap, not a form. Not a `FactRow`,
    /// because that reads its row as one sentence to VoiceOver, which would
    /// swallow the button.
    private func storedIn(_ detail: LotDetail) -> some View {
        let location = detail.item.location
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: location?.symbol ?? "questionmark.square.dashed")
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text("Stored in")
                    .foregroundStyle(.secondary)
                if let location {
                    Text(location.label)
                } else {
                    // Written before places existed (migration 006): not the
                    // cupboard, not anywhere — a question.
                    Text("Where is it kept?")
                        .foregroundStyle(StatusTone.question.color)
                }
                Spacer(minLength: 8)
                Menu {
                    Picker("Stored in", selection: storedInSelection(detail)) {
                        ForEach(StorageLocation.allCases, id: \.self) { place in
                            Label(place.label, systemImage: place.symbol)
                                .tag(Optional(place))
                        }
                    }
                } label: {
                    Text("Change")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
                .fixedSize()
                .accessibilityIdentifier("stored-in-change")
            }
            .font(.subheadline)
            Text(location == .freezer
                 ? "Taking it out of the freezer also marks it not frozen."
                 : "Moving it to the freezer also marks it frozen.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 34)
        }
        .padding(.vertical, 3)
    }

    /// The menu's choice, written straight to the store. Choosing where it
    /// already is writes nothing.
    private func storedInSelection(_ detail: LotDetail) -> Binding<StorageLocation?> {
        Binding(
            get: { detail.item.location },
            set: { place in
                guard let place, place != detail.item.location else { return }
                act { store.setStoredIn(lot: detail.id, location: place) }
            }
        )
    }

    // MARK: This purchase

    private func purchase(_ detail: LotDetail) -> some View {
        let source = detail.item.expirySource ?? "unknown"
        return ItemCard(title: "This purchase") {
            FactRow(symbol: "cart", label: "Bought", value: ItemWording.day(detail.acquiredOn))
            // The label's date is already the Date above when it is the one
            // the app goes by. Shown here only when something else won —
            // an opened jar still has its best-before printed on it.
            if source != "label", detail.expiresOn != nil {
                FactDivider()
                FactRow(symbol: "tag", label: "Label date", value: ItemWording.labelDate(detail))
            }
            FactDivider()
            FactRow(symbol: "lock.open", label: "Opened") {
                answer(ItemWording.opened(detail), question: "Has it been opened?")
            }
            FactDivider()
            FactRow(symbol: "snowflake", label: "Frozen") {
                answer(ItemWording.frozen(detail), question: "Has it been frozen?")
            }
        }
    }

    /// A stored yes or no, or — when nobody said — the question, in purple.
    /// "Not recorded" is not "no" (the schema's NULL), so it is not drawn
    /// like one.
    @ViewBuilder
    private func answer(_ text: String?, question: String) -> some View {
        if let text {
            Text(text)
        } else {
            Text(question).foregroundStyle(StatusTone.question.color)
        }
    }

    /// I opened it… and I froze it…, or their undo once the state is set.
    ///
    /// The undo appears only once the state is set. An unknown state (nobody
    /// said) is not "opened", so it offers opening, not undo. Glass, side by
    /// side, because they are the two things that happen to food after it is
    /// bought, and they sit together under the facts they change.
    private func stateButtons(_ detail: LotDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if detail.isOpened == true {
                        stateButton("Mark as not opened", symbol: "arrow.uturn.backward") {
                            act { store.clearOpened(lot: detail.id) }
                        }
                    } else {
                        stateButton("I opened it…", symbol: "lock.open") { changing = .opened }
                    }

                    if detail.isFrozen == true {
                        stateButton("Mark as not frozen", symbol: "arrow.uturn.backward") {
                            act { store.clearFrozen(lot: detail.id) }
                        }
                    } else if detail.canSplit {
                        stateButton("I froze it…", symbol: "snowflake") { changing = .frozen }
                    } else {
                        // Nothing to ask: one of something goes in the freezer whole.
                        stateButton("I froze it", symbol: "snowflake") {
                            act { store.markFrozen(lot: detail.id, quantity: nil) }
                        }
                    }
                }
            }
            if detail.canSplit {
                Text("Opening or freezing some of it moves that part to a lot of "
                     + "its own, because it now keeps for a different length of "
                     + "time from the rest.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func stateButton(_ title: String, symbol: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.glass)
    }

    /// Runs a change made straight from the page, and shows why if it was
    /// refused. The refusal is copied out and cleared at once, so it never
    /// reaches the pantry tab's "could not be opened" screen.
    private func act(_ change: () -> Bool) {
        if !change() {
            refusal = store.errorMessage ?? "The pantry's database isn't open."
            store.dismissError()
        }
        refresh()
    }

    private var showingRefusal: Binding<Bool> {
        Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
    }

    // MARK: Product

    private func product(_ detail: LotDetail) -> some View {
        ItemCard(title: "Product") {
            FactRow(symbol: "scalemass", label: "Unit") {
                if let unit = detail.item.baseUnit {
                    Text(unit)
                } else {
                    Text("What is it counted in?")
                        .foregroundStyle(StatusTone.question.color)
                }
            }
            FactDivider()
            if detail.barcodes.isEmpty {
                FactRow(symbol: "barcode", label: "Barcode", value: "None")
            } else {
                ForEach(Array(detail.barcodes.enumerated()), id: \.element) { index, code in
                    if index > 0 { FactDivider() }
                    FactRow(symbol: "barcode", label: "Barcode") {
                        Text(code).monospacedDigit()
                    }
                }
            }
        }
    }

    // MARK: History

    /// The ledger, newest first: what happened last is what a person opens
    /// the page to check.
    private func history(_ detail: LotDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ItemCard(title: "History") {
                if detail.history.isEmpty {
                    Text("Nothing recorded yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 3)
                }
                ForEach(Array(detail.history.reversed().enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { FactDivider() }
                    HistoryRow(entry: entry, unit: detail.item.baseUnit)
                }
            }
            // ADR 003, said where it applies. Nothing on this page, Edit
            // included, can change a line above.
            Text("The ledger is never edited. A wrong amount is put right "
                 + "by a recount, which is added to the end.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }
}

// MARK: - Pieces of the page

/// A card of facts on the item page: an optional small heading, then rows on
/// a solid rounded card. Solid rather than glass, as `GlassCard` advises for
/// content on the plain grouped background — glass is kept for the controls.
struct ItemCard<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardBackground()
        }
    }
}

/// The hairline between two rows of a card, indented past the symbols so the
/// symbols read as a column.
struct FactDivider: View {
    var body: some View {
        Divider().padding(.leading, 34)
    }
}

/// One ledger entry: what happened, how sure, and when.
private struct HistoryRow: View {
    let entry: LedgerEntry
    let unit: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ItemWording.symbol(for: entry))
                .foregroundStyle(.tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(ItemWording.event(entry, unit: unit))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(ItemWording.short(entry.occurredAt))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.subheadline)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Several, or one

extension LotDetail {

    /// Whether this lot is more than one of something — several cans,
    /// several packs — so opening or freezing it might mean only some.
    ///
    /// Three ways to tell, because lots record their shape three ways: a
    /// multipack says so in `unitsPerContainer`; a counted product says so
    /// in its balance; and a measured one bought as several packages has
    /// more left than one package holds. That last is ten cans of tomato
    /// paste — 3400 g of 340 g cans — the case ADR 007 was written for.
    var holdsSeveral: Bool {
        if let units = unitsPerContainer, units > 1 { return true }
        guard let balance = item.balance else { return false }
        if item.baseUnit == "count" { return balance > 1 }
        if let size = sizePerUnit, size > 0 { return balance > size }
        return false
    }

    /// Whether part of it can be split off. Several, and a total that is
    /// known: against an unknown total, "one" and "all of it" cannot be told
    /// apart, and Corrections refuses to guess which was meant.
    var canSplit: Bool {
        holdsSeveral && item.balance != nil && item.unknownEvents == 0
    }

    /// One of whatever it holds, as the amount to start the question from:
    /// one, for a counted product; one package, for a measured one. Nil when
    /// one package's size was never recorded — the field starts empty rather
    /// than with a guess.
    var oneUnit: Double? {
        item.baseUnit == "count" ? 1 : sizePerUnit
    }
}

// MARK: - Opening or freezing

/// The question asked before opening or freezing: when, and how much.
///
/// "When" only for opening, because the opened shelf life counts from that
/// day and the rice opened last week should not get a fresh week. "How
/// much" only for a lot that holds several, and starts at one of them.
/// Opening part of such a lot also asks whether any of it is left — see
/// `Outcome` — so a pack cooked the moment it was opened is recorded as
/// eaten, not kept as an opened lot that no longer exists.
///
/// Internal rather than private so the pantry's long-press menu can ask the
/// same question the item page does, in the same words.
struct StateChangeSheet: View {
    let store: PantryStore
    let detail: LotDetail
    let change: ItemDetailView.StateChange

    @Environment(\.dismiss) private var dismiss

    @State private var openedOn = Date()
    @State private var amount: String
    @State private var refusal: String?
    @State private var outcome: Outcome = .stillOpen
    @State private var wasteReason = LedgerSheet.reasons[0].0

    /// What became of the part that was opened.
    ///
    /// Opening one pack out of ten usually means cooking it there and then.
    /// Splitting it off as an "opened" lot would invent a pack that is no
    /// longer in the kitchen — and remind about it in a week. So the sheet
    /// asks first: still there and open (the split), eaten (a CONSUME), or
    /// binned (a WASTE, with why). Only the first adds a lot.
    enum Outcome: Hashable {
        case stillOpen, ate, threwOut
    }

    /// Asked only when opening part of a lot that holds several. A single
    /// jar is marked opened as before — the owner's call, so that opening
    /// something is never more than one question for the common case.
    private var asksWhatHappened: Bool { change == .opened && detail.canSplit }

    init(store: PantryStore, detail: LotDetail, change: ItemDetailView.StateChange) {
        self.store = store
        self.detail = detail
        self.change = change
        _amount = State(initialValue: detail.oneUnit.map { BarcodeForm.plain($0) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ItemSummaryHeader(item: detail.item)
                }

                if let refusal {
                    Section {
                        Label(refusal, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }

                if detail.canSplit {
                    Section {
                        HStack {
                            TextField("Amount", text: $amount)
                                .keyboardType(.decimalPad)
                                .font(.title3.weight(.semibold))
                                .fontDesign(.rounded)
                            Text(detail.item.baseUnit ?? "")
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(change == .opened ? "How much did you open?"
                                               : "How much went in the freezer?")
                    } footer: {
                        Text("Enter everything that's left to mark the whole lot.")
                    }
                }

                if asksWhatHappened {
                    Section {
                        Picker("Is any of it left?", selection: $outcome) {
                            Text("Yes, it's open").tag(Outcome.stillOpen)
                            Text("No, I ate it all").tag(Outcome.ate)
                            Text("No, I threw it out").tag(Outcome.threwOut)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        .accessibilityIdentifier("opened-outcome")

                        if outcome == .threwOut {
                            Picker("Why?", selection: $wasteReason) {
                                ForEach(LedgerSheet.reasons, id: \.0) { Text($0.1).tag($0.0) }
                            }
                        }
                    } header: {
                        Text("Is any of it left?")
                    } footer: {
                        Text(outcomeFooter)
                    }
                }

                // The day only matters for something still open: its opened
                // shelf life counts from it. Eaten or binned, there is nothing
                // left for it to describe.
                if change == .opened && outcome == .stillOpen {
                    Section {
                        DatePicker("Opened on", selection: $openedOn, in: ...Date(),
                                   displayedComponents: .date)
                    } footer: {
                        if detail.holdsSeveral && !detail.canSplit {
                            Text("How much is left isn't known, so this marks the "
                                 + "whole lot. Recount it first to open just one.")
                        } else {
                            Text("How long it keeps once opened is counted from this day.")
                        }
                    }
                }

                if change == .frozen {
                    Section {
                    } footer: {
                        Text("What goes in the freezer is filed under Freezer "
                             + "in the pantry too.")
                    }
                }
            }
            .navigationTitle(change == .opened ? "I opened it" : "I froze it")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) { save() }
                        .disabled(detail.canSplit && quantity == nil)
                }
            }
        }
    }

    private var outcomeFooter: String {
        switch outcome {
        case .stillOpen:
            "The opened part becomes its own entry, with the shorter shelf life of "
                + "something opened. The rest stays sealed."
        case .ate:
            "Recorded as eaten. Nothing new is added, and the rest stays sealed."
        case .threwOut:
            "Recorded as thrown out, with why. The reasons are how the app shows "
                + "where waste comes from."
        }
    }

    /// The button says what will be written, not just that something will.
    private var saveTitle: String {
        guard asksWhatHappened else { return "Save" }
        switch outcome {
        case .stillOpen: return "Save"
        case .ate:       return "Record as eaten"
        case .threwOut:  return "Record as thrown out"
        }
    }

    private var quantity: Double? {
        guard let value = Double(amount.trimmingCharacters(in: .whitespaces)),
              value > 0 else { return nil }
        return value
    }

    /// Closes only once the change has landed, as every save in the app
    /// does; otherwise the refusal is shown here and the form kept.
    private func save() {
        // Nil asks for the whole lot. Corrections also treats an amount that
        // covers everything left as the whole lot, so typing the total works.
        let part = detail.canSplit ? quantity : nil
        let landed: Bool
        switch change {
        case .opened where asksWhatHappened && outcome != .stillOpen:
            guard let part else { return }
            // Eating or binning more than the lot holds would take the
            // balance below zero — food the ledger says is less than none.
            if let balance = detail.item.balance, part > balance {
                refusal = "There's only \(BarcodeForm.plain(balance)) "
                    + "\(detail.item.baseUnit ?? "") left in this lot."
                return
            }
            // Counting is exact; a share of a bag is an estimate — the same
            // rule a split uses for its transfer.
            let precision = detail.item.baseUnit == "count" ? "measured" : "estimated"
            landed = outcome == .ate
                ? store.eat(lot: detail.id, quantity: part, precision: precision)
                : store.waste(lot: detail.id, quantity: part, reason: wasteReason,
                              precision: precision)
        case .opened:
            landed = store.markOpened(
                lot: detail.id, on: CaptureSheet.iso.string(from: openedOn), quantity: part)
        case .frozen:
            landed = store.markFrozen(lot: detail.id, quantity: part)
        }
        if landed {
            dismiss()
        } else {
            refusal = store.errorMessage ?? "The pantry's database isn't open."
            store.dismissError()
        }
    }
}

// MARK: - Words

/// How the item screen says things. Kept apart from the view so the phrasing
/// is in one place, and every line of it reads the stored value rather than
/// a guess at one. The pantry's Use soon card borrows the date line, so a
/// date reads the same on the card and on the page.
enum ItemWording {

    /// The date the app goes by, with where it came from — never a bare date
    /// (ADR 001). "best before 14 Feb · from label", "around 3 Dec ·
    /// estimated since opening", "Doesn't expire".
    ///
    /// A worked-out date says "around", the way the badges add a "~": an
    /// estimate must never pass for something printed on the pack. With no
    /// date to give, it says so as a question, which the screen draws purple.
    static func dateWithProvenance(
        _ date: String?, source: String, kind: String?, monthOnly: Bool
    ) -> String {
        if source == "not_applicable" { return "Doesn't expire" }
        guard let date, !date.isEmpty, source != "unknown" else {
            return "No date — is there one on the label?"
        }
        if source == "label" {
            let when = monthOnly ? month(date) : short(date)
            return "\(kindWords(kind)) \(when) · from label"
        }
        let how: String
        switch source {
        case "derived_opened": how = "estimated since opening"
        case "derived_frozen": how = "estimated in the freezer"
        default:               how = "estimated"
        }
        return "around \(short(date)) · \(how)"
    }

    /// "use by", "best before", "sell by" — or plain "dated" when the label's
    /// kind was never recorded.
    static func kindWords(_ kind: String?) -> String {
        switch kind {
        case "use_by":      "use by"
        case "best_before": "best before"
        case "sell_by":     "sell by"
        default:            "dated"
        }
    }

    static func labelDate(_ detail: LotDetail) -> String {
        guard let date = detail.expiresOn else { return "None" }
        let when = detail.expiresOnPrecision == "month" ? month(date) : short(date)
        return "\(kindWords(detail.expiryKind)) \(when)"
    }

    /// What the product is, beyond its name: "Clover · 340 g package". Nil
    /// when neither a brand nor a size was ever recorded.
    static func packageLine(_ detail: LotDetail) -> String? {
        var parts: [String] = []
        if let brand = detail.item.brand, !brand.isEmpty { parts.append(brand) }
        if let size = detail.sizePerUnit, size > 0, let unit = detail.item.baseUnit {
            parts.append("\(BarcodeForm.plain(size)) \(unit) " + (detail.holdsSeveral ? "each" : "package"))
        } else if let units = detail.unitsPerContainer, units > 1 {
            parts.append("pack of \(units)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The words after the amount: "of 510 g · unopened".
    ///
    /// The total only beside a known amount — "unknown of 510 g" says
    /// nothing — and the state only when it was recorded: a lot nobody said
    /// was opened is not "unopened".
    static func quantityContext(_ detail: LotDetail) -> String {
        let item = detail.item
        var parts: [String] = []
        if item.balance != nil, let total = item.capturedTotal {
            // "10 count of 10", not "of 10 count": the amount beside it has
            // already said what is being counted.
            let unit = item.baseUnit.flatMap { $0 == "count" ? nil : " \($0)" } ?? ""
            parts.append("of \(BarcodeForm.plain(total))\(unit)")
        }
        if item.isFrozen == true {
            parts.append("frozen")
        } else if item.isOpened == true {
            parts.append("opened")
        } else if item.isOpened == false {
            parts.append("unopened")
        }
        return parts.joined(separator: " · ")
    }

    /// Yes, or not yet — or nil when it was never recorded, which is neither,
    /// and which the page asks about instead.
    static func opened(_ detail: LotDetail) -> String? {
        switch detail.isOpened {
        case true?:  detail.openedOn.map { "Yes, on \(short($0))" } ?? "Yes, day not recorded"
        case false?: "Not yet"
        case nil:    nil
        }
    }

    static func frozen(_ detail: LotDetail) -> String? {
        switch detail.isFrozen {
        case true?:  "Yes"
        case false?: "No"
        case nil:    nil
        }
    }

    /// The question behind an item's flag, for the purple banner: what a
    /// person would need to answer to clear it.
    ///
    /// Follows `InventoryItem.attentionReason` case for case and in the same
    /// order, so the question always matches the reason printed under it; a
    /// test holds the two together.
    static func attentionQuestion(_ item: InventoryItem) -> String? {
        if item.baseUnit == nil              { return "What is it counted in?" }
        if item.balance == nil               { return "How much is there?" }
        if item.unknownEvents > 0            { return "How much is left?" }
        if item.expirySource == "unknown"    { return "When does it need using?" }
        if item.shelfLifeClass == nil        { return "How does it keep?" }
        return nil
    }

    /// One ledger entry in plain words: "Added 400 g · measured".
    ///
    /// The precision stays in, because it is part of the record: a weighed
    /// 400 g and an eyeballed one are different facts (ADR 003). The date is
    /// drawn separately, on the right.
    static func event(_ entry: LedgerEntry, unit: String?) -> String {
        let what: String
        switch entry.reason {
        case "CAPTURE":
            what = "Added \(amount(entry.delta, unit))"
        case "COOK":
            what = "Cooked \(amount(entry.delta, unit))" + (entry.recipeName.map { " in \($0)" } ?? "")
        case "CONSUME":
            what = "Ate \(amount(entry.delta, unit))"
        case "WASTE":
            let why = LedgerSheet.reasons.first { $0.0 == entry.wasteReason }?.1.lowercased()
            what = "Threw out \(amount(entry.delta, unit))" + (why.map { " — \($0)" } ?? "")
        case "ADJUSTMENT":
            // The observed amount is the point of a recount. Its delta can be
            // unknown — there was no known total to correct.
            what = "Recounted: \(amount(entry.observedQty, unit)) there"
        case "TRANSFER":
            what = (entry.delta ?? 0) < 0
                ? "Moved \(amount(entry.delta, unit)) to a lot of its own"
                : "Moved \(amount(entry.delta, unit)) in from another lot"
        default:
            what = entry.reason.capitalized
        }
        return [what, entry.precision].compactMap { $0 }.joined(separator: " · ")
    }

    /// The symbol beside an entry, the same one the long-press menu and the
    /// ledger sheet use for that action.
    static func symbol(for entry: LedgerEntry) -> String {
        switch entry.reason {
        case "CAPTURE":    "plus.circle"
        case "COOK":       "frying.pan"
        case "CONSUME":    LedgerAction.eat.symbol
        case "WASTE":      LedgerAction.waste.symbol
        case "ADJUSTMENT": LedgerAction.recount.symbol
        case "TRANSFER":   "arrow.left.arrow.right"
        default:           "circle"
        }
    }

    /// A signed ledger amount as a person says it: no sign, the unit after.
    private static func amount(_ value: Double?, _ unit: String?) -> String {
        guard let value else { return "an unknown amount" }
        let number = abs(value).formatted(.number.precision(.fractionLength(0...1)))
        guard let unit else { return number }
        return "\(number) \(unit)"
    }

    // Dates are stored as civil dates — YYYY-MM-DD, or the start of an ISO
    // timestamp — and read back through the same formatter that wrote them.

    static func day(_ text: String) -> String {
        guard let date = CaptureSheet.iso.date(from: String(text.prefix(10))) else { return text }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func month(_ text: String) -> String {
        guard let date = CaptureSheet.iso.date(from: String(text.prefix(10))) else { return text }
        return date.formatted(.dateTime.month(.wide).year()) + " (month only)"
    }

    /// Day and month, with the year only when it is not this one.
    static func short(_ text: String) -> String {
        guard let date = CaptureSheet.iso.date(from: String(text.prefix(10))) else { return text }
        let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return thisYear
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
