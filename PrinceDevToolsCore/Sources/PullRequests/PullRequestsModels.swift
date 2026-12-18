import Foundation

/// Role a pull request matched in the combined GitHub search query.
public enum PullRequestRole: String, Codable, Hashable, Sendable, CaseIterable {
    case authored
    case reviewRequested
    case assigned
}

/// Aggregated CI check rollup state for the latest commit on a pull request.
public enum PullRequestCIState: String, Codable, Equatable, Sendable {
    case failure
    case pending
    case success
    case none
}

/// GitHub review decision for a pull request.
public enum PullRequestReviewDecision: String, Codable, Equatable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
    case none
}

/// GitHub mergeability state for a pull request.
public enum PullRequestMergeable: String, Codable, Equatable, Sendable {
    case mergeable
    case conflicting
    case unknown
}

/// One open GitHub.com pull request returned by the GraphQL search query.
public struct PullRequestItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let number: Int
    public let title: String
    public let url: String
    public let repository: String
    public let author: String?
    public let isDraft: Bool
    public let updatedAt: Date
    public let ciState: PullRequestCIState
    public let reviewDecision: PullRequestReviewDecision
    public let mergeable: PullRequestMergeable
    public let roles: Set<PullRequestRole>

    public init(
        id: String,
        number: Int,
        title: String,
        url: String,
        repository: String,
        author: String?,
        isDraft: Bool,
        updatedAt: Date,
        ciState: PullRequestCIState,
        reviewDecision: PullRequestReviewDecision,
        mergeable: PullRequestMergeable,
        roles: Set<PullRequestRole>
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.author = author
        self.isDraft = isDraft
        self.updatedAt = updatedAt
        self.ciState = ciState
        self.reviewDecision = reviewDecision
        self.mergeable = mergeable
        self.roles = roles
    }

    /// Canonical `owner/repo#number` reference for copy actions.
    public var reference: String {
        "\(repository)#\(number)"
    }

    /// Urgency tier for display ordering (0 is highest priority, 5 is drafts).
    public var urgencyTier: Int {
        if isDraft { return 5 }
        let isAuthored = roles.contains(.authored)
        if isAuthored && ciState == .failure { return 0 }
        if isAuthored && reviewDecision == .changesRequested { return 1 }
        if roles.contains(.reviewRequested) { return 2 }
        if ciState == .failure
            || ciState == .pending
            || reviewDecision == .changesRequested
            || mergeable == .conflicting
        {
            return 3
        }
        return 4
    }

    /// Sorts pull requests by urgency tier ascending, `updatedAt` descending, `repository`
    /// ascending (case-insensitive), then `number` ascending.
    public static func sortedByUrgency(_ items: [PullRequestItem]) -> [PullRequestItem] {
        items.sorted { lhs, rhs in
            if lhs.urgencyTier != rhs.urgencyTier {
                return lhs.urgencyTier < rhs.urgencyTier
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            let repoOrder = lhs.repository.localizedCaseInsensitiveCompare(rhs.repository)
            if repoOrder != .orderedSame {
                return repoOrder == .orderedAscending
            }
            if lhs.number != rhs.number {
                return lhs.number < rhs.number
            }
            if lhs.repository != rhs.repository {
                return lhs.repository < rhs.repository
            }
            return lhs.id < rhs.id
        }
    }
}

/// One completed snapshot of open GitHub.com pull requests.
public struct PullRequestsScan: Equatable, Sendable {
    public let pullRequests: [PullRequestItem]
    public let fetchedAt: Date
    public let isTruncated: Bool
    public let partialWarning: String?

    public init(
        pullRequests: [PullRequestItem],
        fetchedAt: Date,
        isTruncated: Bool = false,
        partialWarning: String? = nil
    ) {
        self.pullRequests = pullRequests
        self.fetchedAt = fetchedAt
        self.isTruncated = isTruncated
        self.partialWarning = partialWarning
    }
}

/// Classified failure states from invoking `gh` or decoding its GraphQL response.
public enum PullRequestsError: Equatable, Sendable {
    case notInstalled
    case authRequired
    case rateLimited(String)
    case failed(String)

    /// States where background polling disarms until the user opens the panel, clicks Refresh, or
    /// changes Settings.
    public var isInactiveState: Bool {
        switch self {
        case .notInstalled, .authRequired:
            return true
        case .rateLimited, .failed:
            return false
        }
    }

