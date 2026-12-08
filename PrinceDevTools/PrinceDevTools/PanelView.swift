import AIUsage
import AppKit
import CloudLogins
import Containers
import LocalServers
import PanelKit
import SwiftUI
import SystemHealth

/// The menu bar panel: the messages, the read-only system health box and the Keep Awake, Servers,
/// Containers, Logins and AI Usage rows, or one of those tools' second views in their place; and
/// the footer.
struct PanelView: View {
    private static let width: CGFloat = 320
    /// Second views that render multi-column tables (server list, container list) need more room than the main panel.
    private static let listWidth: CGFloat = 520

    let monitor: HealthMonitor
    let servers: ServerMonitor
    let containers: ContainerMonitor
    let cloudLogins: CloudLoginsMonitor
    let keepAwake: KeepAwakeMonitor
    let aiUsage: AIUsageMonitor
    let loginsSession: PanelSession
    let updater: Updater
    let openSettings: () -> Void
    /// Add Logins…: opens Settings → Cloud Logins (Logins tab) with its `+` menu popped open.
    let addLogins: () -> Void
    /// Add Account…: opens Settings → AI Usage directly.
    let openAIUsageSettings: () -> Void
    @State private var footerHeight: CGFloat = 0

    var body: some View {
        let cards = HealthText.cards(
            monitor.readings, monitor.status, windowMinutes: monitor.settings.cpuWindowMinutes, locale: .current)
        VStack(alignment: .leading, spacing: 10) {
            if servers.isListShown {
                ServerListView(monitor: servers)
            } else if containers.isListShown {
                ContainerListView(monitor: containers)
            } else if cloudLogins.isViewShown {
                LoginsView(
                    cloudLogins: cloudLogins,
                    session: loginsSession,
                    chromeHeight: Double(footerHeight) + 42,
                    addLogins: addLogins)
            } else if keepAwake.isViewShown {
                KeepAwakeView(keepAwake: keepAwake)
            } else if aiUsage.isViewShown {
                AIUsageView(aiUsage: aiUsage, openAIUsageSettings: openAIUsageSettings)
            } else {
                MessageArea(
                    messages: panelMessages(
                        monitor, cloudLogins: cloudLogins, keepAwake: keepAwake, aiUsage: aiUsage, locale: .current),
                    openActivityMonitor: ActivityMonitor.open,
                    extraActions: panelMessageActions(cloudLogins: cloudLogins, keepAwake: keepAwake, locale: .current))
                HealthMetricsView(items: cards.map { card in
                    HealthMetricItem(
                        title: card.title,
                        tone: panelTone(card.state),
                        value: card.value,
                        detail: card.detail,
                        gauge: card.gauge,
                        accessibilityLabel: card.accessibilityLabel)
                })
                VStack(spacing: 6) {
                    KeepAwakeRowView(keepAwake: keepAwake)
                    serverRow
                    containerRow
                    loginsRow
                    aiUsageRow
                }
            }
            PanelFooter(
                updateVersion: updater.updateVersion,
                isRelaunchPostponed: updater.isRelaunchPostponed,
                viewUpdate: updater.checkForUpdates,
                openSettings: openSettings,
                quit: { NSApplication.shared.terminate(nil) })
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .padding()
        .frame(width: isListShown ? Self.listWidth : Self.width)
    }

    private var serverRow: some View {
        let card = ServerText.card(servers.scan?.servers, locale: .current)
        return ToolRowView(
            title: ServerText.title,
            systemImage: "network",
            tone: servers.scan == nil ? .notKnown : .info,
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens the server list", perform: servers.showList))
    }

    private var isListShown: Bool {
        servers.isListShown || containers.isListShown
    }

    private var containerRow: some View {
        let card = ContainerText.card(containers.scan, locale: .current)
        return ToolRowView(
            title: ContainerText.title,
            systemImage: "shippingbox",
            tone: containers.scan == nil ? .notKnown : .info,
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens the container list", perform: containers.showList))
    }

    private var loginsRow: some View {
        let card = cloudLogins.coordinator.loginsCard(locale: .current)
        return ToolRowView(
            title: LoginsCard.title,
            systemImage: "person.badge.key",
            tone: panelTone(card.tone),
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens cloud logins", perform: cloudLogins.showView))
    }

    private var aiUsageRow: some View {
        let card = AIUsageText.card(
            statuses: aiUsage.statuses,
            settings: aiUsage.settings,
            isRefreshing: aiUsage.isRefreshing)
        return ToolRowView(
            title: AIUsageCard.title,
            systemImage: AIUsageCard.symbolName,
            tone: panelTone(card.tone),
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens AI usage", perform: aiUsage.showView))
    }
}
