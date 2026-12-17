import Foundation
import os

/// Inspects local Git repositories and linked worktrees using bounded concurrency.
public struct GitWorkScanner: Sendable {
    public static let maxConcurrentRepositories = 4
    public static let commandTimeout: Duration = .seconds(5)

    private let runner: any GitCommandExecuting
    private let discover: @Sendable ([String], Int) -> [String]
    private let canonicalize: @Sendable (String) -> String

    public init(
        runner: any GitCommandExecuting = LiveGitCommandRunner(),
        discover: @escaping @Sendable ([String], Int) -> [String] = { roots, depth in
            GitWorkDiscovery.discoverCandidateRepositories(
                rootFolders: roots,
                maxDepth: depth,
                isCancelled: { Task.isCancelled })
        },
        canonicalize: @escaping @Sendable (String) -> String = { GitWorkDiscovery.canonicalPath($0) }
    ) {
        self.runner = runner
        self.discover = discover
        self.canonicalize = canonicalize
    }

    /// Runs one full scan across `settings.rootFolders`.
    public func scan(settings: GitWorkSettings) async -> GitWorkScanResult {
        let candidates = discover(settings.rootFolders, settings.clampedMaxDepth)
        guard !Task.isCancelled, !candidates.isEmpty else {
            return GitWorkScanResult(repositories: [], totalRepositoryCount: 0, hiddenCleanCount: 0)
        }

        let claimedMainPaths = OSAllocatedUnfairLock(initialState: Set<String>())
        var allRepos: [GitRepositoryRecord] = []

        await withTaskGroup(of: GitRepositoryRecord?.self) { group in
            var index = 0
            let limit = Self.maxConcurrentRepositories

            while index < candidates.count && index < limit {
                let candidate = candidates[index]
                index += 1
                group.addTask {
                    await inspectCandidate(
                        candidate,
                        checkOtherBranches: settings.checkOtherBranches,
                        claimedMainPaths: claimedMainPaths)
                }
            }

            while let result = await group.next() {
                if let repo = result {
                    allRepos.append(repo)
                }
                if index < candidates.count, !Task.isCancelled {
                    let nextCandidate = candidates[index]
                    index += 1
                    group.addTask {
                        await inspectCandidate(
                            nextCandidate,
                            checkOtherBranches: settings.checkOtherBranches,
                            claimedMainPaths: claimedMainPaths)
                    }
                }
            }
        }

        let sortedActionable = Self.sortRepositories(allRepos.filter(\.isActionable))
        let hiddenCleanCount = allRepos.count - sortedActionable.count
        return GitWorkScanResult(
            repositories: sortedActionable,
            totalRepositoryCount: allRepos.count,
            hiddenCleanCount: hiddenCleanCount)
    }

