import AppKit
import BuildFolders
import Foundation
import GitWork
import Observation
import os

/// AppKit/Observation bridge for the Build Folders tool: runs the launch clean-up, scans when the
/// panel or a notification asks, and deletes folders the user confirmed. A removal is never
/// cancelled, and nothing here awaits a background task on the main actor.
@MainActor
@Observable
final class BuildFoldersMonitor {
    private nonisolated static let logger = Logger(subsystem: "com.princelundgren.princedevtools", category: "BuildFolders")

    let scans: BuildFolderScans
    /// As the listed paths give it.
    let home: String

    private(set) var isViewShown = false
    /// Folders being deleted, and those deleted that the last scan may still list.
    private(set) var deletingFolders: Set<BuildFolderIdentity> = []
    /// The same for unfinished deletions being tried again.
    private(set) var retryingLeftovers: Set<String> = []
    private(set) var deletionError: String?
    private(set) var copiedItemID: String?

    private let service: BuildFolderService
    private let gitWorkSettings: @MainActor () -> GitWorkSettings
    private var isPanelOpen = false
    private var copyClearTask: Task<Void, Never>?

    init(
        gitWorkSettings: @escaping @MainActor () -> GitWorkSettings,
        locations: BuildFolderLocations = BuildFolderLocations(
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.princelundgren.princedevtools"),
        scans: BuildFolderScans? = nil
    ) {
        let service = BuildFolderService(locations: locations)
        self.service = service
        self.gitWorkSettings = gitWorkSettings
        self.home = locations.home
        self.scans = scans ?? BuildFolderScans {
            let settings = gitWorkSettings()
            return { try await service.scan(gitWork: settings) }
        }
    }

    var hasGitWorkFolders: Bool { !gitWorkSettings().rootFolders.isEmpty }

    /// Removes what a quit or crash left of confirmed deletions; call once, at launch.
    func start() {
        service.removeUnfinished()
    }

    func terminate() {
        scans.cancel()
        copyClearTask?.cancel()
    }

    func panelOpened() {
        isPanelOpen = true
        scans.scanForPanel()
    }

    func panelClosed() {
        isPanelOpen = false
        isViewShown = false
        deletionError = nil
        scans.panelClosed()
    }

    /// For a drop that posts no notification: scans only while the panel is open.
    func diskBecameLow() {
        if isPanelOpen { scans.scanForPanel() }
    }

    func showView() {
        isViewShown = true
    }

    func hideView() {
        isViewShown = false
    }

    func refreshNow() {
        scans.refresh()
    }

    /// Call only from the confirmation: this deletes.
    func delete(_ folder: BuildFolder) {
        guard deletingFolders.insert(folder.id).inserted else { return }
        deletionError = nil
        let service = service
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let removal = try await service.delete(folder)
                // Awaited at the removal's own priority, so that waiting doesn't raise it.
                Task.detached(priority: .background) {
                    _ = await removal.value
                    await self?.deletionEnded()
                }
            } catch {
                await self?.deletionFailed(folder, error)
            }
        }
    }

    func retry(_ leftover: BuildFolderLeftover) {
        guard retryingLeftovers.insert(leftover.id).inserted else { return }
        let removal = service.retry(leftover)
        Task.detached(priority: .background) { [weak self] in
            let isRemoved = await removal.value
            await self?.retryEnded(leftover.id, isRemoved: isRemoved)
        }
    }

    func dismissDeletionError() {
        deletionError = nil
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Opens a new Terminal window in the folder at `path`; a failure is only logged. Terminal would
    /// run a file, so a path that is no longer a folder isn't opened.
    func openInTerminal(path: String) {
        let folder = URL(fileURLWithPath: path)
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            Self.logger.error("Not opening Terminal: \(path, privacy: .private) is no longer a folder")
            return
        }
        let terminalID = TerminalOpener.terminalBundleID
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalID) else {
            Self.logger.error("No app found for \(terminalID, privacy: .public)")
            return
        }
        NSWorkspace.shared.open(
            [folder], withApplicationAt: terminal,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error {
                Self.logger.error("Opening Terminal failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func copyPath(_ path: String, itemID: String) {
        copyToPasteboard(path)
        copiedItemID = itemID
        copyClearTask?.cancel()
        copyClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, self.copiedItemID == itemID else { return }
            self.copiedItemID = nil
        }
    }

    private func deletionEnded() {
        scans.deletionFinished()
    }

    private func deletionFailed(_ folder: BuildFolder, _ error: any Error) {
        deletingFolders.remove(folder.id)
        deletionError = BuildFolderText.deletionError(error, folder: folder, home: home)
        scans.deletionFinished()
    }

    private func retryEnded(_ id: String, isRemoved: Bool) {
        if !isRemoved { retryingLeftovers.remove(id) }
        scans.deletionFinished()
    }
}
