import AIUsage
import CloudLogins
import Foundation
import KeepAwake
import PanelKit
import SystemHealth

/// All messages for the main panel's `MessageArea` and status item, in panel order: System Health
/// messages first, then Cloud Logins, then Keep Awake (only when action is needed), then AI Usage.
@MainActor
func panelMessages(
    _ monitor: HealthMonitor,
    cloudLogins: CloudLoginsMonitor,
    keepAwake: KeepAwakeMonitor,
    aiUsage: AIUsageMonitor,
    locale: Locale
) -> [PanelMessage] {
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
    var awake: [PanelMessage] = []
    if let alert = KeepAwakeText.alert(controller: keepAwake.controller, changeFailed: keepAwake.changeFailed) {
        switch alert {
        case .registerHelper:
            awake.append(PanelMessage(
                id: "keepAwake.registerHelper",
                tone: .yellow,
                text: "Keep Awake is on, but its helper isn't registered",
                detail: "Register the helper so sleep is restored if the app quits.",
                opensActivityMonitor: false))
        case .approveHelper(let isOn):
            awake.append(PanelMessage(
                id: "keepAwake.approveHelper",
                tone: .yellow,
                text: isOn ? "Keep Awake is on, but its helper needs approval" : "Keep Awake helper needs approval",
                detail: "Allow PrinceDevTools in Login Items so sleep is restored if the app quits.",
                opensActivityMonitor: false))
        case .changeFailed:
            awake.append(PanelMessage(
                id: "keepAwake.changeFailed",
                tone: .red,
                text: "Keep Awake couldn't change sleep",
                detail: "Check that the Keep Awake helper is approved in Login Items.",
                opensActivityMonitor: false))
        }
    }
    let usage = AIUsageText.messages(statuses: aiUsage.statuses, settings: aiUsage.settings).map { message in
        PanelMessage(
            id: message.id,
            tone: panelTone(message.tone),
            text: message.text,
            detail: message.detail,
            opensActivityMonitor: false)
    }
    return health + logins + awake + usage
}

/// Trailing actions contributed by Cloud Logins and Keep Awake to the main panel's `MessageArea`.
@MainActor
func panelMessageActions(
    cloudLogins: CloudLoginsMonitor,
    keepAwake: KeepAwakeMonitor,
    locale: Locale
) -> [PanelMessageAction] {
    var actions = cloudLogins.coordinator.panelMessages(locale: locale).compactMap { message -> PanelMessageAction? in
        guard let title = message.actionTitle, !message.actionLoginIDs.isEmpty else { return nil }
        let ids = message.actionLoginIDs
        return PanelMessageAction(id: message.id, title: title) {
            cloudLogins.coordinator.logIn(ids)
        }
    }
    if let alert = KeepAwakeText.alert(controller: keepAwake.controller, changeFailed: keepAwake.changeFailed) {
        switch alert {
        case .registerHelper:
            actions.append(PanelMessageAction(id: "keepAwake.registerHelper", title: "Register Helper") {
                keepAwake.registerHelper()
            })
        case .approveHelper:
            actions.append(PanelMessageAction(id: "keepAwake.approveHelper", title: "Open Login Items…") {
                keepAwake.openLoginItems()
            })
        case .changeFailed:
            actions.append(PanelMessageAction(id: "keepAwake.changeFailed", title: "Open Login Items…") {
                keepAwake.openLoginItems()
            })
        }
    }
    return actions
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

func panelTone(_ tone: KeepAwakeTone) -> PanelTone {
    switch tone {
    case .info: .info
    case .green: .green
    case .yellow: .yellow
    case .red: .red
    }
}

func panelTone(_ tone: AIUsageTone) -> PanelTone {
    switch tone {
    case .notKnown: .notKnown
    case .info: .info
    case .green: .green
    case .yellow: .yellow
    case .red: .red
    }
}
