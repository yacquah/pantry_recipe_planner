import Foundation
import PantryCore

// What the scan review form holds, and the CaptureRequest it turns into. The
// screens that show it are in AddTab.swift and ScanFlow.swift.

/// What the raw row should say about the lookup that produced this draft.
///
/// This is the whole of ADR 005's "record now, resolve later" from the app's
/// side. An answer — found, or definitely not there — is final, so the row is
/// marked as such and carries what the server said. No answer leaves it
/// 'pending', which is the queue a later retry would work through; that retry
/// is not built yet, but the row is already in the shape it will need.
extension BarcodeDraft {
    var lookupStatus: String {
        switch self {
        // Recognised from this phone's own records. The identity is settled,
        // so nothing is waiting to be looked up.
        case .known, .found: "resolved"
        case .notFound: "unresolvable"
        case .unreachable: "pending"
        // Never reaches a form — the flow stops these at the door. If one
        // did, the check digit has already answered, and asking a server
        // again would not change it.
        case .invalid: "unresolvable"
        }
    }

    /// The server's own words, verbatim. Nil when there are none: an
    /// unreachable server said nothing, and nothing is not "{}".
    var lookupPayload: String? {
        switch self {
        // The raw row's payload is for evidence of where an answer came
        // from. Here it came from the phone, and saying so keeps a local
        // match distinguishable from an Open Food Facts one later.
        case .known: #"{"source":"local"}"#
        case .found(_, let payload, _, _), .notFound(let payload, _, _): payload
        case .unreachable, .invalid: nil
        }
    }
}

/// The review form's contents, as plain data.
///
/// Kept out of the view so the rules about what a scan may and may not change
/// are a struct a test can build and read, rather than behaviour that can only
/// be checked by tapping. The view binds to it; the request comes out of it.
struct BarcodeForm {
    let draft: BarcodeDraft

    var name: String
    var brand: String

    /// Every brand the lookup listed, for working out the food's name — the
    /// field above shows only the first (ADR 013).
    let lookupBrands: [String]

    /// The "Counts as" row (ADR 013). Only a new product uses it: a known
    /// one keeps the food it already counts as.
    var countsAs = CountsAs()

    /// What the row settled on, set by the form as it saves. Nil leaves it
    /// to capture, which applies the same default the row shows.
    var ingredient: IngredientRef?

    /// What a known product already counts as, to show on a repeat scan.
    let knownIngredient: String?

    /// Whether this product is already in the pantry. If it is, its identity
    /// came from the barcode — name, brand and unit are the product's, and
    /// the form only asks about this purchase.
    let isKnown: Bool

    /// The product's own base unit, when it has one, and then not editable.
    ///
    /// Capture reuses a known product as it stands, unit included. A form
    /// that let you switch Cheerios from grams to millilitres would write the
    /// number into the ledger under the old unit regardless — 500 ml of
    /// cereal, silently recorded as 500 g. Fixing the unit removes the choice
    /// that could not have been honoured anyway.
    let fixedUnit: String?
    var unit: String

    /// Whether the amount is worked out from a package size, or typed as a
    /// quantity the way the manual form does it. Decided once, from the
    /// draft: a form that swapped layouts while you typed would be worse
    /// than one that asked a slightly redundant question.
    let usesPackageSize: Bool
    var sizeText: String
    var unitsPerContainer: Int
    /// Set when the label is a multipack, so the per-pack count is shown and
    /// can be corrected. Fixed at the start, so the row does not vanish if
    /// someone steps the count down to one.
    let isMultipack: Bool
    var howMany = 1

    /// For a repeat purchase, the package the last lot recorded — "510 g".
    let lastPackage: String?

    var quantityText = ""
    var precision: String

    /// Nil is "Not sure yet", and that is the default for anything new.
    /// Guessing a class would decide, unasked, whether a missing date is a
    /// problem — so an unknown class lands as unknown, flagged for review
    /// (ADR 002), until somebody who has the food in front of them says.
    var shelfLifeClass: String?

