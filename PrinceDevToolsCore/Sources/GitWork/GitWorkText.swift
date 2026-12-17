import Foundation

/// Presentation model for the first-page **Git Work** row in `MONITORS`.
public struct GitWorkCard: Equatable, Sendable {
    public static let title = "Git Work"
    public static let symbolName = "arrow.triangle.branch"

    public let value: String
    public let detail: String?
    public let accessibilityLabel: String
    public let isUnknown: Bool

    public init(value: String, detail: String?, accessibilityLabel: String, isUnknown: Bool = false) {
        self.value = value
        self.detail = detail
        self.accessibilityLabel = accessibilityLabel
        self.isUnknown = isUnknown
    }
}

/// Pure wording helpers for `PanelView`'s Git Work row and `GitWorkView`.
public enum GitWorkText {
    public static func card(
        settings: GitWorkSettings,
        scan: GitWorkScanResult?,
        isScanning: Bool
    ) -> GitWorkCard {
        if settings.rootFolders.isEmpty {
            return GitWorkCard(
                value: "Not configured",
                detail: "Add folders in Settings",
                accessibilityLabel: "\(GitWorkCard.title): Not configured, add folders in Settings")
        }

        guard let scan else {
            return GitWorkCard(
                value: isScanning ? "Scanning…" : "Not scanned",
                detail: nil,
                accessibilityLabel: "\(GitWorkCard.title): \(isScanning ? "Scanning" : "Not scanned")",
                isUnknown: true)
        }

        if scan.totalRepositoryCount == 0 {
            return GitWorkCard(
                value: "No repositories",
                detail: "Check folders in Settings",
                accessibilityLabel: "\(GitWorkCard.title): No repositories, check folders in Settings")
        }

        if scan.repositories.isEmpty {
            let countLabel = scan.totalRepositoryCount == 1
                ? "1 repository"
                : "\(scan.totalRepositoryCount) repositories"
            return GitWorkCard(
                value: "All clean",
                detail: countLabel,
                accessibilityLabel: "\(GitWorkCard.title): All clean, \(countLabel)")
        }

        let repoCount = scan.repositories.count
        let worktreeCount = scan.totalLinkedWorktreeCount
        let repoLabel = repoCount == 1 ? "1 repo" : "\(repoCount) repos"
        let value: String
        if worktreeCount > 0 {
            let wtLabel = worktreeCount == 1 ? "1 worktree" : "\(worktreeCount) worktrees"
            value = "\(repoLabel) · \(wtLabel)"
        } else {
            value = repoLabel
        }

        var detailParts: [String] = []
        let dirtyCount = scan.repositories.filter(\.hasAnyDirty).count
        let unpushedCount = scan.repositories.filter { $0.hasAnyUnpushed || !$0.otherUnpushedBranches.isEmpty }.count
        let stashCount = scan.repositories.reduce(0) { $0 + $1.stashCount }
        let errorCount = scan.repositories.filter(\.hasAnyError).count

        if dirtyCount > 0 { detailParts.append("\(dirtyCount) dirty") }
        if unpushedCount > 0 { detailParts.append("\(unpushedCount) unpushed") }
        if stashCount > 0 { detailParts.append(stashCount == 1 ? "1 stash" : "\(stashCount) stashes") }
        if errorCount > 0 { detailParts.append(errorCount == 1 ? "1 error" : "\(errorCount) errors") }

        let detail = detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")
        let label = detail.map { "\(GitWorkCard.title): \(value), \($0)" } ?? "\(GitWorkCard.title): \(value)"
        return GitWorkCard(value: value, detail: detail, accessibilityLabel: label)
    }

    public static func cleanEmptyState(totalCount: Int) -> String {
        if totalCount == 1 {
            return "1 repository is clean."
        }
        return "All \(totalCount) repositories are clean."
    }

    public static func hiddenCleanFooter(hiddenCount: Int) -> String? {
        guard hiddenCount > 0 else { return nil }
        return hiddenCount == 1
            ? "1 clean repository hidden"
            : "\(hiddenCount) clean repositories hidden"
    }
}
