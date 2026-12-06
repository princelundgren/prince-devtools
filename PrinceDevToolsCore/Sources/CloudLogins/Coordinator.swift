import Foundation
import Observation

/// Posts Cloud Logins notifications.
public protocol Notifying: Sendable {
    /// One grouped notification for logins entering their warning window, with a **Log In** action.
    func postExpiryNotification(logins: [Login]) async
    /// A custom login waits for **Done**; carries a **Done** action.
    func postCustomDone(login: Login) async
    /// An unapproved custom login paused a batch; body click opens Logins view, no **Run It** action.
    func postApprovalNeeded(login: Login) async
    /// Saving `cloud-logins.json` failed.
    func postSaveFailed(reason: String) async
}

/// Reads an AWS SSO session's cache file.
public protocol AWSCacheReading: Sendable {
    func state(session: String, previous: AWSCacheState) -> AWSCacheState
}

public struct AWSCacheFileReader: AWSCacheReading {
    public let cacheDirectory: URL

    public init(cacheDirectory: URL) {
        self.cacheDirectory = cacheDirectory
    }

    public func state(session: String, previous: AWSCacheState) -> AWSCacheState {
        let file = awsCacheFile(forSession: session, cacheDirectory: cacheDirectory)
        do {
            return try readCacheState(at: file, previous: previous)
        } catch {
            return previous
        }
    }
}

/// Reads gcloud's `credentials.db`.
public protocol GcloudCredentialsReading: Sendable {
    func read() -> GcloudCredentials?
}

public struct GcloudCredentialsFileReader: GcloudCredentialsReading {
    public let configDirectory: URL

    public init(configDirectory: URL) {
        self.configDirectory = configDirectory
    }

    public func read() -> GcloudCredentials? {
        try? readGcloudCredentials(at: gcloudCredentialsFile(configDirectory: configDirectory))
    }
}

/// How one login of the running batch ended.
public enum LoginOutcome: Equatable, Sendable {
    case succeeded(id: UUID)
    case failed(id: UUID, reason: LoginFailure)
    case cancelled(id: UUID)
    case skipped(id: UUID)

    public var id: UUID {
        switch self {
        case .succeeded(let id), .failed(let id, _), .cancelled(let id), .skipped(let id): id
        }
    }

    init?(_ event: QueueEvent) {
        switch event {
        case .succeeded(let id, _): self = .succeeded(id: id)
        case .failed(let id, .cancelled): self = .cancelled(id: id)
        case .failed(let id, let reason): self = .failed(id: id, reason: reason)
        case .skipped(let id): self = .skipped(id: id)
        case .queued, .started, .waitingForApproval, .waitingForDone, .finished: return nil
        }
    }
}

/// Which CLI config/cache directories currently have tracked logins and need FSEvents watchers.
public struct TrackedWatchKinds: Equatable, Sendable {
    public let hasAWS: Bool
    public let hasGcloud: Bool
    public let hasAzure: Bool

    public var isEmpty: Bool { !hasAWS && !hasGcloud && !hasAzure }

    public init(hasAWS: Bool, hasGcloud: Bool, hasAzure: Bool) {
        self.hasAWS = hasAWS
        self.hasGcloud = hasGcloud
        self.hasAzure = hasAzure
    }
}

/// Owns Cloud Logins state, persistence, sequential login queue, live checks, external detection,
/// and notifications. Completely idle (no FSEvents, no timer, no shell PATH) when zero logins are
/// tracked.
@MainActor
@Observable
public final class Coordinator {
    private enum CheckableCLI: Hashable {
        case databricks, gcloud, azure
    }

    private enum QueueCommand: Sendable {
        case enqueue([Login], timeout: TimeInterval)
        case cancel
        case done(UUID)
        case confirmApproval(UUID, approved: Bool)
        case remove(UUID)
    }

    public private(set) var model: LoginsModel
    /// The time of the last tick or refresh.
    public private(set) var now: Date
    /// Where an unreadable or unsupported `cloud-logins.json` was set aside at load.
    public private(set) var loadNotice: URL?
    /// Running batch progress, or `nil` when idle.
    public private(set) var batch: BatchProgress?
    /// The login currently running or paused in the queue.
    public private(set) var running: UUID?
    /// Logins waiting in the queue, in order.
    public private(set) var queued: [UUID] = []
    /// Outcomes of finished logins in the current batch.
    public private(set) var outcomes: [LoginOutcome] = []
    /// The custom login waiting for **Done**.
    public private(set) var waitingCustomID: UUID?
    /// The custom login paused in the queue waiting for **Run It** / **Not Now**.
    public private(set) var awaitingApprovalID: UUID?
    /// Last non-cancel failure per login, in memory only.
    public private(set) var lastFailures: [UUID: LoginFailure] = [:]
    /// Why the last save failed; `nil` once a save succeeds.
    public private(set) var saveFailure: String?
    /// Set after importing from `PrinceClockIn` so the UI can show the one-time quit/Launch-at-Login note.
    public private(set) var didImportFromPrinceClockIn = false
    /// Invoked whenever a batch pauses on an unapproved custom command or waits for **Done**, so
    /// an open panel can switch to the Logins second view.
    @ObservationIgnored public var onFocusLoginsViewRequested: (@MainActor () -> Void)?

