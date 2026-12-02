import SwiftUI
import PantryCore

/// Putting something in.
///
/// The mockup opens on a barcode viewfinder, and spec §2 does make v1
/// barcode-first. This still opens on a list rather than a live camera: a
/// viewfinder that starts the moment the tab is touched would ask for camera
/// access before the app has said what it wants it for (see `ScanFlow`), and
/// it would make typing something in by hand — loose vegetables, the
/// notebook — the awkward path instead of an equal one.
struct AddTab: View {
    let store: PantryStore

    @State private var showingCapture = false
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showingCapture = true
                    } label: {
                        Label("Enter by hand", systemImage: "square.and.pencil")
                    }

                    Button {
                        scanning = true
                    } label: {
                        Label("Scan a barcode", systemImage: "barcode.viewfinder")
                    }
                    .accessibilityIdentifier("scan-barcode")
                }

                if store.isEmpty {
                    Section {
                        Button("Import starter inventory") {
                            store.importStarterInventory()
                        }
                    } footer: {
                        Text("The eleven hand-collected items the whole schema "
                             + "was designed against.")
                    }
                }

                if !store.stock.isEmpty {
                    Section("Recently added") {
                        ForEach(store.stock.prefix(5)) { item in
                            LabeledContent {
                                QuantityText(item: item).font(.subheadline)
                            } label: {
                                Text(item.name)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add")
            .sheet(isPresented: $showingCapture) {
                CaptureSheet(store: store)
            }
            // Full screen rather than a sheet: a camera wants every pixel,
            // and a sheet's swipe-to-dismiss is too easy to trigger by
            // accident while waving a box in front of the phone.
            .fullScreenCover(isPresented: $scanning) {
                ScanFlow(store: store)
            }
        }
    }
}

/// Capture: by hand, or reviewing what a barcode scan found.
///
/// Only a name is required. ADR 002 is explicit that capture is never blocked:
/// identity matters most and quantity can always be improved later, so an item
/// with nothing but a name still lands, flagged for review, rather than being
/// refused at the door.
///
/// One sheet with two modes, because both end in the same `CaptureRequest` and
/// most of the questions are the same questions. What differs is where the
/// answers start from: a blank form, or a draft the scan filled in.
struct CaptureSheet: View {
    let store: PantryStore
    @Environment(\.dismiss) private var dismiss

    /// What the scan flow handed over. Nil when typing by hand.
    private let review: Review?

    /// A scan to review, and what to do once the person has decided.
    ///
    /// The sheet saves for itself, but it does not decide what happens next —
    /// resume the camera, show the session so far, close everything. That
    /// belongs to the flow that owns the camera, so the sheet just reports.
    struct Review {
        let draft: BarcodeDraft
        /// Discard this scan and leave scanning altogether.
        let onCancel: () -> Void
        /// Discard this scan and go back to the camera.
        let onScanAgain: () -> Void
        /// It landed. `scanNext` is which of the two save buttons was used.
        let onSaved: (_ entry: SessionEntry, _ scanNext: Bool) -> Void
    }

    @State private var name = ""
    @State private var brand = ""
    @State private var quantity = ""
    @State private var baseUnit = "g"
    @State private var shelfLifeClass = "ambient_stable"
    @State private var precision = "estimated"
    @State private var hasDate = false
    @State private var expiresOn = Date()
    @State private var expiryKind = "best_before"

    /// Entering by hand.
    init(store: PantryStore) {
        self.store = store
        self.review = nil
    }

    /// Reviewing a scan.
    init(
        store: PantryStore,
        reviewing draft: BarcodeDraft,
        onCancel: @escaping () -> Void,
        onScanAgain: @escaping () -> Void,
        onSaved: @escaping (_ entry: SessionEntry, _ scanNext: Bool) -> Void
    ) {
        self.store = store
        self.review = Review(draft: draft, onCancel: onCancel,
                             onScanAgain: onScanAgain, onSaved: onSaved)
    }

    // Shared by both modes. Static, so the review form can use them without
    // a CaptureSheet of its own.
    static let units = ["g", "ml", "count"]
    static let classes = [
        ("ambient_stable", "Doesn't really expire"),
        ("stable_until_opened", "Keeps until opened"),
        ("perishable", "Perishable"),
    ]
    static let precisions = [
        ("measured", "Weighed it"),
        ("derived", "Worked it out"),
        ("estimated", "Eyeballed it"),
    ]

    /// A class in the words the picker uses, with nil as "Not sure yet" —
    /// unknown said plainly, never shown as one of the three.
    static func classLabel(_ code: String?) -> String {
        classes.first { $0.0 == code }?.1 ?? "Not sure yet"
    }

    var body: some View {
        if let review {
            BarcodeReview(store: store, review: review)
        } else {
            manual
        }
    }

    private var manual: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Brand (optional)", text: $brand)
                } footer: {
                    Text("Only the name is required. Anything you don't know "
                         + "can be filled in later — capture is never blocked.")
                }

                Section("How much") {
                    HStack {
                        TextField("Quantity", text: $quantity)
                            .keyboardType(.decimalPad)
                        Picker("Unit", selection: $baseUnit) {
                            ForEach(Self.units, id: \.self) { Text($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                    }
                    Picker("How do you know?", selection: $precision) {
                        ForEach(Self.precisions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }

                Section {
                    Picker("Keeps", selection: $shelfLifeClass) {
                        ForEach(Self.classes, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } footer: {
                    Text("This decides whether a missing date is a gap worth "
                         + "chasing or simply not applicable.")
                }

                LabelDateSection(hasDate: $hasDate, expiresOn: $expiresOn,
                                 expiryKind: $expiryKind)
            }
            .navigationTitle("Enter by hand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.capture(request)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var request: CaptureRequest {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let amount = Double(quantity.trimmingCharacters(in: .whitespaces))

        return CaptureRequest(
            // The raw layer keeps what was typed, unedited, whatever the
            // normalised row ends up saying (ADR 008).
            verbatim: [trimmedName, brand, quantity]
                .filter { !$0.isEmpty }
                .joined(separator: " "),
            name: trimmedName,
            brand: brand.isEmpty ? nil : brand,
            baseUnit: amount == nil ? nil : baseUnit,
            shelfLifeClass: shelfLifeClass,
            quantity: amount,
            // Precision travels with the amount. Without a quantity there is
            // nothing for it to describe.
            precision: amount == nil ? nil : precision,
            expiresOn: hasDate ? Self.iso.string(from: expiresOn) : nil,
            expiryKind: hasDate ? expiryKind : nil,
            expiryPrecision: hasDate ? "day" : nil,
            deviceId: "ios"
        )
    }

    /// Not private: a scanned item's label date is written the same way
    /// (`BarcodeForm`), and two formatters could drift apart.
    static let iso: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// The date printed on the label, if there is one. The same three questions
/// whether the item was typed in or scanned, so they are written once.
struct LabelDateSection: View {
    @Binding var hasDate: Bool
    @Binding var expiresOn: Date
    @Binding var expiryKind: String

    private let kinds = [
        ("use_by", "Use by (safety)"),
        ("best_before", "Best before (quality)"),
        ("sell_by", "Sell by (the shop's)"),
    ]

    var body: some View {
        Section {
            Toggle("Has a date on the label", isOn: $hasDate)
            if hasDate {
                DatePicker("Date", selection: $expiresOn, displayedComponents: .date)
                Picker("Kind of date", selection: $expiryKind) {
                    ForEach(kinds, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
        } footer: {
            Text("Which kind matters: a use-by is about safety, a "
                 + "best-before only about quality.")
        }
    }
}

// MARK: - Reviewing a scan

/// The scan's review form: laid out as the item will be stored, so what you
/// check is what lands.
private struct BarcodeReview: View {
    let store: PantryStore
    let review: CaptureSheet.Review

    @State private var form: BarcodeForm
    @State private var showingDetails = false
    @State private var saveError: String?
    @FocusState private var nameFocused: Bool

    init(store: PantryStore, review: CaptureSheet.Review) {
        self.store = store
        self.review = review
        _form = State(initialValue: BarcodeForm(draft: review.draft))
    }

    var body: some View {
        NavigationStack {
            Form {
                if form.isQuickReview {
                    quickReview
                } else {
                    fullReview
                }
            }
            .navigationTitle(form.isQuickReview ? "Add another" : "Check and save")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { review.onCancel() }
                        .accessibilityIdentifier("cancel-scan")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Scan again") { review.onScanAgain() }
                        .accessibilityIdentifier("scan-again")
                }
            }
            // Pinned below the form rather than in the toolbar: these are the
            // buttons pressed thirty times in a row while unpacking shopping,
            // and they belong where a thumb already is.
            .safeAreaInset(edge: .bottom) { saveButtons }
            .alert("Couldn't save", isPresented: showingError, presenting: saveError) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .onAppear {
                // Nothing to check, so the first job is typing the name.
                if !form.isKnown && form.name.isEmpty { nameFocused = true }
            }
        }
    }

    // MARK: Full form — anything new

    @ViewBuilder
    private var fullReview: some View {
        Section {
            SourceBanner(draft: form.draft)
        }

        Section {
            TextField("Name", text: $form.name)
                .focused($nameFocused)
            TextField("Brand (optional)", text: $form.brand)
            LabeledContent("Barcode") {
                Text(form.draft.scanned).monospacedDigit()
            }
        } footer: {
            Text("Only the name is required. Anything you don't know "
                 + "can be filled in later — capture is never blocked.")
        }

        amountSection

        Section {
            Picker("Keeps", selection: $form.shelfLifeClass) {
                Text("Not sure yet").tag(String?.none)
                ForEach(CaptureSheet.classes, id: \.0) { Text($0.1).tag(Optional($0.0)) }
            }
        } footer: {
            Text("This decides whether a missing date is a gap worth "
                 + "chasing or simply not applicable. Not sure is a fine "
                 + "answer — it is flagged to fill in later.")
        }

        LabelDateSection(hasDate: $form.hasDate, expiresOn: $form.expiresOn,
                         expiryKind: $form.expiryKind)
    }

    private var amountSection: some View {
        Section {
            if form.usesPackageSize {
                packageRows
                howManyRows
            } else {
                quantityRow
            }
            precisionPicker
        } header: {
            Text("How much")
        } footer: {
            printedQuantityNote
        }
    }

    // MARK: Quick review — a repeat purchase

    /// The product is already known, so the only questions left are about
    /// this purchase: how many, and what the label says. Everything else is
    /// one tap away rather than in the way.
    @ViewBuilder
    private var quickReview: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(form.name) · already in your pantry")
                    .font(.headline)
                if !form.brand.isEmpty {
                    Text(form.brand).foregroundStyle(.secondary)
                }
                if let package = form.lastPackage {
                    Text("Last time: \(package)").font(.subheadline)
                }
                Text(form.draft.scanned)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }

        Section {
            if form.usesPackageSize {
                howManyRows
            } else {
                quantityRow
            }
        }

        LabelDateSection(hasDate: $form.hasDate, expiresOn: $form.expiresOn,
                         expiryKind: $form.expiryKind)

        Section {
            DisclosureGroup("Edit details", isExpanded: $showingDetails) {
                if form.usesPackageSize {
                    packageRows
                }
                precisionPicker
                LabeledContent("Keeps", value: CaptureSheet.classLabel(form.shelfLifeClass))
                // Not a picker. Capture reuses a known product as it is, so a
                // class chosen here would be quietly ignored — and a control
                // that does nothing is worse than one that is not there.
                Text("Keeps belongs to the product, not this purchase. It was "
                     + "set the first time this was added.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Pieces

    private var packageRows: some View {
        Group {
            HStack {
                Text("Package")
                Spacer()
                TextField("Size", text: $form.sizeText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 90)
                unitControl(choices: ["g", "ml"], width: 100)
            }
            if form.isMultipack {
                Stepper(value: $form.unitsPerContainer, in: 1...99) {
                    LabeledContent("In each pack", value: form.unitsPerContainer.formatted())
                }
            }
        }
    }

    private var howManyRows: some View {
        Group {
            Stepper(value: $form.howMany, in: 1...99) {
                LabeledContent("How many", value: form.howMany.formatted())
            }
            if let total = form.totalText {
                Text("= \(total)")
                    .font(.headline)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    /// No package size known, so the amount is asked the way the manual form
    /// asks it.
    private var quantityRow: some View {
        HStack {
            TextField("Quantity", text: $form.quantityText)
                .keyboardType(.decimalPad)
            unitControl(choices: CaptureSheet.units, width: 160)
        }
    }

    private var precisionPicker: some View {
        Picker("How do you know?", selection: $form.precision) {
            ForEach(CaptureSheet.precisions, id: \.0) { Text($0.1).tag($0.0) }
        }
    }

    /// The unit, as a choice — or, for a product that already has one, as a
    /// fact.
    @ViewBuilder
    private func unitControl(choices: [String], width: CGFloat) -> some View {
        if let fixed = form.fixedUnit {
            Text(fixed).foregroundStyle(.secondary)
        } else {
            Picker("Unit", selection: $form.unit) {
                ForEach(choices, id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: width)
        }
    }

    /// The label's own words beside the number read from them, so a wrong
    /// reading is visible — and so a label the parser refused still shows
    /// the person something.
    @ViewBuilder
    private var printedQuantityNote: some View {
        if case .found(let proposal, _, _, _) = form.draft, let printed = proposal.printedQuantity {
            Text("Open Food Facts lists “\(printed)”.")
        }
    }

    private var saveButtons: some View {
        VStack(spacing: 8) {
            Button {
                save(scanNext: true)
            } label: {
                Text("Save & scan next").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("save-scan-next")

            Button("Save & done") { save(scanNext: false) }
                .accessibilityIdentifier("save-done")
        }
        .disabled(!form.canSave)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var showingError: Binding<Bool> {
        Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    }

    /// Hands back only once the item is really in the ledger. On failure the
    /// form stays exactly as it is, so nothing typed is lost to a retry.
    private func save(scanNext: Bool) {
        guard store.capture(form.request) else {
            saveError = store.errorMessage ?? "The pantry's database isn't open."
            return
        }
        review.onSaved(form.sessionEntry, scanNext)
    }
}

/// Where the form's starting values came from, said plainly at the top.
///
/// The words matter more than the colour: "check it" is the instruction
/// ADR 005 implies — a lookup proposes, the person decides — and an
/// unreachable lookup says what is true now rather than what was hoped for.
private struct SourceBanner: View {
    let draft: BarcodeDraft

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
    }

    private var title: String {
        switch draft {
        case .found:                        "From Open Food Facts · check it"
        case .known:                        "Already in your pantry"
        case .notFound, .invalid:           "Not found · type the name"
        case .unreachable(let reason, _, _):
            "Couldn't reach Open Food Facts (\(reason)) · saved for a later lookup"
        }
    }

    private var detail: String? {
        switch draft {
        case .found:
            "Volunteers enter this data. Fix anything that doesn't match the box."
        case .unreachable:
            // Honest about what exists. The row is marked pending, which is
            // what a retry would look for — but the retry itself is not
            // written, and the banner should not promise one.
            "The barcode is kept with the item. Looking it up again later "
                + "isn't built yet, so the name you type is what it will be called."
        case .known, .notFound, .invalid:
            nil
        }
    }

    private var symbol: String {
        switch draft {
        case .found:              "network"
        case .known:              "checkmark.circle"
        case .notFound, .invalid: "questionmark.circle"
        case .unreachable:        "wifi.slash"
        }
    }

    private var tint: Color {
        switch draft {
        case .found, .known:      .green
        case .notFound, .invalid: .orange
        case .unreachable:        .secondary
        }
    }
}
