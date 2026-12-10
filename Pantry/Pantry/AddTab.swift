import SwiftUI
import PantryCore

/// Putting something in.
///
/// The mockup opens on a barcode viewfinder, and spec §2 does make v1
/// barcode-first. This still opens on two choices rather than a live camera:
/// a viewfinder that starts the moment the tab is touched would ask for
/// camera access before the app has said what it wants it for (see
/// `ScanFlow`), and it would make typing something in by hand — loose
/// vegetables, the notebook — the awkward path instead of an equal one.
///
/// Scanning comes first and is tinted, because it is the common case; typing
/// is the same size beside it, because it is never second-class.
struct AddTab: View {
    let store: PantryStore

    @State private var showingCapture = false
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    actions

                    if store.isEmpty {
                        starter
                    }

                    if !recentlyAdded.isEmpty {
                        recent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .background(Theme.screenBackground)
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
        // The accent, stated. Controls take it from the asset catalogue
        // anyway, but iOS 26 draws bar buttons and glass buttons in the
        // label colour unless a tint is set — and the mockups' Cancel,
        // Scan again and Save & done are green.
        .tint(Color.accentColor)
    }

    // MARK: The two ways in

    /// In one `GlassEffectContainer`, so the two panes are drawn as one
    /// sheet of glass that knows about both — the same reason `FilterChips`
    /// groups its chips.
    private var actions: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                ActionCard(
                    title: "Scan a barcode",
                    detail: "Check what it finds, save, and go straight on to the next box.",
                    symbol: "barcode.viewfinder",
                    prominent: true
                ) {
                    scanning = true
                }
                .accessibilityIdentifier("scan-barcode")

                ActionCard(
                    title: "Enter by hand",
                    detail: "Loose food, the notebook, anything without a barcode.",
                    symbol: "square.and.pencil",
                    prominent: false
                ) {
                    showingCapture = true
                }
            }
        }
    }

    // MARK: An empty pantry

    private var starter: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nothing in here yet")
                .font(.headline)
            Text("The eleven hand-collected items the whole schema was "
                 + "designed against can go in with one tap.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Import starter inventory") {
                store.importStarterInventory()
            }
            .buttonStyle(.glass)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    // MARK: Recently added

    /// The newest lots, newest first.
    ///
    /// By lot id, because ids are handed out in the order lots are written —
    /// so the highest is the last thing saved. `store.stock` itself comes in
    /// expiry order, which is the pantry's question ("what goes first?"),
    /// not this screen's ("did that land?").
    private var recentlyAdded: [InventoryItem] {
        Array(store.stock.sorted { $0.lotId > $1.lotId }.prefix(5))
    }

    /// A receipt, not a list to work from: the rows are not links. Correcting
    /// something is done from its page in the pantry.
    private var recent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recently added")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(recentlyAdded.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider().padding(.leading, 66)
                    }
                    RecentRow(item: item)
                }
            }
            .cardBackground()
            // A container for the rows, so a UI test can ask whether
            // something landed *here*, not merely somewhere on screen.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recently-added")
        }
    }
}

/// One of the two big buttons at the top of the Add tab.
private struct ActionCard: View {
    let title: String
    let detail: String
    let symbol: String
    /// Tinted with the accent and given a solid tile: the one to reach for.
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                tile
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .fontDesign(.rounded)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect(cornerRadius: Theme.Radius.tile))
        }
        .buttonStyle(.plain)
        .glassEffect(prominent ? .regular.tint(.accentColor.opacity(0.16)).interactive()
                               : .regular.interactive(),
                     in: .rect(cornerRadius: Theme.Radius.tile, style: .continuous))
        // The title alone is the button's name — "Enter by hand" is what the
        // UI tests tap and what Voice Control users say. The sentence under
        // it is a hint, read after a pause, rather than part of the name.
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    @ViewBuilder
    private var tile: some View {
        if prominent {
            // The SummaryCard's tile: white on a gradient of the accent.
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Color.accentColor.gradient,
                            in: .rect(cornerRadius: Theme.Radius.icon(56), style: .continuous))
                .accessibilityHidden(true)
        } else {
            IconTile(symbol: symbol, tint: .accentColor, size: 56)
        }
    }
}

/// A recently added lot: its icon, its name, where it went, and how much.
private struct RecentRow: View {
    let item: InventoryItem

