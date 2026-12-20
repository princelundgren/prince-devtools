import Foundation

public enum AgentKind: String, Codable, CaseIterable, Hashable, Sendable {
    case claude
    case kiro
    case antigravity

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .kiro: "Kiro"
        case .antigravity: "Antigravity"
        }
    }

    public var shortName: String {
        switch self {
        case .claude: "Claude"
        case .kiro: "Kiro"
        case .antigravity: "agy"
        }
    }

    public var symbolName: String {
        switch self {
        case .claude: "sparkle"
        case .kiro: "bolt.horizontal"
        case .antigravity: "sparkles"
        }
    }
}

public enum TerminalKind: String, Codable, CaseIterable, Hashable, Sendable {
    case orca
    case herdr

    public var displayName: String {
        switch self {
        case .orca: "Orca"
        case .herdr: "Herdr"
        }
    }
}

public struct SavedSession: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let agent: AgentKind
    public let sessionID: String
    public let cwd: String
    public let worktreeRoot: String?
    public let worktreeName: String?
    public let claudeConfigDir: String?
    public let trustAllTools: Bool
    public let title: String?
    public let terminal: TerminalKind
    public let terminalHandle: String
    public let terminalTabTitle: String?
    public let terminalSpaceID: String?
    public let terminalSpaceName: String?

    public var id: String {
        "\(agent.rawValue):\(sessionID)"
    }

    /// Directory to `cd` into (or pass as the workspace root) when restoring.
    public var launchDirectory: String {
        worktreeRoot ?? cwd
    }

    /// Display label for the session: explicit title, tab title, or last folder component.
    public var displayTitle: String {
        for candidate in [title, terminalTabTitle] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? cwd : name
    }

    public init(
        agent: AgentKind,
        sessionID: String,
        cwd: String,
        worktreeRoot: String? = nil,
        worktreeName: String? = nil,
        claudeConfigDir: String? = nil,
        trustAllTools: Bool = false,
        title: String? = nil,
        terminal: TerminalKind,
        terminalHandle: String,
        terminalTabTitle: String? = nil,
        terminalSpaceID: String? = nil,
        terminalSpaceName: String? = nil
    ) {
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.worktreeRoot = worktreeRoot
        self.worktreeName = worktreeName
        self.claudeConfigDir = claudeConfigDir
        self.trustAllTools = trustAllTools
        self.title = title
        self.terminal = terminal
        self.terminalHandle = terminalHandle
        self.terminalTabTitle = terminalTabTitle
        self.terminalSpaceID = terminalSpaceID
        self.terminalSpaceName = terminalSpaceName
    }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public let savedAt: Date
    public let sessions: [SavedSession]
    public let bootID: String?
    public let pendingPriorBootIDs: [String]?

    public init(
        savedAt: Date,
        sessions: [SavedSession],
        bootID: String? = nil,
        pendingPriorBootIDs: [String]? = nil
    ) {
        self.savedAt = savedAt
        self.sessions = sessions
        self.bootID = bootID
        self.pendingPriorBootIDs = pendingPriorBootIDs
    }
}

public enum SessionStatus: Equatable, Sendable {
    case live
    case restorable
    case missingFolder
}

public struct SessionRestoreSettings: Codable, Equatable, Sendable {
    public static let minIntervalMinutes = 1
    public static let maxIntervalMinutes = 30
    public static let defaultIntervalMinutes = 5

    public var autoSnapshotEnabled: Bool
    public var snapshotIntervalMinutes: Int
    public var orcaPathOverride: String
    public var hcPathOverride: String
    public var herdrAppPathOverride: String

    public init(
        autoSnapshotEnabled: Bool = true,
        snapshotIntervalMinutes: Int = defaultIntervalMinutes,
        orcaPathOverride: String = "",
        hcPathOverride: String = "",
        herdrAppPathOverride: String = ""
    ) {
        self.autoSnapshotEnabled = autoSnapshotEnabled
        self.snapshotIntervalMinutes = min(
            max(snapshotIntervalMinutes, Self.minIntervalMinutes),
            Self.maxIntervalMinutes)
        self.orcaPathOverride = orcaPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hcPathOverride = hcPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        self.herdrAppPathOverride = herdrAppPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func clamped() -> SessionRestoreSettings {
        SessionRestoreSettings(
            autoSnapshotEnabled: autoSnapshotEnabled,
            snapshotIntervalMinutes: snapshotIntervalMinutes,
            orcaPathOverride: orcaPathOverride,
            hcPathOverride: hcPathOverride,
            herdrAppPathOverride: herdrAppPathOverride)
    }

    public var snapshotInterval: TimeInterval {
        TimeInterval(snapshotIntervalMinutes * 60)
    }

    public static func load(from defaults: UserDefaults = .standard) -> SessionRestoreSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SessionRestoreSettings.self, from: data)
        else {
            return SessionRestoreSettings()
        }
        return decoded.clamped()
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(clamped()) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    public static let storageKey = "sessionRestoreSettings.v1"
}
