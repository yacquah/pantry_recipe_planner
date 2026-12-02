import PantryCore

/// The Stored in question on the add forms, as plain data (ADR 012).
///
/// The owner's decision: where food goes is asked when it is added, with
/// the rule's answer already selected. Three behaviours make that work, and
/// all three live here so a test can check them without tapping anything:
///
/// - **A suggestion is preselected.** The rule (`LocationRecommendation`)
///   picks a place from how the food keeps. A new lot is sealed and not
///   frozen, so those two facts are always false here.
/// - **The suggestion follows Keeps.** Choose Perishable and the fridge is
///   selected; go back to Not sure yet and it returns to the cupboard.
/// - **Until the person chooses.** Once they tap a place themselves, that is
///   their answer, and changing Keeps afterwards does not overrule it. Eggs
///   kept in the fridge stay in the fridge however Keeps is set.
///
/// What is stored is only "what the person tapped, if anything" — never the
/// place on screen. The place on screen is worked out from that and the
/// current Keeps every time it is asked for, so there is no second copy to
/// keep in step with the picker, and no `onChange` to forget. It is the same
/// idea as `ScanFlow`'s sheet binding: one fact, read in one place.
struct StoredInChoice: Equatable {

    /// The place the person tapped. Nil until they tap one.
    private(set) var chosen: StorageLocation?

    init(chosen: StorageLocation? = nil) {
        self.chosen = chosen
    }

    /// Whether the person has answered for themselves.
    var isChosen: Bool { chosen != nil }

    /// The person's answer. Any tap counts, including a tap on the place that
    /// was already suggested: they have looked and agreed, so a later change
    /// to Keeps should not move it out from under them.
    mutating func choose(_ place: StorageLocation) {
        chosen = place
    }

    /// The rule's suggestion for food that keeps like this — and whether it
    /// is only a fallback, because nothing is known about how it keeps.
    ///
    /// The rule is PantryCore's, called directly rather than through
    /// `PantryStore.recommendedLocation`: the scan form builds its request
    /// as a plain struct with no store to ask, and the chips must show
    /// exactly the place that request will save. The store's passthrough is
    /// the same function, so the two cannot disagree.
    static func recommendation(for shelfLifeClass: String?) -> LocationRecommendation {
        LocationRecommendation.recommended(
            shelfLifeClass: shelfLifeClass, isOpened: false, isFrozen: false)
    }

    /// Where it will be saved: the person's choice, or else the suggestion.
    func location(for shelfLifeClass: String?) -> StorageLocation {
        chosen ?? Self.recommendation(for: shelfLifeClass).location
    }

    /// The line under the chips: why this place was suggested, or what would
    /// make the suggestion better. Shared wording with the item page.
    static func explanation(for shelfLifeClass: String?) -> String {
        LocationRecommendation.explanation(
            shelfLifeClass: shelfLifeClass, isOpened: false, isFrozen: false)
    }
}
