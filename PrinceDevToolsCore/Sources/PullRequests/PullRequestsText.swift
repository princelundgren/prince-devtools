import Foundation

/// Static metadata for the Pull Requests monitor row and second view.
public enum PullRequestsCard {
    public static let title = "Pull Requests"
    public static let symbolName = "arrow.triangle.pull"
}

/// Summary rendered in the `MONITORS` column of `PanelView`.
public struct PullRequestsCardSummary: Equatable, Sendable {
    public let value: String
    public let detail: String?
    public let tone: PullRequestsTone
    public let accessibilityLabel: String

    public init(value: String, detail: String?, tone: PullRequestsTone, accessibilityLabel: String) {
        self.value = value
        self.detail = detail
        self.tone = tone
        self.accessibilityLabel = accessibilityLabel
    }
}

/// Presentation text and attention-message helpers for the Pull Requests tool.
public enum PullRequestsText {
    /// Emits menu bar attention messages for non-draft pull requests according to settings.
    public static func messages(
        scan: PullRequestsScan?,
        settings: PullRequestsSettings
    ) -> [PullRequestsMessage] {
        guard let scan, settings.hasEnabledCategory else { return [] }

        let nonDraft = scan.pullRequests.filter { !$0.isDraft }
        var result: [PullRequestsMessage] = []

        if settings.alertOnFailingCI && settings.includeAuthored {
            let failingCount = nonDraft.filter {
                $0.roles.contains(.authored) && $0.ciState == .failure
            }.count
            if failingCount > 0 {
                let text = failingCount == 1
                    ? "1 PR has failing CI"
                    : "\(failingCount) PRs have failing CI"
                result.append(PullRequestsMessage(
                    id: "pullRequests.failingCI",
                    tone: .red,
                    text: text))
            }
        }

        if settings.alertOnReviewNeeded {
            let reviewRequestedIDs: Set<String> = settings.includeReviewRequested
                ? Set(nonDraft.filter { $0.roles.contains(.reviewRequested) }.map(\.id))
                : []
            let changesRequestedIDs: Set<String> = settings.includeAuthored
                ? Set(nonDraft.filter { $0.roles.contains(.authored) && $0.reviewDecision == .changesRequested }.map(\.id))
                : []
            let combinedIDs = reviewRequestedIDs.union(changesRequestedIDs)

            if !combinedIDs.isEmpty {
                let text: String
                if !reviewRequestedIDs.isEmpty && !changesRequestedIDs.isEmpty {
                    let count = combinedIDs.count
                    text = count == 1 ? "1 PR needs attention" : "\(count) PRs need attention"
                } else if !reviewRequestedIDs.isEmpty {
                    let count = reviewRequestedIDs.count
                    text = count == 1 ? "1 PR needs your review" : "\(count) PRs need your review"
                } else {
                    let count = changesRequestedIDs.count
                    text = count == 1 ? "1 PR has changes requested" : "\(count) PRs have changes requested"
                }
                result.append(PullRequestsMessage(
                    id: "pullRequests.reviewNeeded",
                    tone: .yellow,
                    text: text))
            }
        }

        return result
    }

    /// Computes the summary row for the `MONITORS` section of `PanelView`.
    public static func card(
        settings: PullRequestsSettings,
        scan: PullRequestsScan?,
        error: PullRequestsError?
    ) -> PullRequestsCardSummary {
        if !settings.hasEnabledCategory {
            return summary(value: "Off", detail: "Enable in Settings", tone: .info)
        }
        if error == .notInstalled {
            return summary(value: "gh not found", detail: "Install GitHub CLI", tone: .notKnown)
        }
        if error == .authRequired {
            return summary(value: "Sign in needed", detail: "Run gh auth login", tone: .notKnown)
        }
        guard let scan else {
            if let error {
                return summary(value: "Unavailable", detail: error.shortDescription, tone: .notKnown)
            }
            return summary(value: "Loading…", detail: nil, tone: .notKnown)
        }

        if scan.pullRequests.isEmpty {
            return summary(value: "None open", detail: nil, tone: .info)
        }

        let nonDraft = scan.pullRequests.filter { !$0.isDraft }
        let failingCount = settings.includeAuthored
            ? nonDraft.filter { $0.roles.contains(.authored) && $0.ciState == .failure }.count
            : 0
        let reviewCount = settings.includeReviewRequested
            ? nonDraft.filter { $0.roles.contains(.reviewRequested) }.count
            : 0
        let changesCount = settings.includeAuthored
            ? nonDraft.filter { $0.roles.contains(.authored) && $0.reviewDecision == .changesRequested }.count
            : 0
        let draftCount = scan.pullRequests.filter(\.isDraft).count

        let tone: PullRequestsTone
        if settings.alertOnFailingCI && failingCount > 0 {
            tone = .red
        } else if settings.alertOnReviewNeeded && (reviewCount > 0 || changesCount > 0) {
            tone = .yellow
        } else {
            tone = .info
        }

        var parts: [String] = []
        if failingCount > 0 {
            parts.append("\(failingCount) failing")
        }
        if reviewCount > 0 {
            parts.append("\(reviewCount) to review")
        }
        if changesCount > 0 {
            parts.append("\(changesCount) changes requested")
        }
        if parts.isEmpty && draftCount > 0 {
            parts.append(draftCount == 1 ? "1 draft" : "\(draftCount) drafts")
        }

        let value = "\(scan.pullRequests.count) open"
        let detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
        return summary(value: value, detail: detail, tone: tone)
    }

    /// Formats a short relative timestamp for a pull request's `updatedAt` date.
    public static func relativeUpdatedString(from date: Date, relativeTo now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 { return "just now" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        if days < 14 { return "\(days)d ago" }
        let weeks = days / 7
        return "\(weeks)w ago"
    }

    private static func summary(
        value: String,
        detail: String?,
        tone: PullRequestsTone
    ) -> PullRequestsCardSummary {
        let accessibilityLabel = detail.map { "\(PullRequestsCard.title): \(value), \($0)" }
            ?? "\(PullRequestsCard.title): \(value)"
        return PullRequestsCardSummary(
            value: value,
            detail: detail,
            tone: tone,
            accessibilityLabel: accessibilityLabel)
    }
}
