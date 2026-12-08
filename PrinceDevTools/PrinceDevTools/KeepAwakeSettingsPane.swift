import KeepAwake
import SwiftUI

/// Settings → Tools → Keep Awake: weekday schedule, battery floor, Low Power Mode, restart
/// recovery, and privileged helper status.
struct KeepAwakeSettingsPane: View {
    private static let weekdayOrder: [(Int, String, String)] = [
        (2, "M", "Monday"),
        (3, "T", "Tuesday"),
        (4, "W", "Wednesday"),
        (5, "T", "Thursday"),
        (6, "F", "Friday"),
        (7, "S", "Saturday"),
        (1, "S", "Sunday"),
    ]

    let keepAwake: KeepAwakeMonitor
    @State private var draft: Preferences
    @State private var scheduleEnabled: Bool
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var weekdays: Set<Int>
    @State private var scheduleMode: ScheduleMode

    init(keepAwake: KeepAwakeMonitor) {
        self.keepAwake = keepAwake
        let prefs = keepAwake.controller.preferences
        let window = prefs.schedule
        let start = window?.start ?? TimeOfDay(hour: 9, minute: 0)
        let end = window?.end ?? TimeOfDay(hour: 18, minute: 0)
        _draft = State(initialValue: prefs)
        _scheduleEnabled = State(initialValue: window != nil)
        _startDate = State(initialValue: Self.date(for: start))
        _endDate = State(initialValue: Self.date(for: end))
        _weekdays = State(initialValue: window?.weekdays ?? [2, 3, 4, 5, 6])
        _scheduleMode = State(initialValue: window?.mode ?? .automatic)
    }

    var body: some View {
        Form {
            Section("Schedule") {
                Toggle("Use a daily schedule", isOn: $scheduleEnabled)
                    .onChange(of: scheduleEnabled) { _, _ in applySchedule() }

                if scheduleEnabled {
                    DatePicker("Start", selection: $startDate, displayedComponents: .hourAndMinute)
                        .onChange(of: startDate) { _, _ in applySchedule() }
                    DatePicker("End", selection: $endDate, displayedComponents: .hourAndMinute)
                        .onChange(of: endDate) { _, _ in applySchedule() }

                    if Self.timeOfDay(from: startDate) == Self.timeOfDay(from: endDate) {
                        SettingsNote("Start and end times must be different for the schedule to run.")
                    }

                    HStack(spacing: 6) {
                        Text("Days")
                        Spacer()
                        ForEach(Self.weekdayOrder, id: \.0) { day, short, full in
                            Toggle(short, isOn: Binding(
                                get: { weekdays.contains(day) },
                                set: { isOn in
                                    if isOn {
                                        weekdays.insert(day)
                                    } else {
                                        weekdays.remove(day)
                                    }
                                    applySchedule()
                                }
                            ))
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .accessibilityLabel(full)
                        }
                    }

                    Picker("At boundaries", selection: $scheduleMode) {
                        Text("Automatic").tag(ScheduleMode.automatic)
                        Text("Notify me").tag(ScheduleMode.notify)
                    }
                    .onChange(of: scheduleMode) { _, _ in applySchedule() }
                }
            }

            Section("Battery") {
                Stepper(
                    "Turn off at \(draft.floor)% battery",
                    value: $draft.floor, in: 5...50, step: 5
                )
                .onChange(of: draft.floor) { _, _ in commit() }

                Toggle("Turn off in Low Power Mode", isOn: $draft.lowPowerModeRule)
                    .onChange(of: draft.lowPowerModeRule) { _, _ in commit() }

                SettingsNote(
                    "Both rules apply only on battery. Switching on manually while Low Power Mode is already active still works.")
            }

            Section("Restart") {
                Toggle("Stay on after a restart", isOn: $draft.stayOnAfterRestart)
                    .onChange(of: draft.stayOnAfterRestart) { _, _ in commit() }

                SettingsNote(
                    "Every boot clears sleep-disabled for safety. With this on, PrinceDevTools launches at login and switches Keep Awake back on after a restart.")
            }

            Section("Helper") {
                LabeledContent("Status", value: KeepAwakeText.helperStatusLabel(keepAwake.controller.helper))
                Button("Open Login Items…", action: keepAwake.openLoginItems)
                SettingsNote(
                    "Keep Awake uses a privileged helper to guard macOS's sleep-disabled setting and restore normal sleep if the app quits or crashes. It is never registered until you use Keep Awake.")
            }
        }
        .formStyle(.grouped)
    }

    private func applySchedule() {
        if scheduleEnabled {
            let start = Self.timeOfDay(from: startDate)
            let end = Self.timeOfDay(from: endDate)
            draft.schedule = ScheduleWindow(start: start, end: end, weekdays: weekdays, mode: scheduleMode)
        } else {
            draft.schedule = nil
        }
        commit()
    }

    private func commit() {
        keepAwake.updatePreferences(draft)
    }

    private static func date(for time: TimeOfDay) -> Date {
        let cal = Calendar.autoupdatingCurrent
        return cal.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: Date()) ?? Date()
    }

    private static func timeOfDay(from date: Date) -> TimeOfDay {
        let components = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        return TimeOfDay(hour: components.hour ?? 0, minute: components.minute ?? 0)
    }
}
