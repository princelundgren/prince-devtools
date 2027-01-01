import AgentWatcher
import AIUsage
import AppKit
import BuildFolders
import CloudLogins
import Containers
import GitWork
import LocalServers
import PanelKit
import PullRequests
import SessionRestore
import SwiftUI
import SystemHealth

/// The menu bar panel: a uniform 520 pt Control Center bento layout (tactile Controls on the left
/// and a calm grouped Monitors list on the right at the top for a short mouse move, with a 1×4
/// read-only System Health strip at the bottom), or one of the tools' second views in its place,
/// plus an update banner only while a Sparkle update is ready.
struct PanelView: View {
    private static let width: CGFloat = 520
    private static let controlsColumnWidth: CGFloat = 216

    let monitor: HealthMonitor
    let servers: ServerMonitor
    let containers: ContainerMonitor
    let cloudLogins: CloudLoginsMonitor
    let keepAwake: KeepAwakeMonitor
    let aiUsage: AIUsageMonitor
    let sessions: SessionRestoreMonitor
    let agents: AgentWatcherMonitor
    let gitWork: GitWorkMonitor
    let pullRequests: PullRequestsMonitor
    let buildFolders: BuildFoldersMonitor
    let loginsSession: PanelSession
    let updater: Updater
    /// Add Logins…: opens Settings → Cloud Logins (Logins tab) with its `+` menu popped open.
    let addLogins: () -> Void
    /// Open Settings…: opens Settings → AI Usage directly.
    let openAIUsageSettings: () -> Void
    /// Add Folders…: opens Settings → Git Work directly.
    let openGitWorkSettings: () -> Void
    /// Open Settings…: opens Settings → Pull Requests directly.
    let openPullRequestsSettings: () -> Void
    @State private var updateBannerHeight: CGFloat = 0

    var body: some View {
        let cards = HealthText.cards(
            monitor.readings, monitor.status, windowMinutes: monitor.settings.cpuWindowMinutes, locale: .current)
        let loginsChromeHeight = updater.updateVersion == nil ? 32.0 : Double(updateBannerHeight) + 44.0
        VStack(alignment: .leading, spacing: 12) {
            if servers.isListShown {
                ServerListView(monitor: servers)
            } else if containers.isListShown {
                ContainerListView(monitor: containers)
            } else if cloudLogins.isViewShown {
                LoginsView(
                    cloudLogins: cloudLogins,
                    session: loginsSession,
                    chromeHeight: loginsChromeHeight,
                    addLogins: addLogins)
            } else if keepAwake.isViewShown {
                KeepAwakeView(keepAwake: keepAwake)
            } else if aiUsage.isViewShown {
                AIUsageView(aiUsage: aiUsage, openAIUsageSettings: openAIUsageSettings)
            } else if sessions.isViewShown {
                SessionsView(sessions: sessions)
            } else if agents.isViewShown {
                AgentsView(agents: agents)
            } else if gitWork.isViewShown {
                GitWorkView(gitWork: gitWork, openGitWorkSettings: openGitWorkSettings)
            } else if buildFolders.isViewShown {
                BuildFoldersView(buildFolders: buildFolders, openGitWorkSettings: openGitWorkSettings)
            } else if pullRequests.isViewShown {
                PullRequestsView(
                    pullRequests: pullRequests,
                    openPullRequestsSettings: openPullRequestsSettings)
            } else {
                bentoColumns
                systemHealthSection(cards: cards)
            }
            if let updateVersion = updater.updateVersion {
                updateBanner(version: updateVersion)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { updateBannerHeight = $0 }
            }
        }
        .padding()
        .frame(width: Self.width)
        .onChange(of: monitor.status.disk == .red) { _, isLow in
            if isLow { buildFolders.diskBecameLow() }
        }
    }

    private func updateBanner(version: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Text(panelFooterUpdateText(version: version, isRelaunchPostponed: updater.isRelaunchPostponed))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !updater.isRelaunchPostponed {
                    Button("View…", action: updater.checkForUpdates)
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        }
    }

