import SwiftUI
import PantryCore

/// The symbol and colour an item is drawn with: a bottle for milk, a hexagon
/// for honey, a bird for chicken.
///
/// Icons only, never photos — an owner's decision. A photo has to be found,
/// stored and licensed, and a symbol is recognisable at 40 points.
///
/// Worked out from the product's name, because the name is the one thing
/// every product has (ADR 002). A keyword table catches the common groceries;
/// what it does not recognise falls back to how the food keeps and what it is
/// measured in, so "Hummus" (perishable) still looks fresh and "Lipton box"
/// with nothing known still gets a plain box rather than a wrong picture.
/// Nothing here is stored: rename a product and its icon follows.
///
/// Purple is never used. In this app purple means "a question the app can't
/// answer" (`StatusTone.question`), and an icon tinted purple would read as
/// one.
struct ItemIcon: Equatable {
    let symbol: String
    let tint: Color

    /// The icon for a product. Its name is tried first, then its brand —
    /// "Hazelnut spread" by Nutella — then the class and unit.
    init(name: String, brand: String? = nil, shelfLifeClass: String?, baseUnit: String?) {
        let match = Self.rules.first { $0.matches(name) }
            ?? brand.flatMap { brand in Self.rules.first { $0.matches(brand) } }
        if let match {
            self.init(symbol: match.symbol, tint: match.tint)
        } else {
            self = Self.fallback(shelfLifeClass: shelfLifeClass, baseUnit: baseUnit)
        }
    }

    /// The icon for a pantry row.
    init(_ item: InventoryItem) {
        self.init(name: item.name, brand: item.brand,
                  shelfLifeClass: item.shelfLifeClass, baseUnit: item.baseUnit)
    }

    init(symbol: String, tint: Color) {
        self.symbol = symbol
        self.tint = tint
    }

    // MARK: Colours

    /// Food colours, so a tile's hue says something about what is in it.
    /// Fixed rather than light/dark pairs: they sit on a pale tint of
    /// themselves (`IconTile`), which already adapts.
    enum Hue {
        static let honey    = Color(red: 0.86, green: 0.58, blue: 0.06)
        static let olive    = Color(red: 0.46, green: 0.56, blue: 0.12)
        static let cocoa    = Color(red: 0.55, green: 0.34, blue: 0.20)
        static let eggshell = Color(red: 0.78, green: 0.52, blue: 0.30)
        static let cereal   = Color(red: 0.88, green: 0.66, blue: 0.00)
        static let grain    = Color(red: 0.55, green: 0.52, blue: 0.45)
        static let wheat    = Color(red: 0.80, green: 0.60, blue: 0.32)
        static let cheese   = Color(red: 0.93, green: 0.72, blue: 0.10)
        static let butter   = Color(red: 0.90, green: 0.74, blue: 0.25)
        static let caramel  = Color(red: 0.75, green: 0.50, blue: 0.25)
        static let dairy    = Color(red: 0.35, green: 0.60, blue: 0.92)
        static let steel    = Color(red: 0.32, green: 0.47, blue: 0.68)
        static let fruit    = Color(red: 0.88, green: 0.26, blue: 0.32)
        static let sauce    = Color(red: 0.85, green: 0.30, blue: 0.20)
        static let coffee   = Color(red: 0.45, green: 0.30, blue: 0.20)
        static let tea      = Color(red: 0.62, green: 0.46, blue: 0.20)
        static let wine     = Color(red: 0.62, green: 0.12, blue: 0.24)
        static let pulse    = Color(red: 0.65, green: 0.45, blue: 0.30)
    }

    // MARK: The keyword table

    /// One line of the table: any of these words means this icon.
    struct Rule {
        let keywords: [String]
        let symbol: String
        let tint: Color

        /// Whole words only, so "tea" is not found in "steak", "egg" not in
        /// "eggplant" and "ham" not in "graham". A keyword may be several
        /// words ("hot sauce"), and a plural ending is forgiven ("wings",
        /// "tomatoes").
        func matches(_ text: String) -> Bool {
            let words = ItemIcon.words(text)
            return keywords.contains { ItemIcon.contains(words, ItemIcon.words($0)) }
        }
    }