    var body: some View {
        HStack(spacing: 12) {
            IconTile(ItemIcon(item))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .lineLimit(1)
                if let place = item.location {
                    PlaceCaption(place: place)
                }
            }
            Spacer(minLength: 8)
            QuantityText(item: item)
                .font(.subheadline)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // One line to VoiceOver: "Milk, Fridge, 1000 ml".
        .accessibilityElement(children: .combine)
    }
}

/// Where a lot went, small, under its name: "❄ Freezer".
///
/// An HStack rather than a `Label`, because a Label inside a List row is
/// given the row's icon column — a wide gap, and the separator pushed in to
/// line up with it. Shared with the scan receipt, which is a List.
struct PlaceCaption: View {
    let place: StorageLocation

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: place.symbol)
                .accessibilityHidden(true)
            Text(place.label)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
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
    /// Where it is going. Follows Keeps until the person taps a place.
    @State private var storedIn = StoredInChoice()
    @State private var hasDate = false
    @State private var expiresOn = Date()
    @State private var expiryKind = "best_before"
    @State private var saveError: String?
    /// What it counts as (ADR 013): the suggestion, until something is picked.
    @State private var countsAs = CountsAs()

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
                .listRowInsets(CaptureFormStyle.rowInsets)

                Section {
                    CountsAsRow(store: store, suggestion: suggestion, countsAs: $countsAs)
                } footer: {
                    Text(CountsAsRow.footer)
                }
                .listRowInsets(CaptureFormStyle.rowInsets)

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
                .listRowInsets(CaptureFormStyle.rowInsets)

                Section {
                    Picker("Keeps", selection: $shelfLifeClass) {
                        ForEach(Self.classes, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .accessibilityIdentifier("capture-keeps")

                    StoredInRow(
                        selection: storedIn.location(for: shelfLifeClass),
                        recommended: StoredInChoice.recommendation(for: shelfLifeClass).location,
                        choose: { storedIn.choose($0) }
                    )
                } footer: {
                    StoredInFooter(
                        text: StoredInChoice.explanation(for: shelfLifeClass),
                        isFallback: StoredInChoice.recommendation(for: shelfLifeClass).isFallback
                    )
                }
                .listRowInsets(CaptureFormStyle.rowInsets)

                LabelDateSection(hasDate: $hasDate, expiresOn: $expiresOn,
                                 expiryKind: $expiryKind)
            }
            .modifier(CaptureFormStyle())
            .navigationTitle("Enter by hand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            // At the bottom, as on the scan form, where a thumb already is —
            // and above the keyboard while the name is being typed.
            .safeAreaBar(edge: .bottom) {
                Button {
                    save()
                } label: {
                    Text("Save")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.horizontal, 16)
                .padding(.bottom, 2)
            }
            .alert("Couldn't save", isPresented: showingError, presenting: saveError) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
        .tint(Color.accentColor)   // see AddTab
    }

    /// Closes only once the item is really in the ledger. On failure the
    /// form stays as it is, so nothing typed is lost to a retry — the same
    /// promise the scan form makes.
    private func save() {
        guard store.capture(request) else {
            saveError = store.errorMessage ?? "The pantry's database isn't open."
            return
        }
        dismiss()
    }

    private var showingError: Binding<Bool> {
        Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    }

    /// Where "Counts as" starts, following the name and brand as typed.
    private var suggestion: IngredientSuggestion {
        let typedBrand = brand.trimmingCharacters(in: .whitespaces)
        return store.suggestIngredient(name: name.trimmingCharacters(in: .whitespaces),
                                       brands: typedBrand.isEmpty ? [] : [typedBrand])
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
            deviceId: "ios",
            // The place the chips showed, chosen or suggested (ADR 012).
            storedIn: storedIn.location(for: shelfLifeClass).rawValue,
            // And the food the row showed (ADR 013).
            ingredient: countsAs.ref(suggestion)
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
///
/// The kind and the date share a row — "Use by · 9 Dec 2026" reads the way
/// the label does. The kinds are short there, so what each one means moves
/// to the footer, shown while there is a kind to choose.
struct LabelDateSection: View {
    @Binding var hasDate: Bool
    @Binding var expiresOn: Date
    @Binding var expiryKind: String

    private let kinds = [
        ("use_by", "Use by"),
        ("best_before", "Best before"),
        ("sell_by", "Sell by"),
    ]

    var body: some View {
        Section {
            Toggle("Has a date on the label", isOn: $hasDate.animation())
            if hasDate {
                HStack {
                    // Hidden labels still name the controls to VoiceOver:
                    // "Kind of date, Use by" and "Date, 9 December".
                    Picker("Kind of date", selection: $expiryKind) {
                        ForEach(kinds, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    DatePicker("Date", selection: $expiresOn, displayedComponents: .date)
                        .labelsHidden()
                }
            }
        } footer: {
            if hasDate {
                Text("Which kind matters: a use-by is about safety, a "
                     + "best-before only about quality, and a sell-by is the shop's.")
            }
        }
        .listRowInsets(CaptureFormStyle.rowInsets)
    }
}

// MARK: - Stored in

/// Keeps' neighbour on every add form: the question, and three places to
/// answer it with.
private struct StoredInRow: View {
    let selection: StorageLocation
    let recommended: StorageLocation
    let choose: (StorageLocation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stored in")
            StoredInChips(selection: selection, recommended: recommended, choose: choose)
        }
        .padding(.vertical, 2)
    }
}

/// Fridge, Freezer, Cupboard, as three glass chips: the selected one tinted,
/// the suggested one labelled "Recommended" whether or not it is selected —
/// so after choosing the freezer, you can still see what the app would have
/// said.
///
/// Its own control rather than `FilterChips`, because these share the width
/// equally and carry a second line, where filter chips size to their words
/// and scroll. Private here: the add forms are its only users.
private struct StoredInChips: View {
    let selection: StorageLocation
    let recommended: StorageLocation
    let choose: (StorageLocation) -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(StorageLocation.allCases, id: \.self) { place in
                    chip(place)
                }
            }
        }
        // The tint slides between chips as Keeps moves the suggestion,
        // rather than jumping — so a change nobody tapped is noticed.
        .animation(.snappy, value: selection)
    }

    private func chip(_ place: StorageLocation) -> some View {
        let selected = place == selection
        let isRecommended = place == recommended
        return Button {
            choose(place)
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: place.symbol)
                    Text(place.label)
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // Always laid out, and hidden when it does not apply, so the
                // three chips stay one height and the row never jumps.
                Text("Recommended")
                    .font(.caption2.weight(.semibold))
                    .opacity(isRecommended ? 0.9 : 0)
            }
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(.rect)
        }
        // Plain, so a tap lands on this chip alone. A bordered button inside
        // a Form row makes the whole row one big button, and a tap anywhere
        // in it would fire all three.
        .buttonStyle(.plain)
        .glassEffect(selected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: Theme.Radius.control, style: .continuous))
        // "Fridge, Recommended, selected, button".
        .accessibilityLabel(place.label)
        .accessibilityValue(isRecommended ? "Recommended" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("stored-in-\(place.rawValue)")
    }
}

