import Foundation

/// How much is in one package, in the product's base unit.
///
/// This is where modelling rule 1 meets the outside world. A pantry stores
/// grams and millilitres and nothing else; a label prints "18 oz (510 g)",
/// "1,5 l", "6 x 330 ml" or, in the README's own example, "Gold Medal All
/// Purpose Flour, 5 LB Bag". Ounces and litres may exist on the box — they
/// stop existing here.
///
/// The base unit is never `count`. Whether granola bars are tracked as ten
/// bars or as 400 g is a decision about how the food leaves the cupboard
/// (spec §4), and a label cannot make it. A "10 pcs" label therefore parses
/// to nothing, and the person decides.
public struct PackageSize: Sendable, Equatable {

    /// "g" or "ml".
    public let baseUnit: String

    /// One unit's worth: the 330 in "6 x 330 ml".
    public let sizePerUnit: Double

    /// 1 unless the label is a multipack.
    ///
    /// Kept apart from the size rather than multiplied in, because both
    /// numbers matter separately. Six cans leave the fridge one at a time,
    /// and 330 ml is the exact, printed per-piece amount that spec §4 says a
    /// manufactured countable should read off the box.
    public let unitsPerContainer: Int

    public init(baseUnit: String, sizePerUnit: Double, unitsPerContainer: Int = 1) {
        self.baseUnit = baseUnit
        self.sizePerUnit = sizePerUnit
        self.unitsPerContainer = unitsPerContainer
    }

    /// Everything in the container: 1,980 ml for a six-pack of 330s.
    public var total: Double { sizePerUnit * Double(unitsPerContainer) }

    /// Reads a label's printed quantity, or returns nil.
    ///
    /// Nil is the common answer and the correct one. Open Food Facts'
    /// `quantity` field is typed by volunteers, so it holds everything from
    /// "400 g e" to "12 count" to "approx. a handful". Any string this cannot
    /// read with confidence is refused — a proposed package size the person
    /// has to correct is worse than none, because it looks finished.
    ///
    /// When a label prints the same amount in two systems, metric wins. It
    /// is already in the pantry's units, so taking it means converting
    /// nothing — and a conversion is exactly where our figure and the box's
    /// would drift apart. Every amount in the winning system must then agree
    /// with every other: "16 oz (1 lb)" is one amount said twice, "1 lb 8 oz"
    /// is not, and picking either half of the second would be a guess.
    public static func parse(_ printed: String) -> PackageSize? {
        guard let tokens = Token.scan(printed.lowercased()) else { return nil }

        var amounts: [Amount] = []
        var index = 0
        while index < tokens.count {
            guard case .number(let number) = tokens[index] else {
                // Words are context, not content: "Net wt", "Bag", and the
                // EU's estimated mark — the e in "400 g e", which says the
                // packer fills to an average rather than a minimum. It is a
                // statement about the filling machine, not the amount. (The
                // proper ℮ symbol never gets this far; the scanner drops it.)
                index += 1
                continue
            }

            // "6 x 330 ml": a whole count, a multiplication sign, then the
            // amount in each one.
            if let count = number.asCount,
               index + 2 < tokens.count, tokens[index + 1] == .times,
               case .number(let each) = tokens[index + 2],
               let found = unitAt(index + 3, in: tokens) {
                amounts.append(Amount(each, found.unit, count: count))
                index += 3 + found.width
                continue
            }

            // A number with no unit is a count ("12 count"), a pack ("12
            // pack"), a promotion ("20% free") — something that changes the
            // total in a way this parser cannot see. Refused outright, since
            // the alternative is a size that might be off by a factor of 12.
            guard let found = unitAt(index + 1, in: tokens) else { return nil }
            index += 1 + found.width

            // "330 ml x 6": the same multipack, written the other way round.
            var count = 1
            if index + 1 < tokens.count, tokens[index] == .times,
               case .number(let trailing) = tokens[index + 1],
               unitAt(index + 2, in: tokens) == nil {
                guard let whole = trailing.asCount else { return nil }
                count = whole
                index += 2
            }
            amounts.append(Amount(number, found.unit, count: count))
        }

        let candidates = amounts.contains(where: \.isMetric)
            ? amounts.filter(\.isMetric)
            : amounts
        guard let chosen = candidates.first,
              candidates.allSatisfy({ $0.baseUnit == chosen.baseUnit && $0.agrees(with: chosen) })
        else { return nil }

        // Zero, or a rounding of something too small to weigh, is not a size.
        let size = PackageSize(baseUnit: chosen.baseUnit, sizePerUnit: chosen.size,
                               unitsPerContainer: chosen.count)
        guard size.sizePerUnit > 0, size.total.isFinite else { return nil }
        return size
    }