    private func systemHealthSection(cards: [HealthCard]) -> some View {
        let showsActivityMonitor = monitor.status.messages.contains(where: \.opensActivityMonitor)
        return VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader("SYSTEM") {
                if showsActivityMonitor {
                    Button(action: ActivityMonitor.open) {
                        HStack(spacing: 3) {
                            Text("Activity Monitor")
                            Image(systemName: "arrow.up.forward")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .font(.caption)
                        .foregroundStyle(PanelColor.link)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityHint("Opens Activity Monitor")
                }
            }
            HealthMetricsView(
                items: cards.map { card in
                    HealthMetricItem(
                        title: card.title,
                        tone: panelTone(card.state),
                        value: card.value,
                        detail: card.detail,
                        gauge: card.gauge,
                        accessibilityLabel: card.accessibilityLabel)
                },
                notes: healthStripNotes(monitor, locale: .current),
                link: largestBuildFolderLink)
        }
    }

    private var largestBuildFolderLink: HealthMetricLink? {
        guard monitor.status.disk == .red,
              let note = BuildFolderText.diskNote(buildFolders.scans.latest, locale: .current)
        else { return nil }
        return HealthMetricLink(
            text: note,
            action: CardAction(accessibilityHint: "Opens build folders", perform: buildFolders.showView))
    }

    private var bentoColumns: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                PanelSectionHeader("CONTROLS")
                VStack(spacing: 8) {
                    KeepAwakeCardView(keepAwake: keepAwake)
                    LoginsControlCard(cloudLogins: cloudLogins)
                    SessionsControlCard(sessions: sessions)
                }
            }
            .frame(width: Self.controlsColumnWidth)

