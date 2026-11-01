import Testing
import Foundation
import PantryCore
@testable import Pantry

/// What the app's own layer does, as opposed to what PantryCore decides.
///
/// The rules are checked in the package, without a simulator. These check the
/// thin part on top: that the store opens a database, migrates it, turns
/// results into the shape the screens read, and never blocks a capture.
@MainActor
@Suite("PantryStore")
struct PantryStoreTests {

    /// A store pointed at a throwaway file, with notifications off.
    ///
    /// Both matter. Without the injected path this runs against the real
    /// pantry in Application Support; with notifications on, the first
    /// scheduled alert trips a system permission alert and the test hangs.
    private func withStore(_ body: (PantryStore) throws -> Void) rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("store-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = PantryStore(databaseURL: url, schedulesNotifications: false)
        store.start()
        try body(store)
    }

    @Test("a fresh install migrates cleanly and reports itself empty")
    func freshInstall() {
        withStore { store in
            #expect(store.errorMessage == nil, "migration should not fail on a new file")
            #expect(store.isEmpty)
            #expect(store.stock.isEmpty)
            #expect(store.recipes.isEmpty)
        }
    }

    @Test("importing the starter inventory fills every screen's data")
    func starterImport() {
        withStore { store in
            store.importStarterInventory()

            #expect(store.errorMessage == nil)
            #expect(store.isEmpty == false)
            #expect(store.stock.count == 11, "the eleven hand-collected items")
            #expect(store.recipes.count == 4)
            #expect(store.alerts.count == 1, "only the frozen wings may interrupt anyone")
        }
    }

    /// The two rows the whole schema was designed around: a box nobody can
    /// identify, and a bag whose size was never written down.
    @Test("the two unanswerable rows surface as questions, not as zeroes")
    func needsAttention() {
        withStore { store in
            store.importStarterInventory()

            let names = Set(store.needsAttention.map(\.name))
            #expect(names.contains("UNRESOLVED - Lipton box"))
            #expect(names.contains("Basmati rice"))
            #expect(store.needsAttention.count == 2)

            // And none of them are pretending to be empty.
            #expect(store.needsAttention.allSatisfy { $0.balance == nil })
        }
    }

    /// A well-stocked kitchen has nothing running out. The section should be
    /// empty rather than showing whatever happens to be lowest.
    @Test("nothing is running low in a freshly imported pantry")
    func nothingRunningLow() {
        withStore { store in
            store.importStarterInventory()
            #expect(store.runningLow.isEmpty)
        }
    }

    /// ADR 002: identity matters most, quantity can always be improved later,
    /// and capture is never blocked.
    @Test("an item with nothing but a name still lands")
    func captureIsNeverBlocked() {
        withStore { store in
            store.capture(CaptureRequest(verbatim: "some lentils", name: "Red lentils"))

            #expect(store.errorMessage == nil)
            let lentils = store.stock.first { $0.name == "Red lentils" }
            let found = try? #require(lentils)
            #expect(found?.balance == nil, "no quantity was given, so none is invented")
            #expect(found?.needsAttention == true, "it asks to be completed later")
        }
    }

    @Test("a fully specified capture lands with its quantity intact")
    func captureWithQuantity() throws {
        try withStore { store in
            store.capture(CaptureRequest(
                verbatim: "2.5 kg jasmine rice",
                name: "Jasmine rice",
                baseUnit: "g",
                shelfLifeClass: "ambient_stable",
                quantity: 2500,
                precision: "measured"
            ))

            #expect(store.errorMessage == nil)
            let rice = try #require(store.stock.first { $0.name == "Jasmine rice" })
            #expect(rice.balance == 2500)
            #expect(rice.baseUnit == "g")
            #expect(rice.needsAttention == false)
        }
    }

    // MARK: - Food leaving

    @Test("eating from a lot takes it off the balance")
    func eating() throws {
        try withStore { store in
            store.importStarterInventory()
            let before = try #require(store.stock.first { $0.name == "Jasmine rice" })
            let had = try #require(before.balance)

            store.eat(lot: before.lotId, quantity: 275, precision: "measured")

            #expect(store.errorMessage == nil)
            let after = try #require(store.stock.first { $0.lotId == before.lotId })
            #expect(after.balance == had - 275)
        }
    }

    @Test("throwing something out records the cause, not just the loss")
    func wasting() throws {
        try withStore { store in
            store.importStarterInventory()
            let before = try #require(store.stock.first { $0.name == "Tomato paste" })
            let had = try #require(before.balance)

            store.waste(lot: before.lotId, quantity: 60,
                        reason: "spoiled", precision: "estimated")

            #expect(store.errorMessage == nil)
            let after = try #require(store.stock.first { $0.lotId == before.lotId })
            #expect(after.balance == had - 60)
        }
    }

