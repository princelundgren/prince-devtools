import CloudLogins
import Foundation
import PanelKit
import SystemHealth

/// All messages for the main panel's `MessageArea` and status item, in panel order: System Health
/// messages first, then Cloud Logins messages.
@MainActor
func panelMessages(_ monitor: HealthMonitor, cloudLogins: CloudLoginsMonitor, locale: Locale) -> [PanelMessage] {
    let health = monitor.status.messages.map { message in
        PanelMessage(
            id: String(describing: message.cause),
            tone: .red,
            text: HealthText.message(message, locale: locale),
            detail: monitor.culprits[message.cause].map { HealthText.culprit($0, locale: locale) },
            opensActivityMonitor: message.opensActivityMonitor)
    }
    let logins = cloudLogins.coordinator.panelMessages(locale: locale).map { message in
        PanelMessage(
            id: message.id,
            tone: panelTone(message.tone),
            text: message.text,
            detail: message.detail,
            opensActivityMonitor: false)
    }
    return health + logins
}

/// Trailing actions contributed by Cloud Logins to the main panel's `MessageArea`.
@MainActor
func cloudLoginsMessageActions(_ cloudLogins: CloudLoginsMonitor, locale: Locale) -> [PanelMessageAction] {
    cloudLogins.coordinator.panelMessages(locale: locale).compactMap { message in
        guard let title = message.actionTitle, !message.actionLoginIDs.isEmpty else { return nil }
        let ids = message.actionLoginIDs
        return PanelMessageAction(id: message.id, title: title) {
            cloudLogins.coordinator.logIn(ids)
        }
    }
}

func panelTone(_ state: CardState) -> PanelTone {
    switch state {
    case .notKnown: .notKnown
    case .green: .green
    case .yellow: .yellow
    case .red: .red
    }
}

func panelTone(_ tone: LoginsCardTone) -> PanelTone {
    switch tone {
    case .notKnown: .notKnown
    case .info: .info
    case .green: .green
    case .yellow: .yellow
    case .red: .red
    }
}

func panelTone(_ tone: CloudLoginsMessageTone) -> PanelTone {
    switch tone {
    case .yellow: .yellow
    case .red: .red
    }
}
