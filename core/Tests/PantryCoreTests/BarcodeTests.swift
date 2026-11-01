import Testing
import PantryCore

@Suite("Barcode keys — one product, one key")
struct BarcodeKeyTests {

    @Test("a valid EAN-13 is already a key")
    func ean13() {
        #expect(Barcode.normalize("3017620422003") == "3017620422003", "Nutella, 400 g")
    }

    /// The case normalisation exists for. The box prints the 12-digit UPC-A;
    /// iOS reports the same bars as a 13-digit EAN. Two strings, one cereal —
    /// and without this the second scan would create a second product.
    @Test("the typed UPC-A and the scanned EAN-13 of one box are one key")
    func upcAndEanAgree() {
        let typed = Barcode.normalize("016000275287")
        let scanned = Barcode.normalize("0016000275287", symbology: .ean13)
        #expect(typed == "0016000275287")
        #expect(typed == scanned)
    }

    @Test("spaces and hyphens are how codes are printed, not part of them",
          arguments: ["0 16000 27528 7", "0-16000-27528-7", " 016000275287 ", "3017620-422003"])
    func layoutIsIgnored(raw: String) {
        #expect(Barcode.normalize(raw) != nil)
    }

    /// A misread or a typo almost always breaks the check digit. Accepting it
    /// would file a real product under a number nothing else will ever match.
    @Test("a wrong check digit is refused, not filed",
          arguments: ["3017620422004", "016000275288", "96385075", "00016000275288"])
    func badCheckDigit(raw: String) {
        #expect(Barcode.normalize(raw) == nil)
    }

    @Test("anything that is not a run of digits is not a barcode", arguments: [
        "30176204220O3",            // a letter O where a zero belongs
        "abc",
        "0016000275287\n",          // a newline is not layout
        "٣٠١٧٦٢٠٤٢٢٠٠٣",            // digits, but not ones a barcode is printed in
        "",
    ])
    func notDigits(raw: String) {
        #expect(Barcode.normalize(raw) == nil)
    }

    @Test("a length no barcode has is refused",
          arguments: ["1234567", "12345678901", "123456789012345"])
    func wrongLength(raw: String) {
        #expect(Barcode.normalize(raw) == nil)
    }
}

@Suite("Short and long codes — EAN-8, UPC-E, GTIN-14")
struct BarcodeLengthTests {

    @Test("an EAN-8 stays eight digits, typed or scanned",
          arguments: [Barcode.Symbology.ean8, .unknown])
    func ean8(symbology: Barcode.Symbology) {
        #expect(Barcode.normalize("96385074", symbology: symbology) == "96385074")
    }

    @Test("a UPC-E expands to the UPC-A it abbreviates")
    func upce() {
        #expect(Barcode.normalize("04252614", symbology: .upce) == "0042100005264")
        // …which is the key the full-length code gets on its own, so a can
        // scanned small and a can typed long are one product.
        #expect(Barcode.normalize("042100005264") == "0042100005264")
    }

    /// The last data digit says where the zeros were taken out, and each of
    /// its four ranges puts them somewhere different. One vector per branch;
    /// the expected keys were worked by hand and checked independently.
    @Test("every UPC-E compression pattern expands correctly", arguments: [
        (upcE: "11234502", key: "0112000003452"),   // d6 0–2, number system 1
        (upcE: "01234531", key: "0012300000451"),   // d6 = 3
        (upcE: "01234640", key: "0012340000060"),   // d6 = 4
        (upcE: "01234572", key: "0012345000072"),   // d6 5–9
    ])
    func upceBranches(upcE: String, key: String) {
        #expect(Barcode.normalize(upcE, symbology: .upce) == key)
    }

    /// The UPC-E check digit belongs to the expanded code, so this one fails
    /// only once it has been expanded — checking the eight digits as they
    /// stand would test the wrong number.
    @Test("a UPC-E is checked after expansion")
    func upceCheckDigit() {
        #expect(Barcode.normalize("04252615", symbology: .upce) == nil)
    }

    /// Eight digits are the one length where the digits cannot say what they
    /// are. A valid EAN-8 read as UPC-E starts with number system 9, which
    /// UPC-E does not have — so trusting the scanner's word is the only way to
    /// get either right.
    @Test("only the scanner can tell an EAN-8 from a UPC-E")
    func symbologyDecides() {
        #expect(Barcode.normalize("96385074", symbology: .ean8) == "96385074")
        #expect(Barcode.normalize("96385074", symbology: .upce) == nil)
    }

    @Test("a GTIN-14 with no packaging level drops to the shelf unit's key")
    func gtin14Padded() {
        #expect(Barcode.normalize("00016000275287") == "0016000275287")
    }

    @Test("a GTIN-14 for a case keeps its own key")
    func gtin14Case() {
        #expect(Barcode.normalize("10016000275284") == "10016000275284")
    }
}