    /// Where it is going (ADR 012). Starts with nothing chosen, so the form
    /// shows the rule's suggestion for `shelfLifeClass` — and keeps showing
    /// the suggestion for whatever Keeps is changed to, until the person
    /// taps a place. For a repeat purchase the class is the product's own,
    /// so the suggestion comes from what is already known about it.
    var storedIn = StoredInChoice()

    var hasDate = false
    var expiresOn = Date()
    var expiryKind = "best_before"

    init(draft: BarcodeDraft) {
        self.draft = draft

        var name = ""
        var brand = ""
        var unit: String?
        var size: Double?
        var units = 1
        var shelfLifeClass: String?
        var lookupBrands: [String] = []
        var knownIngredient: String?

        switch draft {
        case .known(let product, _, _):
            name = product.name
            brand = product.brand ?? ""
            knownIngredient = product.ingredientName
            unit = product.baseUnit
            size = product.lastSizePerUnit
            units = product.lastUnitsPerContainer ?? 1
            shelfLifeClass = product.shelfLifeClass
        case .found(let proposal, _, _, _):
            name = proposal.name ?? ""
            brand = proposal.brand ?? ""
            lookupBrands = proposal.brands
            unit = proposal.size?.baseUnit
            size = proposal.size?.sizePerUnit
            units = proposal.size?.unitsPerContainer ?? 1
        case .notFound, .unreachable, .invalid:
            break
        }

        let isKnown: Bool
        if case .known = draft { isKnown = true } else { isKnown = false }

        // A package size is in grams or millilitres by definition (see
        // PackageSize). A countable product's last lot with a size on it
        // would be a size in some other sense, so it falls back to a plain
        // quantity rather than being dressed up as one.
        let measurable = unit == nil || unit == "g" || unit == "ml"
        let usesPackageSize = size != nil && measurable

        self.name = name
        self.brand = brand
        self.lookupBrands = lookupBrands
        self.knownIngredient = knownIngredient
        self.isKnown = isKnown
        self.fixedUnit = isKnown ? unit : nil
        self.unit = unit ?? "g"
        self.shelfLifeClass = shelfLifeClass
        self.usesPackageSize = usesPackageSize
        self.sizeText = size.map { Self.plain($0) } ?? ""
        self.unitsPerContainer = max(units, 1)
        self.isMultipack = units > 1

        // "Worked it out" when the total is arithmetic on a printed size —
        // that is what derived means. Eyeballed otherwise, as by hand.
        self.precision = usesPackageSize ? "derived" : "estimated"

        // Captured now, so editing the size below does not rewrite history
        // in the header that says what was bought last time.
        if isKnown, usesPackageSize, let size {
            let each = "\(Self.plain(size)) \(unit ?? "g")"
            self.lastPackage = units > 1 ? "\(units) × \(each)" : each
        } else {
            self.lastPackage = nil
        }
    }

    /// Repeat purchases get the short form: how many, and the date.
    var isQuickReview: Bool { isKnown }

    /// The place the chips show selected, and the place the request saves.
    var location: StorageLocation { storedIn.location(for: shelfLifeClass) }

