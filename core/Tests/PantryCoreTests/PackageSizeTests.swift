import Testing
import PantryCore

@Suite("Package sizes — label strings into base units (rule 1)")
struct PackageSizeParsingTests {

    @Test("metric labels keep exactly what was printed", arguments: [
        (printed: "750 g",  unit: "g",  size: 750.0),
        (printed: "1 kg",   unit: "g",  size: 1000.0),
        (printed: "500 mg", unit: "g",  size: 0.5),
        (printed: "1 L",    unit: "ml", size: 1000.0),
        (printed: "1.5 L",  unit: "ml", size: 1500.0),
        (printed: "33 cl",  unit: "ml", size: 330.0),
        (printed: "2 dl",   unit: "ml", size: 200.0),
        (printed: "250ML",  unit: "ml", size: 250.0),
    ])
    func metric(printed: String, unit: String, size: Double) {
        #expect(PackageSize.parse(printed) == PackageSize(baseUnit: unit, sizePerUnit: size))
    }

    /// Half of Europe writes the decimal mark as a comma.
    @Test("a comma is a decimal mark")
    func commaDecimal() {
        #expect(PackageSize.parse("1,5 l") == PackageSize(baseUnit: "ml", sizePerUnit: 1500))
        #expect(PackageSize.parse("0,750 l") == PackageSize(baseUnit: "ml", sizePerUnit: 750),
                "nobody groups thousands as 0,750 — so this one is not ambiguous")
    }

    /// 2.2 × 100 is 220.00000000000003 in binary floating point. A label that
    /// says 2.2 dl means 220 ml, and that is what gets stored.
    @Test("metric conversion does not leak floating-point error")
    func noFloatingPointNoise() {
        #expect(PackageSize.parse("2.2 dl")?.sizePerUnit == 220)
        #expect(PackageSize.parse("1.15 dl")?.sizePerUnit == 115)
        #expect(PackageSize.parse("2.5 g")?.sizePerUnit == 2.5, "a printed decimal is kept, not rounded away")
    }

    /// The ℮ says the packer fills to an average rather than a minimum. It is
    /// about the filling machine, not the amount — Nutella's label, live.
    @Test("the EU estimated mark is not part of the amount",
          arguments: ["400 g e", "400 g ℮", "400g℮", "400 G E"])
    func estimatedMark(printed: String) {
        #expect(PackageSize.parse(printed) == PackageSize(baseUnit: "g", sizePerUnit: 400))
    }

    /// Converted, then rounded to a whole unit. 12 fl oz is 354.88 ml by
    /// arithmetic; the label never claimed hundredths of a millilitre.
    @Test("imperial-only labels are converted and rounded to the label's precision", arguments: [
        (printed: "12 fl oz",  unit: "ml", size: 355.0),
        (printed: "12 fl. oz", unit: "ml", size: 355.0),
        (printed: "2 lb",      unit: "g",  size: 907.0),
        (printed: "2 lbs",     unit: "g",  size: 907.0),
        (printed: "16 oz",     unit: "g",  size: 454.0),
        (printed: "16 oz (1 lb)", unit: "g", size: 454.0),
    ])
    func imperial(printed: String, unit: String, size: Double) {
        #expect(PackageSize.parse(printed) == PackageSize(baseUnit: unit, sizePerUnit: size))
    }

    /// A fluid ounce is a volume and an ounce is a weight. Twelve of each, in
    /// milk, are different amounts in different base units.
    @Test("a fluid ounce is never read as an ounce")
    func fluidOunceIsNotOunce() {
        #expect(PackageSize.parse("12 fl oz")?.baseUnit == "ml")
        #expect(PackageSize.parse("12 oz") == PackageSize(baseUnit: "g", sizePerUnit: 340))
    }

    /// Metric is the primary declaration; the ounces beside it are a rounded
    /// conversion. Cheerios is the live example: 18 oz is 510.29 g, the box
    /// says 510 g, and 510 g is what the pantry should hold.
    @Test("when a label prints both, metric wins", arguments: [
        (printed: "18 oz (510 g)",             grams: 510.0),
        (printed: "Net wt 16 oz (1 lb) 454 g", grams: 454.0),
        (printed: "NET WT. 16 OZ (1 LB) 454g", grams: 454.0),
        (printed: "500g/1.1lb",                grams: 500.0),
    ])
    func metricWins(printed: String, grams: Double) {
        #expect(PackageSize.parse(printed) == PackageSize(baseUnit: "g", sizePerUnit: grams))
    }

    /// The README's own example of messy input, end to end.
    @Test("a product name with a size buried in it")
    func buriedInAName() {
        #expect(PackageSize.parse("Gold Medal All Purpose Flour, 5 LB Bag")
                == PackageSize(baseUnit: "g", sizePerUnit: 2268))
    }
}

