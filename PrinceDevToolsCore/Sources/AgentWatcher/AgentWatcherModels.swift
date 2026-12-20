import Darwin
import Foundation

/// Live execution state of a coding-agent session, ordered by user urgency.
public enum AgentState: String, Codable, Equatable, Sendable, CaseIterable {
    case waiting
    case error
    case working
    case done
    case idle

    /// Lower rank sorts first in `AgentsView` and wins when merging two sources.
    public var urgencyRank: Int {
        switch self {
        case .waiting: 0
        case .error: 1
        case .working: 2
        case .done: 3
        case .idle: 4
        }
    }

    public var displayName: String {
        switch self {
        case .waiting: "Waiting"
        case .error: "Error"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }
}

/// Where an agent session was discovered and what one-click action it supports.
public enum AgentSource: Equatable, Hashable, Sendable {
    case herdr(address: String)
    case claudeStandalone(pid: pid_t)
}

/// One live coding-agent session shown in `AgentsView`.
public struct AgentSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: AgentSource
    public let agentApp: String
    public let agentLabel: String
    public let title: String
    public let locationLabel: String
    public let cwd: String?
    public let sessionID: String?
    public let state: AgentState
    public let statusMessage: String?
    public let statusUpdatedAt: Date?

    public init(
        id: String,
        source: AgentSource,
        agentApp: String,
        agentLabel: String,
        title: String,
        locationLabel: String,
        cwd: String?,
        sessionID: String?,
        state: AgentState,
        statusMessage: String?,
        statusUpdatedAt: Date?
    ) {
        self.id = id
        self.source = source
        self.agentApp = agentApp
        self.agentLabel = agentLabel
        self.title = title
        self.locationLabel = locationLabel
        self.cwd = cwd
        self.sessionID = sessionID
        self.state = state
        self.statusMessage = statusMessage
        self.statusUpdatedAt = statusUpdatedAt
    }
}

/// Output of one subprocess-free Agent Watcher scan.
public struct AgentWatcherScan: Equatable, Sendable {
    public let sessions: [AgentSession]
    /// Every live PID discovered from `<configDir>/sessions/<pid>.json` before Herdr deduplication,
    /// so process-exit watchers clear crashed sessions even when merged into a Herdr row.
    public let watchedClaudePIDs: Set<pid_t>
    /// Active target files (`terminals.json` and live `<pid>.json` files) for file-level watching.
    public let watchedFilePaths: [String]
    public let scannedAt: Date

    public init(
        sessions: [AgentSession],
        watchedClaudePIDs: Set<pid_t>,
        watchedFilePaths: [String],
        scannedAt: Date
    ) {
        self.sessions = sessions
        self.watchedClaudePIDs = watchedClaudePIDs
        self.watchedFilePaths = watchedFilePaths
        self.scannedAt = scannedAt
    }

    public static let empty = AgentWatcherScan(
        sessions: [],
        watchedClaudePIDs: [],
        watchedFilePaths: [],
        scannedAt: Date(timeIntervalSince1970: 0))
}

/// Persisted settings for Agent Watcher.
public struct AgentWatcherSettings: Codable, Equatable, Sendable {
    public var showMenuBarAttention: Bool
    public var herdrAppPathOverride: String
    public var extraClaudeConfigDirs: [String]

    public static let `default` = AgentWatcherSettings(
        showMenuBarAttention: true,
        herdrAppPathOverride: "",
        extraClaudeConfigDirs: [])

    public init(
        showMenuBarAttention: Bool = true,
        herdrAppPathOverride: String = "",
        extraClaudeConfigDirs: [String] = []
    ) {
        self.showMenuBarAttention = showMenuBarAttention
        self.herdrAppPathOverride = herdrAppPathOverride
        self.extraClaudeConfigDirs = extraClaudeConfigDirs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            showMenuBarAttention: try container.decodeIfPresent(Bool.self, forKey: .showMenuBarAttention) ?? Self.default.showMenuBarAttention,
            herdrAppPathOverride: try container.decodeIfPresent(String.self, forKey: .herdrAppPathOverride) ?? Self.default.herdrAppPathOverride,
            extraClaudeConfigDirs: try container.decodeIfPresent([String].self, forKey: .extraClaudeConfigDirs) ?? Self.default.extraClaudeConfigDirs)
    }
}

public enum AgentWatcherTone: Equatable, Sendable {
    case info
    case yellow
}

public struct AgentWatcherMessage: Equatable, Sendable {
    public let id: String
    public let tone: AgentWatcherTone
    public let text: String
    public let detail: String?

    public init(id: String, tone: AgentWatcherTone, text: String, detail: String?) {
        self.id = id
        self.tone = tone
        self.text = text
        self.detail = detail
    }
}
