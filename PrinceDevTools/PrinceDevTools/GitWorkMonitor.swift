import AppKit
import Foundation
import GitWork
import Observation
import os

/// AppKit/Observation bridge for the Git Work tool: runs `/usr/bin/git` scans only while the panel
/// is open, cancels in-flight scans on popover close, and executes user-confirmed clean worktree
/// removals without cancelling them if the popover closes.
@MainActor
@Observable
final class GitWorkMonitor {
    private static let settingsKey = "gitWorkSettings"
    private static let logger = Logger(subsystem: "com.princelundgren.princedevtools", category: "GitWork")

    private let defaults: UserDefaults
    private let scanner: GitWorkScanner
    private let runner: any GitCommandExecuting

    private(set) var settings: GitWorkSettings
    private(set) var scan: GitWorkScanResult?
    private(set) var isScanning = false
    private(set) var isViewShown = false
    private(set) var removingWorktreePaths: Set<String> = []
    private(set) var removalError: String?
    private(set) var copiedItemID: String?

    private var isPanelOpen = false
    private var scanTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0
    private var copyClearTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        runner: any GitCommandExecuting = LiveGitCommandRunner(),
        scanner: GitWorkScanner? = nil
    ) {
        self.defaults = defaults
        self.runner = runner
        self.scanner = scanner ?? GitWorkScanner(runner: runner)
        self.settings = Self.loadSettings(from: defaults)
    }

    func panelOpened() {
        isPanelOpen = true
        guard !settings.rootFolders.isEmpty else {
            scan = nil
            isScanning = false
            return
        }
        startScan()
    }

    func panelClosed() {
        isPanelOpen = false
        isViewShown = false
        removalError = nil
        cancelActiveScan()
    }

    func terminate() {
        cancelActiveScan()
        copyClearTask?.cancel()
        copyClearTask = nil
    }

    func showView() {
        isViewShown = true
    }

    func hideView() {
        isViewShown = false
    }

    func refreshNow() {
        guard !settings.rootFolders.isEmpty else {
            scan = nil
            isScanning = false
            return
        }
        startScan()
    }

    func addRootFolders(_ paths: [String]) {
        var updated = settings.rootFolders
        var changed = false
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !updated.contains(trimmed) else { continue }
            updated.append(trimmed)
            changed = true
        }
        guard changed else { return }
        var next = settings
        next.rootFolders = updated
        applySettings(next)
    }

    func removeRootFolder(_ path: String) {
        let updated = settings.rootFolders.filter { $0 != path }
        guard updated != settings.rootFolders else { return }
        var next = settings
        next.rootFolders = updated
        applySettings(next)
    }

    func setMaxDepth(_ depth: Int) {
        let clamped = GitWorkSettings.clampDepth(depth)
        guard clamped != settings.maxDepth else { return }
        var next = settings
        next.maxDepth = clamped
        applySettings(next)
    }

    func setCheckOtherBranches(_ enabled: Bool) {
        guard enabled != settings.checkOtherBranches else { return }
        var next = settings
        next.checkOtherBranches = enabled
        applySettings(next)
    }

    func dismissRemovalError() {
        removalError = nil
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ path: String, itemID: String) {
        copyToPasteboard(path)
        flashCopied(itemID: itemID)
    }

    func copyBranch(_ branch: String, itemID: String) {
        copyToPasteboard(branch)
        flashCopied(itemID: itemID)
    }

    func removeWorktree(plan: WorktreeRemovalPlan) {
        guard !removingWorktreePaths.contains(plan.worktreePath) else { return }

        removalError = nil
        removingWorktreePaths.insert(plan.worktreePath)

        // Intentionally not stored in scanTask: closing the popover must never cancel an in-flight
        // user-initiated `git worktree remove`.
        let runner = self.runner
        Task { [weak self] in
            let outcome: Result<GitCommandResult, any Error>
            do {
                let res = try await Task.detached(priority: .userInitiated) {
                    try await runner.run(arguments: plan.arguments, timeout: WorktreeRemovalPlan.timeout)
                }.value
                outcome = .success(res)
            } catch {
                outcome = .failure(error)
            }

            guard let self else { return }
            self.removingWorktreePaths.remove(plan.worktreePath)

            switch outcome {
            case .success(let result) where result.succeeded:
                if self.isPanelOpen {
                    self.startScan()
                } else {
                    self.scan = nil
                }
            case .success(let result):
                if result.timedOut {
                    self.removalError = "Removing worktree timed out after 60 seconds."
                } else {
                    let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.removalError = stderr.isEmpty ? "git worktree remove failed (exit \(result.exitCode))." : stderr
                    if self.isPanelOpen {
                        self.startScan()
                    } else {
                        self.scan = nil
                    }
                }
            case .failure(let error):
                self.removalError = error.localizedDescription
            }
        }
    }

    private func applySettings(_ next: GitWorkSettings) {
        settings = next
        saveSettings(next)
        if next.rootFolders.isEmpty {
            cancelActiveScan()
            scan = nil
        } else if isPanelOpen {
            startScan()
        } else {
            scan = nil
        }
    }

    private func startScan() {
        cancelActiveScan()
        let currentSettings = settings
        guard !currentSettings.rootFolders.isEmpty else {
            scan = nil
            isScanning = false
            return
        }

        scanGeneration &+= 1
        let generation = scanGeneration
        isScanning = true
        let scanner = self.scanner

        scanTask = Task.detached(priority: .background) { [weak self] in
            let result = await scanner.scan(settings: currentSettings)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.scanGeneration == generation else { return }
                self.scan = result
                self.isScanning = false
                self.scanTask = nil
            }
        }
    }

    private func cancelActiveScan() {
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    private func flashCopied(itemID: String) {
        copiedItemID = itemID
        copyClearTask?.cancel()
        copyClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, self.copiedItemID == itemID else { return }
            self.copiedItemID = nil
        }
    }

    private static func loadSettings(from defaults: UserDefaults) -> GitWorkSettings {
        guard let stored = defaults.object(forKey: settingsKey) else {
            return GitWorkSettings()
        }
        guard let data = stored as? Data else {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): stored value is not Data")
            return GitWorkSettings()
        }
        do {
            return try JSONDecoder().decode(GitWorkSettings.self, from: data)
        } catch {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return GitWorkSettings()
        }
    }

    private func saveSettings(_ settings: GitWorkSettings) {
        do {
            defaults.set(try JSONEncoder().encode(settings), forKey: Self.settingsKey)
        } catch {
            Self.logger.error("Couldn't save \(Self.settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
