import Foundation

/// Tone of the Keep Awake card and alert, mapped to `PanelKit.PanelTone` in the app target.
public enum KeepAwakeTone: Equatable, Sendable {
    case info
    case green
    case yellow
    case red
}

/// Content for the Keep Awake card in the main panel.
public struct KeepAwakeCard: Equatable, Sendable {
    public static let title = "Keep Awake"

    public let tone: KeepAwakeTone
    public let value: String
    public let detail: String?
    public let accessibilityLabel: String
    public let toggleAccessibilityHint: String
}

/// An actionable Keep Awake alert for the panel's message area and menu bar attention icon.
/// Staying awake intentionally returns `nil` — only issues needing user action raise an alert.
public enum KeepAwakeAlert: Equatable, Sendable {
    case registerHelper
    case approveHelper(isOn: Bool)
    case changeFailed
}

/// Notification category and action identifiers for Keep Awake.
public enum KeepAwakeNotificationID {
    public static let scheduleOnCategory = "KEEP_AWAKE_SCHEDULE_ON"
    public static let scheduleOffCategory = "KEEP_AWAKE_SCHEDULE_OFF"
    public static let infoCategory = "KEEP_AWAKE_INFO"
    public static let turnOnAction = "KEEP_AWAKE_TURN_ON"
    public static let turnOffAction = "KEEP_AWAKE_TURN_OFF"
}

/// Ready-to-post notification text and category for a `Notice`.
public struct KeepAwakeNotificationContent: Equatable, Sendable {
    public let title: String
    public let body: String
    public let categoryIdentifier: String
}

/// Pure presentation wording for Keep Awake's card, second view, alerts and notifications.
public enum KeepAwakeText {
    /// Builds the main-panel card model.
    public static func card(
        controller: Controller,
        changeFailed: Bool,
        now: Date,
        calendar: Calendar,
        locale: Locale = .current
    ) -> KeepAwakeCard {
        let value = controller.isOn ? "On" : "Off"
        let tone: KeepAwakeTone
        if changeFailed {
            tone = .red
        } else if controller.isOn && !controller.isProtected {
            tone = .yellow
        } else if controller.isProtected {
            tone = .green
        } else if controller.helper == .requiresApproval {
            tone = .yellow
        } else {
            tone = .info
        }

        let detail = cardDetail(
            controller: controller,
            changeFailed: changeFailed,
            now: now,
            calendar: calendar,
            locale: locale)

        let accessibilityLabel = detail.map { "\(KeepAwakeCard.title): \(value), \($0)" }
            ?? "\(KeepAwakeCard.title): \(value)"
        let toggleHint = controller.isOn ? "Turns Keep Awake off" : "Turns Keep Awake on"
        return KeepAwakeCard(
            tone: tone,
            value: value,
            detail: detail,
            accessibilityLabel: accessibilityLabel,
            toggleAccessibilityHint: toggleHint)
    }

    /// Builds the single-line status text shown in the Keep Awake second view.
    public static func statusLine(
        controller: Controller,
        changeFailed: Bool,
        now: Date,
        calendar: Calendar,
        locale: Locale = .current
    ) -> String {
        if changeFailed {
            return "Couldn't change sleep"
        }
        if controller.isOn {
            if !controller.isProtected {
                return controller.helper == .notRegistered
                    ? "On · Helper not registered"
                    : "On · Approve in Login Items"
            }
            if let end = controller.state.timerEnd {
                return "Awake · off in \(formatCountdown(remaining: end.timeIntervalSince(now)))"
            }
            if let endTime = scheduledEndText(controller: controller, now: now, calendar: calendar, locale: locale) {
                return "Awake · off at \(endTime)"
            }
            return "Awake"
        }
        if controller.helper == .requiresApproval {
            return "Approve in Login Items"
        }
        if let reason = controller.state.lastOffReason, let text = offReasonStatus(reason) {
            return text
        }
        if let startWhen = nextScheduledStartText(controller: controller, now: now, calendar: calendar, locale: locale) {
            return "Auto-on \(startWhen)"
        }
        return "Off"
    }

    /// Returns an alert for the message area / menu bar icon only when user action is needed.
    public static func alert(controller: Controller, changeFailed: Bool) -> KeepAwakeAlert? {
        if changeFailed {
            return .changeFailed
        }
        if controller.isOn && !controller.isProtected {
            return controller.helper == .notRegistered
                ? .registerHelper
                : .approveHelper(isOn: true)
        }
        if controller.helper == .requiresApproval {
            return .approveHelper(isOn: false)
        }
        return nil
    }

