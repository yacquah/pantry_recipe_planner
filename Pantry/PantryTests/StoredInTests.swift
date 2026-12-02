import Testing
import Foundation
import PantryCore
@testable import Pantry

/// The Stored in question on the add forms (ADR 012): a place suggested from
/// Keeps and preselected, following Keeps until the person picks one, and
/// saved exactly as shown.
///
/// The rule that picks the place is PantryCore's and is tested there. These
/// check the app's half: that the form's choice behaves as the owner asked,
/// and that what the chips show is what the request carries and the ledger
/// keeps.
@MainActor
@Suite("Stored in")
struct StoredInTests {

    private let nutella = "3017620422003"

    // MARK: - The choice

    @Test("the suggestion follows Keeps while nobody has chosen")
    func followsKeeps() {
        let choice = StoredInChoice()
        #expect(!choice.isChosen)

        #expect(choice.location(for: nil) == .cupboard)
        #expect(StoredInChoice.recommendation(for: nil).isFallback,
                "Not sure yet gets the cupboard for want of anything better")

        #expect(choice.location(for: "perishable") == .fridge)
        #expect(choice.location(for: "stable_until_opened") == .cupboard, "a new jar is sealed")
        #expect(choice.location(for: "ambient_stable") == .cupboard)
        #expect(!StoredInChoice.recommendation(for: "perishable").isFallback)
    }

    @Test("once a place is tapped, changing Keeps no longer moves it")
    func choiceSticks() {
        var choice = StoredInChoice()
        choice.choose(.freezer)
        #expect(choice.isChosen)

        for keeps in [nil, "perishable", "stable_until_opened", "ambient_stable"] {
            #expect(choice.location(for: keeps) == .freezer, "Keeps = \(keeps ?? "Not sure yet")")
        }
        // The suggestion itself still follows Keeps, so the chip labelled
        // "Recommended" keeps saying what the app would have picked.
        #expect(StoredInChoice.recommendation(for: "perishable").location == .fridge)
    }

    /// Eggs: perishable, so the fridge is suggested, and the person taps the
    /// fridge to agree. If they then change Keeps, the fridge was still
    /// their answer — a tap on the suggestion is a choice like any other.
    @Test("tapping the suggested place counts as choosing it")
    func agreeingIsChoosing() {
        var choice = StoredInChoice()
        #expect(choice.location(for: "perishable") == .fridge)
        choice.choose(.fridge)
        #expect(choice.location(for: "ambient_stable") == .fridge)
    }

    @Test("the line under the chips gives the reason, or asks for Keeps")
    func explanation() {
        #expect(StoredInChoice.explanation(for: "perishable")
                == "Recommended because it's perishable — change it any time.")
        #expect(StoredInChoice.explanation(for: nil) == "Set Keeps for a better suggestion.")
    }

    // MARK: - The scan form

    private func found(_ proposal: ProductProposal) -> BarcodeDraft {
        .found(proposal, payload: #"{"status":1}"#, scanned: nutella, key: nutella)
    }

    private let nutellaProposal = ProductProposal(
        name: "Nutella", brand: "Ferrero",
        size: PackageSize(baseUnit: "g", sizePerUnit: 400),
        printedQuantity: "400 g"
    )

    @Test("the scan form sends the place its chips show")
    func formMapsStoredIn() {
        var form = BarcodeForm(draft: found(nutellaProposal))
        #expect(form.shelfLifeClass == nil, "a lookup never says how food keeps")
        #expect(form.location == .cupboard)
        #expect(form.recommendation.isFallback)
        #expect(form.request.storedIn == "cupboard",
                "sent even untouched, so the place saved is the place shown")

        form.shelfLifeClass = "perishable"
        #expect(form.location == .fridge)
        #expect(form.request.storedIn == "fridge")

        form.storedIn.choose(.freezer)
        form.shelfLifeClass = "ambient_stable"
        #expect(form.location == .freezer)
        #expect(form.recommendation.location == .cupboard)
        #expect(form.request.storedIn == "freezer")
        #expect(form.sessionEntry.place == .freezer, "the receipt says where it went")
    }

    /// A repeat purchase cannot change Keeps — it belongs to the product —
    /// so the suggestion comes from the class the product already has.
    @Test("a repeat purchase is suggested a place from the product's own class")
    func quickReviewUsesProductClass() {
        let milk = KnownProduct(
            id: 1, name: "Milk", brand: nil, baseUnit: "ml",
            shelfLifeClass: "perishable", lastSizePerUnit: 1000, lastUnitsPerContainer: 1)
        let form = BarcodeForm(draft: .known(milk, scanned: nutella, key: nutella))
        #expect(form.isQuickReview)
        #expect(form.location == .fridge)
        #expect(form.request.storedIn == "fridge")

        let unknown = KnownProduct(
            id: 2, name: "Lipton box", brand: nil, baseUnit: nil,
            shelfLifeClass: nil, lastSizePerUnit: nil, lastUnitsPerContainer: nil)
        let unsure = BarcodeForm(draft: .known(unknown, scanned: nutella, key: nutella))
        #expect(unsure.location == .cupboard)
        #expect(unsure.recommendation.isFallback)
    }

    @Test("the working behind the total, and an unknown amount on the receipt")
    func workingAndUnknown() {
        var form = BarcodeForm(draft: found(nutellaProposal))
        #expect(form.workingText == "400 g × 1")
        form.howMany = 2
        #expect(form.workingText == "400 g × 2")
        #expect(form.totalText == "800 g")

        // Not found: no size to multiply and no quantity typed. The receipt
        // must say unknown, so the entry carries nil rather than a zero.
        var blank = BarcodeForm(draft: .notFound(payload: "{}", scanned: nutella, key: nutella))
        blank.name = "Mystery tin"
        #expect(blank.workingText == nil)
        #expect(blank.sessionEntry.amount == nil)
    }

    // MARK: - Saved

    /// A store on a throwaway file, with a lookup that never answers — the
    /// same arrangement as `PantryStoreTests.withScanningStore`, copied
    /// because that one is private to its suite. The URL comes back too, so
    /// a check can read the lot row the screens never show.
    private func withScanningStore(
        _ body: (PantryStore, URL) async throws -> Void
    ) async rethrows {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("stored-in-test-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = PantryStore(databaseURL: url, schedulesNotifications: false) { _ in
            .unreachable(reason: "no network in tests")
        }
        store.start()
        try await body(store, url)
    }

    @Test("a saved scan lands where it was put, and the freezer freezes it")
    func savedWhereChosen() async throws {
        try await withScanningStore { store, url in
            let draft = await store.lookUp(barcode: nutella, symbology: .ean13)

            // Peas: perishable, so the fridge is suggested — but these went
            // straight into the freezer.
            var peas = BarcodeForm(draft: draft)
            peas.name = "Frozen peas"
            peas.shelfLifeClass = "perishable"
            #expect(peas.location == .fridge)
            peas.storedIn.choose(.freezer)
            #expect(store.capture(peas.request))

            let saved = try #require(store.stock.first { $0.name == "Frozen peas" })
            #expect(saved.location == .freezer)
            #expect(saved.isFrozen == true, "the freezer and frozen are one fact")

            let db = try Database(path: url.path)
            let row = try #require(try db.query(
                "SELECT stored_in, is_frozen FROM lot WHERE id = ?", [.int(saved.lotId)]
            ).first)
            #expect(row.string("stored_in") == "freezer")
            #expect(row.int("is_frozen") == 1)
        }
    }

    @Test("an untouched choice saves the suggestion")
    func savedAsSuggested() async throws {
        try await withScanningStore { store, _ in
            var yoghurt = BarcodeForm(
                draft: .unreachable(reason: "offline", scanned: nutella, key: nutella))
            yoghurt.name = "Greek yoghurt"
            yoghurt.shelfLifeClass = "perishable"
            #expect(store.capture(yoghurt.request))

            let saved = try #require(store.stock.first { $0.name == "Greek yoghurt" })
            #expect(saved.location == .fridge)
            #expect(saved.isFrozen == false)
        }
    }
}
