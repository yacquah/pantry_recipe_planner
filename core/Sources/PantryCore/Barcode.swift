import Foundation

/// Turns whatever number a scanner or a person produced into the one key a
/// product is filed under.
///
/// One physical box of Cheerios has several correct spellings of its number.
/// Printed under the bars it is the 12-digit UPC-A `016000275287`. iOS reads
/// the same bars as EAN-13 and reports `0016000275287`, because EAN-13 is a
/// superset and UPC-A is EAN-13 with a leading zero. A shipping case of it
/// carries a 14-digit GTIN, and a small can can carry an 8-digit UPC-E that
/// is the 12-digit code with its zeros squeezed out. Look them up as strings
/// and the second scan of the same cereal is a stranger.
///
/// So the normalised form is the identity key, and the `product_barcode`
/// table is keyed by it. The as-scanned string is still kept, verbatim, on
/// `raw_capture.barcode` — that column records what the camera saw, and the
/// schema's immutability trigger keeps it that way. The two never compete:
/// one is evidence, the other is an index built from it.
public enum Barcode {

    /// What the scanner said it was reading.
    ///
    /// It only changes the answer for 8-digit codes, which are the one case
    /// the digits alone cannot settle: an EAN-8 and a UPC-E are both eight
    /// digits, mean entirely different numbers, and a given string can pass
    /// both checks. The camera knows which pattern of bars it decoded; a
    /// typed number does not, which is what `.unknown` is for.
    public enum Symbology: Sendable { case ean13, ean8, upce, unknown }

    /// The GTIN-13 key for a scan or a typed number, or EAN-8 for the codes
    /// that really are eight digits. Nil when it is not a barcode at all.
    ///
    /// Every code carries a check digit, so a misread or a typo is caught
    /// here rather than becoming a product nobody can ever find again. A
    /// rejected scan costs one more try; an accepted bad one costs a row in
    /// `product_barcode` that points at nothing real, forever.
    public static func normalize(_ raw: String, symbology: Symbology = .unknown) -> String? {
        // People type codes the way they are printed, in groups:
        // "0 16000 27528 7". Spaces and hyphens are layout, not content.
        // Anything else is refused rather than quietly dropped — a letter in
        // a barcode means the input is something else.
        var digits: [Int] = []
        for character in raw where character != " " && character != "-" {
            // ASCII only. `Character.isNumber` would also accept "٣" and
            // other scripts' digits, and no barcode is printed in them.
            guard let ascii = character.asciiValue, (48...57).contains(ascii) else { return nil }
            digits.append(Int(ascii - 48))
        }

        switch digits.count {
        case 13:
            // EAN-13, the form everything else is widened to.
            return hasValidCheckDigit(digits) ? text(digits) : nil

        case 12:
            // UPC-A. The leading zero is what makes the typed `016000275287`
            // and the scanned `0016000275287` land on the same key. Adding a
            // zero on the left cannot change the check digit, because zero
            // times any weight is still zero.
            return hasValidCheckDigit(digits) ? text([0] + digits) : nil

        case 8 where symbology == .upce:
            guard let upcA = expandUPCE(digits), hasValidCheckDigit(upcA) else { return nil }
            return text([0] + upcA)

        case 8:
            // EAN-8: a genuinely short number for small packets, not a
            // compressed long one, so it stays eight digits. There is no
            // rule that widens it to thirteen.
            return hasValidCheckDigit(digits) ? text(digits) : nil

        case 14:
            // GTIN-14, the form trade systems use. Its first digit is a
            // packaging indicator, and zero means none: the code is a GTIN-13
            // written out to fourteen places, so it drops back to thirteen.
            // Any other indicator names a different trade item — the case
            // of 24, not the can — and keeps a key of its own.
            guard hasValidCheckDigit(digits) else { return nil }
            return digits.first == 0 ? text(Array(digits.dropFirst())) : text(digits)

        default:
            return nil
        }
    }

    /// GS1's mod-10 check: weight the data digits 3, 1, 3, 1… starting from
    /// the rightmost one, and the check digit is whatever brings the sum up
    /// to a multiple of ten.
    ///
    /// Counting from the right is what lets one rule serve every length. The
    /// digit next to the check digit is always weighted 3, however long the
    /// code — which is also why left-padding with zeros is harmless.
    static func hasValidCheckDigit(_ digits: [Int]) -> Bool {
        guard let check = digits.last, digits.count > 1 else { return false }
        var sum = 0
        for (offset, digit) in digits.dropLast().reversed().enumerated() {
            sum += digit * (offset.isMultiple(of: 2) ? 3 : 1)
        }
        return (10 - sum % 10) % 10 == check
    }

    /// UPC-E back to the UPC-A it abbreviates, or nil if it cannot be one.
    ///
    /// UPC-E exists so a 12-digit code fits on a small can: when the
    /// manufacturer and product numbers have enough zeros in them, the zeros
    /// are dropped and the last data digit records where they were. That
    /// digit (d6 below) is not data, it is instructions:
    ///
    ///     d6 0–2   manufacturer d1 d2 d6 0 0   product 0 0 d3 d4 d5
    ///     d6 3     manufacturer d1 d2 d3 0 0   product 0 0 0 d4 d5
    ///     d6 4     manufacturer d1 d2 d3 d4 0  product 0 0 0 0 d5
    ///     d6 5–9   manufacturer d1 d2 d3 d4 d5 product 0 0 0 0 d6
    ///
    /// The check digit is carried over untouched. It was computed on the
    /// full UPC-A, so it can only be verified after expansion — checking the
    /// eight digits as they stand would be checking the wrong number.
    static func expandUPCE(_ digits: [Int]) -> [Int]? {
        guard digits.count == 8 else { return nil }

        // UPC-E is only defined for number systems 0 and 1. Anything else
        // is not a compressed UPC-A, whatever the scanner thought it saw.
        let system = digits[0]
        guard system == 0 || system == 1 else { return nil }

        let d = Array(digits[1...6])   // d[0] is d1 … d[5] is d6
        let check = digits[7]

        let manufacturer: [Int]
        let product: [Int]
        switch d[5] {
        case 0...2:
            manufacturer = [d[0], d[1], d[5], 0, 0]
            product      = [0, 0, d[2], d[3], d[4]]
        case 3:
            manufacturer = [d[0], d[1], d[2], 0, 0]
            product      = [0, 0, 0, d[3], d[4]]
        case 4:
            manufacturer = [d[0], d[1], d[2], d[3], 0]
            product      = [0, 0, 0, 0, d[4]]
        default:
            manufacturer = [d[0], d[1], d[2], d[3], d[4]]
            product      = [0, 0, 0, 0, d[5]]
        }
        return [system] + manufacturer + product + [check]
    }

    private static func text(_ digits: [Int]) -> String {
        digits.map(String.init).joined()
    }
}