    /// ADR 005: a recount is a checkpoint, not another delta. The number you
    /// can see replaces the running total outright.
    @Test("a recount replaces the balance rather than adjusting it")
    func recounting() throws {
        try withStore { store in
            store.importStarterInventory()
            let before = try #require(store.stock.first { $0.name == "Honey" })
            #expect(before.balance == 340)

            store.recount(lot: before.lotId, observed: 120, precision: "measured")

            let after = try #require(store.stock.first { $0.lotId == before.lotId })
            #expect(after.balance == 120, "what the eyes saw, not 340 minus anything")
        }
    }

    /// The whole point of the consumption UI: quantities can now go down, so
    /// "running low" is reachable instead of theoretical.
    @Test("eating enough makes something show as running low")
    func runningLowBecomesReachable() throws {
        try withStore { store in
            store.importStarterInventory()
            #expect(store.runningLow.isEmpty, "a freshly imported pantry is full")

            let rice = try #require(store.stock.first { $0.name == "Jasmine rice" })
            let had = try #require(rice.balance)
            store.eat(lot: rice.lotId, quantity: had * 0.8, precision: "estimated")

            #expect(store.runningLow.contains { $0.lotId == rice.lotId },
                    "a fifth of a bag left is running low")
        }
    }

    @Test("cooking a recipe draws from every lot it needs")
    func cooking() throws {
        try withStore { store in
            store.importStarterInventory()
            let plan = try #require(store.plan(forRecipe: "Jollof-ish rice"))
            #expect(plan.isSatisfiable)
            #expect(plan.draws.count == 2)

            let before = Dictionary(
                uniqueKeysWithValues: store.stock.map { ($0.lotId, $0.balance) })

            store.cook(plan)
            #expect(store.errorMessage == nil)

            for draw in plan.draws {
                let had = try #require(before[draw.lotId] ?? nil)
                let now = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)
                #expect(now == had - draw.amount, "\(draw.productName) came off the shelf")
            }
        }
    }

    /// ADR 003: the recipe's amount is a default, not a decision. A number
    /// somebody typed is worth more than one the recipe assumed, and the
    /// precision has to say so.
    @Test("an edited cook amount is written, and recorded as measured")
    func editedCookAmount() throws {
        try withStore { store in
            store.importStarterInventory()
            let plan = try #require(store.plan(forRecipe: "Jollof-ish rice"))
            let draw = try #require(plan.draws.first { $0.unit == "g" })
            let had = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)

            let amended = plan.amending(lotId: draw.lotId, to: draw.amount + 100)
            let edited = try #require(amended.draws.first { $0.lotId == draw.lotId })
            #expect(edited.amount == draw.amount + 100)
            #expect(edited.precision == "measured", "somebody looked, so it is not derived")

            store.cook(amended)
            let now = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)
            #expect(now == had - (draw.amount + 100))
        }
    }

    /// Editing an amount must not talk the app out of a problem it found.
    @Test("amending a plan leaves its problems intact")
    func amendingKeepsProblems() throws {
        try withStore { store in
            store.importStarterInventory()
            let plan = try #require(store.plan(forRecipe: "Basmati side"))
            #expect(plan.isSatisfiable == false, "the basmati quantity is unknown")

            let amended = plan.amending(lotId: plan.draws.first?.lotId ?? 0, to: 1)
            #expect(amended.isSatisfiable == false, "typing a number does not create rice")
        }
    }

    @Test("importing twice is refused rather than doubling the ledger")
    func doubleImportRefused() {
        withStore { store in
            store.importStarterInventory()
            store.importStarterInventory()

            #expect(store.stock.count == 11, "still eleven, not twenty-two")
            #expect(store.errorMessage != nil, "and it says why rather than failing silently")
        }
    }

    /// The scan flow moves on only when this says true, so it has to say
    /// false when nothing landed.
    @Test("a save that fails says so instead of claiming it landed")
    func failedSaveReportsFalse() {
        withStore { store in
            let landed = store.capture(CaptureRequest(verbatim: "500", name: "Mystery", quantity: 500))

            #expect(landed == false, "500 of what? capture refuses it")
            #expect(store.errorMessage != nil)
            #expect(store.stock.isEmpty)
        }
    }

    // MARK: - Barcodes

    /// The Cheerios box from PantryCore's own tests: printed as the 12-digit
    /// UPC-A, read by iOS as this 13-digit EAN.
    private let cheerios = "0016000275287"
    private let nutella = "3017620422003"

    private let nutellaProposal = ProductProposal(
        name: "Nutella", brand: "Ferrero",
        size: PackageSize(baseUnit: "g", sizePerUnit: 400),
        printedQuantity: "400 g"
    )

    /// A store whose "network" is a stub that answers `outcome` and writes
    /// down every key it was asked about.
    ///
    /// The database URL is handed to the body too, so a check can open its
    /// own connection and read the raw rows the screens never show.
    private func withScanningStore(
        answering outcome: LookupOutcome = .unreachable(reason: "no network in tests"),
        _ body: (PantryStore, LookupLog, URL) async throws -> Void
    ) async rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scan-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }

        let log = LookupLog()
        let store = PantryStore(databaseURL: url, schedulesNotifications: false) { key in
            await log.record(key)
            return outcome
        }
        store.start()
        try await body(store, log, url)
    }

    /// A box of Cheerios already in the pantry, captured from its barcode.
    private func captureCheerios(into store: PantryStore) {
        store.capture(CaptureRequest(
            verbatim: "Cheerios General Mills 510 g",
            name: "Cheerios",
            brand: "General Mills",
            baseUnit: "g",
            shelfLifeClass: "ambient_stable",
            quantity: 510,
            precision: "derived",
            deviceId: "ios",
            scannedBarcode: "016000275287",
            barcodeKey: cheerios,
            lookupStatus: "resolved",
            lookupPayload: "{}",
            unitsPerContainer: 1,
            sizePerUnit: 510
        ))
    }

    /// ADR 005: the second box of something should not need a signal.
    @Test("a barcode seen before is recognised locally, without asking the network")
    func knownBarcodeIsLocal() async {
        await withScanningStore { store, log, _ in
            captureCheerios(into: store)

            let draft = await store.lookUp(barcode: cheerios, symbology: .ean13)

            guard case .known(let product, let scanned, let key) = draft else {
                Issue.record("expected a local match, got \(draft)")
                return
            }
            #expect(product.name == "Cheerios")
            #expect(product.lastSizePerUnit == 510)
            #expect(scanned == cheerios)
            #expect(key == cheerios, "the typed UPC-A and the scanned EAN-13 are one key")
            #expect(await log.keys.isEmpty, "no request was made")
        }
    }

    @Test("an unknown barcode comes back as the lookup's proposal")
    func unknownBarcodeIsProposed() async {
        await withScanningStore(
            answering: .found(nutellaProposal, payload: #"{"status":1}"#)
        ) { store, log, _ in
            let draft = await store.lookUp(barcode: nutella, symbology: .ean13)

            guard case .found(let proposal, let payload, _, let key) = draft else {
                Issue.record("expected a proposal, got \(draft)")
                return
            }
            #expect(proposal == nutellaProposal)
            #expect(payload == #"{"status":1}"#)
            #expect(key == nutella)
            #expect(await log.keys == [nutella], "asked once, by the normalised key")
        }
    }

    /// A proposal fills in what a label can say — name, brand, size — and
    /// leaves what it cannot say unknown. Open Food Facts has no idea whether
    /// this jar is in a cupboard or a fridge.
    @Test("a proposal fills in the size, but never guesses how the food keeps")
    func proposalNeverGuessesClass() async {
        await withScanningStore(
            answering: .found(nutellaProposal, payload: #"{"status":1}"#)
        ) { store, _, _ in
            let form = BarcodeForm(draft: await store.lookUp(barcode: nutella, symbology: .ean13))

            #expect(form.name == "Nutella")
            #expect(form.usesPackageSize)
            #expect(form.precision == "derived", "a total worked out from a printed size")
            #expect(form.shelfLifeClass == nil, "Not sure yet, until somebody says")
            #expect(form.request.quantity == 400)
            #expect(form.request.lookupStatus == "resolved")
        }
    }

    @Test("a code that fails its check digit is refused before any lookup")
    func invalidCodeNeverLooksUp() async {
        await withScanningStore { store, log, _ in
            let typo = await store.lookUp(barcode: "0016000275288", symbology: .unknown)
            let nonsense = await store.lookUp(barcode: "hello", symbology: .unknown)

            guard case .invalid(let scanned) = typo else {
                Issue.record("expected the typo to be refused, got \(typo)")
                return
            }
            #expect(scanned == "0016000275288")
            if case .invalid = nonsense {} else {
                Issue.record("expected letters to be refused, got \(nonsense)")
            }
            #expect(await log.keys.isEmpty, "a misread costs a retry, not a request")
        }
    }

    /// ADR 005's "record now, resolve later", end to end: no answer, so the
    /// item lands with what the person typed, and the raw row keeps the code
    /// and says it is still waiting.
    @Test("an unreachable lookup is saved as pending, barcode and all")
    func unreachableSavedAsPending() async throws {
        try await withScanningStore(answering: .unreachable(reason: "offline")) { store, _, url in
            // Typed as printed on the box, in its groups.
            let draft = await store.lookUp(barcode: "0 16000 27528 7", symbology: .unknown)
            guard case .unreachable(let reason, _, _) = draft else {
                Issue.record("expected unreachable, got \(draft)")
                return
            }
            #expect(reason == "offline")

            var form = BarcodeForm(draft: draft)
            #expect(form.name.isEmpty, "nothing to propose, so nothing is")
            form.name = "Cheerios"
            #expect(store.capture(form.request))

            let db = try Database(path: url.path)
            let raw = try #require(try db.query("""
                SELECT source, barcode, lookup_status, lookup_at,
                       json_extract(payload, '$.lookup') AS lookup
                  FROM raw_capture
                """).first)
            #expect(raw.string("source") == "barcode")
            #expect(raw.string("barcode") == "0 16000 27528 7", "verbatim, spaces and all")
            #expect(raw.string("lookup_status") == "pending")
            #expect(raw.string("lookup_at") == nil, "it was never answered")
            #expect(raw.string("lookup") == nil, "an unreachable server said nothing")

            let link = try #require(try db.query(
                "SELECT product_id FROM product_barcode WHERE barcode = ?", [.text(cheerios)]
            ).first)
            let item = try #require(store.stock.first { $0.name == "Cheerios" })
            #expect(link.int("product_id") == item.productId,
                    "the next scan will find this product by its key")

            let product = try #require(try db.query("SELECT needs_review FROM product").first)
            #expect(product.int("needs_review") == 1, "its class is unknown, so it asks")
        }
    }

    /// ADR 007: a lot is one purchase. Two shopping trips, two lots — but one
    /// product, because the barcode says it is the same food.
    @Test("saving the same code twice gives one product and two lots")
    func sameCodeTwice() async throws {
        let cheeriosProposal = ProductProposal(
            name: "Cheerios", brand: "General Mills",
            size: PackageSize(baseUnit: "g", sizePerUnit: 510), printedQuantity: "18 oz (510 g)")

        try await withScanningStore(
            answering: .found(cheeriosProposal, payload: #"{"status":1}"#)
        ) { store, log, url in
            let first = await store.lookUp(barcode: cheerios, symbology: .ean13)
            #expect(store.capture(BarcodeForm(draft: first).request))

            let second = await store.lookUp(barcode: cheerios, symbology: .ean13)
            guard case .known = second else {
                Issue.record("the second box should be recognised, got \(second)")
                return
            }
            var form = BarcodeForm(draft: second)
            form.howMany = 2
            #expect(store.capture(form.request))

            #expect(await log.keys == [cheerios], "only the first box needed the network")

            let lots = store.stock.filter { $0.name == "Cheerios" }
            #expect(lots.count == 2)
            #expect(Set(lots.map(\.productId)).count == 1)
            #expect(Set(lots.compactMap(\.balance)) == [510, 1020])

            let db = try Database(path: url.path)
            #expect(try db.query("SELECT COUNT(*) AS n FROM product").first?.int("n") == 1)
            let sources = try db.query("""
                SELECT json_extract(payload, '$.lookup.source') AS source
                  FROM raw_capture WHERE lookup_status = 'resolved'
                 ORDER BY captured_at, id
                """).map { $0.string("source") }
            #expect(sources == [nil, "local"], "the second answer came from the phone")
        }
    }

    /// The unit belongs to the product. Letting a rescan pick another one
    /// would put millilitres of cereal into a ledger counted in grams.
    @Test("a known product keeps its base unit")
    func knownProductKeepsUnit() async {
        await withScanningStore { store, _, _ in
            captureCheerios(into: store)

            let form = BarcodeForm(draft: await store.lookUp(barcode: cheerios, symbology: .ean13))
            #expect(form.fixedUnit == "g")
            #expect(form.isQuickReview)
            #expect(form.lastPackage == "510 g")
            #expect(form.request.baseUnit == "g")

            #expect(store.capture(form.request))
            #expect(store.stock.filter { $0.name == "Cheerios" }.allSatisfy { $0.baseUnit == "g" })

            // A product that never had a unit has none to keep, so the
            // person may choose one rather than being stuck without.
            let lipton = KnownProduct(
                id: 1, name: "Lipton box", brand: nil, baseUnit: nil,
                shelfLifeClass: nil, lastSizePerUnit: nil, lastUnitsPerContainer: nil)
            let unitless = BarcodeForm(draft: .known(lipton, scanned: nutella, key: nutella))
            #expect(unitless.fixedUnit == nil)
        }
    }
}

/// Every key the stub lookup was asked about.
///
/// An actor because the stub is `@Sendable`: the store may run it off the
/// main actor, and a plain array captured by it would be written from one
/// thread and read from another with nothing ordering the two.
private actor LookupLog {
    private(set) var keys: [String] = []

    func record(_ key: String) {
        keys.append(key)
    }
}
