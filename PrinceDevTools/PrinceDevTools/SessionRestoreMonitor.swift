import Foundation
import Observation
import SessionRestore

/// `@MainActor` coordinator for Session Restore: runs subprocess-free background snapshots on a
/// low-frequency timer (plus sleep/quit/manual triggers), tracks which saved sessions are currently
/// live and which directories exist without blocking SwiftUI renders, and executes user-initiated
/// restores via `orca`, `hc`, or `herdr-app`.
@MainActor
@Observable
final class SessionRestoreMonitor {
    private(set) var snapshot: SessionSnapshot?
    private(set) var liveSessionIDs: Set<String> = []
    private(set) var existingDirectories: Set<String> = []
    private(set) var settings: SessionRestoreSettings
    private(set) var isViewShown = false
    private(set) var isRestoring = false
    private(set) var statusBanner: String?

    private let store: SessionSnapshotStore
    private let defaults: UserDefaults
    private var timer: Timer?
    private var postRestoreRefreshTask: Task<Void, Never>?
    private var isScanning = false
    private var isAsleep = false
    private var snapshotGeneration: UInt64 = 0

    init(
        store: SessionSnapshotStore = SessionSnapshotStore(fileURL: SessionSnapshotStore.defaultURL()),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.defaults = defaults
        self.settings = SessionRestoreSettings.load(from: defaults)
        let loaded = store.load()
        self.snapshot = loaded
        if let loaded {
            self.existingDirectories = Self.computeExistingDirectories(for: loaded.sessions)
        }
    }

    func start() {
        scheduleTimer()
        refreshAndAutoSnapshot(recordIfNonEmpty: settings.autoSnapshotEnabled)
    }

    func sleep() {
        isAsleep = true
        timer?.invalidate()
        timer = nil
        postRestoreRefreshTask?.cancel()
        postRestoreRefreshTask = nil
        guard settings.autoSnapshotEnabled else { return }
        // Best-effort synchronous snapshot before the Mac goes to sleep.
        snapshotGeneration &+= 1
        let found = SessionDiscoverer.scan(source: .live)
        liveSessionIDs = Set(found.map(\.id))
        if !found.isEmpty, let updated = store.recordSnapshot(sessions: found) {
            snapshot = updated
            existingDirectories = Self.computeExistingDirectories(for: updated.sessions)
        }
    }

    func wake() {
        isAsleep = false
        scheduleTimer()
        refreshAndAutoSnapshot(recordIfNonEmpty: false)
    }

    func terminate() {
        timer?.invalidate()
        timer = nil
        postRestoreRefreshTask?.cancel()
        postRestoreRefreshTask = nil
        guard settings.autoSnapshotEnabled else { return }
        let found = SessionDiscoverer.scan(source: .live)
        if !found.isEmpty {
            _ = store.recordSnapshot(sessions: found)
        }
    }

    func panelOpened() {
        refreshAndAutoSnapshot(recordIfNonEmpty: false)
    }

    func panelClosed() {
        isViewShown = false
        statusBanner = nil
    }

    func showView() {
        isViewShown = true
        refreshAndAutoSnapshot(recordIfNonEmpty: false)
    }

    func hideView() {
        isViewShown = false
        statusBanner = nil
    }