    public var isChecking: Bool { runningChecks > 0 }
    public var isBatchRunning: Bool { batch != nil }

    /// The Logins view's card for the running batch, or `nil` when the queue is idle.
    public var batchCard: BatchCard? {
        batch.map {
            CloudLogins.batchCard(
                batch: $0,
                running: running.flatMap(login),
                next: queued.lazy.compactMap(login).first,
                outcomes: outcomes,
                waitingForDone: waitingCustomID.flatMap(login))
        }
    }

    /// Due logins not currently running or queued, in tracked order.
    public var actionableDueLoginIDs: [UUID] {
        var active = Set(queued)
        if let running { active.insert(running) }
        let leadTime = model.state.settings.notificationLeadTime
        return model.state.logins
            .filter { isDue($0, now: now, leadTime: leadTime) && !active.contains($0.id) }
            .map(\.id)
    }

    /// The main-panel **Logins** card at the last tick or refresh.
    public func loginsCard(locale: Locale) -> LoginsCard {
        CloudLogins.loginsCard(
            logins: model.state.logins,
            isLoaded: true,
            now: now,
            leadTime: model.state.settings.notificationLeadTime,
            batch: batch,
            runningID: running,
            queuedIDs: queued,
            failures: lastFailures,
            locale: locale)
    }

    /// Messages Cloud Logins contributes to the main panel's `MessageArea`.
    public func panelMessages(locale: Locale) -> [CloudLoginsMessage] {
        cloudLoginsMessages(
            logins: model.state.logins,
            now: now,
            leadTime: model.state.settings.notificationLeadTime,
            runningID: running,
            queuedIDs: queued,
            saveFailure: saveFailure,
            locale: locale)
    }

    /// Login `id`'s tile at the last tick or refresh, or `nil` for a login not tracked.
    public func tile(for id: UUID, locale: Locale, calendar: Calendar) -> TilePresentation? {
        guard let login = login(id) else { return nil }
        let isAwaitingApproval = awaitingApprovalID == id
        let activity: TileActivity = (running == id && !isAwaitingApproval)
            ? .running
            : queued.contains(id) ? .queued : .idle
        let facts = TileFacts(
            activity: activity,
            failure: lastFailures[id],
            isAwaitingApproval: isAwaitingApproval,
            possibleLoginAt: model.possibleLogins[id]?.time,
            isPossibleLoginFoundOnWake: model.possibleLogins[id]?.isFoundOnWake ?? false)
        return tilePresentation(
            for: login,
            now: now,
            leadTime: model.state.settings.notificationLeadTime,
            facts: facts,
            locale: locale,
            calendar: calendar)
    }

    public var canCheckNow: Bool {
        !isChecking && !isCLICheckedLoginRunning && isCheckableLoginTracked
    }

    public var checkNowHelp: String {
        if !isCheckableLoginTracked {
            "Nothing to check: no Databricks workspace profile, gcloud account or Azure tenant is tracked."
        } else if isChecking {
            "A check is running."
        } else if isCLICheckedLoginRunning {
            "Available once the Databricks, gcloud or Azure login that's running ends."
        } else {
            "Ask the Databricks, gcloud and Azure CLIs whether each of their logins is still valid."
        }
    }

    /// Which FSEvents watchers should be active for the currently tracked logins.
    public var trackedWatchKinds: TrackedWatchKinds {
        var hasAWS = false
        var hasGcloud = false
        var hasAzure = false
        for login in model.state.logins {
            switch login.kind {
            case .awsSSOSession: hasAWS = true
            case .gcloudAccount: hasGcloud = true
            case .azureTenant: hasAzure = true
            case .databricksProfile, .custom: break
            }
        }
        return TrackedWatchKinds(hasAWS: hasAWS, hasGcloud: hasGcloud, hasAzure: hasAzure)
    }

