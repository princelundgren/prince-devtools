import Foundation

/// Supported AI coding providers tracked by `AIUsage`.
public enum AIProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case claude
    case kiro
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .kiro: "Kiro"
        case .antigravity: "Gemini (Antigravity)"
        }
    }

    public var shortName: String {
        switch self {
        case .claude: "Claude"
        case .kiro: "Kiro"
        case .antigravity: "Gemini"
        }
    }

    public var symbolName: String {
        switch self {
        case .claude: "sparkles"
        case .kiro: "bolt.horizontal.circle"
        case .antigravity: "atom"
        }
    }

    /// Hint shown in Settings when adding a custom account for this provider.
    public var sourcePathPlaceholder: String {
        switch self {
        case .claude: "Config dir (e.g. ~/.claude-work)"
        case .kiro: "Data dir or data.sqlite3 path"
        case .antigravity: "OAuth credentials JSON path"
        }
    }
}

/// One configured or auto-discovered AI provider account.
public struct AIAccountConfig: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let provider: AIProvider
    public var label: String
    public var isEnabled: Bool
    public let isAutoDiscovered: Bool
    /// Custom config directory (`CLAUDE_CONFIG_DIR`, `KIRO_DATA_DIR`) or credentials file path
    /// (Antigravity OAuth JSON). `nil` uses the provider's default local location.
    public var sourcePath: String?

    public init(
        id: UUID = UUID(),
        provider: AIProvider,
        label: String,
        isEnabled: Bool = true,
        isAutoDiscovered: Bool = false,
        sourcePath: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.isEnabled = isEnabled
        self.isAutoDiscovered = isAutoDiscovered
        self.sourcePath = sourcePath
    }

    public static func defaultAccounts() -> [AIAccountConfig] {
        AIProvider.allCases.map { provider in
            AIAccountConfig(
                id: Self.deterministicDefaultID(for: provider),
                provider: provider,
                label: "Default",
                isEnabled: true,
                isAutoDiscovered: true,
                sourcePath: nil)
        }
    }

    /// Stable UUIDs for the built-in default accounts so persisted settings stay consistent.
    public static func deterministicDefaultID(for provider: AIProvider) -> UUID {
        switch provider {
        case .claude: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!
        case .kiro: UUID(uuidString: "A1000002-0000-4000-8000-000000000002")!
        case .antigravity: UUID(uuidString: "A1000003-0000-4000-8000-000000000003")!
        }
    }
}

/// One quota or credit window reported by a provider.
public struct AIUsageWindow: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    /// Percentage of the quota used, clamped to `0...100`.
    public let usedPercent: Double
    /// Optional detail string (e.g. `"142 / 500 credits"`).
    public let detail: String?
    public let resetsAt: Date?

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        detail: String? = nil,
        resetsAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.usedPercent = min(max(usedPercent.isFinite ? usedPercent : 0, 0), 100)
        self.detail = detail
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Double {
        max(0, 100 - usedPercent)
    }
}

/// A point-in-time usage reading for one account.
public struct AIUsageSnapshot: Equatable, Sendable {
    public let accountID: UUID
    public let provider: AIProvider
    public let accountLabel: String
    public let accountEmail: String?
    public let planName: String?
    public let windows: [AIUsageWindow]
    public let fetchedAt: Date

    public init(
        accountID: UUID,
        provider: AIProvider,
        accountLabel: String,
        accountEmail: String? = nil,
        planName: String? = nil,
        windows: [AIUsageWindow],
        fetchedAt: Date
    ) {
        self.accountID = accountID
        self.provider = provider
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.planName = planName
        self.windows = windows
        self.fetchedAt = fetchedAt
    }

    /// The window with the highest percentage used.
    public var peakWindow: AIUsageWindow? {
        windows.max(by: { $0.usedPercent < $1.usedPercent })
    }

    public var highestUsedPercent: Double? {
        peakWindow?.usedPercent
    }
}

/// Current fetch state for a single account.
public enum AIAccountState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case notConfigured
    case needsKeychainAccess
    case needsSignIn(String)
    case rateLimited(retryAfter: Date?)
    case error(String)
}

