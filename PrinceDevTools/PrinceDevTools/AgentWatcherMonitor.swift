import AgentWatcher
import AppKit
import Darwin
import Foundation
import Observation
import os

/// Manages subprocess-free Agent Watcher discovery, event-driven filesystem + process-exit
/// watching (zero background polling timer), persisted settings, and user-initiated focus actions.
@MainActor
@Observable
final class AgentWatcherMonitor {
    private static let settingsKey = "agentWatcherSettings"
    private static let debounceNanoseconds: UInt64 = 250_000_000
    private static let logger = Logger(subsystem: "com.princelundgren.princedevtools", category: "AgentWatcher")

    private let source: AgentDiscoverySource
    private let defaults: UserDefaults

    private var fileWatchers: [String: WatchedVnode] = [:]
    private var pidWatchers: [pid_t: DispatchSourceProcess] = [:]
    private var debounceTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var copyClearTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0
    private var started = false

    private(set) var scan: AgentWatcherScan = .empty
    private(set) var settings: AgentWatcherSettings
    private(set) var isViewShown = false
    private(set) var isFocusing = false
    private(set) var statusBanner: String?
    private(set) var copiedSessionID: String?

    var sessions: [AgentSession] { scan.sessions }

    init(source: AgentDiscoverySource = .live, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        self.settings = Self.loadSettings(from: defaults)
    }

    func start() {
        guard !started else { return }
        started = true
        refreshNow()
    }

    func terminate() {
        started = false
        debounceTask?.cancel()
        debounceTask = nil
        scanTask?.cancel()
        scanTask = nil
        copyClearTask?.cancel()
        copyClearTask = nil
        cancelAllWatchers()
    }

    func wake() {
        guard started else { return }
        refreshNow()
    }

    func panelOpened() {
        refreshNow()
    }

    func panelClosed() {
        isViewShown = false
        statusBanner = nil
        copiedSessionID = nil
    }

    func showView() {
        isViewShown = true
        refreshNow()
    }

    func hideView() {
        isViewShown = false
        statusBanner = nil
    }

    func refreshNow() {
        debounceTask?.cancel()
        debounceTask = nil
        runScan()
    }

    // MARK: - Settings

    func setShowMenuBarAttention(_ enabled: Bool) {
        guard settings.showMenuBarAttention != enabled else { return }
        settings.showMenuBarAttention = enabled
        saveSettings()
    }

    func setHerdrAppPathOverride(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.herdrAppPathOverride != trimmed else { return }
        settings.herdrAppPathOverride = trimmed
        saveSettings()
    }

    func setExtraClaudeConfigDirs(_ dirs: [String]) {
        let cleaned = dirs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard settings.extraClaudeConfigDirs != cleaned else { return }
        settings.extraClaudeConfigDirs = cleaned
        saveSettings()
        refreshNow()
    }

    // MARK: - User-initiated actions

    func performPrimaryAction(for session: AgentSession) {
        switch session.source {
        case .herdr(let address):
            focusHerdrTerminal(address: address)
        case .claudeStandalone:
            copyPath(for: session)
        }
    }

    func copyPath(for session: AgentSession) {
        guard let cwd = session.cwd, !cwd.isEmpty else { return }
        copyToPasteboard(cwd, sessionID: session.id)
    }

    func copySessionID(for session: AgentSession) {
        guard let sessionID = session.sessionID, !sessionID.isEmpty else { return }
        copyToPasteboard(sessionID, sessionID: session.id)
    }