    /// Whether **Import from PrinceClockIn** should be offered (zero tracked logins and a readable
    /// `PrinceClockIn/state.json` that does not cleanly decode with zero logins).
    public var canOfferPrinceClockInImport: Bool {
        guard model.state.logins.isEmpty, let sourceURL = princeClockInStateURL else { return false }
        return CloudLoginsStore.canOfferPrinceClockInImport(from: sourceURL)
    }

    public let configPaths: ConfigPaths

    private var isCheckableLoginTracked: Bool { model.state.logins.contains { $0.kind.isCheckable } }
    private var isCLICheckedLoginRunning: Bool {
        runningDatabricksID != nil || runningGcloudID != nil || runningAzureID != nil
    }

    private let store: CloudLoginsStore
    private let queue: LoginQueue
    private let checker: DatabricksChecker
    private let gcloudChecker: GcloudChecker
    private let azureChecker: AzureChecker
    private let aws: any AWSCacheReading
    private let gcloud: any GcloudCredentialsReading
    private let azure: any AzureProfileReading
    private let notifier: any Notifying
    private let approvals: any ApprovalStoring
    private let princeClockInStateURL: URL?
    private let clock: () -> Date
    private let commands: AsyncStream<QueueCommand>
    private let commandSink: AsyncStream<QueueCommand>.Continuation

    private struct CheckedPhase: Equatable {
        let expiry: Date
        let postExpiry: Bool
    }

    private struct CheckRequest {
        let loginIDs: [UUID]
        let phases: [UUID: CheckedPhase]
        let now: Date
        let bypassCooldown: Bool
        let forcePathRetry: Bool
        let completion: CheckedContinuation<Void, Never>
    }

    @ObservationIgnored private var savedState: CloudLoginsState
    @ObservationIgnored private var awsStates: [UUID: AWSCacheState] = [:]
    @ObservationIgnored private var checkedPhaseByExpiry: [UUID: CheckedPhase] = [:]
    private var runningDatabricksID: UUID?
    private var runningGcloudID: UUID?
    private var runningAzureID: UUID?
    private var runningChecks = 0
    private var approvalRevision: UInt64 = 0
    @ObservationIgnored private var activeCheck: (token: UUID, loginID: UUID, cli: CheckableCLI, task: Task<LiveCheckOutcome, Never>)?
    @ObservationIgnored private var checkQueue: [CheckRequest] = []
    @ObservationIgnored private var isRunningCheckLoop = false
    @ObservationIgnored private var loginStartGeneration: [CheckableCLI: UInt64] = [:]
    @ObservationIgnored private var isFirstCheckAfterWake = false
    @ObservationIgnored private var shouldCheckDueOnNextTick = true
    @ObservationIgnored private var isTicking = false
    @ObservationIgnored private var isTickPending = false
    @ObservationIgnored private var isStarted = false

    public init(
        store: CloudLoginsStore,
        queue: LoginQueue,
        checker: DatabricksChecker,
        gcloudChecker: GcloudChecker,
        azureChecker: AzureChecker,
        aws: any AWSCacheReading,
        gcloud: any GcloudCredentialsReading,
        azure: any AzureProfileReading,
        notifier: any Notifying,
        approvals: any ApprovalStoring,
        configPaths: ConfigPaths,
        princeClockInStateURL: URL? = nil,
        clock: @escaping () -> Date = Date.init
    ) {
        var state = CloudLoginsState()
        switch store.load() {
        case .loaded(let loaded): state = loaded
        case .empty: break
        case .setAside(let backup): loadNotice = backup
        }
        model = LoginsModel(state: state)
        savedState = state
        now = clock()
        self.store = store
        self.queue = queue
        self.checker = checker
        self.gcloudChecker = gcloudChecker
        self.azureChecker = azureChecker
        self.aws = aws
        self.gcloud = gcloud
        self.azure = azure
        self.notifier = notifier
        self.approvals = approvals
        self.configPaths = configPaths
        self.princeClockInStateURL = princeClockInStateURL
        self.clock = clock
        (commands, commandSink) = AsyncStream.makeStream(of: QueueCommand.self)
    }

    deinit {
        commandSink.finish()
    }

    /// Starts the queue event/command loops and baselines currently tracked logins without eagerly
    /// resolving login-shell `PATH` or touching disk when zero logins are tracked.
    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        Task { [weak self, events = queue.events] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
        Task { [queue, commands] in
            for await command in commands {
                switch command {
                case .enqueue(let logins, let timeout): await queue.enqueue(logins, timeout: timeout)
                case .cancel: await queue.cancel()
                case .done(let id): await queue.confirmCustomDone(id: id)
                case .confirmApproval(let id, let approved): await queue.confirmApproval(id: id, approved: approved)
                case .remove(let id): await queue.remove(id: id)
                }
            }
        }
        guard !model.state.logins.isEmpty else { return }
        let launchTime = clock()
        observeAWSCaches(now: launchTime)
        observeGcloudCredentials(now: launchTime)
        observeAzureProfile(now: launchTime)
        saveIfChanged()
        if model.state.logins.contains(where: { if case .databricksProfile = $0.kind { true } else { false } }) {
            await rereadAccountLevels()
        }
    }

