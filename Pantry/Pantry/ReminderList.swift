import SwiftUI
import UIKit
import PantryCore

/// What the bell on the pantry opens: every reminder the app means to send,
/// and whether iOS will actually deliver them.
///
/// Two different claims, kept apart on purpose. The list is the plan —
/// `store.alerts`, worked out from the dates. The status at the top is what
/// iOS confirms it is holding (`scheduledCount`), or that notifications are
/// off. A screen that showed only the plan would promise reminders nobody is
/// going to get.
///
/// Only some food gets a reminder at all: a use-by date, or anything
/// perishable (`ExpiryItem.shouldPush`, ADR 001). Everything else is shown on
/// the Use soon card and never interrupts anybody.
struct ReminderList: View {
    let store: PantryStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    status
                }

                if store.alerts.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("Nothing to remind you about", systemImage: "bell")
                        } description: {
                            Text("Reminders are sent for use-by dates and perishable "
                                 + "food. Nothing like that is coming up.")
                        }
                    }
                } else {
                    Section {
                        ForEach(store.alerts, id: \.identifier) { alert in
                            ReminderRow(alert: alert, expiry: expiry(for: alert))
                        }
                    } header: {
                        Text("Coming up")
                    } footer: {
                        Text("Each reminder arrives at \(ExpiryAlerts.hour):00, up to "
                             + "\(ExpiryAlerts.ceilingDays) days before the food needs "
                             + "using — sooner for food that only keeps a few days, "
                             + "so the warning is never most of its life.")
                    }
                }
            }
            .navigationTitle("Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// What iOS will actually do with the plan below.
    @ViewBuilder
    private var status: some View {
        if store.notificationsRefused {
            HStack(spacing: 12) {
                IconTile(symbol: "bell.slash.fill", tint: StatusTone.soon.color, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications are off — turn them on in Settings")
                        .font(.subheadline.weight(.semibold))
                    Text("Nothing below will be sent until they are.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
        } else {
            HStack(spacing: 12) {
                IconTile(symbol: "bell.badge.fill", tint: .accentColor, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(TodaySummary.plural(store.scheduledCount, "reminder", "reminders")
                         + " scheduled")
                        .font(.subheadline.weight(.semibold))
                    // Said because the two numbers can differ: iOS holds at
                    // most 64, and a reminder whose morning has already passed
                    // is not scheduled at all.
                    Text("As confirmed by iOS, which may hold fewer than are planned.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The dated row behind an alert, for where its date came from. The
    /// alert carries the date but not its provenance, and a date without one
    /// is what ADR 001 exists to prevent.
    private func expiry(for alert: ExpiryAlert) -> ExpiryItem? {
        store.items.first { $0.lotId == alert.lotId }
    }
}

/// One reminder: the food, the date it should be used by and where that
/// came from, and when the reminder will arrive.
private struct ReminderRow: View {
    let alert: ExpiryAlert
    let expiry: ExpiryItem?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(ItemIcon(name: alert.item, shelfLifeClass: expiry?.shelfLifeClass,
                              baseUnit: nil), size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(alert.item)
                    .font(.headline)
                Text(dateLine)
                    .font(.subheadline)
                Text(when)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// "use by 3 Dec · from label", in the item page's words.
    private var dateLine: String {
        guard let expiry else { return "Use by \(ItemWording.short(alert.expiresOn))" }
        return ItemWording.dateWithProvenance(
            expiry.effectiveDate, source: expiry.source, kind: expiry.kind,
            monthOnly: expiry.isMonthPrecision)
    }

    /// "Reminder Mon 1 Dec, 09:00 · 2 days' notice".
    private var when: String {
        let at = alert.fireAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                                            .hour().minute())
        let notice = alert.leadDays == 1 ? "1 day's notice" : "\(alert.leadDays) days' notice"
        return "Reminder \(at) · \(notice)"
    }
}
