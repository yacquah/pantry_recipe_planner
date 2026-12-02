import Foundation
import PantryCore

// The arithmetic behind the pantry grid: which tiles a chip shows, how many
// it would show, what a search finds and what order the tiles come in. Kept
// out of the view, and free of SwiftUI, so every rule here is checked by a
// unit test in milliseconds rather than by driving the simulator.

/// Which part of the pantry the grid shows: everything, one place, or only
/// the items with a question hanging over them.
///
/// One value rather than a place plus a separate "needs a look" switch, so
/// the grid can never be in a state the header cannot explain. The chips and
/// the purple pill choose from the same set, and exactly one is chosen.
enum PantryShelf: Hashable {
    case all
    case place(StorageLocation)
    /// The lots `InventoryItem.needsAttention` flags — ADR 002's rule that a
    /// flag is surfaced, not just stored.
    case needsALook

    func contains(_ item: InventoryItem) -> Bool {
        switch self {
        case .all:              true
        // A lot with no place recorded (written before migration 006) is in
        // none of the three: "not recorded" is never read as the cupboard.
        case .place(let place): item.location == place
        case .needsALook:       item.needsAttention
        }
    }
}

/// The two orders the grid can be read in.
enum PantrySort: String, CaseIterable, Identifiable {
    case alphabetical
    case soonest

    var id: String { rawValue }

    /// Short, because it sits in the header beside the title and the pill.
    var title: String {
        switch self {
        case .alphabetical: "A–Z"
        case .soonest:      "Soonest"
        }
    }

    /// What the menu offering it says, where there is room for the words.
    var menuTitle: String {
        switch self {
        case .alphabetical: "A–Z"
        case .soonest:      "Soonest first"
        }
    }
}

enum PantryGrid {

    /// How many tiles a chip would show. The number on the chip and the tiles
    /// under it come from the same `contains`, so they cannot disagree.
    static func count(_ items: [InventoryItem], on shelf: PantryShelf) -> Int {
        items.filter(shelf.contains).count
    }

    /// Lots with no place recorded. They count under All and under no place,
    /// so the three place chips add up to less than All by exactly this —
    /// and rule 4 says a total states what it left out, so the screen says so.
    static func unplaced(_ items: [InventoryItem]) -> Int {
        items.filter { $0.location == nil }.count
    }

    /// Whether a search finds this item: its name or its brand, ignoring
    /// capitals and accents, so "creme" finds "Crème" and "clover" finds the
    /// honey by its brand. An empty search finds everything.
    static func matches(_ item: InventoryItem, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return item.name.range(of: needle, options: options) != nil
            || (item.brand?.range(of: needle, options: options) != nil)
    }

    /// The tiles in the chosen order.
    ///
    /// Soonest first goes by the date the app goes by. Dates are stored as
    /// "YYYY-MM-DD", which sorts correctly as text. Undated lots — ones that
    /// don't expire and ones nobody can date — go last, the order the store
    /// and FEFO already use: a known deadline outranks an unknown one. Ties,
    /// and everything in A–Z, go by name the way Finder sorts, so "Item 2"
    /// comes before "Item 10".
    static func sorted(_ items: [InventoryItem], by sort: PantrySort) -> [InventoryItem] {
        items.sorted { a, b in
            if sort == .soonest {
                switch (a.effectiveDate, b.effectiveDate) {
                case let (x?, y?) where x != y: return x < y
                case (_?, nil):                 return true
                case (nil, _?):                 return false
                default:                        break
                }
            }
            let byName = a.name.localizedStandardCompare(b.name)
            return byName == .orderedSame ? a.lotId < b.lotId : byName == .orderedAscending
        }
    }

    /// What the grid shows. A search looks through the whole pantry,
    /// whichever chip was chosen: "where's the honey?" should not depend on
    /// remembering which shelf it was filed under.
    static func visible(
        _ items: [InventoryItem], shelf: PantryShelf, query: String, sort: PantrySort
    ) -> [InventoryItem] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let chosen = searching
            ? items.filter { matches($0, query: query) }
            : items.filter(shelf.contains)
        return sorted(chosen, by: sort)
    }
}
