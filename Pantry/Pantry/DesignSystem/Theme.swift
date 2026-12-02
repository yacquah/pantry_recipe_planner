import SwiftUI
import UIKit

// The app's visual language, in one place: what each colour means, the Today
// cards' gradients, the corner radii, and the two surfaces content sits on.
//
// Light first, and it follows the phone's light/dark setting — nothing here
// forces a scheme. Every colour that has to change in the dark is built from
// a pair below, so a screen never checks `colorScheme` to pick one itself.
//
// Colour is reserved for signal. Red, orange and purple mean something (see
// `StatusTone`), so they are never used for decoration; everything that is
// fine stays grey. The accent, fresh green, comes from the asset catalogue's
// AccentColor, which is why `Color.accentColor` and `.tint` are green.

/// What a status colour means. Every badge, dot and pill in the app picks one
/// of these rather than a raw colour, so "orange" can only ever mean "soon".
enum StatusTone: CaseIterable {
    /// Today, within three days, or a use-by that has passed. Red.
    case urgent
    /// Within two weeks, or a best-before that has passed. Orange.
    case soon
    /// Further off. Grey: nothing to do yet, so nothing to shout about.
    case later
    /// Doesn't really expire. Grey, like `later`.
    case keeps
    /// Anything the app cannot answer. Purple, on purpose — a question is
    /// closer to "help me out" than to "something is wrong", and painting it
    /// red would make an unknown look like a failure (the same reasoning as
    /// "Can't tell" in the recipe verdicts).
    case question
    /// Running low. Blue: worth knowing, not urgent.
    case low

    var color: Color {
        switch self {
        case .urgent:         .red
        case .soon:           .orange
        case .later, .keeps:  Color(uiColor: .systemGray)
        case .question:       .purple
        case .low:            .blue
        }
    }

    /// Whether this tone is a signal worth a solid fill. The quiet ones get a
    /// pale tint instead, so a screen full of "fine" reads as calm and the
    /// two things that need doing stand out.
    var isEmphasised: Bool {
        switch self {
        case .urgent, .soon, .question, .low: true
        case .later, .keeps:                  false
        }
    }

    /// The text or symbol drawn on top of a badge in this tone.
    var foreground: Color {
        isEmphasised ? .white : .secondary
    }

    /// The badge's fill: solid for a signal, a pale tint for the rest.
    var fill: Color {
        isEmphasised ? color : color.opacity(0.16)
    }
}

enum Theme {

    // MARK: Accent

    /// The app's green, read from the asset catalog by name.
    ///
    /// By name rather than as `Color.accentColor`, because iOS 26 draws glass
    /// buttons and bar items black when handed `.accentColor` as a tint —
    /// found independently by the Pantry and Add screens during the redesign.
    /// ContentView applies it once at the root, so every tab inherits it.
    static let accent = Color("AccentColor")

    // MARK: Corner radii

    /// Continuous corners throughout (`style: .continuous`), the squircle
    /// iOS itself uses — a plain circular corner looks pinched beside them.
    enum Radius {
        /// The big Use soon card.
        static let hero: CGFloat = 28
        /// The two half-width Today cards.
        static let todayCard: CGFloat = 24
        /// A pantry or recipe tile in the grid.
        static let tile: CGFloat = 22
        /// A card of facts on the item page.
        static let card: CGFloat = 20
        /// A glass row inside a coloured card.
        static let inset: CGFloat = 18
        /// A chip that is a button (the Stored in choices).
        static let control: CGFloat = 14

        /// An icon tile's corner, in proportion to its size, so a 40-point
        /// tile and a 64-point one look like the same shape.
        static func icon(_ size: CGFloat) -> CGFloat { size * 0.28 }
    }

    // MARK: Surfaces

    /// The screen behind everything: the grouped background, so tiles and
    /// cards read as raised without needing shadows.
    static let screenBackground = Color(uiColor: .systemGroupedBackground)