    /// Refreshes external state, takes due expiry notifications (respecting working hours), runs
    /// live checks for newly due checkable logins, and posts one grouped notification for those not
    /// found still valid.
    public func tick(calendar: Calendar) async {
        guard !isTicking else {
            isTickPending = true
            return
        }
        isTicking = true
        defer { isTicking = false }
        repeat {
            isTickPending = false
            refresh()
            guard !model.state.logins.isEmpty else { continue }
            let tickTime = now
            let leadTime = model.state.settings.notificationLeadTime
            let checkOnThisTick = shouldCheckDueOnNextTick
            shouldCheckDueOnNextTick = false
            var checkIDs: [UUID] = []
            var targetPhases: [UUID: CheckedPhase] = [:]
            for login in model.state.logins {
                guard login.kind.isCheckable, isDue(login, now: tickTime, leadTime: leadTime) else { continue }
                if let targetExpiry = expiry(of: login) {
                    let phase = CheckedPhase(expiry: targetExpiry, postExpiry: tickTime >= targetExpiry)
                    if checkOnThisTick || checkedPhaseByExpiry[login.id] != phase {
                        targetPhases[login.id] = phase
                        checkIDs.append(login.id)
                    }
                } else if checkOnThisTick {
                    checkIDs.append(login.id)
                }
            }
            let due = model.takeExpiryNotifications(now: tickTime, calendar: calendar)
            saveIfChanged()
            await check(checkIDs, phases: targetPhases, now: tickTime, bypassCooldown: false, forcePathRetry: false)
            let notified = due.compactMap(login).filter {
                isDue($0, now: tickTime, leadTime: leadTime) && !isStillValid($0, now: tickTime)
            }
            if !notified.isEmpty {
                await notifier.postExpiryNotification(logins: notified)
            }
        } while isTickPending
    }

    /// Advances `now` and checks AWS/gcloud/Azure local files for external logins or logouts.
    public func refresh() {
        now = clock()
        guard !model.state.logins.isEmpty else {
            isFirstCheckAfterWake = false
            return
        }
        observeAWSCaches(now: now, isFirstCheckAfterWake: isFirstCheckAfterWake)
        observeGcloudCredentials(now: now)
        observeAzureProfile(now: now)
        isFirstCheckAfterWake = false
        saveIfChanged()
    }

    /// Next deadline when `tick` must run, or `nil` when nothing needs waking.
    public func nextTickDeadline(shown: ShownTimes, calendar: Calendar) -> Date? {
        guard !model.state.logins.isEmpty else { return nil }
        return CloudLogins.nextTickDeadline(
            model.state.logins,
            now: now,
            leadTime: model.state.settings.notificationLeadTime,
            workingHours: model.state.settings.workingHours,
            shown: shown,
            calendar: calendar)
    }

    /// Manual **Check Now**: bypasses the 5-minute per-login cooldown and retries a failed shell
    /// `PATH` resolution if needed.
    public func checkNow() async {
        await check(model.checkNowTargets().map(\.id), now: clock(), bypassCooldown: true, forcePathRetry: true)
    }

    /// Enqueues logins in order. Unapproved custom commands pause when their turn arrives in the
    /// queue rather than being dropped or run silently.
    public func logIn(_ ids: [UUID]) {
        let logins = ids.compactMap(login)
        guard !logins.isEmpty else { return }
        commandSink.yield(.enqueue(logins, timeout: model.state.settings.appliedLoginTimeout))
    }

    /// Whether `id` is a custom login whose command is not approved on this Mac.
    public func needsApproval(id: UUID) -> Bool {
        _ = approvalRevision
        guard let login = login(id) else { return false }
        return CloudLogins.needsApproval(login, approvals: approvals)
    }

    /// Explicit **Approve Command** in Settings → Logins (approves without starting a login).
    public func approveCommand(id: UUID) {
        guard let login = login(id), case .custom(let command?) = login.kind, !command.isEmpty else { return }
        approvals.approve(loginID: id, command: command)
        approvalRevision &+= 1
    }

