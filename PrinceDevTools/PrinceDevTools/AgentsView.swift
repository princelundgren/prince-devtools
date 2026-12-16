import AgentWatcher
import PanelKit
import SwiftUI

/// The Agent Watcher second view: lists live coding-agent sessions across Herdr.app and standalone
/// Claude Code sorted by urgency, with one-click Focus (Herdr) or Copy (standalone).
struct AgentsView: View {
    let agents: AgentWatcherMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let banner = agents.statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if agents.sessions.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(agents.sessions) { session in
                            sessionRow(session)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
    }

    private var header: some View {
        ZStack {
            ListHeader(title: AgentsCard.title, back: agents.hideView)
            HStack(spacing: 8) {
                Spacer()
                if agents.isFocusing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button(action: agents.refreshNow) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Refresh running agents")
                    .accessibilityLabel("Refresh running agents")
                }
            }
            .padding(.bottom, 4)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No running agent sessions")
                .font(.subheadline.weight(.medium))
            Text("Watches live sessions in Herdr.app and standalone Claude Code (~/.claude/sessions). Sessions waiting for input or approval appear at the top.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sessionRow(_ session: AgentSession) -> some View {
        let isHerdr: Bool = if case .herdr = session.source { true } else { false }
        let hasCWD = !(session.cwd?.isEmpty ?? true)
        let canPerformPrimary = isHerdr || hasCWD
        let isCopied = agents.copiedSessionID == session.id

        return Button {
            agents.performPrimaryAction(for: session)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(statusColor(for: session.state))
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(session.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(session.agentLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary))
                        Spacer(minLength: 4)
                        if let updatedAt = session.statusUpdatedAt {
                            Text(AgentWatcherText.elapsedText(since: updatedAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(subtitle(for: session))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let message = session.statusMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(session.state == .waiting || session.state == .error
                                ? statusColor(for: session.state) : .secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 6)

                if canPerformPrimary || isCopied {
                    Text(actionLabel(isHerdr: isHerdr, isCopied: isCopied))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isHerdr ? PanelColor.link : .secondary)
                        .padding(.top, 2)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowBackground(for: session.state)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled((isHerdr && agents.isFocusing) || !canPerformPrimary)
        .accessibilityLabel(accessibilityLabel(for: session))
        .accessibilityHint(accessibilityHint(isHerdr: isHerdr, canPerformPrimary: canPerformPrimary))
        .contextMenu {
            if isHerdr {
                Button("Focus in Herdr") {
                    agents.performPrimaryAction(for: session)
                }
            }
            if session.cwd != nil {
                Button("Copy Folder Path") {
                    agents.copyPath(for: session)
                }
                Button("Show in Finder") {
                    agents.revealInFinder(for: session)
                }
            }
            if session.sessionID != nil {
                Button("Copy Session ID") {
                    agents.copySessionID(for: session)
                }
            }
        }
    }

    private func subtitle(for session: AgentSession) -> String {
        let stateLabel = session.state.displayName
        let showLocation = !session.locationLabel.isEmpty && session.locationLabel != session.title
        if let cwd = session.cwd, !cwd.isEmpty {
            let shortCWD = abbreviateHome(cwd)
            if showLocation && session.locationLabel != shortCWD
                && !shortCWD.hasSuffix("/" + session.locationLabel)
            {
                return "\(stateLabel) · \(session.locationLabel) · \(shortCWD)"
            }
            return "\(stateLabel) · \(shortCWD)"
        }
        return showLocation ? "\(stateLabel) · \(session.locationLabel)" : stateLabel
    }

    private func accessibilityHint(isHerdr: Bool, canPerformPrimary: Bool) -> String {
        guard canPerformPrimary else { return "" }
        return isHerdr ? "Focuses this terminal in Herdr" : "Copies the session folder path"
    }

    private func actionLabel(isHerdr: Bool, isCopied: Bool) -> String {
        if isCopied { return "Copied" }
        return isHerdr ? "Focus" : "Copy"
    }

    private func statusColor(for state: AgentState) -> Color {
        switch state {
        case .waiting: PanelTone.yellow.color
        case .error: PanelTone.red.color
        case .working: PanelTone.green.color
        case .done, .idle: .secondary
        }
    }

    private func rowBackground(for state: AgentState) -> Color {
        switch state {
        case .waiting: PanelTone.yellow.color.opacity(0.12)
        case .error: PanelTone.red.color.opacity(0.10)
        case .working, .done, .idle: Color.secondary.opacity(0.08)
        }
    }

    private func accessibilityLabel(for session: AgentSession) -> String {
        var parts = [session.title, session.agentLabel, session.state.displayName]
        if let message = session.statusMessage {
            parts.append(message)
        }
        return parts.joined(separator: ", ")
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
