import SwiftUI

/// A small capsule: an expiry badge on a tile, or any short status in one of
/// the app's tones.
///
/// Solid for a signal (urgent, soon, a question), a pale grey tint for
/// everything that is fine — so a grid of forty tiles shows the three that
/// need doing, not forty coloured pills. The question is drawn as a
/// question-mark symbol rather than the character, so it reads as an icon.
struct Badge: View {
    let text: String
    let tone: StatusTone
    /// What VoiceOver says. Defaults to the text.
    var accessibilityText: String? = nil

    /// The usual case: an item's expiry, as worked out by `ExpiryBadge`.
    init(_ badge: ExpiryBadge) {
        self.text = badge.text
        self.tone = badge.tone
        self.accessibilityText = badge.accessibilityLabel
    }

    init(text: String, tone: StatusTone, accessibilityText: String? = nil) {
        self.text = text
        self.tone = tone
        self.accessibilityText = accessibilityText
    }

    var body: some View {
        Group {
            if text == "?" {
                Image(systemName: "questionmark")
            } else {
                Text(text)
            }
        }
        .font(.caption.weight(.bold))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, text == "?" ? 8 : 9)
        .padding(.vertical, 4)
        .foregroundStyle(tone.foreground)
        .background(tone.fill, in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText ?? text)
    }
}

#Preview("Badges") {
    let today = Date()
    VStack(spacing: 10) {
        Badge(ExpiryBadge(effectiveDate: nil, expirySource: "unknown", expiryKind: nil,
                          needsAttention: true, today: today))
        Badge(ExpiryBadge(effectiveDate: nil, expirySource: "not_applicable", expiryKind: nil,
                          needsAttention: false, today: today))
        ForEach(StatusTone.allCases, id: \.self) { tone in
            Badge(text: "\(tone)", tone: tone)
        }
    }
    .padding()
}