            VStack(alignment: .leading, spacing: 6) {
                PanelSectionHeader("MONITORS")
                ToolGroupView {
                    serverRow
                    ToolGroupDivider()
                    containerRow
                    ToolGroupDivider()
                    aiUsageRow
                    ToolGroupDivider()
                    agentsRow
                    ToolGroupDivider()
                    gitWorkRow
                    ToolGroupDivider()
                    buildFoldersRow
                    ToolGroupDivider()
                    pullRequestsRow
                }
            }
            .frame(maxWidth: .infinity)
        }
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

    private var agentsRow: some View {
        let card = AgentWatcherText.card(sessions: agents.sessions)
        return ToolRowView(
            title: AgentsCard.title,
            systemImage: AgentsCard.symbolName,
            tone: panelTone(card.tone),
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens running agents", perform: agents.showView))
    }

    private var gitWorkRow: some View {
        let card = GitWorkText.card(
            settings: gitWork.settings,
            scan: gitWork.scan,
            isScanning: gitWork.isScanning)
        return ToolRowView(
            title: GitWorkCard.title,
            systemImage: GitWorkCard.symbolName,
            tone: card.isUnknown ? .notKnown : .info,
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens Git repositories and worktrees", perform: gitWork.showView))
    }

    private var buildFoldersRow: some View {
        let card = BuildFolderText.card(
            buildFolders.scans.latest, isScanning: buildFolders.scans.isScanning, locale: .current)
        return ToolRowView(
            title: BuildFolderText.title,
            systemImage: BuildFolderText.symbolName,
            tone: card.isUnknown ? .notKnown : .info,
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens build folders", perform: buildFolders.showView))
    }

    private var pullRequestsRow: some View {
        let card = PullRequestsText.card(
            settings: pullRequests.settings,
            scan: pullRequests.scan,
            error: pullRequests.error)
        return ToolRowView(
            title: PullRequestsCard.title,
            systemImage: PullRequestsCard.symbolName,
            tone: panelTone(card.tone),
            value: card.value,
            detail: card.detail,
            accessibilityLabel: card.accessibilityLabel,
            action: CardAction(accessibilityHint: "Opens pull requests", perform: pullRequests.showView))
    }
}

/// Tactile control card for Cloud Logins: shows status and opens `LoginsView`, with an inline
/// **Log In** button whenever one or more due sessions can be logged in right away.
private struct LoginsControlCard: View {
    let cloudLogins: CloudLoginsMonitor
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let card = cloudLogins.coordinator.loginsCard(locale: .current)
        let messages = cloudLogins.coordinator.panelMessages(locale: .current)
        let dueMessage = messages.first { $0.actionTitle != nil && !$0.actionLoginIDs.isEmpty }
        let errorMessage = messages.first { $0.tone == .red && $0.actionTitle == nil }
        let tone: PanelTone = errorMessage != nil ? .red : panelTone(card.tone)
        let isAttention = tone == .yellow || tone == .red
        let detail = errorMessage?.text ?? card.detail
        let accessibilityLabel = errorMessage.map { "\(LoginsCard.title): \($0.text)" } ?? card.accessibilityLabel

        VStack(alignment: .leading, spacing: 6) {
            Button(action: cloudLogins.showView) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: isAttention ? tone.symbolName : "person.badge.key")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(isAttention ? tone.color : .secondary)
                            .frame(width: 18, alignment: .center)

                        Text(LoginsCard.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(card.value)
                            .font(.caption.weight(isAttention ? .medium : .regular))
                            .foregroundStyle(isAttention ? tone.color : .secondary)
                            .lineLimit(1)
                            .layoutPriority(1)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isHovered ? .secondary : .tertiary)
                    }

                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(colorScheme == .light && isAttention ? .primary : .secondary)
                            .lineLimit(errorMessage == nil ? 1 : 2)
                            .truncationMode(errorMessage == nil ? .middle : .tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("Opens cloud logins")
            .accessibilityAddTraits(.isButton)

            if let dueMessage, let actionTitle = dueMessage.actionTitle {
                let ids = dueMessage.actionLoginIDs
                Button(actionTitle) {
                    cloudLogins.coordinator.logIn(ids)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill(tone: tone, isAttention: isAttention), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor(tone: tone, isAttention: isAttention), lineWidth: 1)
        )
    }

    private func cardFill(tone: PanelTone, isAttention: Bool) -> AnyShapeStyle {
        if isAttention {
            return AnyShapeStyle(tone.color.opacity(isHovered ? 0.16 : 0.10))
        }
        return isHovered ? AnyShapeStyle(.quaternary.opacity(0.85)) : AnyShapeStyle(.quinary.opacity(0.85))
    }

    private func borderColor(tone: PanelTone, isAttention: Bool) -> Color {
        if isAttention {
            return tone.color.opacity(isHovered ? 0.36 : 0.22)
        }
        return Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.16 : 0.14) : (colorScheme == .dark ? 0.10 : 0.08))
    }
}

/// Tactile control card for Session Restore: shows live or restorable session counts and opens
/// `SessionsView`, with an inline **Restore** button whenever saved sessions are ready to restore.
private struct SessionsControlCard: View {
    let sessions: SessionRestoreMonitor
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let card = SessionRestoreText.card(
            snapshot: sessions.snapshot,
            liveSessionIDs: sessions.liveSessionIDs,
            directoryExists: { sessions.existingDirectories.contains($0) },
            isRestoring: sessions.isRestoring)

        VStack(alignment: .leading, spacing: 6) {
            Button(action: sessions.showView) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: SessionsCard.symbolName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, alignment: .center)

                        Text(SessionsCard.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(card.value)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isHovered ? .secondary : .tertiary)
                    }

                    if let detail = card.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.accessibilityLabel)
            .accessibilityHint("Opens saved agent sessions")
            .accessibilityAddTraits(.isButton)

            if card.restorableCount > 0 && !sessions.isRestoring {
                Button(SessionRestoreText.restoreButtonTitle(restorableCount: card.restorableCount)) {
                    sessions.restoreAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isHovered ? AnyShapeStyle(.quaternary.opacity(0.85)) : AnyShapeStyle(.quinary.opacity(0.85)),
            in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.16 : 0.14) : (colorScheme == .dark ? 0.10 : 0.08)),
                    lineWidth: 1)
        )
    }
}