/// Why that place was suggested, under the chips.
///
/// A fallback — Keeps is "Not sure yet", so the cupboard was picked for want
/// of anything better — gets the purple question mark. It is a question the
/// app cannot answer, and purple is what those look like everywhere.
private struct StoredInFooter: View {
    let text: String
    let isFallback: Bool

    var body: some View {
        if isFallback {
            Label {
                Text(text)
            } icon: {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(StatusTone.question.color)
            }
        } else {
            Text(text)
        }
    }
}

/// How the add forms are laid out: rows a little tighter than a settings
/// screen, and sections closer together, so the questions that matter fit
/// above the keyboard — the signed-off mockup's spacing.
private struct CaptureFormStyle: ViewModifier {
    static let rowInsets = EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)

    func body(content: Content) -> some View {
        content
            .environment(\.defaultMinListRowHeight, 36)
            .listSectionSpacing(6)
            .contentMargins(.top, 4, for: .scrollContent)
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
                Section {
                    SourceBanner(draft: form.draft)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if form.isQuickReview {
                    quickReview
                } else {
                    fullReview
                }
            }
            .modifier(CaptureFormStyle())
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
            .safeAreaBar(edge: .bottom) { saveButtons }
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
        .tint(Color.accentColor)   // see AddTab
    }

    // MARK: Full form — anything new

    @ViewBuilder
    private var fullReview: some View {
        Section {
            TextField("Name", text: $form.name)
                .focused($nameFocused)
            TextField("Brand (optional)", text: $form.brand)
            LabeledContent("Barcode") {
                Text(form.draft.scanned).monospacedDigit()
            }
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        Section {
            CountsAsRow(store: store, suggestion: suggestion, countsAs: $form.countsAs)
        } footer: {
            Text(CountsAsRow.footer)
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        amountSections

        Section {
            Picker("Keeps", selection: $form.shelfLifeClass) {
                Text("Not sure yet").tag(String?.none)
                ForEach(CaptureSheet.classes, id: \.0) { Text($0.1).tag(Optional($0.0)) }
            }
            // Not sure yet is an unanswered question, so it is drawn in the
            // question colour, like every other thing the app can't answer.
            .tint(form.shelfLifeClass == nil ? StatusTone.question.color : Color.accentColor)
            // A menu picker sets its colour once, when it is first drawn,
            // and ignores a later change of tint — Perishable stayed purple.
            // A new identity when the answer goes between unknown and known
            // makes SwiftUI build a fresh picker, which takes the new colour.
            .id(form.shelfLifeClass == nil)
            .accessibilityIdentifier("capture-keeps")

            storedInRow
        } footer: {
            StoredInFooter(text: fullReviewNote, isFallback: form.recommendation.isFallback)
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        LabelDateSection(hasDate: $form.hasDate, expiresOn: $form.expiresOn,
                         expiryKind: $form.expiryKind)
    }

    /// Where "Counts as" starts, worked out afresh from the name and brand
    /// as they are typed — so fixing a misspelt name can turn a new food
    /// into a match.
    private var suggestion: IngredientSuggestion {
        store.suggestIngredient(name: form.trimmedName, brands: form.suggestionBrands)
    }

    /// The suggestion's reason — and, while Keeps is unknown, the reassurance
    /// that unknown is a fine answer. The note is not there to push anyone
    /// into guessing a class just to get a better suggestion.
    private var fullReviewNote: String {
        let why = StoredInChoice.explanation(for: form.shelfLifeClass)
        return form.recommendation.isFallback
            ? why + " Not sure is a fine answer — it's flagged to fill in later."
            : why
    }

    /// Package × how many = the total, as the mockup lays it out — then how
    /// the total is known, under it. With no package size to multiply, the
    /// amount is one typed quantity and its precision sits beside it.
    @ViewBuilder
    private var amountSections: some View {
        if form.usesPackageSize {
            Section {
                packageRows
                howManyRow
            } footer: {
                amountFooter
            }
            .listRowInsets(CaptureFormStyle.rowInsets)

            Section {
                precisionPicker
            }
            .listRowInsets(CaptureFormStyle.rowInsets)
        } else {
            Section {
                quantityRow
                precisionPicker
            } header: {
                Text("How much")
            } footer: {
                printedQuantityNote
            }
            .listRowInsets(CaptureFormStyle.rowInsets)
        }
    }

    // MARK: Quick review — a repeat purchase

    /// The product is already known, so the only questions left are about
    /// this purchase: how many, where it is going, and what the label says.
    /// Everything else is one tap away rather than in the way.
    @ViewBuilder
    private var quickReview: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(ItemIcon(name: form.name, brand: form.brand,
                                  shelfLifeClass: form.shelfLifeClass, baseUnit: form.fixedUnit),
                         size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(form.name)
                        .font(.headline)
                    if !form.brand.isEmpty {
                        Text(form.brand)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let package = form.lastPackage {
                        Text("Last time: \(package)")
                            .font(.subheadline)
                    }
                }
                Spacer(minLength: 8)
                Text(form.draft.scanned)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        Section {
            if form.usesPackageSize {
                howManyRow
            } else {
                quantityRow
            }
        } footer: {
            if form.usesPackageSize { amountFooter }
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        Section {
            storedInRow
        } footer: {
            StoredInFooter(text: quickReviewNote, isFallback: form.recommendation.isFallback)
        }
        .listRowInsets(CaptureFormStyle.rowInsets)

        LabelDateSection(hasDate: $form.hasDate, expiresOn: $form.expiresOn,
                         expiryKind: $form.expiryKind)

        Section {
            DisclosureGroup("Edit details", isExpanded: $showingDetails) {
                if form.usesPackageSize {
                    packageRows
                }
                precisionPicker
                LabeledContent("Keeps") {
                    Text(CaptureSheet.classLabel(form.shelfLifeClass))
                        .foregroundStyle(form.shelfLifeClass == nil
                                         ? AnyShapeStyle(StatusTone.question.color)
                                         : AnyShapeStyle(.secondary))
                }
                if let food = form.knownIngredient {
                    LabeledContent("Counts as") {
                        Text(food).foregroundStyle(.secondary)
                    }
                }
                // Not a picker. Capture reuses a known product as it is, so a
                // class chosen here would be quietly ignored — and a control
                // that does nothing is worse than one that is not there.
                Text("Keeps and what it counts as belong to the product, not "
                     + "this purchase. Change them from the item's page.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .listRowInsets(CaptureFormStyle.rowInsets)
    }

    /// The shared explanation says "Set Keeps", but Keeps cannot be set on
    /// this form (see Edit details), so for a product with none the note
    /// says where it can be.
    private var quickReviewNote: String {
        form.recommendation.isFallback
            ? "Keeps isn't set for this product, so this is only a guess. "
              + "Set it on the item's page for a better suggestion."
            : StoredInChoice.explanation(for: form.shelfLifeClass)
    }

    // MARK: Pieces

    private var storedInRow: some View {
        StoredInRow(selection: form.location,
                    recommended: form.recommendation.location,
                    choose: { form.storedIn.choose($0) })
    }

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

    private var howManyRow: some View {
        Stepper(value: $form.howMany, in: 1...99) {
            LabeledContent("How many", value: form.howMany.formatted())
        }
    }

    /// "500 g × 2 ······ = 1000 g": the working on the left, the answer on
    /// the right, then the label's own words if Open Food Facts had them.
    /// With no size to work from, the total says unknown rather than
    /// disappearing — or, worse, saying 0.
    private var amountFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if let working = form.workingText {
                    Text(working)
                        .monospacedDigit()
                }
                Spacer()
                if let total = form.totalText {
                    // `Color.primary`, not `.primary`: a footer draws in the
                    // secondary style, and the hierarchical `.primary` means
                    // "the first level of whatever style is current" — grey
                    // here. The answer should be as dark as the rows above.
                    Text("= \(total)")
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(Color.primary)
                } else {
                    Text("Total unknown")
                        .italic()
                }
            }
            printedQuantityNote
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

    /// Side by side, the owner's choice: the one used thirty times in a row
    /// is big, green and first; the one that ends the session is smaller
    /// beside it, so it is not hit by a thumb on its way to the other.
    private var saveButtons: some View {
        HStack(spacing: 10) {
            Button {
                save(scanNext: true)
            } label: {
                Text("Save & scan next")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("save-scan-next")

            Button {
                save(scanNext: false)
            } label: {
                Text("Save & done")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 36)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .fixedSize()
            .accessibilityIdentifier("save-done")
        }
        .disabled(!form.canSave)
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
    }

    private var showingError: Binding<Bool> {
        Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    }

    /// Hands back only once the item is really in the ledger. On failure the
    /// form stays exactly as it is, so nothing typed is lost to a retry.
    private func save(scanNext: Bool) {
        // Exactly what the row showed, not left to capture to work out
        // again — the row tried every brand the lookup listed.
        form.ingredient = form.countsAs.ref(suggestion)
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
///
/// Green when there is an answer to check; purple when there is none, since
/// "what is this?" is then a question only the person holding the box can
/// answer — the same purple as every other unanswered question in the app.
private struct SourceBanner: View {
    let draft: BarcodeDraft

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.12)),
                     in: .rect(cornerRadius: Theme.Radius.inset, style: .continuous))
        .accessibilityElement(children: .combine)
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
            "Volunteer data — fix anything that doesn't match the box."
        case .known:
            "Only this purchase is asked about. The product stays as it is."
        case .unreachable:
            // Honest about what exists. The row is marked pending, which is
            // what a retry would look for — but the retry itself is not
            // written, and the banner should not promise one.
            "The barcode is kept with the item. Looking it up again later "
                + "isn't built yet, so the name you type is what it will be called."
        case .notFound, .invalid:
            "Open Food Facts doesn't know this one, so the name is yours to give."
        }
    }

    private var symbol: String {
        switch draft {
        case .found:              "network"
        case .known:              "checkmark.circle.fill"
        case .notFound, .invalid: "questionmark.circle.fill"
        case .unreachable:        "wifi.slash"
        }
    }

    private var tint: Color {
        switch draft {
        case .found, .known:                   .accentColor
        case .notFound, .invalid, .unreachable: StatusTone.question.color
        }
    }
}