    func saveSnapshotNow() {
        statusBanner = nil
        let generation = snapshotGeneration
        let existingSaved = snapshot?.sessions ?? []
        Task.detached(priority: .userInitiated) {
            let found = SessionDiscoverer.scan(source: .live)
            let candidateDirs = Self.computeExistingDirectories(for: found.isEmpty ? existingSaved : found)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.liveSessionIDs = Set(found.map(\.id))
                guard self.snapshotGeneration == generation else { return }
                if found.isEmpty {
                    self.existingDirectories = candidateDirs
                    self.statusBanner = "No live agent sessions found in Orca or Herdr"
                } else {
                    let newSnapshot = SessionSnapshot(savedAt: Date(), sessions: found)
                    if self.store.save(newSnapshot) {
                        self.snapshotGeneration &+= 1
                        self.snapshot = newSnapshot
                        self.existingDirectories = candidateDirs
                        self.statusBanner = "Saved \(found.count) \(found.count == 1 ? "session" : "sessions")"
                    } else {
                        self.statusBanner = "Could not save snapshot"
                    }
                }
            }
        }
    }

    func clearSnapshot() {
        snapshotGeneration &+= 1
        store.clear()
        snapshot = nil
        existingDirectories = []
        statusBanner = "Saved snapshot cleared"
    }

    func restoreAll() {
        guard let sessions = snapshot?.sessions, !sessions.isEmpty else { return }
        restore(sessions: sessions)
    }

    func restoreSession(_ session: SavedSession) {
        restore(sessions: [session])
    }

    func setAutoSnapshotEnabled(_ enabled: Bool) {
        settings.autoSnapshotEnabled = enabled
        settings.save(to: defaults)
        scheduleTimer()
    }

    func setSnapshotInterval(_ minutes: Int) {
        settings = SessionRestoreSettings(
            autoSnapshotEnabled: settings.autoSnapshotEnabled,
            snapshotIntervalMinutes: minutes,
            orcaPathOverride: settings.orcaPathOverride,
            hcPathOverride: settings.hcPathOverride,
            herdrAppPathOverride: settings.herdrAppPathOverride)
        settings.save(to: defaults)
        scheduleTimer()
    }

    func setOrcaPathOverride(_ path: String) {
        settings.orcaPathOverride = path.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.save(to: defaults)
    }

    func setHcPathOverride(_ path: String) {
        settings.hcPathOverride = path.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.save(to: defaults)
    }

    func setHerdrAppPathOverride(_ path: String) {
        settings.herdrAppPathOverride = path.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.save(to: defaults)
    }

    nonisolated static func directoryExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    nonisolated static func computeExistingDirectories(for sessions: [SavedSession]) -> Set<String> {
        var result: Set<String> = []
        for path in Set(sessions.map(\.launchDirectory)) where directoryExists(path) {
            result.insert(path)
        }
        return result
    }

    // MARK: - Private

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard !isAsleep, settings.autoSnapshotEnabled else { return }
        let interval = settings.snapshotInterval
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAndAutoSnapshot(recordIfNonEmpty: true)
            }
        }
        newTimer.tolerance = max(5, interval * 0.1)
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func refreshAndAutoSnapshot(recordIfNonEmpty: Bool) {
        guard !isScanning else { return }
        isScanning = true
        let generation = snapshotGeneration
        let currentSaved = snapshot?.sessions ?? []
        Task.detached(priority: .background) {
            let found = SessionDiscoverer.scan(source: .live)
            let dirsToCheck = (recordIfNonEmpty && !found.isEmpty) ? found : currentSaved
            let computedDirs = Self.computeExistingDirectories(for: dirsToCheck)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isScanning = false
                self.liveSessionIDs = Set(found.map(\.id))
                guard self.snapshotGeneration == generation else { return }
                if recordIfNonEmpty && !found.isEmpty {
                    if let updated = self.store.recordSnapshot(sessions: found) {
                        self.snapshotGeneration &+= 1
                        self.snapshot = updated
                        self.existingDirectories = computedDirs
                    }
                } else if self.snapshot != nil {
                    self.existingDirectories = computedDirs
                }
            }
        }
    }

    private func restore(sessions: [SavedSession]) {
        guard !isRestoring else { return }
        isRestoring = true
        statusBanner = nil
        postRestoreRefreshTask?.cancel()
        postRestoreRefreshTask = nil
        let currentSettings = settings
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        let generation = snapshotGeneration
        let savedSessions = snapshot?.sessions ?? []

        Task.detached(priority: .userInitiated) {
            let liveFound = SessionDiscoverer.scan(source: .live)
            let liveIDs = Set(liveFound.map(\.id))
            let herdrTerminals = SessionDiscoverer.readHerdrTerminals(
                homeURL: homeURL,
                readFile: { SessionSafeIO.readRegularFile(at: $0) })
            let plan = SessionRestorer.planRestore(
                sessions: sessions,
                liveSessionIDs: liveIDs,
                herdrTerminals: herdrTerminals,
                directoryExists: SessionRestoreMonitor.directoryExists,
                resolveCLI: { name in
                    SessionRestorer.resolveCLI(named: name, settings: currentSettings)
                })
            let summary = await SessionRestorer.execute(plan: plan)
            let postLive = SessionDiscoverer.scan(source: .live)
            let updatedDirs = Self.computeExistingDirectories(for: savedSessions)

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRestoring = false
                self.liveSessionIDs = Set(postLive.map(\.id))
                if self.snapshotGeneration == generation {
                    self.existingDirectories = updatedDirs
                }
                self.statusBanner = SessionRestoreText.summaryMessage(for: summary)
                if summary.restoredCount > 0 {
                    self.schedulePostRestoreLiveRefresh()
                }
            }
        }
    }

    /// Re-scans live sessions briefly after a restore so newly launched agents transition to Live
    /// once their shell finishes starting them.
    private func schedulePostRestoreLiveRefresh() {
        postRestoreRefreshTask?.cancel()
        postRestoreRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.refreshAndAutoSnapshot(recordIfNonEmpty: false)
        }
    }
}
