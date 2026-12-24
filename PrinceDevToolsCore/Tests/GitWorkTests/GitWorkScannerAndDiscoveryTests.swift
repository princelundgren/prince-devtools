import Darwin
import Foundation
import Testing
@testable import GitWork

private struct StubGitRunner: GitCommandExecuting {
    let handler: @Sendable ([String]) -> GitCommandResult

    func run(arguments: [String], timeout: Duration) async throws -> GitCommandResult {
        handler(arguments)
    }
}

@Suite("GitWorkDiscovery, Scanner, RemovalPlanner, and Text")
struct GitWorkScannerAndDiscoveryTests {
    @Test("discovery handles depth 0, maxDepth clamping, symlinks, and excluded directories")
    func discoveryRules() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("gitwork-discovery-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        // Depth 1 repo
        let repoA = base.appendingPathComponent("repoA", isDirectory: true)
        try fm.createDirectory(at: repoA.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        // Nested repo inside repoA should not be descended into
        let nested = repoA.appendingPathComponent("sub/nested", isDirectory: true)
        try fm.createDirectory(at: nested.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        // Excluded dir repo
        let excluded = base.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try fm.createDirectory(at: excluded.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        // Package bundle (e.g. .app) should not be descended into
        let bundle = base.appendingPathComponent("Sample.app/nested", isDirectory: true)
        try fm.createDirectory(at: bundle.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        // Depth 2 repo
        let repoB = base.appendingPathComponent("org/repoB", isDirectory: true)
        try fm.createDirectory(at: repoB.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        // Symlinked dir pointing to another repo outside
        let outside = fm.temporaryDirectory.appendingPathComponent("gitwork-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outside.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        try fm.createSymbolicLink(at: base.appendingPathComponent("linked"), withDestinationURL: outside)

        // Depth 0 root is itself a repo
        let depth0 = GitWorkDiscovery.discoverCandidateRepositories(rootFolders: [repoA.path], maxDepth: 1)
        #expect(depth0 == [GitWorkDiscovery.canonicalPath(repoA.path)])

        // Max depth 1 finds repoA only (not org/repoB, not excluded, not symlink)
        let depth1 = GitWorkDiscovery.discoverCandidateRepositories(rootFolders: [base.path], maxDepth: 0) // clamped to 1
        #expect(depth1 == [GitWorkDiscovery.canonicalPath(repoA.path)])

        // Max depth 2 finds org/repoB and repoA (sorted alphabetically by directory entry)
        let depth2 = GitWorkDiscovery.discoverCandidateRepositories(rootFolders: [base.path], maxDepth: 2)
        #expect(depth2 == [
            GitWorkDiscovery.canonicalPath(repoB.path),
            GitWorkDiscovery.canonicalPath(repoA.path)
        ])

        #expect(GitWorkSettings.clampDepth(0) == 1)
        #expect(GitWorkSettings.clampDepth(99) == 5)

        // Pre-cancelled walk returns no candidates
        let cancelled = GitWorkDiscovery.discoverCandidateRepositories(
            rootFolders: [base.path],
            maxDepth: 2,
            isCancelled: { true })
        #expect(cancelled.isEmpty)
    }

    @Test("scanner deduplicates linked worktrees, keeps repo-level stashCount, and preserves error fallback")
    func scannerDeduplicationAndStashFallback() async {
        let mainPath = "/repos/alpha"
        let wtPath = "/repos/alpha/.worktrees/feat"

        let runner = StubGitRunner { args in
            guard args.count >= 6, args[0] == "-C",
                  args[2] == "--no-optional-locks",
                  args[3] == "-c", args[4] == "core.fsmonitor=false"
            else {
                return GitCommandResult(exitCode: 1, stdout: "", stderr: "bad args")
            }
            let target = args[1]
            let cmd = args[5]
            if cmd == "worktree" {
                return GitCommandResult(
                    exitCode: 0,
                    stdout: """
                    worktree \(mainPath)
                    HEAD 1111111
                    branch refs/heads/main

                    worktree \(wtPath)
                    HEAD 2222222
                    branch refs/heads/feat
                    """,
                    stderr: "")
            }
            if cmd == "status" {
                if target == mainPath {
                    // Main fails, linked succeeds with stash 3 -> repo stashCount should fall back to 3!
                    return GitCommandResult(exitCode: 128, stdout: "", stderr: "fatal: index corrupt")
                }
                return GitCommandResult(
                    exitCode: 0,
                    stdout: """
                    # branch.oid 2222222
                    # branch.head feat
                    # branch.upstream origin/feat
                    # branch.ab +0 -0
                    # stash 3
                    """,
                    stderr: "")
            }
            if cmd == "for-each-ref" {
                return GitCommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            return GitCommandResult(exitCode: 1, stdout: "", stderr: "unexpected")
        }

        // Both mainPath and wtPath appear as discovered candidates
        let scanner = GitWorkScanner(
            runner: runner,
            discover: { _, _ in [mainPath, wtPath] },
            canonicalize: { $0 })
        let result = await scanner.scan(settings: GitWorkSettings(rootFolders: ["/repos"]))

        #expect(result.totalRepositoryCount == 1)
        #expect(result.repositories.count == 1)
        let repo = result.repositories[0]
        #expect(repo.mainPath == mainPath)
        #expect(repo.worktrees.count == 2)
        #expect(repo.stashCount == 3)
        #expect(repo.hasAnyError)
        // Errored main worktree must not be classified as unpushed
        #expect(repo.mainWorktree?.hasUnpushedWork == false)
        // Clean linked worktree is removable
        #expect(repo.linkedWorktrees.first?.isRemovableLinkedWorktree == true)
    }

    @Test("classification and sorting place detached linked worktrees in tier 0, prunable in tier 1, clean linked in tier 2")
    func sortingAndClassification() {
        let cleanLinkedRepo = GitRepositoryRecord(
            name: "zeta",
            mainPath: "/repos/zeta",
            worktrees: [
                GitWorktreeRecord(path: "/repos/zeta", isMain: true, branch: "main", upstream: "origin/main"),
                GitWorktreeRecord(path: "/repos/zeta-wt", isMain: false, branch: "wt", upstream: "origin/wt")
            ])

        let prunableRepo = GitRepositoryRecord(
            name: "beta",
            mainPath: "/repos/beta",
            worktrees: [
                GitWorktreeRecord(path: "/repos/beta", isMain: true, branch: "main", upstream: "origin/main"),
                GitWorktreeRecord(path: "/repos/beta-gone", isMain: false, branch: "old", isPrunable: true)
            ])

        let detachedLinkedRepo = GitRepositoryRecord(
            name: "alpha",
            mainPath: "/repos/alpha",
            worktrees: [
                GitWorktreeRecord(path: "/repos/alpha", isMain: true, branch: "main", upstream: "origin/main"),
                GitWorktreeRecord(path: "/repos/alpha-det", isMain: false, headOID: "abcdef123", isDetached: true)
            ])

        let bareCleanLinkedRepo = GitRepositoryRecord(
            name: "bare-repo",
            mainPath: "/repos/bare-repo",
            worktrees: [
                GitWorktreeRecord(path: "/repos/bare-repo", isMain: true, isBare: true),
                GitWorktreeRecord(path: "/repos/bare-wt", isMain: false, branch: "main", upstream: "origin/main")
            ])

        // Bare and prunable entries must not be flagged as unpushed
        #expect(prunableRepo.linkedWorktrees[0].hasUnpushedWork == false)
        #expect(bareCleanLinkedRepo.mainWorktree?.hasUnpushedWork == false)

        #expect(detachedLinkedRepo.sortTier == 0)
        #expect(prunableRepo.sortTier == 1)
        #expect(cleanLinkedRepo.sortTier == 2)
        #expect(bareCleanLinkedRepo.sortTier == 2)

        let sorted = GitWorkScanner.sortRepositories([cleanLinkedRepo, bareCleanLinkedRepo, prunableRepo, detachedLinkedRepo])
        #expect(sorted.map(\.name) == ["alpha", "beta", "bare-repo", "zeta"])
    }

    @Test("WorktreeRemovalPlanner enforces eligibility and builds safe argument list without --force")
    func removalPlanner() throws {
        let mainWT = GitWorktreeRecord(path: "/repos/app", isMain: true, branch: "main", upstream: "origin/main")
        #expect(WorktreeRemovalPlanner.plan(worktree: mainWT, mainRepoPath: "/repos/app") == nil)

        let dirtyWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, branch: "f", upstream: "origin/f", modifiedCount: 1)
        #expect(WorktreeRemovalPlanner.plan(worktree: dirtyWT, mainRepoPath: "/repos/app") == nil)

        let untrackedWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, branch: "f", upstream: "origin/f", untrackedCount: 1)
        #expect(WorktreeRemovalPlanner.plan(worktree: untrackedWT, mainRepoPath: "/repos/app") == nil)

        let erroredWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, branch: "f", error: "Timed out")
        #expect(WorktreeRemovalPlanner.plan(worktree: erroredWT, mainRepoPath: "/repos/app") == nil)

        let lockedWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, branch: "f", isLocked: true)
        #expect(WorktreeRemovalPlanner.plan(worktree: lockedWT, mainRepoPath: "/repos/app") == nil)

        let prunableWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, branch: "f", isPrunable: true)
        #expect(WorktreeRemovalPlanner.plan(worktree: prunableWT, mainRepoPath: "/repos/app") == nil)

        let bareWT = GitWorktreeRecord(path: "/repos/wt", isMain: false, isBare: true)
        #expect(WorktreeRemovalPlanner.plan(worktree: bareWT, mainRepoPath: "/repos/app") == nil)

        let cleanDetachedWT = GitWorktreeRecord(
            path: "/repos/app/.worktrees/agent",
            isMain: false,
            headOID: "abcdef123456",
            isDetached: true)
        let plan = WorktreeRemovalPlanner.plan(worktree: cleanDetachedWT, mainRepoPath: "/repos/app")
        #expect(plan != nil)
        #expect(plan?.arguments == [
            "-C", "/repos/app",
            "-c", "core.fsmonitor=false",
            "worktree", "remove", "--", "/repos/app/.worktrees/agent"
        ])
        #expect(!(plan?.arguments.contains("--force") ?? true))
        #expect(!(plan?.arguments.contains("-f") ?? true))

        let message = WorktreeRemovalPlanner.confirmationMessage(for: plan!)
        #expect(message.contains("abcdef1"))
        #expect(message.contains("gitignored"))
        #expect(message.contains("per-worktree HEAD reflog"))

        let aheadWT = GitWorktreeRecord(
            path: "/repos/app/.worktrees/ahead",
            isMain: false,
            branch: "feat",
            upstream: "origin/feat",
            aheadCount: 2)
        let aheadPlan = try #require(WorktreeRemovalPlanner.plan(worktree: aheadWT, mainRepoPath: "/repos/app"))
        #expect(WorktreeRemovalPlanner.confirmationMessage(for: aheadPlan).contains("unpushed commits"))

        let goneWT = GitWorktreeRecord(
            path: "/repos/app/.worktrees/gone",
            isMain: false,
            branch: "old",
            upstream: "origin/old",
            upstreamGone: true)
        let gonePlan = try #require(WorktreeRemovalPlanner.plan(worktree: goneWT, mainRepoPath: "/repos/app"))
        #expect(WorktreeRemovalPlanner.confirmationMessage(for: gonePlan).contains("no active upstream"))
    }

    @Test("GitWorkText formats unconfigured, scanning, zero repos, singular/plural clean, and actionable states")
    func textFormatting() {
        let unconfigured = GitWorkText.card(settings: GitWorkSettings(), scan: nil, isScanning: false)
        #expect(unconfigured.value == "Not configured")
        #expect(unconfigured.detail == "Add folders in Settings")

        let configured = GitWorkSettings(rootFolders: ["/repos"])
        let scanning = GitWorkText.card(settings: configured, scan: nil, isScanning: true)
        #expect(scanning.value == "Scanning…")
        #expect(scanning.isUnknown)

        let noneFound = GitWorkText.card(
            settings: configured,
            scan: GitWorkScanResult(repositories: [], totalRepositoryCount: 0, hiddenCleanCount: 0),
            isScanning: false)
        #expect(noneFound.value == "No repositories")
        #expect(noneFound.detail == "Check folders in Settings")

        let oneClean = GitWorkText.card(
            settings: configured,
            scan: GitWorkScanResult(repositories: [], totalRepositoryCount: 1, hiddenCleanCount: 1),
            isScanning: false)
        #expect(oneClean.value == "All clean")
        #expect(oneClean.detail == "1 repository")
        #expect(GitWorkText.cleanEmptyState(totalCount: 1) == "1 repository is clean.")
        #expect(GitWorkText.cleanEmptyState(totalCount: 4) == "All 4 repositories are clean.")
        #expect(GitWorkText.hiddenCleanFooter(hiddenCount: 0) == nil)
        #expect(GitWorkText.hiddenCleanFooter(hiddenCount: 1) == "1 clean repository hidden")
        #expect(GitWorkText.hiddenCleanFooter(hiddenCount: 3) == "3 clean repositories hidden")

        let repo = GitRepositoryRecord(
            name: "demo",
            mainPath: "/repos/demo",
            worktrees: [
                GitWorktreeRecord(path: "/repos/demo", isMain: true, branch: "main", upstream: "origin/main", modifiedCount: 2),
                GitWorktreeRecord(path: "/repos/demo-wt", isMain: false, branch: "feat", upstream: nil)
            ],
            stashCount: 1)
        let actionable = GitWorkText.card(
            settings: configured,
            scan: GitWorkScanResult(repositories: [repo], totalRepositoryCount: 3, hiddenCleanCount: 2),
            isScanning: false)
        #expect(actionable.value == "1 repo · 1 worktree")
        #expect(actionable.detail == "1 dirty · 1 unpushed · 1 stash")
    }

    @Test("live integration test against a temporary git repository and linked worktree")
    func liveIntegrationTest() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gitwork-live-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let repoURL = root.appendingPathComponent("sample-repo", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)

        let runner = LiveGitCommandRunner()
        func runGit(_ args: [String]) async throws {
            let res = try await runner.run(arguments: args, timeout: .seconds(10))
            #expect(res.succeeded, "git \(args.joined(separator: " ")) failed: \(res.stderr)")
        }

        try await runGit(["-C", repoURL.path, "init", "-b", "main"])
        try await runGit(["-C", repoURL.path, "config", "user.email", "test@example.com"])
        try await runGit(["-C", repoURL.path, "config", "user.name", "Test User"])
        try await runGit(["-C", repoURL.path, "config", "commit.gpgsign", "false"])
        try "hello\n".write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await runGit(["-C", repoURL.path, "add", "README.md"])
        try await runGit(["-C", repoURL.path, "commit", "-m", "Initial commit"])

        let wtURL = root.appendingPathComponent("sample-wt", isDirectory: true)
        try await runGit(["-C", repoURL.path, "worktree", "add", "-b", "feature/test", wtURL.path])

        let scanner = GitWorkScanner(runner: runner)
        let scan1 = await scanner.scan(settings: GitWorkSettings(rootFolders: [root.path], maxDepth: 2))
        #expect(scan1.totalRepositoryCount == 1)
        #expect(scan1.repositories.count == 1)
        let repo = scan1.repositories[0]
        #expect(repo.linkedWorktrees.count == 1)
        let linked = repo.linkedWorktrees[0]
        #expect(linked.branch == "feature/test")
        #expect(linked.isRemovableLinkedWorktree)

        // Remove the clean linked worktree using the planner's exact command
        let plan = try #require(WorktreeRemovalPlanner.plan(worktree: linked, mainRepoPath: repo.mainPath))
        let removal = try await runner.run(arguments: plan.arguments, timeout: WorktreeRemovalPlan.timeout)
        #expect(removal.succeeded, "worktree remove failed: \(removal.stderr)")

        let scan2 = await scanner.scan(settings: GitWorkSettings(rootFolders: [root.path], maxDepth: 2))
        #expect(scan2.totalRepositoryCount == 1)
        #expect(scan2.repositories[0].linkedWorktrees.isEmpty)
    }

    @Test("LiveGitCommandRunner starts from the given environment and still sets its own two variables")
    func runnerEnvironment() async throws {
        let runner = LiveGitCommandRunner(
            executablePath: "/usr/bin/env",
            inheritedEnvironment: ["KEPT": "yes", "LC_ALL": "sv_SE.UTF-8"])

        let result = try await runner.run(arguments: [], timeout: .seconds(5))

        #expect(Set(result.stdout.split(separator: "\n")) == ["KEPT=yes", "LC_ALL=C", "GIT_TERMINAL_PROMPT=0"])
    }

    @Test("LiveGitCommandRunner drains >64 KB stdout without deadlocking")
    func runnerDrainsLargeStdout() async throws {
        // /usr/bin/head -c 131072 /dev/zero outputs 128 KB directly without a shell.
        let runner = LiveGitCommandRunner(executablePath: "/usr/bin/head")
        let result = try await runner.run(arguments: ["-c", "131072", "/dev/zero"], timeout: .seconds(5))
        #expect(result.succeeded)
        #expect(result.stdout.utf8.count == 131_072)
    }

    @Test("LiveGitCommandRunner enforces timeout and reports timedOut")
    func runnerEnforcesTimeout() async throws {
        let runner = LiveGitCommandRunner(executablePath: "/bin/sleep")
        let result = try await runner.run(arguments: ["10"], timeout: .milliseconds(150))
        #expect(result.timedOut)
        #expect(!result.succeeded)
    }

    @Test("LiveGitCommandRunner throws CancellationError and terminates process on Task cancel")
    func runnerHandlesCancellation() async throws {
        let runner = LiveGitCommandRunner(executablePath: "/bin/sleep")
        let task = Task {
            try await runner.run(arguments: ["10"], timeout: .seconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    @Test("LiveGitCommandRunner returns on timeout even when a grandchild keeps stdout and stderr open")
    func runnerReturnsOnTimeoutWhenGrandchildKeepsPipesOpen() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwork-grandchild-timeout-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        defer {
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let runner = LiveGitCommandRunner(executablePath: "/bin/sh")
        let start = ContinuousClock.now
        let runTask = Task {
            try await runner.run(
                arguments: [
                    "-c",
                    "/bin/sh -c 'trap \"\" TERM; echo $$ > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; exec /bin/sleep 6' sh \"$1\" & until [ -f \"$1\" ]; do /bin/sleep 0.01; done; exec /bin/sleep 6",
                    "sh",
                    pidFile.path
                ],
                timeout: .milliseconds(500))
        }
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            runTask.cancel()
        }
        defer { watchdog.cancel() }

        let result = try await runTask.value
        let elapsed = ContinuousClock.now - start

        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(elapsed < .seconds(2.5))
        let grandchildPID = try #require(Self.readPID(from: pidFile))
        #expect(Darwin.kill(grandchildPID, 0) == 0, "Expected grandchild to still hold pipes open when runner returned")
    }

    @Test("LiveGitCommandRunner returns on timeout when child exits before a grandchild closes pipes")
    func runnerReturnsOnTimeoutWhenChildExitsBeforeGrandchildClosesPipes() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwork-grandchild-exit-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        defer {
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let runner = LiveGitCommandRunner(executablePath: "/bin/sh")
        let start = ContinuousClock.now
        let runTask = Task {
            try await runner.run(
                arguments: [
                    "-c",
                    "/bin/sleep 6 & echo $! > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; printf 'before-exit'",
                    "sh",
                    pidFile.path
                ],
                timeout: .milliseconds(300))
        }
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            runTask.cancel()
        }
        defer { watchdog.cancel() }

        let result = try await runTask.value
        let elapsed = ContinuousClock.now - start

        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(result.stdout == "before-exit")
        #expect(elapsed < .seconds(2))
        let grandchildPID = try #require(Self.readPID(from: pidFile))
        #expect(Darwin.kill(grandchildPID, 0) == 0, "Expected grandchild to still hold pipes open when runner returned")
    }

    @Test("LiveGitCommandRunner returns promptly with bounded memory when a grandchild writes continuously")
    func runnerReturnsOnTimeoutWhenGrandchildContinuouslyWritesToPipes() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwork-grandchild-noisy-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        defer {
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let runner = LiveGitCommandRunner(executablePath: "/bin/sh")
        let start = ContinuousClock.now
        let runTask = Task {
            try await runner.run(
                arguments: [
                    "-c",
                    "/bin/sh -c 'trap \"\" TERM; echo $$ > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; exec /usr/bin/yes' sh \"$1\" & until [ -f \"$1\" ]; do /bin/sleep 0.01; done; exec /bin/sleep 6",
                    "sh",
                    pidFile.path
                ],
                timeout: .milliseconds(350))
        }
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            runTask.cancel()
        }
        defer { watchdog.cancel() }

        let result = try await runTask.value
        let elapsed = ContinuousClock.now - start

        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(elapsed < .seconds(2))
        #expect(Self.readPID(from: pidFile) != nil)
        #expect(result.stdout.contains("y\n"))
        #expect(result.stdout.utf8.count <= PipeReader.defaultMaxBufferedBytes)
    }

    @Test("LiveGitCommandRunner escalates to SIGKILL when a timed-out child ignores SIGTERM")
    func runnerEscalatesToSigkillWhenChildIgnoresSigterm() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwork-sigkill-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        var childReaped = false
        defer {
            if !childReaped, let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let runner = LiveGitCommandRunner(executablePath: "/bin/sh")
        let start = ContinuousClock.now
        let runTask = Task {
            try await runner.run(
                arguments: [
                    "-c",
                    "trap '' TERM; echo $$ > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; exec /bin/sleep 6",
                    "sh",
                    pidFile.path
                ],
                timeout: .milliseconds(400))
        }
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            runTask.cancel()
        }
        defer { watchdog.cancel() }

        let result = try await runTask.value
        childReaped = true
        let elapsed = ContinuousClock.now - start

        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(result.exitCode == SIGKILL)
        #expect(Self.readPID(from: pidFile) != nil)
        #expect(elapsed >= .seconds(1))
        #expect(elapsed < .seconds(3.5))
    }

    @Test("LiveGitCommandRunner cancels promptly even when a grandchild keeps stdout and stderr open")
    func runnerCancelsPromptlyWhenGrandchildKeepsPipesOpen() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitwork-grandchild-cancel-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        defer {
            if let pid = Self.readPID(from: pidFile) {
                _ = Darwin.kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let runner = LiveGitCommandRunner(executablePath: "/bin/sh")
        let runTask = Task {
            try await runner.run(
                arguments: [
                    "-c",
                    "/bin/sh -c 'trap \"\" TERM; echo $$ > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; exec /bin/sleep 6' sh \"$1\" & until [ -f \"$1\" ]; do /bin/sleep 0.01; done; exec /bin/sleep 6",
                    "sh",
                    pidFile.path
                ],
                timeout: .seconds(10))
        }
        defer { runTask.cancel() }

        var grandchildPID: pid_t?
        for _ in 0..<200 {
            if let pid = Self.readPID(from: pidFile) {
                grandchildPID = pid
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let liveGrandchildPID = try #require(grandchildPID)

        let cancelStart = ContinuousClock.now
        runTask.cancel()
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            _ = Darwin.kill(liveGrandchildPID, SIGKILL)
        }
        defer { watchdog.cancel() }

        do {
            _ = try await runTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
        let elapsed = ContinuousClock.now - cancelStart

        #expect(elapsed < .seconds(2))
        #expect(Darwin.kill(liveGrandchildPID, 0) == 0, "Expected grandchild to still hold pipes open when cancellation returned")
    }

    @Test("PipeReader caps buffered bytes at maxBufferedBytes while draining excess output to EOF")
    func pipeReaderCapsBufferedBytesAndDrainsToEOF() async {
        let pipe = Pipe()
        let writeHandle = pipe.fileHandleForWriting
        let reader = PipeReader(handle: pipe.fileHandleForReading, maxBufferedBytes: 1024)
        defer { reader.close() }
        let payload = Data((0..<(128 * 1024)).map { UInt8($0 & 0xFF) })

        await withCheckedContinuation { (eof: CheckedContinuation<Void, Never>) in
            reader.start {
                eof.resume()
            }
            DispatchQueue.global(qos: .utility).async {
                try? writeHandle.write(contentsOf: payload)
                try? writeHandle.close()
            }
        }

        let collected = reader.collectedData()
        #expect(collected.count == 1024)
        #expect(collected == Data(payload.prefix(1024)))
    }

    private static func readPID(from url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = pid_t(text),
              parsed > 0
        else {
            return nil
        }
        return parsed
    }
}
