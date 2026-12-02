import SwiftUI
import PantryCore

/// Where a pantry row leads: one lot, by its id.
///
/// A row pushes this rather than the lot itself, so what is pushed stays
/// true however the data changes underneath. The page reads the lot fresh
/// when it opens, instead of showing a copy taken when the row was drawn.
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
/// page, beside the state they change.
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
        .navigationTitle(detail?.item.name ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editing = true }
                    .disabled(detail == nil)
            }
        }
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

    private func page(_ detail: LotDetail) -> some View {
        let item = detail.item
        return List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if let brand = item.brand {
                        Text(brand).foregroundStyle(.secondary)
                    }
                    QuantityText(item: item)
                        .font(.title2)
                    RemainingBar(fraction: item.remainingFraction)
                }
                .padding(.vertical, 4)
            }

            if let reason = item.attentionReason {
                Section {
                    attention(reason, detail)
                }
            }

            keeps(detail)
            purchase(detail)
            product(detail)
            history(detail)
        }
    }

    // MARK: Needs attention

    private func attention(_ reason: String, _ detail: LotDetail) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Needs attention")
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 12)
            Button("Fix") { fix(detail) }
                .buttonStyle(.bordered)
        }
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

    // MARK: Keeps

    /// How the food keeps, and the date that follows from it.
    ///
    /// Never a bare date (ADR 001). The provenance line uses the list's own
    /// words, so "worked out from opened" means one thing everywhere.
    private func keeps(_ detail: LotDetail) -> some View {
        let item = detail.item
        let source = item.expirySource ?? "unknown"
        return Section("Keeps") {
            Text(CaptureSheet.classLabel(item.shelfLifeClass))
            LabeledContent {
                Text(ItemWording.effectiveDate(
                    item.effectiveDate, source: source,
                    monthOnly: source == "label" && detail.expiresOnPrecision == "month"))
                    .monospacedDigit()
            } label: {
                Text("Date")
                Text(ExpiryRow.provenance(source: source, kind: detail.expiryKind))
            }
        }
    }

    // MARK: This purchase

    private func purchase(_ detail: LotDetail) -> some View {
        Section {
            LabeledContent("Bought", value: ItemWording.day(detail.acquiredOn))
            LabeledContent("Label date", value: ItemWording.labelDate(detail))
            LabeledContent("Opened", value: ItemWording.opened(detail))
            LabeledContent("Frozen", value: ItemWording.frozen(detail))

            // The undo appears only once the state is set. An unknown state
            // (nobody said) is not "opened", so it offers opening, not undo.
            if detail.isOpened == true {
                Button("Mark as not opened") { act { store.clearOpened(lot: detail.id) } }
            } else {
                Button("I opened it…") { changing = .opened }
            }

            if detail.isFrozen == true {
                Button("Mark as not frozen") { act { store.clearFrozen(lot: detail.id) } }
            } else if detail.canSplit {
                Button("I froze it…") { changing = .frozen }
            } else {
                // Nothing to ask: one of something goes in the freezer whole.
                Button("I froze it") { act { store.markFrozen(lot: detail.id, quantity: nil) } }
            }
        } header: {
            Text("This purchase")
        } footer: {
            if detail.canSplit {
                Text("Opening or freezing some of it moves that part to a lot of "
                     + "its own, because it now keeps for a different length of "
                     + "time from the rest.")
            }
        }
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
        Section("Product") {
            LabeledContent("Unit", value: detail.item.baseUnit ?? "Not set")
            if detail.barcodes.isEmpty {
                LabeledContent("Barcode", value: "None")
            } else {
                ForEach(detail.barcodes, id: \.self) { code in
                    LabeledContent("Barcode") {
                        Text(code).monospacedDigit()
                    }
                }
            }
        }
    }

    // MARK: History

    private func history(_ detail: LotDetail) -> some View {
        Section {
            if detail.history.isEmpty {
                Text("Nothing recorded yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(detail.history) { entry in
                Text(ItemWording.line(entry, unit: detail.item.baseUnit))
                    .font(.subheadline)
            }
        } header: {
            Text("History")
        } footer: {
            // ADR 003, said where it applies. Nothing on this page, Edit
            // included, can change a line above.
            Text("The ledger is never edited. A wrong amount is put right "
                 + "by a recount, which is added to the end.")
        }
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
private struct StateChangeSheet: View {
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
                if let refusal {
                    Section {
                        Text(refusal).foregroundStyle(.red)
                    }
                }

                if detail.canSplit {
                    Section {
                        HStack {
                            TextField("Amount", text: $amount)
                                .keyboardType(.decimalPad)
                            Text(detail.item.baseUnit ?? "")
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent("In this lot") { QuantityText(item: detail.item) }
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
/// a guess at one.
enum ItemWording {

    /// The date the app goes by, in words — or what stands in for one.
    static func effectiveDate(_ date: String?, source: String, monthOnly: Bool) -> String {
        guard let date, !date.isEmpty else {
            return source == "not_applicable" ? "—" : "Unknown"
        }
        return monthOnly ? month(date) : day(date)
    }

    static func labelDate(_ detail: LotDetail) -> String {
        guard let date = detail.expiresOn else { return "None" }
        let when = detail.expiresOnPrecision == "month" ? month(date) : day(date)
        let kind = detail.expiryKind.map { " · " + $0.replacingOccurrences(of: "_", with: " ") } ?? ""
        return when + kind
    }

    /// Yes, no — or not recorded, which is neither.
    static func opened(_ detail: LotDetail) -> String {
        switch detail.isOpened {
        case true?:  detail.openedOn.map { "Yes, on \(day($0))" } ?? "Yes, day not recorded"
        case false?: "No"
        case nil:    "Not recorded"
        }
    }

    static func frozen(_ detail: LotDetail) -> String {
        switch detail.isFrozen {
        case true?:  "Yes"
        case false?: "No"
        case nil:    "Not recorded"
        }
    }

    /// One ledger entry in plain words: "Captured 400 g · measured · 2 Oct".
    ///
    /// The precision stays in, because it is part of the record: a weighed
    /// 400 g and an eyeballed one are different facts (ADR 003).
    static func line(_ entry: LedgerEntry, unit: String?) -> String {
        let what: String
        switch entry.reason {
        case "CAPTURE":
            what = "Captured \(amount(entry.delta, unit))"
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
        return [what, entry.precision, short(entry.occurredAt)]
            .compactMap { $0 }
            .joined(separator: " · ")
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
