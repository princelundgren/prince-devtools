import Observation

/// Decides when Build Folders scans and keeps the latest result. One scan runs at a time, at
/// background priority, and nothing on the main actor awaits it.
@MainActor @Observable
public final class BuildFolderScans {
    /// One scan; throws when cancelled.
    public typealias Scan = @Sendable () async throws -> BuildFolderScan

    /// How long the low-space notification waits for names.
    public static let nameWait = Duration.seconds(10)

    /// The last finished scan; it stays while the next one runs.
    public private(set) var latest: BuildFolderScan?
    /// A scan is running and its result is wanted.
    public private(set) var isScanning = false

    /// The last started, kept when cancelled so that the next one can wait for it to end.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isNeededWithoutPanel = false
    @ObservationIgnored private var waits: [Int: (deadline: Task<Void, Never>, deliver: Delivery)] = [:]
    @ObservationIgnored private var waitCount = 0

    private typealias Delivery = @MainActor (BuildFolderScan?) -> Void
    private let makeScan: @MainActor () -> Scan
    private let sleep: @Sendable (Duration) async throws -> Void

    /// `makeScan` is asked for a new scan each time one starts.
    public convenience init(makeScan: @escaping @MainActor () -> Scan) {
        self.init(makeScan: makeScan, sleep: { try await Task.sleep(for: $0) })
    }

    init(makeScan: @escaping @MainActor () -> Scan, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.makeScan = makeScan
        self.sleep = sleep
    }

    /// The panel opened, or the disk got low while it was open: uses the running scan, if any.
    public func scanForPanel() {
        if !isScanning { start() }
    }

    /// Refresh: starts over.
    public func refresh() {
        start()
    }

    /// Starts over, and closing the panel no longer cancels the scan.
    public func deletionFinished() {
        isNeededWithoutPanel = true
        start()
    }

    /// Uses the running scan, if any, and calls `deliver` once: with the next finished scan, or
    /// with `nil` after ``nameWait``, leaving the scan running.
    public func scanForNotification(deliver: @escaping @MainActor (BuildFolderScan?) -> Void) {
        isNeededWithoutPanel = true
        waitCount += 1
        let wait = waitCount
        let deadline = Task { [weak self, sleep] in
            guard (try? await sleep(Self.nameWait)) != nil else { return }
            self?.waits.removeValue(forKey: wait)?.deliver(nil)
        }
        waits[wait] = (deadline, deliver)
        scanForPanel()
    }

    /// Cancels the running scan if only the panel asked for it.
    public func panelClosed() {
        if !isNeededWithoutPanel { cancel() }
    }

    /// Cancels the running scan whoever asked for it, for quitting.
    public func cancel() {
        generation += 1
        task?.cancel()
        isScanning = false
    }

    private func start() {
        cancel()
        let previous = task
        let scan = makeScan()
        let current = generation
        isScanning = true
        task = Task.detached(priority: .background) { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let result = try? await scan() else { return }
            await self?.finished(result, generation: current)
        }
    }

    private func finished(_ scan: BuildFolderScan, generation: Int) {
        guard generation == self.generation else { return }
        latest = scan
        isScanning = false
        isNeededWithoutPanel = false
        let delivered = waits.values
        waits = [:]
        for wait in delivered {
            wait.deadline.cancel()
            wait.deliver(scan)
        }
    }
}
