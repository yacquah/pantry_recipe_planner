import SwiftUI

/// An SF Symbol on a soft tile of its own colour: how every item and recipe
/// is pictured. No photos, ever.
///
/// The corner is in proportion to the size (`Theme.Radius.icon`), so a tile
/// in a list row and the big one at the top of an item page are visibly the
/// same shape.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 40

    /// An item's icon, as `ItemIcon` works it out.
    init(_ icon: ItemIcon, size: CGFloat = 40) {
        self.symbol = icon.symbol
        self.tint = icon.tint
        self.size = size
    }

    /// Any symbol — a recipe tinted by its verdict, a place, a card's badge.
    init(symbol: String, tint: Color, size: CGFloat = 40) {
        self.symbol = symbol
        self.tint = tint
        self.size = size
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.15),
                        in: .rect(cornerRadius: Theme.Radius.icon(size), style: .continuous))
            // Decoration: the name beside it says what it is.
            .accessibilityHidden(true)
    }
}

#Preview("Icon tiles") {
    let names = ["Milk", "Honey", "Chicken wing pieces", "Jasmine rice", "Tomato paste",
                 "Hot sauce", "Indomie instant noodles", "UNRESOLVED - Lipton box"]
    VStack(alignment: .leading, spacing: 10) {
        ForEach(names, id: \.self) { name in
            HStack(spacing: 12) {
                IconTile(ItemIcon(name: name, shelfLifeClass: nil, baseUnit: nil))
                Text(name)
            }
        }
        IconTile(ItemIcon(name: "Milk", shelfLifeClass: nil, baseUnit: nil), size: 64)
    }
    .padding()
}
