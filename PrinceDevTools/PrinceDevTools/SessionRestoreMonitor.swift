import Foundation
import Observation
import SessionRestore

/// `@MainActor` coordinator for Session Restore: runs subprocess-free background snapshots on a
/// low-frequency timer (plus sleep/quit/manual triggers), tracks which saved sessions are currently
/// live, and executes user-initiated restores via `orca`, `hc`, or `herdr-app`.
@MainActor
@Observable
final class SessionRestoreMonitor {
    private(set) var snapshot: SessionSnapshot?
    private(set) var liveSessionIDs: Set<String> = []
    private(set) var settings: SessionRestoreSettings
    private(set) var isViewShown = false
    private(set) var isRestoring = false
    private(set) var statusBanner: String?

    private let store: SessionSnapshotStore
    private let defaults: UserDefaults
    private var timer: Timer?
    private var isScanning = false
    private var isAsleep = false

    init(
        store: SessionSnapshotStore = SessionSnapshotStore(fileURL: SessionSnapshotStore.defaultURL()),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.defaults = defaults
        self.settings = SessionRestoreSettings.load(from: defaults)
        self.snapshot = store.load()
    }

    func start() {
        scheduleTimer()
        refreshAndAutoSnapshot(recordIfNonEmpty: true)
    }

    func sleep() {
        isAsleep = true
        timer?.invalidate()
        timer = nil
        // Best-effort synchronous snapshot before the Mac goes to sleep.
        let found = SessionDiscoverer.scan(source: .live)
        liveSessionIDs = Set(found.map(\.id))
        if let updated = store.recordSnapshot(sessions: found) {
            snapshot = updated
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
    }

    func showView() {
        isViewShown = true
        refreshAndAutoSnapshot(recordIfNonEmpty: false)
    }

    func hideView() {
        isViewShown = false
    }

    func saveSnapshotNow() {
        statusBanner = nil
        let store = self.store
        Task.detached(priority: .userInitiated) {
            let found = SessionDiscoverer.scan(source: .live)
            let updated = store.recordSnapshot(sessions: found)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.liveSessionIDs = Set(found.map(\.id))
                if let updated {
                    self.snapshot = updated
                }
                self.statusBanner = found.isEmpty
                    ? "No live agent sessions found in Orca or Herdr"
                    : "Saved \(found.count) \(found.count == 1 ? "session" : "sessions")"
            }
        }
    }

    func clearSnapshot() {
        store.clear()
        snapshot = nil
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
        let store = self.store
        Task.detached(priority: .background) {
            let found = SessionDiscoverer.scan(source: .live)
            let updated: SessionSnapshot?
            if recordIfNonEmpty {
                updated = store.recordSnapshot(sessions: found)
            } else {
                updated = nil
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isScanning = false
                self.liveSessionIDs = Set(found.map(\.id))
                if let updated {
                    self.snapshot = updated
                }
            }
        }
    }

    private func restore(sessions: [SavedSession]) {
        guard !isRestoring else { return }
        isRestoring = true
        statusBanner = nil
        let currentSettings = settings
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())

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

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRestoring = false
                self.liveSessionIDs = Set(postLive.map(\.id))
                self.statusBanner = SessionRestoreText.summaryMessage(for: summary)
            }
        }
    }
}