    /// **Run It** on an unapproved custom login: approves its command on this Mac and resumes it
    /// (if paused in the queue) or enqueues it.
    public func approveAndLogIn(_ id: UUID) {
        guard let login = login(id) else { return }
        if case .custom(let command?) = login.kind, !command.isEmpty {
            approvals.approve(loginID: id, command: command)
            approvalRevision &+= 1
        }
        if awaitingApprovalID == id {
            awaitingApprovalID = nil
            commandSink.yield(.confirmApproval(id, approved: true))
        } else {
            logIn([id])
        }
    }

    /// **Not Now** on an unapproved custom login: skips it without approving or marking a failure.
    public func dismissPendingApproval(id: UUID) {
        guard awaitingApprovalID == id else { return }
        awaitingApprovalID = nil
        commandSink.yield(.confirmApproval(id, approved: false))
    }

    public func cancelBatch() {
        commandSink.yield(.cancel)
    }

    public func confirmCustomDone(id: UUID) {
        commandSink.yield(.done(id))
    }

    public func dismissLoadNotice() {
        loadNotice = nil
    }

    public func dismissImportReminder() {
        didImportFromPrinceClockIn = false
    }

    /// Marks the next `refresh()`/`tick()` as the first check after system wake.
    public func systemDidWake() {
        isFirstCheckAfterWake = true
        shouldCheckDueOnNextTick = true
    }

    /// In-memory output of the login's last CLI run (capped to 64 KiB).
    public func output(for id: UUID) async -> String? {
        await queue.lastOutput(id: id)
    }

    public func confirmPossibleLogin(id: UUID) {
        model.confirmPossibleLogin(id: id)
        saveIfChanged()
    }

    /// One-click read-only import from standalone `PrinceClockIn/state.json`. Imported custom
    /// commands stay unapproved until explicitly approved on this Mac.
    public func importFromPrinceClockIn() throws(PrinceClockInImportError) {
        guard model.state.logins.isEmpty else { throw .unreadable }
        guard let sourceURL = princeClockInStateURL else { throw .notFound }
        let imported = try CloudLoginsStore.importPrinceClockInState(from: sourceURL)
        model = LoginsModel(state: imported)
        didImportFromPrinceClockIn = true
        shouldCheckDueOnNextTick = true
        let importTime = clock()
        now = importTime
        observeAWSCaches(now: importTime)
        observeGcloudCredentials(now: importTime)
        observeAzureProfile(now: importTime)
        save()
    }

    /// Discovers untracked CLI logins off the main actor using safe file reads.
    public func discoverCandidates() async -> DiscoveredLogins {
        let found = await Self.discover(in: configPaths)
        let tracked = TrackedConfigNames(logins: model.state.logins)
        return DiscoveredLogins(
            aws: found.aws.filter { !tracked.aws.contains($0) },
            databricks: found.databricks.filter { !tracked.databricks.contains($0.name) },
            gcloud: found.gcloud.filter { !tracked.gcloud.contains($0) },
            azure: found.azure.filter { !tracked.azure.contains($0.account) }
        )
    }

    private nonisolated static func discover(in paths: ConfigPaths) async -> DiscoveredLogins {
        await Task.detached(priority: .userInitiated) {
            discoverAllLogins(paths: paths)
        }.value
    }

    // MARK: Edits

    public func setTimer(id: UUID, _ entry: TimerEntry) throws(TimerError) {
        try model.setTimer(id: id, entry, now: clock())
        saveIfChanged()
    }

    /// Tracks `login`. A new custom login's command is auto-approved only when it contains no
    /// characters requiring approval escaping.
    public func addLogin(_ login: Login) {
        guard self.login(login.id) == nil, CLIIdentifierValidation.isValidLoginKind(login.kind) else { return }
        model.state.logins.append(login)
        if case .custom(let command?) = login.kind, !command.isEmpty,
           shouldAutoApproveEditedCommand(isNewLogin: true, wasApproved: false, newCommand: command)
        {
            approvals.approve(loginID: login.id, command: command)
            approvalRevision &+= 1
        }
        let addTime = clock()
        now = addTime
        if case .awsSSOSession = login.kind { observeAWSCaches(now: addTime) }
        if case .gcloudAccount = login.kind { observeGcloudCredentials(now: addTime) }
        if case .azureTenant = login.kind { observeAzureProfile(now: addTime) }
        saveIfChanged()
    }

    public func removeLogin(id: UUID) {
        commandSink.yield(.remove(id))
        if activeCheck?.loginID == id {
            activeCheck?.task.cancel()
        }
        approvals.revoke(loginID: id)
        approvalRevision &+= 1
        model.removeLogin(id: id)
        queued.removeAll { $0 == id }
        if running == id { running = nil }
        if waitingCustomID == id { waitingCustomID = nil }
        if awaitingApprovalID == id { awaitingApprovalID = nil }
        outcomes.removeAll { $0.id == id }
        lastFailures[id] = nil
        awsStates[id] = nil
        checkedPhaseByExpiry[id] = nil
        saveIfChanged()
    }

