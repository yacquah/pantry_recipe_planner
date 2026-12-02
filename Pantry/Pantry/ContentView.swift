import SwiftUI
import PantryCore

/// The three questions this app answers, one per tab: what is in here, what
/// can I cook, and how do I put something in.
///
/// A plain `TabView`: iOS 26 gives the standard bar its Liquid Glass for
/// free, and hand-rolling one would be work to undo. The middle tab is
/// "Recipes" rather than "Cook": the redesign makes it where recipes live,
/// of which "what can I cook tonight" is the first question asked there.
///
/// The pieces every screen shares — cards, tiles, badges, chips, the bar and
/// the quantity — live in DesignSystem/, with the colours and shapes they
/// are drawn in (Theme.swift).
struct ContentView: View {
    @State private var store = PantryStore()

    var body: some View {
        TabView {
            Tab("Pantry", systemImage: "basket") {
                PantryTab(store: store)
            }
            Tab("Recipes", systemImage: "fork.knife") {
                RecipesTab(store: store)
            }
            Tab("Add", systemImage: "viewfinder") {
                AddTab(store: store)
            }
        }
        // Once, here, so the tab bar and every screen's buttons share the
        // green — see Theme.accent for why it is named, not .accentColor.
        .tint(Theme.accent)
        .task { store.start() }
    }
}