    /// The place to label "Recommended", whatever is selected.
    var recommendation: LocationRecommendation {
        StoredInChoice.recommendation(for: shelfLifeClass)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    var canSave: Bool { !trimmedName.isEmpty }

    /// The brands to drop from the front of the name when working out the
    /// food: whatever is in the Brand field now, then every one the lookup
    /// listed. Edited or not, the field is what the person sees.
    var suggestionBrands: [String] {
        let typed = brand.trimmingCharacters(in: .whitespaces)
        return ([typed] + lookupBrands).filter { !$0.isEmpty }
    }

    /// The size of one piece, if it reads as a positive number.
    var sizePerUnit: Double? {
        guard usesPackageSize,
              let value = Double(sizeText.trimmingCharacters(in: .whitespaces)),
              value > 0 else { return nil }
        return value
    }

    /// Everything being added. Nil, not zero, when it cannot be worked out.
    var quantity: Double? {
        if usesPackageSize {
            return sizePerUnit.map { $0 * Double(unitsPerContainer * howMany) }
        }
        return Double(quantityText.trimmingCharacters(in: .whitespaces))
    }

    /// One package, as it reads on the box: "510 g", "6 × 330 ml".
    var packageText: String? {
        guard sizePerUnit != nil else { return nil }
        let size = "\(sizeText.trimmingCharacters(in: .whitespaces)) \(unit)"
        return unitsPerContainer > 1 ? "\(unitsPerContainer) × \(size)" : size
    }

    /// The amount as the form showed it, for the raw layer: "2 × 510 g".
    var amountAsShown: String {
        guard usesPackageSize else { return quantityText }
        guard let packageText else { return "" }
        return howMany > 1 ? "\(howMany) × \(packageText)" : packageText
    }

    /// The sum behind the total, for the left of the line under the stepper:
    /// "500 g × 2". Nil until there is a package size to multiply.
    var workingText: String? {
        packageText.map { "\($0) × \(howMany)" }
    }

    /// The total, for the line under the stepper and the session list.
    var totalText: String? {
        guard let quantity else { return nil }
        return "\(quantity.formatted(.number.precision(.fractionLength(0...1)))) \(unit)"
    }

    var request: CaptureRequest {
        let amount = quantity
        let size = sizePerUnit

        return CaptureRequest(
            // Built the way the manual form builds it, from what was on the
            // screen — so the raw layer records what the person accepted,
            // not what Open Food Facts proposed (ADR 005).
            verbatim: [trimmedName, brand, amountAsShown]
                .filter { !$0.isEmpty }
                .joined(separator: " "),
            name: trimmedName,
            brand: brand.isEmpty ? nil : brand,
            baseUnit: amount == nil ? nil : unit,
            shelfLifeClass: shelfLifeClass,
            quantity: amount,
            precision: amount == nil ? nil : precision,
            expiresOn: hasDate ? CaptureSheet.iso.string(from: expiresOn) : nil,
            expiryKind: hasDate ? expiryKind : nil,
            expiryPrecision: hasDate ? "day" : nil,
            deviceId: "ios",
            scannedBarcode: draft.scanned,
            barcodeKey: draft.key,
            lookupStatus: draft.lookupStatus,
            lookupPayload: draft.lookupPayload,
            // Packaging only travels with a size. "Six to a pack", with no
            // idea six of what, is not packaging — it is a guess in waiting.
            unitsPerContainer: size == nil ? nil : unitsPerContainer,
            sizePerUnit: size,
            // Always sent, even when nobody touched the chips. The engine
            // would store the same suggestion for a nil, but it works it out
            // from the product's class as saved — and a form should save
            // exactly the place it showed, not trust two copies to agree.
            storedIn: location.rawValue,
            // A known product keeps its own food, whatever is sent.
            ingredient: isKnown ? nil : ingredient
        )
    }

    /// What the session list at the end shows for this item.
    var sessionEntry: SessionEntry {
        SessionEntry(name: trimmedName, amount: totalText, place: location,
                     key: draft.key ?? draft.scanned)
    }

    /// A number as a text field should start with it: no grouping, and a
    /// full stop for the decimal, because the field is read back with
    /// `Double(_:)` — the same parsing the manual form uses.
    static func plain(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))
            .locale(Locale(identifier: "en_US_POSIX")))
    }
}

/// One item saved during a scanning session, for the list at the end.
///
/// In memory only. The ledger already holds everything that was saved; this
/// is just the receipt for the person holding the phone, and it is thrown
/// away with the screen.
struct SessionEntry: Identifiable {
    let id = UUID()
    let name: String
    /// "1020 g". Nil when the amount could not be worked out — and the list
    /// then says "unknown", never a zero (rule 3).
    let amount: String?
    /// Where it went, so a fridge item filed in the cupboard by a hurried
    /// tap is caught on the receipt rather than found in a week.
    let place: StorageLocation
    /// The normalised barcode, so a repeat can be named — "Cheerios again?"
    let key: String
}