    /// A tile or card sitting on `screenBackground`. Solid, not glass: Liquid
    /// Glass is for controls and for things floating over colour, and a wall
    /// of glass tiles over a plain background just looks grey.
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)

    // MARK: Today cards

    /// The three coloured cards at the top of the pantry, each answering one
    /// of the day's questions.
    enum TodayCard: CaseIterable {
        case useSoon, runningLow, cookTonight

        /// Deeper in dark mode. The light-mode colours are bright enough to
        /// glare on a black screen, and white text on them would lose
        /// contrast if they were lightened instead.
        var gradient: LinearGradient {
            let (start, end) = stops
            return LinearGradient(colors: [start, end],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }

        /// The large, faint symbol in the card's corner.
        var watermark: String {
            switch self {
            case .useSoon:     "clock"
            case .runningLow:  "cart"
            case .cookTonight: "frying.pan"
            }
        }

        /// The small symbol beside the card's eyebrow label.
        var symbol: String {
            switch self {
            case .useSoon:     "clock.fill"
            case .runningLow:  "battery.25percent"
            case .cookTonight: "fork.knife"
            }
        }

        var title: String {
            switch self {
            case .useSoon:     "Use soon"
            case .runningLow:  "Running low"
            case .cookTonight: "Cook tonight"
            }
        }

        private var stops: (Color, Color) {
            switch self {
            case .useSoon:
                // Orange into pink.
                (Color(light: UIColor(red: 1.00, green: 0.56, blue: 0.24, alpha: 1),
                       dark:  UIColor(red: 0.86, green: 0.42, blue: 0.14, alpha: 1)),
                 Color(light: UIColor(red: 0.93, green: 0.27, blue: 0.36, alpha: 1),
                       dark:  UIColor(red: 0.74, green: 0.17, blue: 0.27, alpha: 1)))
            case .runningLow:
                // Sky into blue.
                (Color(light: UIColor(red: 0.16, green: 0.62, blue: 0.80, alpha: 1),
                       dark:  UIColor(red: 0.10, green: 0.46, blue: 0.62, alpha: 1)),
                 Color(light: UIColor(red: 0.20, green: 0.42, blue: 0.80, alpha: 1),
                       dark:  UIColor(red: 0.13, green: 0.29, blue: 0.62, alpha: 1)))
            case .cookTonight:
                // The accent green into teal.
                (Color(light: UIColor(red: 0.12, green: 0.62, blue: 0.35, alpha: 1),
                       dark:  UIColor(red: 0.09, green: 0.48, blue: 0.27, alpha: 1)),
                 Color(light: UIColor(red: 0.10, green: 0.55, blue: 0.55, alpha: 1),
                       dark:  UIColor(red: 0.06, green: 0.40, blue: 0.42, alpha: 1)))
            }
        }
    }
}

extension Color {

    /// One colour for light mode and one for dark, resolved by the system as
    /// the appearance changes — so a view never has to ask which it is in.
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

/// The coloured background of a Today card: its gradient, with the card's
/// symbol drawn large and faint in the top corner.
///
/// Only the background. The card's content, padding and corner are the
/// screen's to decide; this keeps the three cards looking like one family.
struct TodayCardBackground: View {
    let card: Theme.TodayCard
    /// How big the corner symbol is drawn. The hero card uses a larger one.
    var watermarkSize: CGFloat = 90

    var body: some View {
        ZStack(alignment: .topTrailing) {
            card.gradient
            Image(systemName: card.watermark)
                .font(.system(size: watermarkSize, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.16))
                .offset(x: watermarkSize * 0.25, y: -watermarkSize * 0.12)
                .accessibilityHidden(true)
        }
    }
}

extension View {

    /// A tile or card on the grouped background: solid, rounded, no shadow.
    func cardBackground(cornerRadius: CGFloat = Theme.Radius.card) -> some View {
        background(Theme.cardBackground,
                   in: .rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Small capitals above a card's headline: "USE SOON", "RUNNING LOW".
struct Eyebrow: View {
    let text: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(text.uppercased())
        }
        .font(.caption.weight(.bold))
        .tracking(0.7)
    }
}