/// Combined state and last-known snapshot for one account, so transient errors or 429s preserve
/// the previous reading.
public struct AIAccountStatus: Equatable, Sendable, Identifiable {
    public let config: AIAccountConfig
    public var state: AIAccountState
    public var lastSnapshot: AIUsageSnapshot?

    public var id: UUID { config.id }

    public init(
        config: AIAccountConfig,
        state: AIAccountState = .idle,
        lastSnapshot: AIUsageSnapshot? = nil
    ) {
        self.config = config
        self.state = state
        self.lastSnapshot = lastSnapshot
    }
}

/// Semantic tone for `AIUsage` cards, bars, and messages, mapped to `PanelTone` in the app.
public enum AIUsageTone: Equatable, Sendable {
    case notKnown
    case info
    case green
    case yellow
    case red
}

/// Persisted preferences for the AI Usage tool, clamped on load.
public struct AIUsageSettings: Codable, Equatable, Sendable {
    public static let refreshRange = 5...60
    public static let warningRange = 50...99
    public static let criticalRange = 60...100

    public static let defaultRefreshIntervalMinutes = 10
    public static let defaultWarningThresholdPercent = 80
    public static let defaultCriticalThresholdPercent = 95

    /// Validates a user-entered custom account path (absolute after tilde expansion, no control characters).
    public static func isValidSourcePath(_ raw: String) -> Bool {
        AIUsageSafeIO.normalizedAbsolutePath(raw) != nil
    }

    public var refreshIntervalMinutes: Int
    public var warningThresholdPercent: Int
    public var criticalThresholdPercent: Int
    public var accounts: [AIAccountConfig]

    public init(
        refreshIntervalMinutes: Int = defaultRefreshIntervalMinutes,
        warningThresholdPercent: Int = defaultWarningThresholdPercent,
        criticalThresholdPercent: Int = defaultCriticalThresholdPercent,
        accounts: [AIAccountConfig] = AIAccountConfig.defaultAccounts()
    ) {
        let clampedRefresh = min(max(refreshIntervalMinutes, Self.refreshRange.lowerBound), Self.refreshRange.upperBound)
        let clampedWarning = min(max(warningThresholdPercent, Self.warningRange.lowerBound), Self.warningRange.upperBound)
        let clampedCritical = min(
            max(max(criticalThresholdPercent, clampedWarning), Self.criticalRange.lowerBound),
            Self.criticalRange.upperBound)
        self.refreshIntervalMinutes = clampedRefresh
        self.warningThresholdPercent = clampedWarning
        self.criticalThresholdPercent = clampedCritical
        self.accounts = accounts
    }

    public var clamped: AIUsageSettings {
        AIUsageSettings(
            refreshIntervalMinutes: refreshIntervalMinutes,
            warningThresholdPercent: warningThresholdPercent,
            criticalThresholdPercent: criticalThresholdPercent,
            accounts: accounts)
    }

    public func tone(for usedPercent: Double) -> AIUsageTone {
        guard usedPercent.isFinite else { return .notKnown }
        let rounded = Int(min(max(usedPercent, 0), 100).rounded())
        if rounded >= criticalThresholdPercent {
            return .red
        }
        if rounded >= warningThresholdPercent {
            return .yellow
        }
        return .green
    }
}

/// `UserDefaults` persistence for `AIUsageSettings`.
public struct AIUsageSettingsStore: Sendable {
    private static let key = "aiUsage.settings.v1"

    public init() {}

    public func load(from defaults: UserDefaults = .standard) -> AIUsageSettings {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode(AIUsageSettings.self, from: data)
        else {
            return AIUsageSettings()
        }
        var clamped = decoded.clamped
        // Ensure all built-in providers exist in the auto-discovered list.
        let existingProviders = Set(clamped.accounts.filter(\.isAutoDiscovered).map(\.provider))
        for provider in AIProvider.allCases where !existingProviders.contains(provider) {
            clamped.accounts.append(AIAccountConfig(
                id: AIAccountConfig.deterministicDefaultID(for: provider),
                provider: provider,
                label: "Default",
                isEnabled: true,
                isAutoDiscovered: true,
                sourcePath: nil))
        }
        return clamped
    }

    public func save(_ settings: AIUsageSettings, to defaults: UserDefaults = .standard) {
        let clamped = settings.clamped
        if let data = try? JSONEncoder().encode(clamped) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