    /// Formats a remaining duration as `H:MM` (≥ 1 hour) or `M:SS` (< 1 hour).
    public static func formatCountdown(remaining: TimeInterval) -> String {
        let totalSeconds = max(0, Int(remaining.rounded(.up)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            let roundedMinutes = (totalSeconds + 59) / 60
            return "\(roundedMinutes / 60):\(String(format: "%02d", roundedMinutes % 60))"
        }
        return "\(minutes):\(String(format: "%02d", seconds))"
    }

    /// Notification title, body and category for a controller `Notice`.
    public static func notificationContent(for notice: Notice) -> KeepAwakeNotificationContent {
        switch notice {
        case .turnedOff(let reason):
            switch reason {
            case .battery(let charge):
                KeepAwakeNotificationContent(
                    title: "Keep Awake turned off",
                    body: "Battery reached \(charge)%.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            case .lowPowerMode:
                KeepAwakeNotificationContent(
                    title: "Keep Awake turned off",
                    body: "Low Power Mode was turned on while on battery.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            case .helperRestored:
                KeepAwakeNotificationContent(
                    title: "Sleep restored",
                    body: "The Keep Awake helper restored normal sleep after PrinceDevTools exited.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            case .timer:
                KeepAwakeNotificationContent(
                    title: "Keep Awake turned off",
                    body: "The timer ended.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            case .schedule:
                KeepAwakeNotificationContent(
                    title: "Keep Awake turned off",
                    body: "The scheduled window ended.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            case .user, .staleAfterBoot:
                KeepAwakeNotificationContent(
                    title: "Keep Awake turned off",
                    body: "Normal sleep is enabled.",
                    categoryIdentifier: KeepAwakeNotificationID.infoCategory)
            }
        case .approveHelper:
            KeepAwakeNotificationContent(
                title: "Approve Keep Awake helper",
                body: "Allow PrinceDevTools in System Settings → Login Items to keep this Mac awake.",
                categoryIdentifier: KeepAwakeNotificationID.infoCategory)
        case .couldNotChange:
            KeepAwakeNotificationContent(
                title: "Couldn't change sleep",
                body: "The Keep Awake helper couldn't update the system sleep setting.",
                categoryIdentifier: KeepAwakeNotificationID.infoCategory)
        case .scheduleReminder(.start):
            KeepAwakeNotificationContent(
                title: "Keep Awake schedule started",
                body: "Turn Keep Awake on for your scheduled window?",
                categoryIdentifier: KeepAwakeNotificationID.scheduleOnCategory)
        case .scheduleReminder(.end):
            KeepAwakeNotificationContent(
                title: "Keep Awake schedule ended",
                body: "Turn Keep Awake off so this Mac can sleep?",
                categoryIdentifier: KeepAwakeNotificationID.scheduleOffCategory)
        }
    }

    /// Helper registration status text for Settings → Keep Awake.
    public static func helperStatusLabel(_ status: HelperStatus) -> String {
        switch status {
        case .enabled: "Approved"
        case .requiresApproval: "Needs approval in Login Items"
        case .notRegistered: "Not registered (registers on first use)"
        }
    }

    // MARK: - Private

    private static func cardDetail(
        controller: Controller,
        changeFailed: Bool,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String? {
        if changeFailed { return "Couldn't change sleep" }
        if controller.isOn {
            if !controller.isProtected {
                return controller.helper == .notRegistered ? "Helper not registered" : "Approve in Login Items"
            }
            if let end = controller.state.timerEnd {
                return "Off in \(formatCountdown(remaining: end.timeIntervalSince(now)))"
            }
            if let endTime = scheduledEndText(controller: controller, now: now, calendar: calendar, locale: locale) {
                return "Off at \(endTime)"
            }
            return "Until turned off"
        }
        if controller.helper == .requiresApproval { return "Approve in Login Items" }
        if let reason = controller.state.lastOffReason {
            switch reason {
            case .battery(let charge): return "Battery at \(charge)%"
            case .lowPowerMode: return "Low Power Mode"
            case .helperRestored: return "Sleep restored"
            case .user, .timer, .schedule, .staleAfterBoot: break
            }
        }
        if let startWhen = nextScheduledStartText(controller: controller, now: now, calendar: calendar, locale: locale) {
            return "On \(startWhen)"
        }
        return nil
    }

    private static func offReasonStatus(_ reason: OffReason) -> String? {
        switch reason {
        case .battery(let charge): "Turned off: battery at \(charge)%"
        case .lowPowerMode: "Turned off: Low Power Mode"
        case .helperRestored: "Sleep restored after exit"
        case .user, .timer, .schedule, .staleAfterBoot: nil
        }
    }

    private static func scheduledEndText(
        controller: Controller, now: Date, calendar: Calendar, locale: Locale
    ) -> String? {
        guard let window = controller.preferences.schedule,
              window.mode == .automatic,
              controller.state.origin == .schedule,
              let next = window.nextBoundary(after: now, calendar: calendar),
              next.kind == .end
        else { return nil }
        return formatTime(next.date, locale: locale, calendar: calendar)
    }

    private static func nextScheduledStartText(
        controller: Controller, now: Date, calendar: Calendar, locale: Locale
    ) -> String? {
        guard let window = controller.preferences.schedule,
              window.mode == .automatic,
              let next = window.nextBoundary(after: now, calendar: calendar),
              next.kind == .start
        else { return nil }
        let time = formatTime(next.date, locale: locale, calendar: calendar)
        if isWithinOneDay(next.date, of: now, calendar: calendar) {
            return "at \(time)"
        }
        let weekday = formatWeekday(next.date, locale: locale, calendar: calendar)
        return "\(weekday) at \(time)"
    }

    private static func isWithinOneDay(_ date: Date, of now: Date, calendar: Calendar) -> Bool {
        guard let oneDayLater = calendar.date(byAdding: .day, value: 1, to: now) else { return false }
        return calendar.compare(date, to: oneDayLater, toGranularity: .minute) == .orderedAscending
    }

    private static func formatTime(_ date: Date, locale: Locale, calendar: Calendar) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted,
                time: .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone))
    }

    private static func formatWeekday(_ date: Date, locale: Locale, calendar: Calendar) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone,
                capitalizationContext: .middleOfSentence)
            .weekday(.abbreviated))
    }
}
