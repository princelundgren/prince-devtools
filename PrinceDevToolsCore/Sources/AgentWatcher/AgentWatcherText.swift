import Foundation

/// Presentation model for the Agents row in the main panel's `MONITORS` group.
public struct AgentsCard: Equatable, Sendable {
    public static let title = "Agents"
    public static let symbolName = "bubble.left.and.exclamationmark.bubble.right"

    public let value: String
    public let detail: String?
    public let tone: AgentWatcherTone
    public let accessibilityLabel: String

    public init(value: String, detail: String?, tone: AgentWatcherTone, accessibilityLabel: String) {
        self.value = value
        self.detail = detail
        self.tone = tone
        self.accessibilityLabel = accessibilityLabel
    }
}

/// Pure text formatting for the Agents card, rows, and menu bar attention message.
public enum AgentWatcherText {
    public static func displayAgentLabel(for app: String) -> String {
        switch app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claude-code", "claude":
            "Claude Code"
        case "antigravity", "agy":
            "Antigravity"
        case "kiro", "kiro-cli", "kiro-cli-chat":
            "Kiro"
        case "codex":
            "Codex"
        case "qwen", "qwen-code":
            "Qwen"
        case let other where !other.isEmpty:
            other.prefix(1).uppercased() + other.dropFirst()
        default:
            "Agent"
        }
    }

    public static func card(sessions: [AgentSession]) -> AgentsCard {
        let waiting = sessions.filter { $0.state == .waiting }
        let errors = sessions.filter { $0.state == .error }
        let working = sessions.filter { $0.state == .working }

        if !waiting.isEmpty {
            let value = "\(waiting.count) waiting"
            let detail: String?
            if let first = waiting.first {
                detail = first.statusMessage.map { "\(first.title): \($0)" } ?? first.title
            } else {
                detail = nil
            }
            let spoken = detail.map { "\(AgentsCard.title), \(value), \($0)" } ?? "\(AgentsCard.title), \(value)"
            return AgentsCard(value: value, detail: detail, tone: .yellow, accessibilityLabel: spoken)
        }

        if !errors.isEmpty {
            let value = errors.count == 1 ? "1 error" : "\(errors.count) errors"
            let detail = errors.first?.title
            let spoken = detail.map { "\(AgentsCard.title), \(value), \($0)" } ?? "\(AgentsCard.title), \(value)"
            return AgentsCard(value: value, detail: detail, tone: .yellow, accessibilityLabel: spoken)
        }

        if !working.isEmpty {
            let value = "\(working.count) working"
            let detail = sessions.count > working.count ? "\(sessions.count) total" : nil
            let spoken = detail.map { "\(AgentsCard.title), \(value), \($0)" } ?? "\(AgentsCard.title), \(value)"
            return AgentsCard(value: value, detail: detail, tone: .info, accessibilityLabel: spoken)
        }

        if !sessions.isEmpty {
            let value = "\(sessions.count) idle"
            return AgentsCard(
                value: value,
                detail: nil,
                tone: .info,
                accessibilityLabel: "\(AgentsCard.title), \(value)")
        }

        return AgentsCard(
            value: "None running",
            detail: nil,
            tone: .info,
            accessibilityLabel: "\(AgentsCard.title), none running")
    }

    public static func messages(
        sessions: [AgentSession],
        settings: AgentWatcherSettings
    ) -> [AgentWatcherMessage] {
        guard settings.showMenuBarAttention else { return [] }
        let waiting = sessions.filter { $0.state == .waiting }
        guard !waiting.isEmpty else { return [] }

        let text = waiting.count == 1
            ? "1 agent waiting for input"
            : "\(waiting.count) agents waiting for input"
        let detail = waiting.first.map { first in
            first.statusMessage.map { "\(first.title): \($0)" } ?? first.title
        }
        return [
            AgentWatcherMessage(
                id: "agentWatcher.waiting",
                tone: .yellow,
                text: text,
                detail: detail)
        ]
    }

    public static func elapsedText(since date: Date, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 60 { return "just now" }
        let minutes = delta / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}