    public func rename(id: UUID, to displayName: String) {
        edit(id) { $0.displayName = displayName }
    }

    public func setSessionLength(id: UUID, to length: TimeInterval?) throws(TimerError) {
        let checked = try length.map(checkedSessionLength)
        edit(id) { $0.sessionLength = checked }
    }

    /// Sets the session length from the session length field's text, as
    /// `sessionLength(fieldText:locale:)` reads it. The text the field shows for the stored length
    /// leaves it exactly as it is.
    public func setSessionLength(id: UUID, fieldText: String, locale: Locale) throws(SessionLengthRefusal) {
        let shown = sessionLengthHoursText(login(id)?.sessionLength, locale: locale)
        guard fieldText.trimmingCharacters(in: .whitespaces) != shown else { return }
        let length = try sessionLength(fieldText: fieldText, locale: locale)
        edit(id) { $0.sessionLength = length }
    }

    /// Updates a custom login's command. Short-circuits when the normalized command is unchanged so
    /// explicit approvals and active queue entries aren't disrupted. Otherwise auto-approves only
    /// when the login was already approved and the new command requires no escaping.
    public func setCommand(id: UUID, to command: String?) {
        guard let existing = login(id), case .custom(let existingCommand) = existing.kind else { return }
        let normalized = command.flatMap { $0.isEmpty ? nil : $0 }
        guard normalized != existingCommand else { return }
        let wasApproved = !CloudLogins.needsApproval(existing, approvals: approvals)
        if let normalized {
            if shouldAutoApproveEditedCommand(isNewLogin: false, wasApproved: wasApproved, newCommand: normalized) {
                approvals.approve(loginID: id, command: normalized)
            } else {
                approvals.revoke(loginID: id)
            }
        } else {
            approvals.revoke(loginID: id)
        }
        approvalRevision &+= 1
        if waitingCustomID != id {
            commandSink.yield(.remove(id))
            if awaitingApprovalID == id { awaitingApprovalID = nil }
            queued.removeAll { $0 == id }
        }
        edit(id) { $0.kind = .custom(command: normalized) }
    }

    public func savePreset(_ preset: Preset) {
        if let index = model.state.presets.firstIndex(where: { $0.id == preset.id }) {
            model.state.presets[index] = preset
        } else {
            model.state.presets.append(preset)
        }
        saveIfChanged()
    }

    public func renamePreset(id: UUID, to name: String) {
        guard let index = model.state.presets.firstIndex(where: { $0.id == id }) else { return }
        model.state.presets[index].name = name
        saveIfChanged()
    }

    public func setLoginOrder(_ ids: [UUID]) {
        model.setLoginOrder(ids)
        saveIfChanged()
    }

    public func setPresetOrder(_ ids: [UUID]) {
        model.setPresetOrder(ids)
        saveIfChanged()
    }

    public func removePreset(id: UUID) {
        model.state.presets.removeAll { $0.id == id }
        saveIfChanged()
    }

    public func retrySave() {
        save()
    }

    public func updateSettings(_ settings: CloudLoginsSettings) {
        model.state.settings = settings.clamped()
        saveIfChanged()
    }

    // MARK: Private

    private func handle(_ event: QueueEvent) async {
        model.apply(event)
        switch event {
        case .queued(let ids, let total):
            queued = ids.filter { login($0) != nil }
            if let batch { self.batch = BatchProgress(position: batch.position, total: total) }
        case .started(let id, let position, let total):
            batch = BatchProgress(position: position, total: total)
            running = id
            queued.removeAll { $0 == id }
            lastFailures[id] = nil
            if let cli = cliKind(for: login(id)?.kind) {
                loginStartGeneration[cli, default: 0] &+= 1
                if activeCheck?.cli == cli {
                    activeCheck?.task.cancel()
                }
                switch cli {
                case .databricks: runningDatabricksID = id
                case .gcloud: runningGcloudID = id
                case .azure: runningAzureID = id
                }
            }
        case .succeeded(let id, _), .failed(let id, _), .skipped(let id):
            if let outcome = LoginOutcome(event), login(id) != nil {
                outcomes.append(outcome)
                if case .failed(_, let reason) = outcome {
                    lastFailures[id] = reason
                }
            }
            if running == id { running = nil }
            if waitingCustomID == id { waitingCustomID = nil }
            if awaitingApprovalID == id { awaitingApprovalID = nil }
            if runningDatabricksID == id { runningDatabricksID = nil }
            if runningGcloudID == id { runningGcloudID = nil }
            if runningAzureID == id { runningAzureID = nil }
        case .waitingForApproval(let id):
            guard let login = login(id) else { break }
            awaitingApprovalID = id
            onFocusLoginsViewRequested?()
            await notifier.postApprovalNeeded(login: login)
        case .waitingForDone(let id):
            guard let login = login(id) else { break }
            waitingCustomID = id
            onFocusLoginsViewRequested?()
            await notifier.postCustomDone(login: login)
        case .finished:
            batch = nil
            running = nil
            outcomes = []
            waitingCustomID = nil
            awaitingApprovalID = nil
            runningDatabricksID = nil
            runningGcloudID = nil
            runningAzureID = nil
        }
        saveIfChanged()
    }