    /// The unit starting at `index`, and how many tokens it spans.
    ///
    /// Two words are tried before one. A fluid ounce is a volume and an
    /// ounce is a weight: twelve of each, in milk, are different amounts in
    /// different base units, so "fl oz" must never be read as "oz".
    private static func unitAt(_ index: Int, in tokens: [Token]) -> (unit: Unit, width: Int)? {
        guard index < tokens.count, case .word(let first) = tokens[index] else { return nil }
        if ["fl", "fluid"].contains(first), index + 1 < tokens.count,
           case .word(let second) = tokens[index + 1],
           ["oz", "ounce", "ounces"].contains(second) {
            return (Unit.fluidOunce, 2)
        }
        guard let unit = Unit.spellings[first] else { return nil }
        return (unit, 1)
    }
}

// MARK: - Units

/// A unit a label might print, and how it reaches a base unit.
private enum Unit: Sendable {

    /// A power of ten away from its base unit: kg is 3, cl is 1, mg is −3.
    case metric(String, powerOfTen: Int)

    /// A fixed factor away. Rounded to a whole gram or millilitre — see
    /// `Amount.size`.
    case imperial(String, factor: Double)

    var baseUnit: String {
        switch self {
        case .metric(let base, _), .imperial(let base, _): return base
        }
    }

    // All three factors are exact by definition, not measurements: the
    // avoirdupois pound has been 453.59237 g since 1959, the ounce is a
    // sixteenth of it, and the US fluid ounce is 1/128 of a gallon defined
    // as 231 cubic inches. The UK's fluid ounce is about 4% smaller, but UK
    // labels lead with millilitres, so metric wins before it would matter.
    static let ounce      = Unit.imperial("g", factor: 28.349523125)
    static let pound      = Unit.imperial("g", factor: 453.59237)
    static let fluidOunce = Unit.imperial("ml", factor: 29.5735295625)

    static let gram       = Unit.metric("g", powerOfTen: 0)
    static let kilogram   = Unit.metric("g", powerOfTen: 3)
    static let milligram  = Unit.metric("g", powerOfTen: -3)
    static let millilitre = Unit.metric("ml", powerOfTen: 0)
    static let centilitre = Unit.metric("ml", powerOfTen: 1)
    static let decilitre  = Unit.metric("ml", powerOfTen: 2)
    static let litre      = Unit.metric("ml", powerOfTen: 3)

    /// Every single-word spelling, lowercased. The abbreviations are what
    /// labels print; the long forms are what people type into Open Food
    /// Facts. Anything missing from here is unparseable, which is safe.
    static let spellings: [String: Unit] = [
        "g": gram, "gr": gram, "gram": gram, "grams": gram,
        "kg": kilogram, "kilo": kilogram, "kilos": kilogram,
        "kilogram": kilogram, "kilograms": kilogram,
        "mg": milligram, "milligram": milligram, "milligrams": milligram,
        "ml": millilitre, "millilitre": millilitre, "millilitres": millilitre,
        "milliliter": millilitre, "milliliters": millilitre,
        "cl": centilitre, "dl": decilitre,
        "l": litre, "litre": litre, "litres": litre, "liter": litre, "liters": litre,
        "oz": ounce, "ounce": ounce, "ounces": ounce,
        "lb": pound, "lbs": pound, "pound": pound, "pounds": pound,
        "floz": fluidOunce,
    ]
}

/// One amount found on the label, before the parser decides which to trust.
private struct Amount {
    let baseUnit: String
    let isMetric: Bool
    let count: Int

    /// The conversion before any rounding. Only ever compared, never
    /// returned: it is how "16 oz" and "1 lb" are recognised as the same
    /// amount without rounding error deciding the question.
    let exact: Double

    /// What gets stored, at the precision the label itself had.
    ///
    /// Metric keeps exactly what was printed. "2.2 dl" is 220 ml — and the
    /// rounding is still needed to get there, because 2.2 × 100 in binary
    /// floating point is 220.00000000000003. The label had one decimal place
    /// in decilitres, which is none in millilitres, so that is what is kept.
    ///
    /// Imperial is rounded to a whole gram or millilitre. "12 fl oz" is
    /// 354.88 ml by arithmetic, but the label never claimed hundredths of a
    /// millilitre; it claimed twelve ounces, to the nearest ounce if that. A
    /// whole unit is already finer than either the printed figure or any
    /// kitchen scale, and carrying the decimals into the ledger would state
    /// a precision nobody measured.
    let size: Double