    func revealInFinder(for session: AgentSession) {
        guard let cwd = session.cwd, !cwd.isEmpty else { return }
        let url = URL(fileURLWithPath: cwd)
        guard FileManager.default.fileExists(atPath: url.path) else {
            statusBanner = "Folder no longer exists on disk."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func copyToPasteboard(_ string: String, sessionID: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        copiedSessionID = sessionID
        copyClearTask?.cancel()
        copyClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            if self?.copiedSessionID == sessionID {
                self?.copiedSessionID = nil
            }
        }
    }

    private func focusHerdrTerminal(address: String) {
        guard !isFocusing else { return }
        let plan = AgentFocusPlanner.planFocus(
            address: address,
            settings: settings,
            homeDirectory: source.homeDirectory)
        switch plan {
        case .failure(let error):
            statusBanner = error.userMessage
        case .success(let action):
            isFocusing = true
            statusBanner = nil
            Task { [weak self] in
                let result: Result<Void, AgentFocusError> = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(returning: AgentFocusRunner.run(action))
                    }
                }
                guard let self else { return }
                self.isFocusing = false
                switch result {
                case .success:
                    self.statusBanner = nil
                case .failure(let error):
                    self.statusBanner = error.userMessage
                }
            }
        }
    }

    // MARK: - Scanning & watcher reconciliation

    private func scheduleDebouncedRescan() {
        guard started else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.runScan()
        }
    }

    private func runScan() {
        scanGeneration &+= 1
        let generation = scanGeneration
        let currentSettings = settings
        let discoverySource = source

        scanTask?.cancel()
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let result = AgentDiscoverer.scan(settings: currentSettings, source: discoverySource)
            await MainActor.run {
                guard let self, self.started, self.scanGeneration == generation else { return }
                self.scan = result
                self.reconcileWatchers(for: result)
            }
        }
    }

    private func reconcileWatchers(for result: AgentWatcherScan) {
        guard started else { return }

        // 1. Desired directory and target-file paths (falling back to nearest existing ancestor
        //    up to homeDirectory when a watched directory does not exist yet).
        var desiredPaths: Set<String> = []
        let herdrDir = AgentDiscoverer.herdrTerminalsURL(homeDirectory: source.homeDirectory)
            .deletingLastPathComponent()
            .path
        if let watchPath = nearestExistingAncestor(of: herdrDir, stoppingAt: source.homeDirectory) {
            desiredPaths.insert(watchPath)
        }

        let configDirs = AgentDiscoverer.claudeConfigDirectories(
            settings: settings,
            homeDirectory: source.homeDirectory,
            standardizePath: source.standardizePath)
        for dir in configDirs {
            let sessionsDir = URL(fileURLWithPath: dir).appendingPathComponent("sessions").path
            if let watchPath = nearestExistingAncestor(of: sessionsDir, stoppingAt: source.homeDirectory) {
                desiredPaths.insert(watchPath)
            }
        }
        for filePath in result.watchedFilePaths {
            desiredPaths.insert(filePath)
        }

        // Remove watchers for paths no longer desired, or whose inode changed (atomic replace).
        for (path, watcher) in fileWatchers {
            let currentIdentity = AgentWatcherSafeIO.fileIdentity(atPath: path)
            if !desiredPaths.contains(path) || currentIdentity != watcher.identity {
                watcher.source.cancel()
                fileWatchers.removeValue(forKey: path)
            }
        }

        // Attach watchers for existing desired paths not currently watched.
        for path in desiredPaths where fileWatchers[path] == nil {
            if let watcher = makeFileWatcher(atPath: path) {
                fileWatchers[path] = watcher
            }
        }

        // 2. Reconcile pre-dedup Claude PID process-exit watchers.
        let desiredPIDs = result.watchedClaudePIDs
        for (pid, source) in pidWatchers where !desiredPIDs.contains(pid) {
            source.cancel()
            pidWatchers.removeValue(forKey: pid)
        }
        for pid in desiredPIDs where pidWatchers[pid] == nil {
            let procSource = DispatchSource.makeProcessSource(
                identifier: pid,
                eventMask: .exit,
                queue: .main)
            procSource.setEventHandler { [weak self, weak procSource] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let existing = self.pidWatchers[pid], existing === procSource {
                        self.pidWatchers.removeValue(forKey: pid)
                        existing.cancel()
                    }
                    self.scheduleDebouncedRescan()
                }
            }
            procSource.resume()
            if Darwin.kill(pid, 0) != 0 {
                procSource.cancel()
                scheduleDebouncedRescan()
            } else {
                pidWatchers[pid] = procSource
            }
        }
    }

    private func nearestExistingAncestor(of path: String, stoppingAt root: String) -> String? {
        var url = URL(fileURLWithPath: path)
        let stopPath = URL(fileURLWithPath: root).standardizedFileURL.path
        while true {
            let candidate = url.path
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
            if candidate == stopPath || candidate == "/" {
                return nil
            }
            url.deleteLastPathComponent()
        }
    }

    private func makeFileWatcher(atPath path: String) -> WatchedVnode? {
        let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return nil
        }
        let identity = FileIdentity(device: st.st_dev, inode: st.st_ino)

        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main)
        dispatchSource.setEventHandler { [weak self, weak dispatchSource] in
            MainActor.assumeIsolated {
                guard let self, let flags = dispatchSource?.data else { return }
                if flags.contains(.delete) || flags.contains(.rename),
                   let existing = self.fileWatchers[path],
                   existing.identity == identity
                {
                    self.fileWatchers.removeValue(forKey: path)
                    existing.source.cancel()
                }
                self.scheduleDebouncedRescan()
            }
        }
        dispatchSource.setCancelHandler {
            Darwin.close(fd)
        }
        dispatchSource.resume()
        return WatchedVnode(identity: identity, source: dispatchSource)
    }

    private func cancelAllWatchers() {
        for (_, watcher) in fileWatchers {
            watcher.source.cancel()
        }
        fileWatchers.removeAll()
        for (_, source) in pidWatchers {
            source.cancel()
        }
        pidWatchers.removeAll()
    }

    private func saveSettings() {
        do {
            defaults.set(try JSONEncoder().encode(settings), forKey: Self.settingsKey)
        } catch {
            Self.logger.error("Couldn't save \(Self.settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func loadSettings(from defaults: UserDefaults) -> AgentWatcherSettings {
        guard let stored = defaults.object(forKey: settingsKey) else {
            return .default
        }
        guard let data = stored as? Data else {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): stored value is not Data")
            return .default
        }
        do {
            return try JSONDecoder().decode(AgentWatcherSettings.self, from: data)
        } catch {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .default
        }
    }
}

private struct WatchedVnode {
    let identity: FileIdentity
    let source: DispatchSourceFileSystemObject
}
