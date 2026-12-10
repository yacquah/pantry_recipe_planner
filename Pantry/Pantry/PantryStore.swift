import Foundation
import Observation
import PantryCore

/// Owns the app's database and everything read out of it.
///
/// Deliberately thin. Every rule — the expiry chain, what counts as unknown,
/// what may be said confidently — already lives in PantryCore and is checked
/// there. This exists to open a file, keep results around for SwiftUI, and
/// turn thrown errors into something displayable.
@MainActor
@Observable
final class PantryStore {

    private(set) var items: [ExpiryItem] = []
    private(set) var expiringSoon: ExpiryReport?

    /// Everything on hand with quantities, and the two cuts of it the pantry
    /// screen shows. Kept as three stored properties rather than computed on
    /// demand because each is a database read, and a SwiftUI body can run many
    /// times per frame.
    private(set) var stock: [InventoryItem] = []
    private(set) var runningLow: [InventoryItem] = []
    private(set) var needsAttention: [InventoryItem] = []

    /// What can be cooked tonight, four-state verdicts intact.
    private(set) var recipes: [RecipeMatch] = []

    /// Every food something still uses, in stock first (ADR 013) — the
    /// picker's list, and what "Counts as" suggestions are made from. Held
    /// rather than read on demand so a suggestion can follow each keystroke
    /// in the name field without a database read per letter.
    private(set) var ingredients: [IngredientChoice] = []
    /// What iOS should have pending. Kept here so the screen can say what the
    /// app will actually do, rather than implying it from a bell icon.
    private(set) var alerts: [ExpiryAlert] = []

    /// What iOS confirms it is actually holding, which is not the same claim.
    /// Scheduling can be refused — permission withheld, the 64-request limit,
    /// a trigger already in the past — and a screen that reports the plan
    /// instead of the fact would promise reminders nobody is going to get.
    private(set) var scheduledCount = 0
    private(set) var notificationsRefused = false
    private(set) var errorMessage: String?
    private(set) var hasLoaded = false

    private var database: Database?

    var isEmpty: Bool { hasLoaded && items.isEmpty }

    /// Where this store's database lives, or nil to use the real one.
    ///
    /// Injectable for one reason: without it every test runs against the
    /// user's actual pantry in Application Support. A test that can only be
    /// written by first destroying real data does not get written.
    private let location: URL?

    /// Whether to talk to iOS's notification centre at all.
    ///
    /// Off in tests. Scheduling asks for permission the first time there is
    /// something to schedule, and a test that trips a system permission alert
    /// is a test that hangs on CI — while a store whose data cannot be
    /// exercised without one is a store nobody writes tests for.
    private let schedulesNotifications: Bool

    /// Asks the outside world what a barcode is. Open Food Facts unless a
    /// test says otherwise.
    ///
    /// Injected for the same reason as the database path: a test that needs
    /// the network passes or fails on the café's Wi-Fi, not on the code. The
    /// closure is `@Sendable` because whatever runs it may not be on the
    /// main actor — a request in flight is exactly the kind of work that
    /// should not hold up the screen.
    private let lookup: @Sendable (String) async -> LookupOutcome

    /// Every parameter has a default, so `PantryStore()` in the app and the
    /// two-argument form in the older tests compile unchanged.
    init(
        databaseURL: URL? = nil,
        schedulesNotifications: Bool = true,
        lookup: @escaping @Sendable (String) async -> LookupOutcome = { await OpenFoodFacts().lookUp($0) }
    ) {
        self.location = databaseURL
        self.schedulesNotifications = schedulesNotifications
        self.lookup = lookup
    }