    /// First match wins, so the order is the point: the more specific line
    /// comes first. Peanut butter is a spread before it is butter, a granola
    /// bar is a bar before it is cereal, "Hot cocoa mix, double chocolate"
    /// is cocoa before it is chocolate, and egg noodles are noodles.
    static let rules: [Rule] = [
        Rule(keywords: ["nutella", "chocolate spread", "hazelnut spread",
                        "peanut butter", "almond butter"],
             symbol: "birthday.cake.fill", tint: Hue.cocoa),
        Rule(keywords: ["hot cocoa", "cocoa", "hot chocolate", "drinking chocolate",
                        "milo", "ovaltine"],
             symbol: "mug.fill", tint: Hue.cocoa),
        Rule(keywords: ["chocolate", "cacao"],
             symbol: "birthday.cake.fill", tint: Hue.cocoa),
        Rule(keywords: ["bar", "granola bar", "flapjack"],
             symbol: "rectangle.split.3x1.fill", tint: Hue.caramel),
        Rule(keywords: ["protein", "whey", "casein", "creatine", "supplement"],
             symbol: "dumbbell.fill", tint: Hue.steel),
        Rule(keywords: ["cheese", "cheddar", "mozzarella", "parmesan", "feta",
                        "brie", "halloumi", "gouda", "ricotta"],
             symbol: "triangle.fill", tint: Hue.cheese),
        Rule(keywords: ["yogurt", "yoghurt", "skyr"],
             symbol: "cylinder.fill", tint: Hue.dairy),
        Rule(keywords: ["milk", "buttermilk", "cream", "half and half", "kefir"],
             symbol: "waterbottle.fill", tint: Hue.dairy),
        Rule(keywords: ["cereal", "cheerios", "oat", "oatmeal", "porridge", "granola",
                        "muesli", "cornflakes", "corn flakes", "bran", "weetabix",
                        "rice krispies"],
             symbol: "sun.horizon.fill", tint: Hue.cereal),
        Rule(keywords: ["noodle", "pasta", "spaghetti", "macaroni", "penne", "fusilli",
                        "lasagna", "lasagne", "ramen", "udon", "indomie", "vermicelli",
                        "linguine", "tagliatelle"],
             symbol: "water.waves", tint: Hue.wheat),
        Rule(keywords: ["rice", "jasmine", "basmati", "quinoa", "couscous", "risotto",
                        "arborio", "barley", "bulgur"],
             symbol: "circles.hexagongrid.fill", tint: Hue.grain),
        Rule(keywords: ["bread", "loaf", "bagel", "baguette", "toast", "bun", "tortilla",
                        "wrap", "pita", "naan", "croissant", "brioche", "sourdough"],
             symbol: "rectangle.roundedtop.fill", tint: Hue.wheat),
        Rule(keywords: ["egg"],
             symbol: "oval.portrait.fill", tint: Hue.eggshell),
        Rule(keywords: ["chicken", "wing", "turkey", "duck", "poultry", "drumstick"],
             symbol: "bird.fill", tint: .pink),
        Rule(keywords: ["fish", "salmon", "tuna", "cod", "tilapia", "sardine", "mackerel",
                        "shrimp", "prawn", "seafood", "anchovy", "trout", "crab"],
             symbol: "fish.fill", tint: .teal),
        Rule(keywords: ["beef", "steak", "mince", "pork", "bacon", "ham", "sausage", "lamb",
                        "meat", "chorizo", "salami", "pepperoni", "hot dog", "goat"],
             symbol: "frying.pan.fill", tint: .red),
        Rule(keywords: ["butter", "margarine", "ghee"],
             symbol: "rectangle.fill", tint: Hue.butter),
        Rule(keywords: ["honey", "syrup", "maple", "agave", "molasses", "treacle"],
             symbol: "hexagon.fill", tint: Hue.honey),
        Rule(keywords: ["hot sauce", "sriracha", "chili sauce", "chilli sauce", "tabasco",
                        "chili", "chilli", "jalapeno", "harissa", "gochujang"],
             symbol: "flame.fill", tint: .orange),
        Rule(keywords: ["tomato", "passata", "marinara"],
             symbol: "cylinder.fill", tint: .red),
        Rule(keywords: ["oil", "vinegar"],
             symbol: "drop.fill", tint: Hue.olive),
        Rule(keywords: ["sauce", "salsa", "ketchup", "mustard", "mayo", "mayonnaise",
                        "dressing", "soy", "vinaigrette", "pesto", "relish", "bbq",
                        "barbecue", "gravy", "aioli"],
             symbol: "drop.fill", tint: Hue.sauce),
        Rule(keywords: ["coffee", "espresso", "nescafe", "latte", "cappuccino"],
             symbol: "cup.and.heat.waves.fill", tint: Hue.coffee),
        Rule(keywords: ["tea", "lipton", "chai", "matcha", "chamomile", "earl grey",
                        "rooibos", "teabag"],
             symbol: "cup.and.saucer.fill", tint: Hue.tea),
        Rule(keywords: ["juice", "soda", "cola", "lemonade", "water", "drink", "smoothie",
                        "kombucha"],
             symbol: "waterbottle.fill", tint: .orange),
        Rule(keywords: ["wine", "beer", "cider", "prosecco", "champagne"],
             symbol: "wineglass.fill", tint: Hue.wine),
        Rule(keywords: ["chip", "crisp", "cracker", "cookie", "biscuit", "popcorn",
                        "pretzel", "nut", "almond", "peanut", "cashew", "snack",
                        "trail mix", "candy"],
             symbol: "popcorn.fill", tint: .orange),
        Rule(keywords: ["spinach", "lettuce", "greens", "kale", "salad", "arugula", "rocket",
                        "cabbage", "herb", "basil", "parsley", "cilantro", "coriander",
                        "mint", "chard", "bok choy"],
             symbol: "leaf.fill", tint: .green),
        Rule(keywords: ["carrot", "onion", "potato", "pepper", "broccoli", "garlic",
                        "vegetable", "veg", "veggie", "cucumber", "zucchini", "courgette",
                        "eggplant", "aubergine", "mushroom", "celery", "corn", "squash",
                        "pumpkin", "yam", "plantain", "cauliflower", "ginger", "pea"],
             symbol: "carrot.fill", tint: .orange),
        Rule(keywords: ["fruit", "apple", "banana", "orange", "berry", "berries",
                        "strawberry", "strawberries", "blueberry", "blueberries",
                        "raspberry", "raspberries", "grape", "lemon", "lime", "mango",
                        "pear", "peach", "plum", "pineapple", "melon", "kiwi", "avocado",
                        "cherry", "cherries", "apricot", "raisin"],
             symbol: "basket.fill", tint: Hue.fruit),
        Rule(keywords: ["sugar", "salt", "sweetener", "stevia"],
             symbol: "cube.fill", tint: Color(uiColor: .systemGray)),
        Rule(keywords: ["flour", "baking", "yeast", "cornstarch", "cornflour", "cornmeal",
                        "semolina"],
             symbol: "bag.fill", tint: Hue.wheat),
        Rule(keywords: ["bean", "chickpea", "lentil", "can", "canned", "tin", "tinned",
                        "soup", "stock", "broth"],
             symbol: "cylinder.fill", tint: Hue.pulse),
    ]

