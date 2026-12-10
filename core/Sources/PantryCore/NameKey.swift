import Foundation

/// The one answer to "do these two names say the same thing?" (ADR 013).
///
/// A person reads "Jalapeño", "jalapeno" and " JALAPEÑO " as one word, so the
/// key does too:
///
/// 1. **NFKC**, so the ligature "ﬁ" and full-width letters compare as the
///    plain letters they stand for.
/// 2. **Case and accent folding**, with `locale: nil`. A phone set to Turkish
///    would otherwise fold "I" to a dotless "ı", and the same pantry would
///    key its names differently depending on the region it was opened in.
/// 3. **Spaces**: trimmed, and any run inside collapsed to one.
///
/// What it deliberately does **not** do is strip plurals. "Tomatoes" →
/// "tomato" looks harmless until "hummus" becomes "hummu" and "couscous"
/// becomes "couscou"; English plurals have too many exceptions for a rule.
/// The ingredient picker's search matches either way round instead, so
/// typing "tomatoes" still finds "Tomato" (ADR 013).
///
/// Keys are **stored** (`ingredient.name_key`) rather than computed by the
/// schema. A key written today has to compare equal to one computed from the
/// same name next year, so the rules are versioned: changing anything below
/// means bumping `version` and writing a migration that re-keys every row.
/// `NameKeyTests` pins the current behaviour to a fixed table so a change
/// cannot slip in unnoticed — not even one made by an iOS update to
/// Foundation's folding.
public enum NameKey {

    /// Bump with a re-keying migration, never on its own.
    public static let version = 1

    public static func normalize(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// Turns what a package calls itself into what a recipe would call the food.
///
/// "Tesco Basmati Rice 1kg" is a product. The food in it is "Basmati Rice",
/// and that is the name an ingredient should have, or every brand and pack
/// size would become an ingredient of its own and no recipe would ever see
/// the second bag (ADR 013).
public enum IngredientName {

    /// The food name inside a product name, keeping the product's own
    /// capitals. Two steps, in this order:
    ///
    /// 1. **Trailing pack sizes go**: "1kg", "500 g", "4 x 400g", "(1kg)",
    ///    and multipack marks like "x4" or "6 pack". A size is only removed
    ///    if `PackageSize.parse` — the parser that reads labels — accepts it
    ///    as one, so "Heinz 57" keeps its 57.
    /// 2. **A leading brand goes**, trying every brand given, longest first:
    ///    Open Food Facts lists "Tesco, Tesco Finest", and the longer one is
    ///    the more specific match.
    ///
    /// If dropping the brand would leave nothing — "Nutella" by Nutella,
    /// "Weetabix", "Marmite" — the brand *is* the food's name, and it stays.
    /// Returns "" only for a name that was empty to begin with.
    public static func clean(name: String, brands: [String] = []) -> String {
        var words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        words = withoutTrailingSizes(words)

        let brandWords = brands
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        for brand in brandWords where brand.count < words.count {
            let leading = words.prefix(brand.count).map(NameKey.normalize)
            guard leading == brand.map(NameKey.normalize) else { continue }
            // "Tesco - Basmati Rice": the dash belonged to the brand.
            let rest = words.dropFirst(brand.count).drop { $0.allSatisfy(\.isPunctuation) }
            if !rest.isEmpty {
                words = Array(rest)
            }
            break
        }

        return words.joined(separator: " ")
    }

    // MARK: - Pack sizes

    /// Strips size runs off the end until none is left, keeping at least one
    /// word: "Beans 4 x 400g" → "Beans", and a name that is nothing but a
    /// size is left alone rather than emptied.
    private static func withoutTrailingSizes(_ words: [String]) -> [String] {
        var words = words
        while words.count > 1 {
            let run = trailingSizeRun(words)
            guard run > 0, run < words.count else { break }
            words.removeLast(run)
        }
        return words
    }

    /// How many words at the end make up a pack size, or 0.
    ///
    /// The run is every trailing word that could be part of a size — a
    /// number, a number with its unit, a unit, a multiplication sign — and
    /// it only counts if the label parser agrees it reads as one. That
    /// second check is what keeps "Heinz 57" and "Vitamin B12" whole.
    private static func trailingSizeRun(_ words: [String]) -> Int {
        // Multipack marks the label parser refuses on purpose (a count with
        // no unit is not a size): "x4", "4x", "6 pack", "6-pack", "6pk".
        if let last = words.last?.lowercased() {
            if last.wholeMatch(of: /[x×]\d+|\d+[x×]|\d+-?pack|\d+pk/) != nil { return 1 }
            if last == "pack" || last == "pk", words.count >= 2,
               words[words.count - 2].wholeMatch(of: /\d+/) != nil {
                return 2
            }
        }

        var run = 0
        for word in words.reversed() {
            guard looksLikePartOfASize(word) else { break }
            run += 1
        }
        guard run > 0 else { return 0 }
        let printed = words.suffix(run).joined(separator: " ")
        return PackageSize.parse(printed) != nil ? run : 0
    }

    private static func looksLikePartOfASize(_ word: String) -> Bool {
        let bare = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "()[],"))
        guard !bare.isEmpty else { return false }
        return bare.wholeMatch(of:
            /[x×]|\d+([.,]\d+)?\s*(g|kg|mg|ml|cl|dl|l|ltr|litre|liter|litres|liters|oz|lb|lbs|fl)?|g|kg|mg|ml|cl|dl|l|oz|lb|lbs|fl/
        ) != nil
    }
}