    /// Application Support, not Documents.
    ///
    /// Documents is user-visible in the Files app and meant for things a
    /// person creates and manages. A database is internal state they should
    /// never have to see, let alone be able to delete by hand.
    static func defaultDatabaseURL() throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true                     // does not exist on a fresh install
        )
        return directory.appendingPathComponent("pantry.db")
    }

    /// Opens the database and brings its schema up to date.
    ///
    /// Migrating on every launch is safe precisely because re-running is a
    /// no-op (ADR 009) — so the app never has to decide whether it should.
    func start() {
        do {
            let url = try location ?? Self.defaultDatabaseURL()
            let database = try Database(path: url.path)
            try database.migrate()
            self.database = database
            try reload()
        } catch {
            errorMessage = String(describing: error)
            hasLoaded = true
        }
    }

    func reload() throws {
        guard let database else { return }
        let expiry = Expiry(db: database)
        items = try expiry.all()
        expiringSoon = try expiry.upcoming(withinDays: Expiry.useSoonDays)
        alerts = ExpiryAlerts.plan(for: items)

        let inventory = Inventory(db: database)
        stock = try inventory.all()
        runningLow = try inventory.runningLow(limit: 3)
        needsAttention = try inventory.needingAttention()
        recipes = try Matcher(db: database).cookTonight()
        ingredients = try Ingredients(db: database).choices()
        errorMessage = nil
        hasLoaded = true

        // Re-synced after every read, because every read follows a change.
        // The plan is the whole intended state, so this both schedules new
        // alerts and retires ones whose lot has been cooked or thrown out.
        if schedulesNotifications {
            Task { await syncNotifications() }
        }
    }

    /// Brings iOS's pending notifications in line with the plan, asking for
    /// permission first if there is now something worth asking about.
    ///
    /// The prompt is deliberately deferred to here rather than fired at
    /// launch: iOS only ever asks once, and a refusal collected before the app
    /// has shown what it is for is a refusal that cannot be revisited.
    private func syncNotifications() async {
        guard !alerts.isEmpty else {
            await ExpiryNotifications.sync([])
            scheduledCount = 0
            return
        }

        switch await ExpiryNotifications.permission() {
        case .notAskedYet:
            guard await ExpiryNotifications.requestPermission() else {
                notificationsRefused = true
                scheduledCount = 0
                return
            }
        case .denied:
            notificationsRefused = true
            scheduledCount = 0
            return
        case .granted:
            break
        }

        notificationsRefused = false
        await ExpiryNotifications.sync(alerts)

        // Read back rather than assume. This is the only number the screen is
        // entitled to call "scheduled".
        scheduledCount = await ExpiryNotifications.pending().count
    }

    /// Records one item, typed in or scanned. True only if it landed.
    ///
    /// The raw text lands in `raw_capture` unedited and the normalised rows are
    /// derived from it, so a bad guess here is always recoverable — the thing
    /// the user actually typed is never overwritten (ADR 008).
    ///
    /// The answer matters to the scan flow, which moves on to the next item
    /// only once this one is really in the ledger — a "Saved" that was not is
    /// food the app silently forgot. `@discardableResult` keeps the manual
    /// form, which only ever dismisses, from having to care.
    ///
    /// The write and the refresh are judged separately on purpose. If the
    /// write succeeded and only the re-read failed, the item IS saved; saying
    /// otherwise would invite saving it a second time.
    @discardableResult
    func capture(_ request: CaptureRequest) -> Bool {
        guard let database else { return false }
        do {
            try Capture(db: database).record(request)
        } catch {
            errorMessage = String(describing: error)
            return false
        }
        do {
            try reload()
        } catch {
            errorMessage = String(describing: error)
        }
        return true
    }

    // MARK: - Barcodes

    /// Works out what a barcode is: this phone's own records first, then the
    /// network.
    ///
    /// The order is the point. A second jar of the same honey is recognised
    /// from the local database, instantly and in a basement with no signal —
    /// and a product the person already named in their own words is not
    /// re-proposed under whatever a volunteer typed into Open Food Facts.
    /// The network is asked only about a code this pantry has never seen.
    ///
    /// Normalising first means a misread is caught by its check digit before
    /// it costs a request, and that `0016000275287` and `016000275287` — one
    /// box of Cheerios, two spellings — are asked about once, as one key.
    func lookUp(barcode: String, symbology: Barcode.Symbology) async -> BarcodeDraft {
        guard let key = Barcode.normalize(barcode, symbology: symbology) else {
            return .invalid(scanned: barcode)
        }

        if let database {
            do {
                if let known = try Capture(db: database).knownProduct(barcodeKey: key) {
                    return .known(known, scanned: barcode, key: key)
                }
            } catch {
                // A failed local read is reported but not fatal: the network
                // can still say what the product is, and capture will find
                // the existing product by its key anyway when it saves.
                errorMessage = String(describing: error)
            }
        }

        switch await lookup(key) {
        case .found(let proposal, let payload):
            return .found(proposal, payload: payload, scanned: barcode, key: key)
        case .notFound(let payload):
            return .notFound(payload: payload, scanned: barcode, key: key)
        case .unreachable(let reason):
            return .unreachable(reason: reason, scanned: barcode, key: key)
        }
    }

    // MARK: - Food leaving

    /// What cooking this recipe would take off the ledger, before anything is
    /// written, at `servings` (nil: the recipe's own) with any amounts the
    /// person typed (`overrides`, by ingredient id; 0 = left out). Nil when
    /// the recipe cannot be planned at all.
    ///
    /// Planning and executing are separate in PantryCore precisely so a screen
    /// can show the working first. ADR 003: never decrement silently. The cook
    /// sheet asks again every time servings or an amount changes, so what it
    /// shows is always a plan the engine made, never one edited by hand.
    func plan(recipeId: Int64, servings: Int? = nil, overrides: [Int64: Double] = [:]) -> CookPlan? {
        guard let database else { return nil }
        do {
            return try Consumption(db: database).planCook(
                recipeId: recipeId, servings: servings, overrides: overrides)
        } catch {
            errorMessage = String(describing: error)
            return nil
        }
    }

    /// How a cook went.
    enum CookOutcome: Equatable {
        case cooked
        /// The pantry changed after the plan was made — something eaten or
        /// recounted — so nothing was written. Plan again and show it.
        case stockChanged
        /// Anything else, in words.
        case failed(String)
    }

    /// Writes a COOK event per lot the plan draws from — or nothing, if
    /// any lot no longer holds what the plan takes (`execute` re-checks
    /// inside its transaction).
    @discardableResult
    func cook(_ plan: CookPlan) -> CookOutcome {
        guard let database else { return .failed("The pantry's database isn't open.") }
        do {
            try Consumption(db: database).execute(plan)
        } catch Consumption.Failure.stockChanged {
            return .stockChanged
        } catch {
            return .failed(String(describing: error))
        }
        do {
            try reload()
        } catch {
            errorMessage = String(describing: error)
        }
        return .cooked
    }

    // MARK: - Writing recipes (ADR 014)

    /// A saved recipe as the editor starts from it; nil if it's gone.
    func recipeDraft(_ id: Int64) -> RecipeDraft? {
        guard let database else { return nil }
        return try? Recipes(db: database).draft(id)
    }

    /// Saves a new recipe and returns its id, or nil with `errorMessage` set
    /// to the reason in words ("There's already a recipe called …").
    @discardableResult
    func createRecipe(_ draft: RecipeDraft) -> Int64? {
        var id: Int64?
        let landed = correct { id = try Recipes(db: $0).create(draft) }
        return landed ? id : nil
    }

    @discardableResult
    func updateRecipe(_ id: Int64, to draft: RecipeDraft) -> Bool {
        correct { try Recipes(db: $0).update(id, to: draft) }
    }

    /// Hides a recipe: it stops being listed or matched, and the history
    /// keeps its name for what was cooked from it.
    @discardableResult
    func deleteRecipe(_ id: Int64) -> Bool {
        correct { try Recipes(db: $0).delete(id) }
    }

    /// Eating straight from the bag — a CONSUME, not a COOK, because no
    /// recipe accounts for it (ADR 003).
    ///
    /// Answers whether it landed, like the corrections, because the "I opened
    /// it" sheet records an eaten pack through here and closes only on a real
    /// save. The ledger sheet (opened from a tile's long-press menu) reads
    /// `errorMessage` instead, as `recount` gives it nothing else to read.
    @discardableResult
    func eat(lot: Int64, quantity: Double, precision: String) -> Bool {
        correct { try Consumption(db: $0).consume(lotId: lot, quantity: quantity, precision: precision) }
    }

    /// Binning something, with the cause. The sub-reason is the point: this app
    /// exists to reduce waste, and different causes indict different things.
    @discardableResult
    func waste(lot: Int64, quantity: Double, reason: String, precision: String) -> Bool {
        correct {
            try Consumption(db: $0).waste(
                lotId: lot, quantity: quantity, reason: reason, precision: precision)
        }
    }

    /// A recount. Becomes the checkpoint every later event is measured from,
    /// rather than another delta on the pile (ADR 005) — the eyes beat the
    /// ledger, because reality already contains whatever the app missed.
    func recount(lot: Int64, observed: Double, precision: String) {
        write { try Consumption(db: $0).adjust(lotId: lot, observed: observed, precision: precision) }
    }

    // MARK: - One item

    /// Everything about one lot, for the item screen. Nil if there is no
    /// such lot, or it could not be read.
    ///
    /// A method rather than a stored property like `stock`, because only the
    /// screen showing that one item wants it — and that screen asks when it
    /// opens and after each change it makes, never from inside a body.
    func detail(lotId: Int64) -> LotDetail? {
        guard let database else { return nil }
        do {
            return try Inventory(db: database).detail(lotId: lotId)
        } catch {
            errorMessage = String(describing: error)
            return nil
        }
    }

    // MARK: - Corrections

    // Each of these answers whether the change landed, for the same reason
    // capture does: the edit sheet closes only on a real save, and shows the
    // refusal otherwise. The sentences come from Corrections.Invalid, so the
    // rules and their explanations live in one place, in PantryCore.

    /// Puts right what a product is. Every value is what the product should
    /// be afterwards, not a patch — see `Corrections.updateProduct`.
    @discardableResult
    func updateProduct(
        id: Int64, name: String, brand: String?, shelfLifeClass: String?, baseUnit: String?
    ) -> Bool {
        correct {
            try Corrections(db: $0).updateProduct(
                id: id, name: name, brand: brand,
                shelfLifeClass: shelfLifeClass, baseUnit: baseUnit)
        }
    }

    /// Other products with this name under a different brand, for the
    /// "keep both?" question — see `Corrections.sameNameElsewhere`.
    ///
    /// Empty if the database can't be read. This is a courtesy question,
    /// not a rule: failing to ask it must not stop a save, so it does not
    /// set `errorMessage`, which the pantry tab treats as a pantry that
    /// could not be opened.
    func sameNameElsewhere(name: String, brand: String?, excluding productId: Int64) -> [String] {
        guard let database else { return [] }
        return (try? Corrections(db: database).sameNameElsewhere(
            name: name, brand: brand, excluding: productId)) ?? []
    }

    // MARK: - Ingredients (ADR 013)

    /// Where "Counts as" starts for a product with this name: filled in only
    /// for a whole-name match, offered for a partial one, otherwise new.
    func suggestIngredient(name: String, brands: [String]) -> IngredientSuggestion {
        Ingredients.suggest(name: name, brands: brands, among: ingredients)
    }

    /// What a product counts as now. Nil if the database can't be read.
    func ingredient(ofProduct productId: Int64) -> IngredientChoice? {
        guard let database else { return nil }
        return try? Ingredients(db: database).ingredient(ofProduct: productId)
    }

    /// Moves a product to another food — the edit sheet's "Counts as".
    @discardableResult
    func linkProduct(_ productId: Int64, to ref: IngredientRef) -> Bool {
        correct { try Ingredients(db: $0).link(productId: productId, to: ref) }
    }

    /// Renames a food everywhere it is used; refuses a name already taken.
    @discardableResult
    func renameIngredient(_ id: Int64, to name: String) -> Bool {
        correct { try Ingredients(db: $0).rename(id, to: name) }
    }

    /// The date printed on this lot's label, and which kind of date it is.
    @discardableResult
    func setLabelDate(lot: Int64, date: String, kind: String, precision: String = "day") -> Bool {
        correct {
            try Corrections(db: $0).setLabelDate(
                lotId: lot, date: date, kind: kind, precision: precision)
        }
    }

    @discardableResult
    func clearLabelDate(lot: Int64) -> Bool {
        correct { try Corrections(db: $0).clearLabelDate(lotId: lot) }
    }

    /// Opened on `day`: all of the lot, or `quantity` of it split off into a
    /// lot of its own (ADR 007). Nil means all of it.
    @discardableResult
    func markOpened(lot: Int64, on day: String, quantity: Double?) -> Bool {
        correct {
            try Corrections(db: $0).markOpened(
                lotId: lot, on: day, quantity: quantity, deviceId: "ios")
        }
    }

    /// Into the freezer: all of the lot, or `quantity` of it split off.
    @discardableResult
    func markFrozen(lot: Int64, quantity: Double?) -> Bool {
        correct {
            try Corrections(db: $0).markFrozen(lotId: lot, quantity: quantity, deviceId: "ios")
        }
    }

    /// Undoes "opened" tapped by mistake.
    @discardableResult
    func clearOpened(lot: Int64) -> Bool {
        correct { try Corrections(db: $0).clearOpened(lotId: lot) }
    }

    /// Undoes "frozen" tapped by mistake. The lot also leaves the freezer,
    /// for where the rule recommends now — see `Corrections.clearFrozen`.
    @discardableResult
    func clearFrozen(lot: Int64) -> Bool {
        correct { try Corrections(db: $0).clearFrozen(lotId: lot) }
    }

    // MARK: - Where it is kept

    /// Moves the whole lot to `location` (ADR 012).
    ///
    /// Typed, so a screen cannot send a place the engine would refuse. The
    /// freezer is also a state: moving a lot in marks it frozen and moving it
    /// out marks it not frozen, which changes its date — so the item page
    /// should re-read the lot after this, as it does after any change.
    @discardableResult
    func setStoredIn(lot: Int64, location: StorageLocation) -> Bool {
        correct {
            try Corrections(db: $0).setStoredIn(lotId: lot, location: location.rawValue)
        }
    }

    /// The place to preselect on a form, and whether it is only a fallback —
    /// see `LocationRecommendation.recommended`.
    ///
    /// A passthrough, so screens ask the store rather than reaching into
    /// PantryCore for this one rule. Needs no database: it is worked out from
    /// the three facts given, and changes as the form's Keeps changes.
    func recommendedLocation(
        shelfLifeClass: String?, isOpened: Bool, isFrozen: Bool
    ) -> LocationRecommendation {
        LocationRecommendation.recommended(
            shelfLifeClass: shelfLifeClass, isOpened: isOpened, isFrozen: isFrozen)
    }

    /// Forgets the last error, once a screen has shown it where it belongs.
    ///
    /// The pantry tab swaps its whole list for "the pantry could not be
    /// opened" while there is an error to show. That is right for a database
    /// that will not open, and wrong for "that name is taken": a refusal is
    /// shown on the sheet that caused it, then cleared, so it never reaches
    /// the screen meant for real failures.
    func dismissError() {
        errorMessage = nil
    }

    /// A correction, then a reload — judged separately, as `capture` is. A
    /// write that landed is reported as landed even if the re-read after it
    /// fails, because saying otherwise would invite making it twice.
    private func correct(_ body: (Database) throws -> Void) -> Bool {
        guard let database else { return false }
        do {
            try body(database)
        } catch {
            errorMessage = String(describing: error)
            return false
        }
        do {
            try reload()
        } catch {
            errorMessage = String(describing: error)
        }
        return true
    }

    /// One write, then one reload. Every path through here re-derives the
    /// screens and re-syncs the reminders, so a cooked lot stops being
    /// reminded about without any separate bookkeeping.
    private func write(_ body: (Database) throws -> Void) {
        do {
            guard let database else { return }
            try body(database)
            try reload()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    /// Imports the hand-collected eleven-item pantry. Refuses if anything is
    /// already there, so it cannot double the ledger.
    func importStarterInventory() {
        do {
            guard let database else { return }
            try StarterData.load(into: database)
            try reload()
        } catch {
            errorMessage = String(describing: error)
        }
    }
}

/// What a scanned or typed code turned out to be, ready for the review
/// form to show.
///
/// The lookup answer is never applied directly (ADR 005): every case here
/// is a starting point a person confirms. Each one carries the code as it
/// was read — `scanned`, kept verbatim for the raw layer — and, once it
/// has passed its check digit, the normalised `key` products are filed
/// under.
enum BarcodeDraft {
    /// Seen before, on this phone. No network was asked.
    case known(KnownProduct, scanned: String, key: String)
    /// Open Food Facts has it. `payload` is the response, for the raw row.
    case found(ProductProposal, payload: String, scanned: String, key: String)
    /// Open Food Facts answered, and it has no such product.
    case notFound(payload: String, scanned: String, key: String)
    /// No answer at all — offline, timed out, a server having a bad day.
    case unreachable(reason: String, scanned: String, key: String)
    /// Failed its check digit, or was never a barcode. Nothing was asked.
    case invalid(scanned: String)

    /// The code exactly as the camera or the keyboard produced it.
    var scanned: String {
        switch self {
        case .known(_, let scanned, _),
             .found(_, _, let scanned, _),
             .notFound(_, let scanned, _),
             .unreachable(_, let scanned, _),
             .invalid(let scanned):
            return scanned
        }
    }

    /// The normalised key, or nil for a code that never became one.
    var key: String? {
        switch self {
        case .known(_, _, let key),
             .found(_, _, _, let key),
             .notFound(_, _, let key),
             .unreachable(_, _, let key):
            return key
        case .invalid:
            return nil
        }
    }
}
