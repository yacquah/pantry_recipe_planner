import SwiftUI

/// A headline banner: a quiet label, one large answer, and the qualification
/// that keeps the answer honest — on tinted glass, with an optional symbol
/// on a tile of the tint beside it.
///
/// The third line is not decoration. Modelling rule 4 says an aggregate states
/// what it left out, so the card that reports a number is the card that has to
/// carry the exclusions: "1 of 4 recipes ready" comes with "1 ingredient
/// couldn't be assessed", never on its own.
///
/// Moved here from ContentView with the redesign. The call is unchanged —
/// label, headline, tint and the detail — so every screen that used the old
/// flat card gets the banner without being touched; `symbol` is new and
/// optional.
struct SummaryCard<Detail: View>: View {
    let label: String
    let headline: String
    let tint: Color
    /// Drawn white on a tile of the tint, to the left. Nil for none.
    var symbol: String? = nil
    @ViewBuilder var detail: Detail

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(tint.gradient,
                                in: .rect(cornerRadius: Theme.Radius.icon(52), style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label.uppercased())
                    .font(.caption2.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(tint)
                Text(headline)
                    .font(.title3.weight(.semibold))
                    .fontDesign(.rounded)
                    .fixedSize(horizontal: false, vertical: true)
                detail
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.12)),
                     in: .rect(cornerRadius: Theme.Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

#Preview("Summary banner") {
    VStack(spacing: 16) {
        SummaryCard(label: "Without a store run", headline: "1 of 4 recipes ready",
                    tint: .accentColor, symbol: "fork.knife") {
            Text("1 ingredient couldn't be assessed")
        }
        SummaryCard(label: "Act soon", headline: "2 items to use up", tint: .orange) {
            Text("11 lots · 2 don't expire · 1 couldn't be assessed")
        }
    }
    .padding()
    .background(Theme.screenBackground)
}
