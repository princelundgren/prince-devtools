import AppKit
import CloudLogins
import SwiftUI

/// Settings → Cloud Logins → Notifications: warning lead time, optional notification schedule (working hours and
/// weekdays), and macOS notification permission status.
struct NotificationsSettingsPane: View {
    let cloudLogins: CloudLoginsMonitor

    var body: some View {
        let notifications = notificationsSetting(areOff: cloudLogins.notificationsAreOff)
        Form {
            Section {
                DurationPopUp(
                    title: "Notify before a login expires", listed: listedNotificationLeadTimes,
                    value: \.notificationLeadTime, coordinator: cloudLogins.coordinator)
            }
            WorkingHoursSection(coordinator: cloudLogins.coordinator, calendar: .current)
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Notifications") {
                        HStack {
                            Text(notifications.state)
                            Button("Open System Settings…") { NSWorkspace.shared.open(LoginsLinks.notificationSettings) }
                                .controlSize(.small)
                        }
                    }
                    SettingsNote(notifications.note)
                }
            }
        }
        .formStyle(.grouped)
        .task { await cloudLogins.refreshNotificationPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await cloudLogins.refreshNotificationPermission() }
        }
    }
}

private struct WorkingHoursSection: View {
    let coordinator: Coordinator
    let calendar: Calendar

    var body: some View {
        let hours = coordinator.model.state.settings.workingHours
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Notification schedule", isOn: isOn)
                SettingsNote(
                    "Notifications are sent only from From to To, starting on the days picked. Any due at other times are held and sent together at the next From."
                )
            }
            if hours.isOn {
                DatePicker("From", selection: clockTime(\.startMinute), displayedComponents: .hourAndMinute)
                VStack(alignment: .leading, spacing: 4) {
                    DatePicker("To", selection: clockTime(\.endMinute), displayedComponents: .hourAndMinute)
                    if hours.endMinute <= hours.startMinute { SettingsNote("They end the next day.") }
                }
                LabeledContent("Days") {
                    HStack(spacing: 4) {
                        ForEach(weekdaysInDisplayOrder(calendar: calendar), id: \.self) { weekday in
                            let isLastPicked = hours.weekdays == [weekday]
                            let toggle = Toggle(calendar.shortWeekdaySymbols[weekday - 1], isOn: day(weekday))
                                .toggleStyle(.button)
                                .disabled(isLastPicked)
                                .accessibilityLabel(calendar.weekdaySymbols[weekday - 1])
                            if isLastPicked { toggle.help("At least one day stays picked.") } else { toggle }
                        }
                    }
                }
            }
        }
    }

    private func update(_ change: (inout WorkingHours) -> Void) {
        var settings = coordinator.model.state.settings
        change(&settings.workingHours)
        coordinator.updateSettings(settings)
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { coordinator.model.state.settings.workingHours.isOn },
            set: { isOn in update { $0.isOn = isOn } })
    }

    private func clockTime(_ value: WritableKeyPath<WorkingHours, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minute = coordinator.model.state.settings.workingHours[keyPath: value]
                return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now)
                    ?? calendar.startOfDay(for: .now)
            },
            set: { date in
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                update { $0[keyPath: value] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) }
            })
    }

    private func day(_ weekday: Int) -> Binding<Bool> {
        Binding(
            get: { coordinator.model.state.settings.workingHours.weekdays.contains(weekday) },
            set: { isPicked in
                update { hours in
                    if isPicked { hours.weekdays.insert(weekday) } else { hours.weekdays.remove(weekday) }
                }
            })
    }
}