    // MARK: Falling back

    /// When the name says nothing recognisable: what the class and the unit
    /// say instead. Deliberately plain shapes — a fallback should look like a
    /// fallback, not like a confident picture of the wrong food.
    static func fallback(shelfLifeClass: String?, baseUnit: String?) -> ItemIcon {
        switch (shelfLifeClass, baseUnit) {
        case ("perishable", "ml"):
            ItemIcon(symbol: "waterbottle.fill", tint: Hue.dairy)
        case ("perishable", _):
            ItemIcon(symbol: "leaf.fill", tint: .green)
        case (_, "ml"):
            ItemIcon(symbol: "drop.fill", tint: .teal)
        case (_, "count"):
            ItemIcon(symbol: "square.grid.2x2.fill", tint: Color(uiColor: .systemGray))
        case ("stable_until_opened", _):
            ItemIcon(symbol: "cylinder.fill", tint: Hue.pulse)
        case ("ambient_stable", _):
            ItemIcon(symbol: "shippingbox.fill", tint: Hue.caramel)
        default:
            ItemIcon(symbol: "shippingbox.fill", tint: Color(uiColor: .systemGray))
        }
    }

    /// Every symbol this type can return, for the test that checks each one
    /// exists in the SF Symbols that ship with iOS 26 — a misspelt name
    /// renders as nothing at all, silently.
    static var allSymbols: Set<String> {
        let fallbacks: [(String?, String?)] = [
            ("perishable", "ml"), ("perishable", nil), (nil, "ml"), (nil, "count"),
            ("stable_until_opened", nil), ("ambient_stable", nil), (nil, nil),
        ]
        return Set(rules.map(\.symbol))
            .union(fallbacks.map { fallback(shelfLifeClass: $0.0, baseUnit: $0.1).symbol })
    }

