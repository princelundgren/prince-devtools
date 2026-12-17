import AgentWatcher
import AIUsage
import CloudLogins
import Foundation
import KeepAwake
import PanelKit
import PullRequests
import SystemHealth

/// All attention messages for the menu bar status item and its accessibility label, in panel order:
/// System Health first, then Cloud Logins, then Keep Awake (only when action is needed), then AI Usage,
/// then Agent Watcher (when sessions are waiting for input), then Pull Requests.
@MainActor
func panelMessages(
    _ monitor: HealthMonitor,
    cloudLogins: CloudLoginsMonitor,
    keepAwake: KeepAwakeMonitor,
    aiUsage: AIUsageMonitor,
    agents: AgentWatcherMonitor,
    pullRequests: PullRequestsMonitor,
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
    let waitingAgents = AgentWatcherText.messages(sessions: agents.sessions, settings: agents.settings).map { message in
        PanelMessage(
            id: message.id,
            tone: panelTone(message.tone),
            text: message.text,
            detail: message.detail,
            opensActivityMonitor: false)
    }
    let prMessages = PullRequestsText.messages(scan: pullRequests.scan, settings: pullRequests.settings).map { message in
        PanelMessage(
            id: message.id,
            tone: panelTone(message.tone),
            text: message.text,
            detail: message.detail,
            opensActivityMonitor: false)
    }
    return health + logins + awake + usage + waitingAgents + prMessages
}

/// Compact inline notes for `HealthMetricsView` when a System Health alert carries context
/// not already visible inside the 1×4 metric cells (thermal warnings and top-process culprits).
@MainActor
func healthStripNotes(_ monitor: HealthMonitor, locale: Locale) -> [String] {
    var notes: [String] = []
    for message in monitor.status.messages {
        if case .thermal = message {
            notes.append(HealthText.message(message, locale: locale))
        } else if let culprit = monitor.culprits[message.cause] {
            notes.append(HealthText.culprit(culprit, locale: locale))
        }
    }
    return notes
}

/// Inline helper action for the Keep Awake control card when the privileged helper needs attention.
@MainActor
func keepAwakeInlineAction(_ keepAwake: KeepAwakeMonitor) -> (title: String, perform: @MainActor () -> Void)? {
    guard let alert = KeepAwakeText.alert(
        controller: keepAwake.controller,
        changeFailed: keepAwake.changeFailed
    ) else {
        return nil
    }
    switch alert {
    case .registerHelper:
        return ("Register Helper", keepAwake.registerHelper)
    case .approveHelper, .changeFailed:
        return ("Open Login Items…", keepAwake.openLoginItems)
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

func panelTone(_ tone: AgentWatcherTone) -> PanelTone {
    switch tone {
    case .info: .info
    case .yellow: .yellow
    }
}

func panelTone(_ tone: PullRequestsTone) -> PanelTone {
    switch tone {
    case .notKnown: .notKnown
    case .info: .info
    case .yellow: .yellow
    case .red: .red
    }
}