    init(_ number: Number, _ unit: Unit, count: Int) {
        self.baseUnit = unit.baseUnit
        self.count = count
        switch unit {
        case .metric(_, let powerOfTen):
            isMetric = true
            exact = number.value * pow(10, Double(powerOfTen))
            let places = max(0, number.decimals - powerOfTen)
            let scale = pow(10, Double(places))
            size = (exact * scale).rounded() / scale
        case .imperial(_, let factor):
            isMetric = false
            exact = number.value * factor
            size = exact.rounded()
        }
    }

    /// Two amounts are the same if they are within 1%: room for the
    /// rounding a label does when it prints one amount two ways, and far
    /// too little to mistake one amount for a different one.
    func agrees(with other: Amount) -> Bool {
        let mine = exact * Double(count)
        let theirs = other.exact * Double(other.count)
        return abs(mine - theirs) <= 0.01 * max(mine, theirs)
    }
}

// MARK: - Tokens

/// A printed number, and how many digits it had after the decimal mark.
private struct Number: Equatable {
    let value: Double
    let decimals: Int

    /// The 6 in "6 x 330 ml". Has to be whole: there is no such thing as
    /// half a can in a six-pack, so "1.5 x 330 ml" is a misprint, not a size.
    var asCount: Int? {
        guard decimals == 0, let whole = Int(exactly: value), whole >= 1 else { return nil }
        return whole
    }
}

/// The pieces a label string is made of. Punctuation, brackets and symbols
/// such as ℮ separate tokens and are otherwise dropped.
private enum Token: Equatable {
    case number(Number)
    case word(String)
    case times          // x, ×, *

    /// Splits a lowercased label into tokens, or returns nil if a number in
    /// it cannot be read without guessing.
    static func scan(_ text: String) -> [Token]? {
        let characters = Array(text)
        var tokens: [Token] = []
        var index = 0

        func isDigit(_ i: Int) -> Bool {
            i >= 0 && i < characters.count && characters[i].isASCII && characters[i].isNumber
        }
        func isLetter(_ i: Int) -> Bool {
            i >= 0 && i < characters.count && characters[i].isLetter
        }
        // Both marks are decimal points somewhere: "1.5 L" in the US and
        // the UK, "1,5 l" across most of Europe.
        func isDecimalMark(_ i: Int) -> Bool {
            i >= 0 && i < characters.count && (characters[i] == "." || characters[i] == ",")
        }

        while index < characters.count {
            let character = characters[index]

            // A number, including ".5" — but not the ".16" in "wt.16 oz",
            // where the full stop belongs to the abbreviation.
            if isDigit(index) || (isDecimalMark(index) && isDigit(index + 1) && !isLetter(index - 1)) {
                // A dash against a number makes it negative ("-5 g") or the
                // far end of a range ("200-250 g"). Neither is a package size.
                if index > 0, ["-", "−", "–"].contains(characters[index - 1]) { return nil }

                var whole = ""
                while isDigit(index) { whole.append(characters[index]); index += 1 }

                var fraction = ""
                var hasFraction = false
                if isDecimalMark(index) && isDigit(index + 1) {
                    hasFraction = true
                    index += 1
                    while isDigit(index) { fraction.append(characters[index]); index += 1 }
                }

                // "1,000.5" or "1.000.000": digit grouping, and which mark
                // groups and which divides depends on the country.
                if isDecimalMark(index) && isDigit(index + 1) { return nil }

                // "1,000 g" is a kilogram in the US and a single gram in
                // Germany, and nothing in the string says which. Exactly
                // three digits after the mark is the one shape that can be
                // either, so it is refused — unless the whole part is zero,
                // since nobody groups thousands as "0,750".
                if hasFraction && fraction.count == 3 && whole.contains(where: { $0 != "0" }) {
                    return nil
                }

                let literal = (whole.isEmpty ? "0" : whole) + (hasFraction ? "." + fraction : "")
                guard let value = Double(literal) else { return nil }
                tokens.append(.number(Number(value: value, decimals: fraction.count)))

            } else if character == "×" || character == "*" {
                tokens.append(.times)
                index += 1

            } else if isLetter(index) {
                var word = ""
                while isLetter(index) { word.append(characters[index]); index += 1 }
                tokens.append(word == "x" ? .times : .word(word))

            } else if character.isNumber {
                // A numeral this cannot read: "½", "²", another script's
                // digits. Skipping it like punctuation would turn "1½ lb"
                // into one pound — a confident number, a third too small.
                return nil

            } else {
                index += 1
            }
        }
        return tokens
    }
}
