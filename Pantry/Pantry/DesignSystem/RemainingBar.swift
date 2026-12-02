import SwiftUI
import PantryCore

/// How much of a lot is left, as a bar.
///
/// Renders nothing at all when the fraction is unknown. A bar defaulting to
/// empty or full would state a quantity nobody has ever measured, which is the
/// exact failure rule 3 exists to prevent. Not a grey placeholder either: an
/// empty track still reads as "none left".
struct RemainingBar: View {
    let fraction: Double?
    var height: CGFloat = 5

    var body: some View {
        if let fraction {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(Self.fill(for: fraction))
                        // Never thinner than it is tall, so a sliver left is
                        // still a visible dot rather than nothing.
                        .frame(width: max(height, geometry.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel("Amount left")
            .accessibilityValue("\(Int((min(max(fraction, 0), 1) * 100).rounded())) percent")
        }
    }

    /// Colour tracks how little is left, not how much — the warning is the
    /// point of the bar. Red when nearly gone, orange from the point the
    /// pantry calls running low (`Inventory.lowThreshold`, so the bar and the
    /// Running low card change their minds at the same moment), and the quiet
    /// accent green otherwise.
    static func fill(for fraction: Double) -> AnyShapeStyle {
        switch fraction {
        case ..<0.15:                     AnyShapeStyle(Color.red)
        case ..<Inventory.lowThreshold:   AnyShapeStyle(Color.orange)
        default:                          AnyShapeStyle(.tint)
        }
    }
}

/// A quantity, or an honest refusal to state one.
///
/// "unknown", in italics, never "0" — the distinction is the project. Moved
/// here from ContentView unchanged in what it says; it takes its font from
/// wherever it is placed.
struct QuantityText: View {
    let item: InventoryItem

    var body: some View {
        if let balance = item.balance {
            Text("\(balance.formatted(.number.precision(.fractionLength(0...1)))) \(item.baseUnit ?? "")")
                .monospacedDigit()
                .contentTransition(.numericText())
        } else {
            Text("unknown")
                .foregroundStyle(.secondary)
                .italic()
        }
    }
}

#Preview("Remaining") {
    VStack(spacing: 14) {
        ForEach([1.0, 0.6, 0.3, 0.1, 0.0], id: \.self) { RemainingBar(fraction: $0) }
        RemainingBar(fraction: nil)   // draws nothing
    }
    .padding()
}