@Suite("Multipacks — how many, and how much in each")
struct PackageSizeMultipackTests {

    @Test("count and size are read whichever way round they are printed",
          arguments: ["6 x 330 ml", "6×330ml", "330 ml x 6", "6 X 330 ML", "6 * 330 ml"])
    func multipack(printed: String) throws {
        let size = try #require(PackageSize.parse(printed))
        #expect(size == PackageSize(baseUnit: "ml", sizePerUnit: 330, unitsPerContainer: 6))
        #expect(size.total == 1980)
    }

    @Test("a multipack and its printed total are one amount said twice")
    func multipackWithTotal() {
        #expect(PackageSize.parse("4 x 125 g (500 g)")
                == PackageSize(baseUnit: "g", sizePerUnit: 125, unitsPerContainer: 4))
    }

    @Test("an imperial multipack rounds each unit, then counts them")
    func imperialMultipack() {
        let size = PackageSize.parse("12 x 12 fl oz")
        #expect(size == PackageSize(baseUnit: "ml", sizePerUnit: 355, unitsPerContainer: 12))
    }

    @Test("a single item is a container of one")
    func singleItem() {
        let size = PackageSize(baseUnit: "g", sizePerUnit: 400)
        #expect(size.unitsPerContainer == 1)
        #expect(size.total == 400)
    }
}

@Suite("Package sizes that are not known — nil, never a guess")
struct PackageSizeRefusalTests {

    /// Each of these could be turned into a number. Every one of those numbers
    /// would be a guess, and a proposed size that has to be corrected is worse
    /// than none, because it looks finished.
    @Test("refused", arguments: [
        (printed: "12 count",          why: "a count is a modelling decision the label cannot make"),
        (printed: "10 pcs",            why: "pieces are a count too"),
        (printed: "12 pack 12 fl oz",  why: "a stray number might multiply the total"),
        (printed: "500 g + 20% free",  why: "a promotion makes the total ambiguous"),
        (printed: "1 lb 8 oz",         why: "two amounts that disagree — neither half is the package"),
        (printed: "750 ml (690 g)",    why: "a volume and a weight: the label cannot pick the base unit"),
        (printed: "1,000 g",           why: "a kilogram in the US and a gram in Germany"),
        (printed: "1.000.000 g",       why: "digit grouping, in a country we cannot see"),
        (printed: "200-250 g",         why: "a range is not a size"),
        (printed: "1½ lb",             why: "a fraction skipped would be a third too small"),
        (printed: "-5 g",              why: "negative"),
        (printed: "0 g",               why: "zero"),
        (printed: "0 x 330 ml",        why: "a pack of nothing"),
        (printed: "1.5 x 330 ml",      why: "half a can is a misprint"),
        (printed: "2 x 3 x 100 g",     why: "nested packs, read wrong, would be off by a factor"),
        (printed: "approx. a handful", why: "no number at all"),
        (printed: "",                  why: "nothing printed"),
        (printed: "500",               why: "a number without a unit"),
        (printed: "3 pints",           why: "a unit this parser does not know"),
    ])
    func refused(printed: String, why: String) {
        #expect(PackageSize.parse(printed) == nil, "\(why)")
    }
}
