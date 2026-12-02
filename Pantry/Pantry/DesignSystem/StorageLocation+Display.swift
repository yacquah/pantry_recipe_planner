import PantryCore

// How a place is shown. The place itself, and the rule that recommends one,
// live in PantryCore (StorageLocation.swift, ADR 012); a symbol and a
// sentence are the screen's business, so they live here.

extension StorageLocation {

    /// The SF Symbol for the place, on chips, the add form and the item page.
    var symbol: String {
        switch self {
        case .fridge:   "refrigerator"
        case .freezer:  "snowflake"
        case .cupboard: "cabinet"
        }
    }
}

extension LocationRecommendation {

    /// The line under the Stored in choice saying why this place was
    /// suggested — or, for a fallback, what would make the suggestion better.
    ///
    /// Takes the same three facts the rule did, because the recommendation
    /// itself only carries the answer. Written once here so the add form and
    /// the item page cannot explain the same rule two ways. A fallback never
    /// gives a reason, because it has none: it says so, and says what to set.
    static func explanation(shelfLifeClass: String?, isOpened: Bool, isFrozen: Bool) -> String {
        let recommendation = recommended(
            shelfLifeClass: shelfLifeClass, isOpened: isOpened, isFrozen: isFrozen)
        if recommendation.isFallback {
            return "Set Keeps for a better suggestion."
        }
        let because: String
        switch (recommendation.location, shelfLifeClass) {
        case (.freezer, _):                       because = "it's frozen"
        case (.fridge, "perishable"):             because = "it's perishable"
        case (.fridge, _):                        because = "it's been opened and keeps until opened"
        case (.cupboard, "stable_until_opened"):  because = "it keeps until opened"
        case (.cupboard, _):                      because = "it doesn't really expire"
        }
        return "Recommended because \(because) — change it any time."
    }
}
