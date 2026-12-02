import SwiftUI

/// One fact on a card: a symbol, what it is, and its value on the right.
/// "Keeps · Doesn't really expire", "Bought · 2 Aug".
///
/// The value can be any view, for a fact with a button beside it ("Stored in
/// · Fridge · Change") or a date with its provenance under it. A plain string
/// is the common case and has its own initialiser.
struct FactRow<Value: View>: View {
    let symbol: String
    let label: String
    @ViewBuilder var value: Value

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 3)
        // Read as one line: "Keeps, Doesn't really expire".
        .accessibilityElement(children: .combine)
    }
}

extension FactRow where Value == Text {

    init(symbol: String, label: String, value: String) {
        self.init(symbol: symbol, label: label) { Text(value) }
    }
}

#Preview("Fact rows") {
    VStack(alignment: .leading, spacing: 8) {
        FactRow(symbol: "calendar", label: "Date", value: "best before 14 Feb · from the label")
        Divider().padding(.leading, 34)
        FactRow(symbol: "leaf", label: "Keeps", value: "Doesn't really expire")
        Divider().padding(.leading, 34)
        FactRow(symbol: "refrigerator", label: "Stored in") {
            Button("Fridge") {}.buttonStyle(.glass)
        }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .cardBackground()
    .padding()
    .background(Theme.screenBackground)
}