    /// Transient failures that keep the last good snapshot visible and trigger exponential backoff.
    public var isTransient: Bool {
        switch self {
        case .rateLimited, .failed:
            return true
        case .notInstalled, .authRequired:
            return false
        }
    }

    public var shortDescription: String {
        switch self {
        case .notInstalled:
            return "GitHub CLI (gh) not found"
        case .authRequired:
            return "Run gh auth login in a terminal"
        case .rateLimited(let message):
            return message
        case .failed(let message):
            return message
        }
    }
}

/// User-configurable settings for the Pull Requests tool.
public struct PullRequestsSettings: Codable, Equatable, Sendable {
    public static let minPollIntervalMinutes = 2
    public static let maxPollIntervalMinutes = 30
    public static let defaultPollIntervalMinutes = 5

    public var includeAuthored: Bool
    public var includeReviewRequested: Bool
    public var includeAssigned: Bool
    public var alertOnFailingCI: Bool
    public var alertOnReviewNeeded: Bool
    public var pollIntervalMinutes: Int
    public var ghPathOverride: String

    public init(
        includeAuthored: Bool = true,
        includeReviewRequested: Bool = true,
        includeAssigned: Bool = true,
        alertOnFailingCI: Bool = true,
        alertOnReviewNeeded: Bool = true,
        pollIntervalMinutes: Int = PullRequestsSettings.defaultPollIntervalMinutes,
        ghPathOverride: String = ""
    ) {
        self.includeAuthored = includeAuthored
        self.includeReviewRequested = includeReviewRequested
        self.includeAssigned = includeAssigned
        self.alertOnFailingCI = alertOnFailingCI
        self.alertOnReviewNeeded = alertOnReviewNeeded
        self.pollIntervalMinutes = Self.clampPollInterval(pollIntervalMinutes)
        self.ghPathOverride = ghPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            includeAuthored: try container.decodeIfPresent(Bool.self, forKey: .includeAuthored) ?? true,
            includeReviewRequested: try container.decodeIfPresent(Bool.self, forKey: .includeReviewRequested) ?? true,
            includeAssigned: try container.decodeIfPresent(Bool.self, forKey: .includeAssigned) ?? true,
            alertOnFailingCI: try container.decodeIfPresent(Bool.self, forKey: .alertOnFailingCI) ?? true,
            alertOnReviewNeeded: try container.decodeIfPresent(Bool.self, forKey: .alertOnReviewNeeded) ?? true,
            pollIntervalMinutes: try container.decodeIfPresent(Int.self, forKey: .pollIntervalMinutes) ?? Self.defaultPollIntervalMinutes,
            ghPathOverride: try container.decodeIfPresent(String.self, forKey: .ghPathOverride) ?? "")
    }

    public static func clampPollInterval(_ minutes: Int) -> Int {
        min(max(minutes, minPollIntervalMinutes), maxPollIntervalMinutes)
    }

    public var clampedPollIntervalMinutes: Int {
        Self.clampPollInterval(pollIntervalMinutes)
    }

    public var hasEnabledCategory: Bool {
        includeAuthored || includeReviewRequested || includeAssigned
    }

    public var trimmedGHPathOverride: String {
        ghPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var clamped: PullRequestsSettings {
        PullRequestsSettings(
            includeAuthored: includeAuthored,
            includeReviewRequested: includeReviewRequested,
            includeAssigned: includeAssigned,
            alertOnFailingCI: alertOnFailingCI,
            alertOnReviewNeeded: alertOnReviewNeeded,
            pollIntervalMinutes: pollIntervalMinutes,
            ghPathOverride: ghPathOverride)
    }
}

/// Tone mapped into `PanelKit.PanelTone` by the app target.
public enum PullRequestsTone: Equatable, Sendable {
    case notKnown
    case info
    case yellow
    case red
}

/// Menu bar attention message emitted by the Pull Requests tool.
public struct PullRequestsMessage: Equatable, Sendable, Identifiable {
    public let id: String
    public let tone: PullRequestsTone
    public let text: String
    public let detail: String?

    public init(id: String, tone: PullRequestsTone, text: String, detail: String? = nil) {
        self.id = id
        self.tone = tone
        self.text = text
        self.detail = detail
    }
}
