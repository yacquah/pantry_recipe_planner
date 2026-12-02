import Foundation

/// Where a lot is kept in the kitchen (ADR 012).
///
/// Three places, because those are the three a kitchen has and the three the
/// pantry screen is browsed by. The raw values are exactly what the schema's
/// CHECK constraint on `lot.stored_in` accepts (migration 006), so
/// `StorageLocation(rawValue:)` doubles as the validation: a string it
/// cannot turn into a case is a string the database would refuse.
///
/// The cases are declared in the order a person reads them on a screen —
/// cold to warm — and `CaseIterable` keeps that order, so a row of chips
/// built from `allCases` comes out the same everywhere.
public enum StorageLocation: String, CaseIterable, Sendable {
    case fridge, freezer, cupboard

    /// The word a screen shows. Kept here rather than in each view, so the
    /// filter chips, the add form and the item page cannot drift into
    /// "Pantry" in one place and "Cupboard" in another.
    public var label: String {
        switch self {
        case .fridge:   "Fridge"
        case .freezer:  "Freezer"
        case .cupboard: "Cupboard"
        }
    }
}

/// The place an item is suggested to go when it is added, and whether that
/// suggestion rests on anything.
///
/// A recommendation, never a decision: the add form preselects it and the
/// person can choose differently (ADR 012). That is why the rule lives here,
/// as a pure function, and not inside capture — the form has to be able to
/// ask it before anything is saved, and change its answer as Keeps changes.
public struct LocationRecommendation: Sendable, Equatable {
    public let location: StorageLocation

    /// True when the class is unknown, so the cupboard was chosen for want of
    /// anything better — not because the food belongs there. A form uses it
    /// to say "Set Keeps for a better suggestion" rather than presenting a
    /// guess with the same confidence as a reason (rule 3: unknown is never
    /// passed off as known).
    public let isFallback: Bool

    /// Public so the app's tests can build an expected value to compare with.
    /// A memberwise initialiser is internal however public the properties are.
    public init(location: StorageLocation, isFallback: Bool) {
        self.location = location
        self.isFallback = isFallback
    }

    /// The rule, in the order it is checked:
    ///
    ///   frozen                              -> freezer
    ///   perishable                          -> fridge
    ///   keeps until opened, and opened      -> fridge
    ///   doesn't really expire, or sealed    -> cupboard
    ///   class not known ("Not sure yet")    -> cupboard, as a fallback
    ///
    /// Frozen comes first because a frozen lot is in the freezer whatever its
    /// class, and because the two can never disagree: freezing changes the
    /// shelf life (ADR 001), so a "freezer" lot with a fridge's shelf life
    /// would put the wrong date on it. That is also why a frozen lot is never
    /// a fallback — where it is follows from what it is, class or no class.
    ///
    /// Migration 006 backfilled existing lots with a copy of this rule in SQL.
    /// That copy is frozen in time on purpose (ADR 009); this one is live.
    public static func recommended(
        shelfLifeClass: String?, isOpened: Bool, isFrozen: Bool
    ) -> LocationRecommendation {
        if isFrozen {
            return LocationRecommendation(location: .freezer, isFallback: false)
        }
        switch shelfLifeClass {
        case "perishable":
            return LocationRecommendation(location: .fridge, isFallback: false)
        case "stable_until_opened" where isOpened:
            return LocationRecommendation(location: .fridge, isFallback: false)
        case "stable_until_opened", "ambient_stable":
            return LocationRecommendation(location: .cupboard, isFallback: false)
        default:
            // nil, or a value the schema would refuse anyway. Either way
            // nothing is known about how it keeps, and saying "cupboard"
            // with confidence would be a guess dressed as a reason.
            return LocationRecommendation(location: .cupboard, isFallback: true)
        }
    }
}