    private func observeAWSCaches(now: Date, isFirstCheckAfterWake: Bool = false) {
        for login in model.state.logins {
            guard case .awsSSOSession(let session) = login.kind else { continue }
            let previous = awsStates[login.id]
                ?? login.lastAWSCache.map { .present(AWSCacheSnapshot(modified: $0.modified, expiresAt: $0.expiresAt)) }
                ?? (isInvalidated(login) ? .missing : .unread)
            let current = aws.state(session: session, previous: previous)
            let observation = observe(
                previous: previous,
                current: current,
                timerExpiry: expiry(of: login),
                leadTime: model.state.settings.notificationLeadTime)
            model.apply(observation, login: login.id, now: now, isFirstCheckAfterWake: isFirstCheckAfterWake)
            awsStates[login.id] = current
            switch current {
            case .present(let snapshot):
                update(login.id) {
                    $0.lastAWSCache = AWSCacheRecord(modified: snapshot.modified, expiresAt: snapshot.expiresAt)
                }
            case .missing:
                update(login.id) { $0.lastAWSCache = nil }
            case .unread:
                break
            }
        }
    }

    private func observeGcloudCredentials(now: Date) {
        guard model.state.logins.contains(where: { if case .gcloudAccount = $0.kind { true } else { false } }),
              let credentials = gcloud.read()
        else { return }
        for login in model.state.logins {
            guard case .gcloudAccount(let account) = login.kind else { continue }
            let current = credentials.state(account: account)
            let observation = observe(
                previous: login.lastGcloudRow, current: current, modified: credentials.modified ?? now)
            model.apply(observation, login: login.id, now: now)
            update(login.id) { $0.lastGcloudRow = current }
        }
    }

    private func observeAzureProfile(now: Date) {
        guard model.state.logins.contains(where: { if case .azureTenant = $0.kind { true } else { false } }),
              let profile = azure.read()
        else { return }
        for login in model.state.logins {
            guard case .azureTenant(let user, let tenant) = login.kind else { continue }
            let current = profile.presence(of: AzureAccount(user: user, tenant: tenant))
            let observation = observeAzurePresence(
                previous: login.lastAzurePresence, current: current, modified: profile.modified ?? now)
            model.apply(observation, login: login.id, now: now)
            update(login.id) { $0.lastAzurePresence = current }
        }
    }

    private func check(
        _ loginIDs: [UUID],
        phases: [UUID: CheckedPhase] = [:],
        now: Date,
        bypassCooldown: Bool,
        forcePathRetry: Bool
    ) async {
        guard !loginIDs.isEmpty else { return }
        await withCheckedContinuation { continuation in
            checkQueue.append(
                CheckRequest(
                    loginIDs: loginIDs,
                    phases: phases,
                    now: now,
                    bypassCooldown: bypassCooldown,
                    forcePathRetry: forcePathRetry,
                    completion: continuation))
            if !isRunningCheckLoop {
                isRunningCheckLoop = true
                Task { [weak self] in
                    await self?.drainCheckQueue()
                }
            }
        }
    }

    private func drainCheckQueue() async {
        defer { isRunningCheckLoop = false }
        while !checkQueue.isEmpty {
            let request = checkQueue.removeFirst()
            await performCheckRequest(request)
            request.completion.resume()
        }
    }

