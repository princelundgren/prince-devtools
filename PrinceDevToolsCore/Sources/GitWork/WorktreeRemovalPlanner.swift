import Foundation

/// A validated plan to remove a clean, unlocked linked worktree without `--force`.
public struct WorktreeRemovalPlan: Equatable, Sendable {
    public static let timeout: Duration = .seconds(60)

    public let executablePath: String
    public let arguments: [String]
    public let mainRepoPath: String
    public let worktreePath: String
    public let branchDisplay: String
    public let isDetached: Bool
    public let aheadCount: Int
    public let hasUnpushedWork: Bool

    public init(
        executablePath: String,
        arguments: [String],
        mainRepoPath: String,
        worktreePath: String,
        branchDisplay: String,
        isDetached: Bool,
        aheadCount: Int = 0,
        hasUnpushedWork: Bool = false
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.mainRepoPath = mainRepoPath
        self.worktreePath = worktreePath
        self.branchDisplay = branchDisplay
        self.isDetached = isDetached
        self.aheadCount = aheadCount
        self.hasUnpushedWork = hasUnpushedWork
    }
}

/// Validates worktree removal eligibility and constructs the exact `/usr/bin/git` command and
/// confirmation wording.
public enum WorktreeRemovalPlanner {
    /// Returns a removal plan only if `worktree` is a clean, unlocked, successfully inspected linked
    /// worktree; otherwise returns `nil`.
    public static func plan(
        worktree: GitWorktreeRecord,
        mainRepoPath: String,
        executablePath: String = LiveGitCommandRunner.gitExecutablePath
    ) -> WorktreeRemovalPlan? {
        guard worktree.isRemovableLinkedWorktree,
              !mainRepoPath.isEmpty,
              !worktree.path.isEmpty
        else {
            return nil
        }

        let branchDisplay: String
        if worktree.isDetached {
            branchDisplay = worktree.shortOID.map { "detached HEAD (\($0))" } ?? "detached HEAD"
        } else {
            branchDisplay = worktree.branch ?? "unknown branch"
        }

        let arguments = [
            "-C", mainRepoPath,
            "-c", "core.fsmonitor=false",
            "worktree", "remove", "--", worktree.path
        ]

        return WorktreeRemovalPlan(
            executablePath: executablePath,
            arguments: arguments,
            mainRepoPath: mainRepoPath,
            worktreePath: worktree.path,
            branchDisplay: branchDisplay,
            isDetached: worktree.isDetached,
            aheadCount: worktree.aheadCount,
            hasUnpushedWork: worktree.hasUnpushedWork)
    }

    /// Confirmation message shown in the confirmation dialog before executing `plan`.
    public static func confirmationMessage(for plan: WorktreeRemovalPlan) -> String {
        var lines: [String] = [
            "Path: \(plan.worktreePath)",
            "Branch: \(plan.branchDisplay)",
            "",
            "The worktree directory and any gitignored files inside it (such as .env files or build artifacts) will be deleted."
        ]

        if plan.isDetached {
            lines.append(
                "This worktree is in detached HEAD state. Removing it deletes its per-worktree HEAD reflog as well, leaving any commits not on a branch unreachable (subject to git gc).")
        } else if plan.aheadCount > 0 {
            lines.append(
                "This branch has unpushed commits. The branch itself is kept in the main repository.")
        } else if plan.hasUnpushedWork {
            lines.append(
                "This branch has no active upstream tracking branch. The branch itself is kept in the main repository.")
        }

        return lines.joined(separator: "\n")
    }
}

/// Runs a validated removal plan.
public enum WorktreeRemover {
    /// Removes the worktree, then calls `rescan` however it ended, since even a failed or cut-off
    /// removal can have deleted files. Returns the failure to show, or `nil` on success.
    @MainActor
    public static func remove(
        _ plan: WorktreeRemovalPlan,
        using runner: any GitCommandExecuting,
        rescan: () -> Void
    ) async -> String? {
        let failure = await failure(of: plan, using: runner)
        rescan()
        return failure
    }

    private static func failure(of plan: WorktreeRemovalPlan, using runner: any GitCommandExecuting) async -> String? {
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try await runner.run(arguments: plan.arguments, timeout: WorktreeRemovalPlan.timeout)
            }.value
            if result.succeeded { return nil }
            if result.timedOut { return "Removing worktree timed out after 60 seconds." }
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return stderr.isEmpty ? "git worktree remove failed (exit \(result.exitCode))." : stderr
        } catch {
            return error.localizedDescription
        }
    }
}
