import SwiftUI

/// Content on a pane of Liquid Glass, optionally tinted, optionally titled.
///
/// Where to use it: over colour — the rows inside a Today card, a banner at
/// the top of a screen — where glass has something to refract and lifts the
/// content off it. On the plain grouped background a solid card reads
/// better (`.cardBackground()`), and that is what the item page's fact cards
/// use; a wall of glass over grey just looks grey.
///
/// iOS 26's `glassEffect` is used directly. The app targets 26.5, so there is
/// no older system to fall back for.
struct GlassCard<Content: View>: View {
    /// A small heading above the card, outside the glass.
    var title: String? = nil
    /// A wash of colour through the glass. Nil for clear glass.
    var tint: Color? = nil
    var cornerRadius: CGFloat = Theme.Radius.card
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(glass, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    private var glass: Glass {
        tint.map { Glass.regular.tint($0.opacity(0.12)) } ?? .regular
    }
}

#Preview("Glass cards") {
    ZStack {
        TodayCardBackground(card: .useSoon).ignoresSafeArea()
        VStack(spacing: 16) {
            GlassCard {
                Text("Milk").font(.headline)
                Text("use by 3 Dec · from the label").font(.caption)
            }
            GlassCard(title: "Tinted", tint: .accentColor) {
                Text("Fresh green through the glass")
            }
        }
        .padding()
    }
}