    private func performCheckRequest(_ request: CheckRequest) async {
        runningChecks += 1
        defer { runningChecks -= 1 }
        if request.loginIDs.contains(where: { id in
            if case .databricksProfile = login(id)?.kind { true } else { false }
        }) {
            await rereadAccountLevels()
        }
        var shouldForcePathRetry = request.forcePathRetry
        for id in request.loginIDs {
            // Re-fetch on each iteration so removed or edited logins are handled with current state.
            guard let login = self.login(id),
                  login.kind.isCheckable,
                  let cli = cliKind(for: login.kind),
                  !isLoginRunning(for: cli)
            else { continue }
            let startGeneration = loginStartGeneration[cli, default: 0]
            let kindBefore = login.kind
            let loginTimeBefore = login.loginTime
            let invalidatedAtBefore = login.invalidatedAt
            let lastAnswerAt = login.lastLiveAnswer?.at
            let forceRetry = shouldForcePathRetry
            let token = UUID()
            let task = Task<LiveCheckOutcome, Never> { [checker, gcloudChecker, azureChecker] in
                switch login.kind {
                case .databricksProfile(let profile, let accountLevel):
                    return await checker.check(
                        profile: profile,
                        accountLevel: accountLevel,
                        loginRunning: false,
                        lastAnswerAt: lastAnswerAt,
                        bypassCooldown: request.bypassCooldown,
                        forcePathRetry: forceRetry)
                case .gcloudAccount(let account):
                    return await gcloudChecker.check(
                        account: account,
                        loginRunning: false,
                        lastAnswerAt: lastAnswerAt,
                        bypassCooldown: request.bypassCooldown,
                        forcePathRetry: forceRetry)
                case .azureTenant(let user, let tenant):
                    return await azureChecker.check(
                        account: AzureAccount(user: user, tenant: tenant),
                        loginRunning: false,
                        lastAnswerAt: lastAnswerAt,
                        bypassCooldown: request.bypassCooldown,
                        forcePathRetry: forceRetry)
                case .awsSSOSession, .custom:
                    return .skipped
                }
            }
            activeCheck = (token: token, loginID: id, cli: cli, task: task)
            let outcome = await task.value
            if activeCheck?.token == token { activeCheck = nil }
            if outcome != .skipped {
                shouldForcePathRetry = false
            }

            // Discard if cancelled, if a login of the same CLI started during the check, or if the
            // login was removed or updated externally/manually while the check was in flight.
            if task.isCancelled || isLoginRunning(for: cli) || loginStartGeneration[cli, default: 0] != startGeneration {
                continue
            }
            guard let current = self.login(id),
                  current.kind == kindBefore,
                  current.loginTime == loginTimeBefore,
                  current.invalidatedAt == invalidatedAtBefore
            else { continue }
            if let result = outcome.result {
                if let phase = request.phases[login.id] {
                    checkedPhaseByExpiry[login.id] = phase
                }
                model.apply(result, login: login.id, now: max(request.now, clock()))
            }
        }
        saveIfChanged()
    }

    private func rereadAccountLevels() async {
        let profiles = await Self.discover(in: configPaths).databricks
        for profile in profiles {
            for index in model.state.logins.indices {
                guard case .databricksProfile(profile.name, let accountLevel) = model.state.logins[index].kind,
                      accountLevel != profile.accountLevel
                else { continue }
                model.state.logins[index].kind = .databricksProfile(
                    name: profile.name, accountLevel: profile.accountLevel)
            }
        }
        saveIfChanged()
    }

    /// Maps all Databricks profiles (workspace and account-level), gcloud accounts, and Azure
    /// tenants to their CLI kind for mutual exclusion and active-check cancellation.
    private func cliKind(for kind: LoginKind?) -> CheckableCLI? {
        switch kind {
        case .databricksProfile: .databricks
        case .gcloudAccount: .gcloud
        case .azureTenant: .azure
        case .awsSSOSession, .custom, nil: nil
        }
    }

    private func isLoginRunning(for cli: CheckableCLI) -> Bool {
        switch cli {
        case .databricks: runningDatabricksID != nil
        case .gcloud: runningGcloudID != nil
        case .azure: runningAzureID != nil
        }
    }

    private func login(_ id: UUID) -> Login? {
        model.state.logins.first { $0.id == id }
    }

    private func update(_ id: UUID, _ change: (inout Login) -> Void) {
        guard let index = model.state.logins.firstIndex(where: { $0.id == id }) else { return }
        change(&model.state.logins[index])
    }

    private func edit(_ id: UUID, _ change: (inout Login) -> Void) {
        update(id, change)
        saveIfChanged()
    }

    private func saveIfChanged() {
        guard model.state != savedState else { return }
        save()
    }

    private func save() {
        do {
            try store.save(model.state)
            savedState = model.state
            saveFailure = nil
        } catch {
            let reason = error.localizedDescription
            if saveFailure == nil {
                Task { [notifier] in await notifier.postSaveFailed(reason: reason) }
            }
            saveFailure = reason
        }
    }
}