    private func inspectCandidate(
        _ candidatePath: String,
        checkOtherBranches: Bool,
        claimedMainPaths: OSAllocatedUnfairLock<Set<String>>
    ) async -> GitRepositoryRecord? {
        guard !Task.isCancelled else { return nil }

        let worktreeArgs = Self.readArguments(repoPath: candidatePath, subcommand: ["worktree", "list", "--porcelain"])
        let wtResult: GitCommandResult
        do {
            wtResult = try await runner.run(arguments: worktreeArgs, timeout: Self.commandTimeout)
        } catch is CancellationError {
            return nil
        } catch {
            let mainPath = canonicalize(candidatePath)
            guard claimedMainPaths.withLock({ $0.insert(mainPath).inserted }) else { return nil }
            return GitRepositoryRecord(
                name: URL(fileURLWithPath: mainPath).lastPathComponent,
                mainPath: mainPath,
                worktrees: [],
                error: error.localizedDescription)
        }

        guard wtResult.succeeded else {
            let mainPath = canonicalize(candidatePath)
            guard claimedMainPaths.withLock({ $0.insert(mainPath).inserted }) else { return nil }
            let message = wtResult.timedOut ? "Timed out" : Self.cleanError(wtResult.stderr, fallback: "Git worktree list failed")
            return GitRepositoryRecord(
                name: URL(fileURLWithPath: mainPath).lastPathComponent,
                mainPath: mainPath,
                worktrees: [],
                error: message)
        }

        let entries = GitWorkParsers.parseWorktreeList(wtResult.stdout)
        guard let firstEntry = entries.first else {
            let mainPath = canonicalize(candidatePath)
            guard claimedMainPaths.withLock({ $0.insert(mainPath).inserted }) else { return nil }
            return GitRepositoryRecord(
                name: URL(fileURLWithPath: mainPath).lastPathComponent,
                mainPath: mainPath,
                worktrees: [],
                error: "No worktrees reported")
        }

        let mainPath = canonicalize(firstEntry.path)
        guard claimedMainPaths.withLock({ $0.insert(mainPath).inserted }) else {
            return nil
        }

        var inspectedWorktrees: [GitWorktreeRecord] = []
        var repositoryStashCount: Int?
        var checkedOutRefs: Set<String> = []

        for (offset, entry) in entries.enumerated() {
            guard !Task.isCancelled else { return nil }
            let isMain = (offset == 0)
            let canonicalWTPath = canonicalize(entry.path)
            if let branchRef = entry.branchRef {
                checkedOutRefs.insert(branchRef)
            }

            if entry.isBare || entry.isPrunable {
                inspectedWorktrees.append(
                    GitWorktreeRecord(
                        path: canonicalWTPath,
                        isMain: isMain,
                        headOID: entry.headOID,
                        branch: entry.shortBranchName,
                        branchRef: entry.branchRef,
                        isDetached: entry.isDetached,
                        isBare: entry.isBare,
                        isLocked: entry.isLocked,
                        lockReason: entry.lockReason,
                        isPrunable: entry.isPrunable,
                        prunableReason: entry.prunableReason))
                continue
            }

            let statusArgs = Self.readArguments(
                repoPath: canonicalWTPath,
                subcommand: ["status", "--porcelain=v2", "--branch", "--show-stash", "--untracked-files=normal"])
            let statusResult: GitCommandResult
            do {
                statusResult = try await runner.run(arguments: statusArgs, timeout: Self.commandTimeout)
            } catch is CancellationError {
                return nil
            } catch {
                inspectedWorktrees.append(
                    GitWorktreeRecord(
                        path: canonicalWTPath,
                        isMain: isMain,
                        headOID: entry.headOID,
                        branch: entry.shortBranchName,
                        branchRef: entry.branchRef,
                        isDetached: entry.isDetached,
                        isBare: false,
                        isLocked: entry.isLocked,
                        lockReason: entry.lockReason,
                        isPrunable: false,
                        error: error.localizedDescription))
                continue
            }

            guard statusResult.succeeded else {
                let message = statusResult.timedOut ? "Timed out" : Self.cleanError(statusResult.stderr, fallback: "Git status failed")
                inspectedWorktrees.append(
                    GitWorktreeRecord(
                        path: canonicalWTPath,
                        isMain: isMain,
                        headOID: entry.headOID,
                        branch: entry.shortBranchName,
                        branchRef: entry.branchRef,
                        isDetached: entry.isDetached,
                        isBare: false,
                        isLocked: entry.isLocked,
                        lockReason: entry.lockReason,
                        isPrunable: false,
                        error: message))
                continue
            }

            let summary = GitWorkParsers.parseStatusPorcelainV2(statusResult.stdout)
            if repositoryStashCount == nil {
                repositoryStashCount = summary.stashCount
            }

            let branchName = summary.branch ?? entry.shortBranchName
            let branchRef = entry.branchRef ?? branchName.map { "refs/heads/\($0)" }
            if let branchRef {
                checkedOutRefs.insert(branchRef)
            }

            inspectedWorktrees.append(
                GitWorktreeRecord(
                    path: canonicalWTPath,
                    isMain: isMain,
                    headOID: summary.headOID ?? entry.headOID,
                    isInitial: summary.isInitial,
                    branch: branchName,
                    branchRef: branchRef,
                    isDetached: summary.isDetached || entry.isDetached,
                    isBare: false,
                    isLocked: entry.isLocked,
                    lockReason: entry.lockReason,
                    isPrunable: false,
                    upstream: summary.upstream,
                    upstreamGone: summary.upstreamGone,
                    aheadCount: summary.aheadCount,
                    behindCount: summary.behindCount,
                    modifiedCount: summary.modifiedCount,
                    untrackedCount: summary.untrackedCount))
        }

        guard !Task.isCancelled else { return nil }

        var otherBranches: [GitBranchStatus] = []
        var repoError: String?
        if checkOtherBranches {
            let refArgs = Self.readArguments(
                repoPath: mainPath,
                subcommand: [
                    "for-each-ref",
                    "--format=%(refname)%09%(upstream:short)%09%(upstream:track)",
                    "refs/heads"
                ])
            do {
                let refResult = try await runner.run(arguments: refArgs, timeout: Self.commandTimeout)
                if refResult.succeeded {
                    otherBranches = GitWorkParsers.parseForEachRef(refResult.stdout, checkedOutRefs: checkedOutRefs)
                } else {
                    repoError = refResult.timedOut
                        ? "Timed out"
                        : Self.cleanError(refResult.stderr, fallback: "Git for-each-ref failed")
                }
            } catch is CancellationError {
                return nil
            } catch {
                repoError = error.localizedDescription
            }
        }

        guard !Task.isCancelled else { return nil }

        let sortedWorktrees = Self.sortWorktrees(inspectedWorktrees)
        return GitRepositoryRecord(
            name: URL(fileURLWithPath: mainPath).lastPathComponent,
            mainPath: mainPath,
            worktrees: sortedWorktrees,
            stashCount: repositoryStashCount ?? 0,
            otherUnpushedBranches: otherBranches,
            error: repoError)
    }

    public static func readArguments(repoPath: String, subcommand: [String]) -> [String] {
        ["-C", repoPath, "--no-optional-locks", "-c", "core.fsmonitor=false"] + subcommand
    }

    public static func sortWorktrees(_ worktrees: [GitWorktreeRecord]) -> [GitWorktreeRecord] {
        let main = worktrees.filter(\.isMain)
        let linked = worktrees.filter { !$0.isMain }.sorted { lhs, rhs in
            if lhs.linkedSortTier != rhs.linkedSortTier {
                return lhs.linkedSortTier < rhs.linkedSortTier
            }
            return lhs.path < rhs.path
        }
        return main + linked
    }

    public static func sortRepositories(_ repos: [GitRepositoryRecord]) -> [GitRepositoryRecord] {
        repos.sorted { lhs, rhs in
            if lhs.sortTier != rhs.sortTier {
                return lhs.sortTier < rhs.sortTier
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.mainPath < rhs.mainPath
        }
    }

    private static func cleanError(_ stderr: String, fallback: String) -> String {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.split(whereSeparator: \.isNewline).first ?? Substring(fallback))
    }
}
