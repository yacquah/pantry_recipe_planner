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

    /// The id of a recipe on the Recipes tab, by name.
    private func recipeId(_ store: PantryStore, _ name: String) throws -> Int64 {
        try #require(store.recipes.first { $0.recipe == name }?.recipeId)
    }

    @Test("cooking a recipe draws from every lot it needs")
    func cooking() throws {
        try withStore { store in
            store.importStarterInventory()
            let plan = try #require(store.plan(recipeId: try recipeId(store, "Jollof-ish rice")))
            #expect(plan.isSatisfiable)
            #expect(plan.draws.count == 2)

            let before = Dictionary(
                uniqueKeysWithValues: store.stock.map { ($0.lotId, $0.balance) })

            #expect(store.cook(plan) == .cooked)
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
    @Test("a typed cook amount is written, and recorded as measured")
    func editedCookAmount() throws {
        try withStore { store in
            store.importStarterInventory()
            let id = try recipeId(store, "Jollof-ish rice")
            let plan = try #require(store.plan(recipeId: id))
            let rice = try #require(plan.ingredients.first { $0.unit == "g" })
            let draw = try #require(rice.draws.first)
            let had = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)

            let edited = try #require(store.plan(
                recipeId: id, overrides: [rice.ingredientId: rice.amount + 100]))
            let line = try #require(edited.ingredients.first { $0.ingredientId == rice.ingredientId })
            #expect(line.amount == rice.amount + 100)
            #expect(line.draws.allSatisfy { $0.precision == "measured" },
                    "somebody looked, so it is not derived")

            #expect(store.cook(edited) == .cooked)
            let now = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)
            #expect(now == had - (rice.amount + 100))
        }
    }

    /// Typing a number must not talk the app out of a problem it found.
    @Test("a typed amount leaves the plan's problems intact")
    func overrideKeepsProblems() throws {
        try withStore { store in
            store.importStarterInventory()
            let id = try recipeId(store, "Basmati side")
            let plan = try #require(store.plan(recipeId: id))
            #expect(plan.isSatisfiable == false, "the basmati quantity is unknown")

            let basmati = try #require(plan.ingredients.first)
            let typed = try #require(store.plan(recipeId: id, overrides: [basmati.ingredientId: 1]))
            #expect(typed.isSatisfiable == false, "typing a number does not create rice")
        }
    }

    @Test("a cook whose pantry changed underneath it writes nothing, and says so")
    func staleCook() throws {
        try withStore { store in
            store.importStarterInventory()
            let plan = try #require(store.plan(recipeId: try recipeId(store, "Jollof-ish rice")))
            let draw = try #require(plan.draws.first { $0.unit == "g" })
            let had = try #require(store.stock.first { $0.lotId == draw.lotId }?.balance)
            #expect(store.eat(lot: draw.lotId, quantity: had, precision: "measured"))

            #expect(store.cook(plan) == .stockChanged)
            #expect(store.stock.first { $0.lotId == draw.lotId }?.balance == 0,
                    "only the eating happened")
        }
    }

    @Test("a recipe is written, refused under a taken name, and hidden when deleted")
    func writingRecipes() throws {
        try withStore { store in
            store.importStarterInventory()
            let rice = try #require(store.ingredients.first { $0.name == "Jasmine rice" })
            let draft = RecipeDraft(name: "Rice bowl", servings: 1, lines: [
                .init(ingredient: .existing(rice.id), name: rice.name, qty: 150, unit: "g")])

            let id = try #require(store.createRecipe(draft))
            #expect(store.recipes.contains { $0.recipeId == id })
            #expect(store.recipeDraft(id)?.lines.first?.qty == 150)

            #expect(store.createRecipe(draft) == nil)
            #expect(store.errorMessage == "There's already a recipe called Rice bowl.")
            store.dismissError()

            #expect(store.deleteRecipe(id))
            #expect(!store.recipes.contains { $0.recipeId == id })
            #expect(store.recipeDraft(id) == nil)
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

    // MARK: - Corrections

    /// A starter lot by product name. The starter pantry has one lot each.
    private func lot(_ store: PantryStore, _ name: String) throws -> InventoryItem {
        try #require(store.stock.first { $0.name == name })
    }

    @Test("a rename lands, and every screen reads the new name")
    func renaming() throws {
        try withStore { store in
            store.importStarterInventory()
            let honey = try lot(store, "Honey")

            let landed = store.updateProduct(
                id: honey.productId, name: "Clover honey", brand: "Clover",
                shelfLifeClass: "ambient_stable", baseUnit: "g")

            #expect(landed)
            #expect(store.errorMessage == nil)
            #expect(store.stock.contains { $0.name == "Clover honey" })
            #expect(store.detail(lotId: honey.lotId)?.item.name == "Clover honey")
        }
    }

    /// The edit sheet stays open on false and shows the sentence; it has to
    /// be false, and the sentence has to be there, when nothing was written.
    @Test("a refused correction says false, says why, and writes nothing")
    func refusedCorrection() throws {
        try withStore { store in
            store.importStarterInventory()
            let honey = try lot(store, "Honey")

            let landed = store.updateProduct(
                id: honey.productId, name: "Jasmine rice", brand: nil,
                shelfLifeClass: "ambient_stable", baseUnit: "g")

            #expect(landed == false)
            #expect(store.errorMessage?.contains("already a product called 'Jasmine rice'") == true)
            #expect(store.stock.contains { $0.name == "Honey" }, "still Honey")

            // Shown on the sheet, then cleared, so the pantry tab does not
            // mistake a refusal for a pantry that could not be opened.
            store.dismissError()
            #expect(store.errorMessage == nil)

            #expect(store.updateProduct(
                id: honey.productId, name: "Honey", brand: "Clover",
                shelfLifeClass: "ambient_stable", baseUnit: "ml") == false,
                    "a unit already set cannot be changed")
        }
    }

    /// The two halves of the rename rule the edit sheet relies on: the same
    /// name and brand in other capitals is refused outright, and the same name
    /// under another brand is found so the sheet can ask "keep both?".
    @Test("renames: capitals don't dodge a clash, and another brand's name is found to ask about")
    func renameLookalikes() throws {
        try withStore { store in
            store.importStarterInventory()
            let honey = try lot(store, "Honey")

            #expect(store.updateProduct(
                id: honey.productId, name: "jasmine RICE", brand: nil,
                shelfLifeClass: "ambient_stable", baseUnit: "g") == false,
                    "Jasmine rice has no brand either, so this is the same product")
            store.dismissError()

            #expect(store.sameNameElsewhere(
                name: "jasmine rice", brand: "Clover", excluding: honey.productId)
                == ["'Jasmine rice', with no brand"])
            #expect(store.sameNameElsewhere(
                name: "Honey", brand: "Rowse", excluding: honey.productId).isEmpty,
                    "a product is never its own lookalike")
        }
    }

    /// "I opened it… No, I ate it all" records through `eat`, and that sheet
    /// closes only on a real save — so eating and binning have to say
    /// whether they landed, false included.
    @Test("eating and binning say whether they landed")
    func eatAndWasteReport() throws {
        try withStore { store in
            store.importStarterInventory()
            let indomie = try lot(store, "Indomie instant noodles")

            #expect(store.eat(lot: indomie.lotId, quantity: 1, precision: "measured"))
            #expect(try lot(store, "Indomie instant noodles").balance == 9,
                    "one pack eaten, nine left, and no new lot")
            #expect(store.stock.filter { $0.name == "Indomie instant noodles" }.count == 1)

            #expect(store.waste(lot: indomie.lotId, quantity: 1, reason: "no such reason",
                                precision: "measured") == false,
                    "a reason the schema doesn't know is refused")
            store.dismissError()
        }
    }

    @Test("setting how it keeps resolves the attention flag and plans a reminder")
    func settingKeeps() throws {
        try withStore { store in
            store.capture(CaptureRequest(
                verbatim: "chicken thighs", name: "Chicken thighs",
                baseUnit: "g", quantity: 600, precision: "measured"))
            let chicken = try lot(store, "Chicken thighs")
            #expect(store.needsAttention.map(\.lotId) == [chicken.lotId])
            #expect(store.alerts.isEmpty, "unknown never notifies")

            #expect(store.updateProduct(
                id: chicken.productId, name: "Chicken thighs", brand: nil,
                shelfLifeClass: "perishable", baseUnit: "g"))

            #expect(store.needsAttention.isEmpty)
            #expect(store.alerts.map(\.lotId) == [Int(chicken.lotId)],
                    "a sealed perishable now has an estimate, so it can remind")
        }
    }

    @Test("a label date can be set and removed")
    func labelDates() throws {
        try withStore { store in
            store.importStarterInventory()
            let honey = try lot(store, "Honey")
            #expect(honey.expirySource == "label")

            #expect(store.clearLabelDate(lot: honey.lotId))
            #expect(try lot(store, "Honey").expirySource == "not_applicable",
                    "honey does not need one")
            #expect(store.detail(lotId: honey.lotId)?.expiresOn == nil)

            #expect(store.setLabelDate(lot: honey.lotId, date: "2029-01-31", kind: "best_before"))
            let after = try lot(store, "Honey")
            #expect(after.expirySource == "label")
            #expect(after.effectiveDate == "2029-01-31")

            #expect(store.setLabelDate(lot: honey.lotId, date: "2029-02-30", kind: "use_by") == false)
            #expect(store.errorMessage != nil)
        }
    }

    @Test("opening and freezing a whole lot, and undoing both")
    func openAndFreezeWhole() throws {
        try withStore { store in
            store.importStarterInventory()
            let honey = try lot(store, "Honey")

            #expect(store.markOpened(lot: honey.lotId, on: "2026-11-20", quantity: nil))
            var detail = try #require(store.detail(lotId: honey.lotId))
            #expect(detail.isOpened == true)
            #expect(detail.openedOn == "2026-11-20")

            #expect(store.clearOpened(lot: honey.lotId))
            detail = try #require(store.detail(lotId: honey.lotId))
            #expect(detail.isOpened == false)
            #expect(detail.openedOn == nil)

            #expect(store.markFrozen(lot: honey.lotId, quantity: nil))
            #expect(store.detail(lotId: honey.lotId)?.isFrozen == true)
            #expect(store.clearFrozen(lot: honey.lotId))
            #expect(store.detail(lotId: honey.lotId)?.isFrozen == false)
            #expect(store.stock.count == 11, "no lot was split off")
        }
    }

    /// ADR 007's own example, from the real pantry: a lot of tomato paste
    /// cans, one opened.
    @Test("opening one can of several splits it into a lot of its own")
    func openOneOfSeveral() throws {
        try withStore { store in
            store.importStarterInventory()
            let paste = try #require(store.detail(lotId: try lot(store, "Tomato paste").lotId))
            #expect(paste.canSplit)
            #expect(paste.oneUnit == 340, "one can, as the amount to start from")
            // Nine cans, not ten: the seed already cooked one into jollof.
            let had = try #require(paste.item.balance)

            #expect(store.markOpened(lot: paste.id, on: "2026-11-20", quantity: 340))

            let lots = store.stock.filter { $0.name == "Tomato paste" }
            #expect(lots.count == 2)
            #expect(Set(lots.compactMap(\.balance)) == [had - 340, 340],
                    "one can moved, and none lost or made on the way")

            let sealed = try #require(store.detail(lotId: paste.id))
            #expect(sealed.isOpened == false, "the nine stay sealed")
            #expect(sealed.history.last?.reason == "TRANSFER")
            #expect(sealed.history.last?.delta == -340)

            let opened = try #require(lots.first { $0.lotId != paste.id })
            let openedDetail = try #require(store.detail(lotId: opened.lotId))
            #expect(openedDetail.isOpened == true)
            #expect(opened.remainingFraction == 1, "a full can, not a tenth of a purchase")
        }
    }

    /// Basmati rice: nobody knows how much there is, so "some of it" means
    /// nothing. The page only offers the whole lot; the store still refuses.
    @Test("part of a lot of unknown size is refused, with the reason")
    func splitUnknownRefused() throws {
        try withStore { store in
            store.importStarterInventory()
            let basmati = try lot(store, "Basmati rice")
            let detail = try #require(store.detail(lotId: basmati.lotId))
            #expect(detail.canSplit == false)

            #expect(store.markFrozen(lot: basmati.lotId, quantity: 100) == false)
            #expect(store.errorMessage?.contains("how much is left isn't known") == true)
            #expect(store.stock.count == 11)
        }
    }

    @Test("which lots hold several of something, and what one of them is")
    func holdsSeveral() throws {
        try withStore { store in
            store.importStarterInventory()
            var details: [String: LotDetail] = [:]
            for name in ["Indomie instant noodles", "Honey", "Whey protein powder", "Basmati rice"] {
                let found: LotDetail = try #require(store.detail(lotId: try lot(store, name).lotId))
                details[name] = found
            }

            let noodles = try #require(details["Indomie instant noodles"])
            #expect(noodles.canSplit, "ten packs, counted")
            #expect(noodles.oneUnit == 1)

            #expect(details["Honey"]?.holdsSeveral == false, "one bottle")
            #expect(details["Whey protein powder"]?.holdsSeveral == false)
            #expect(details["Basmati rice"]?.holdsSeveral == false,
                    "a bag of unknown size is not known to be several")
            #expect(store.detail(lotId: 999) == nil)
        }
    }

    // MARK: - Where it is kept

    /// ADR 012. The starter pantry gets its places on import, and moving a
    /// lot in or out of the freezer changes whether it is frozen — and so
    /// its date — in the same step.
    @Test("moving a lot lands, and the freezer and frozen move together")
    func setStoredIn() throws {
        try withStore { store in
            store.importStarterInventory()
            #expect(store.stock.allSatisfy { $0.location != nil }, "every starter lot has a place")

            let wings = try lot(store, "Chicken wing pieces")
            #expect(wings.location == .freezer)
            #expect(wings.isFrozen == true)

            #expect(store.setStoredIn(lot: wings.lotId, location: .fridge))
            let moved = try lot(store, "Chicken wing pieces")
            #expect(moved.location == .fridge)
            #expect(moved.isFrozen == false)
            // Not frozen any more, so the frozen shelf life no longer applies.
            // Nobody ever recorded whether the starter bag is open, so there
            // is no fresh shelf life to use instead: the date becomes unknown
            // and the lot asks for attention, rather than being given a
            // sealed bag's three days on a guess.
            #expect(moved.expirySource == "unknown")
            #expect(moved.needsAttention)

            #expect(store.setStoredIn(lot: wings.lotId, location: .freezer))
            #expect(try lot(store, "Chicken wing pieces").expirySource == "derived_frozen")

            #expect(store.setStoredIn(lot: 999, location: .cupboard) == false)
            #expect(store.errorMessage?.contains("no lot with id 999") == true)
        }
    }

    @Test("the store passes the recommendation through, fallback flag and all")
    func recommendedLocation() {
        withStore { store in
            #expect(store.recommendedLocation(shelfLifeClass: "perishable", isOpened: false,
                                              isFrozen: false).location == .fridge)
            let unsure = store.recommendedLocation(shelfLifeClass: nil, isOpened: false,
                                                   isFrozen: false)
            #expect(unsure.location == .cupboard)
            #expect(unsure.isFallback)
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