    // MARK: Matching words

    // Pure string work, so `nonisolated`: the app makes everything main-actor
    // by default, and these are handed to `allSatisfy` as a function, which
    // may call them from anywhere.

    /// Lower case, accents folded ("jalapeño" is "jalapeno"), apostrophes
    /// dropped and everything else that is not a letter or digit treated as
    /// a space — so "Oats 'n Honey bars," is oats, n, honey, bars.
    nonisolated fileprivate static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Whether `phrase` appears in `words` as consecutive whole words.
    nonisolated fileprivate static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for start in 0...(words.count - phrase.count) {
            if zip(words[start...], phrase).allSatisfy(sameWord) { return true }
        }
        return false
    }

    /// The same word, or the keyword with a plural ending: "wing" matches
    /// "wings", "tomato" matches "tomatoes".
    nonisolated private static func sameWord(_ word: String, _ keyword: String) -> Bool {
        word == keyword || word == keyword + "s" || word == keyword + "es"
    }
}

/// The symbol for a recipe, from the words in its name: a traybake gets an
/// oven, an omelette a frying pan, a soup a mug.
///
/// Only the symbol. A recipe tile is tinted by its verdict — green when it
/// can be cooked, purple when the app can't tell — so the colour carries the
/// answer and the shape carries the dish.
enum RecipeIcon {

    static let fallback = "fork.knife"

    /// Same rules as `ItemIcon`: whole words, first match wins, most specific
    /// first. "Chicken & rice traybake" is a traybake before it is chicken.
    static let rules: [(keywords: [String], symbol: String)] = [
        (["soup", "broth", "chowder", "bisque"], "mug.fill"),
        (["salad", "slaw"], "leaf.fill"),
        (["smoothie", "shake", "juice"], "takeoutbag.and.cup.and.straw.fill"),
        (["cake", "cookie", "brownie", "muffin", "dessert", "pudding", "crumble"],
         "birthday.cake.fill"),
        (["traybake", "roast", "roasted", "bake", "baked", "casserole", "lasagna",
          "lasagne", "pie", "pizza", "gratin"], "oven.fill"),
        (["omelette", "omelet", "frittata", "pancake", "scramble", "scrambled", "fried",
          "fry", "stir fry", "breakfast", "eggs"], "frying.pan.fill"),
        (["noodle", "pasta", "spaghetti", "ramen", "macaroni", "carbonara", "bolognese",
          "lo mein"], "water.waves"),
        (["chicken", "wing", "turkey"], "bird.fill"),
        (["fish", "salmon", "tuna", "shrimp", "prawn"], "fish.fill"),
        (["stew", "curry", "chili", "chilli", "jollof", "rice", "risotto", "pilaf",
          "biryani", "basmati", "jasmine", "dal", "beans"], "cooktop.fill"),
    ]

    static func symbol(for name: String) -> String {
        let words = ItemIcon.words(name)
        return rules.first { rule in
            rule.keywords.contains { ItemIcon.contains(words, ItemIcon.words($0)) }
        }?.symbol ?? fallback
    }

    /// Every symbol this can return, for the existence test.
    static var allSymbols: Set<String> {
        Set(rules.map(\.symbol)).union([fallback])
    }
}
