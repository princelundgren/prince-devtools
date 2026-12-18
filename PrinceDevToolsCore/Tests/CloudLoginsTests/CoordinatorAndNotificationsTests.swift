import CloudLogins
import Foundation
import Observation
import Testing
import UserNotifications

private final class SpyNotifier: Notifying, @unchecked Sendable {
    private let lock = NSLock()
    private var _expiry: [[Login]] = []
    private var _customDone: [Login] = []
    private var _approvalNeeded: [Login] = []
    private var _saveFailed: [String] = []

    var expiry: [[Login]] { lock.withLock { _expiry } }
    var customDone: [Login] { lock.withLock { _customDone } }
    var approvalNeeded: [Login] { lock.withLock { _approvalNeeded } }
    var saveFailed: [String] { lock.withLock { _saveFailed } }

    func postExpiryNotification(logins: [Login]) async { lock.withLock { _expiry.append(logins) } }
    func postCustomDone(login: Login) async { lock.withLock { _customDone.append(login) } }
    func postApprovalNeeded(login: Login) async { lock.withLock { _approvalNeeded.append(login) } }
    func postSaveFailed(reason: String) async { lock.withLock { _saveFailed.append(reason) } }
}

private struct EmptyAWSReader: AWSCacheReading {
    func state(session: String, previous: AWSCacheState) -> AWSCacheState { previous }
}

private final class MutableGcloudReader: GcloudCredentialsReading, @unchecked Sendable {
    private let lock = NSLock()
    private var current: GcloudCredentials?
    init(_ initial: GcloudCredentials?) { self.current = initial }
    func set(_ value: GcloudCredentials?) { lock.withLock { current = value } }
    func read() -> GcloudCredentials? { lock.withLock { current } }
}

private struct EmptyGcloudReader: GcloudCredentialsReading {
    func read() -> GcloudCredentials? { GcloudCredentials.none }
}

private struct EmptyAzureReader: AzureProfileReading {
    func read() -> AzureProfile? { AzureProfile.none }
}

private final class MemoryApprovals: ApprovalStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var digests: [UUID: String] = [:]

    func approvedDigest(for loginID: UUID) -> String? { lock.withLock { digests[loginID] } }
    func approve(loginID: UUID, command: String) { lock.withLock { digests[loginID] = commandDigest(for: command) } }
    func revoke(loginID: UUID) { _ = lock.withLock { digests.removeValue(forKey: loginID) } }
}

private actor CountingPathResolver: PathResolving {
    var count = 0
    let path: ResolvedPath

    init(path: ResolvedPath = ResolvedPath(directories: [], fromShell: true)) {
        self.path = path
    }

    func resolvePath(forceRetry: Bool) async -> ResolvedPath {
        count += 1
        return path
    }
}

private actor MockTerminal: TerminalOpening {
    var opened: [String] = []
    func open(command: String) async throws { opened.append(command) }
}

private actor ControllableRunner: ProcessRunning {
    private let handler: @Sendable (URL, [String], Bool) async -> ProcessOutcome

    init(handler: @escaping @Sendable (URL, [String], Bool) async -> ProcessOutcome) {
        self.handler = handler
    }

    func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> ProcessOutcome {
        await handler(executable, arguments, false)
    }

    func runDiscardingStandardOutput(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> ProcessOutcome {
        await handler(executable, arguments, true)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) { self.value = value }
    func now() -> Date { lock.withLock { value } }
    func set(_ newValue: Date) { lock.withLock { value = newValue } }
}

@Suite("Coordinator and ExpiryNotifications")
struct CoordinatorAndNotificationsTests {
    @Test func notificationContentAndActions() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiring = Login(
            displayName: "Prod",
            kind: .awsSSOSession(name: "prod"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-3000))
        let expired = Login(
            displayName: "Dev",
            kind: .awsSSOSession(name: "dev"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-4000))

        let single = expiryNotificationContent([expiring], now: now, locale: Locale(identifier: "en_US"))
        #expect(single.title == "Prod expires in 10m")
        #expect(single.ids == [expiring.id])

        let grouped = expiryNotificationContent([expiring, expired], now: now, locale: Locale(identifier: "en_US"))
        #expect(grouped.title == "2 logins need logging in")
        #expect(grouped.body.contains("Prod: expires in 10m"))
        #expect(grouped.body.contains("Dev: expired"))

        let customWithCmd = Login(displayName: "VPN", kind: .custom(command: "vpn"))
        let customNoCmd = Login(displayName: "Portal", kind: .custom(command: nil))
        #expect(customDoneContent(customWithCmd).title.contains("Terminal"))
        #expect(!customDoneContent(customNoCmd).title.contains("Terminal"))
        #expect(customApprovalContent(customWithCmd).title == "VPN needs approval")

        #expect(notificationAction(actionIdentifier: NotificationActionID.logIn, loginIDs: [expiring.id.uuidString])
            == .logIn([expiring.id]))
        #expect(notificationAction(actionIdentifier: NotificationActionID.done, loginIDs: [customWithCmd.id.uuidString])
            == .customDone(customWithCmd.id))
        #expect(notificationAction(actionIdentifier: UNNotificationDefaultActionIdentifier, loginIDs: [])
            == .openLoginsView)
        #expect(notificationAction(actionIdentifier: UNNotificationDismissActionIdentifier, loginIDs: []) == nil)
    }

    @MainActor
    @Test func zeroLoginsHasZeroIdleWork() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals)
        let coordinator = Coordinator(
            store: CloudLoginsStore(directory: dir),
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader()),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")))

        await coordinator.start()
        #expect(coordinator.trackedWatchKinds.isEmpty)
        #expect(coordinator.nextTickDeadline(shown: .none, calendar: Calendar(identifier: .gregorian)) == nil)
        #expect(await pathResolver.count == 0)
    }

    @MainActor
    @Test func commandApprovalFlow() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-approval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let unapprovedCustom = Login(displayName: "VPN", kind: .custom(command: "vpn-connect"))
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("pdt", isDirectory: true))
        try store.save(CloudLoginsState(logins: [unapprovedCustom]))

        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let notifier = SpyNotifier()
        let terminal = MockTerminal()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: terminal, approvals: approvals)
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader()),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: notifier,
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")))

        await coordinator.start()
        #expect(coordinator.needsApproval(id: unapprovedCustom.id))

        // Editing an unapproved command keeps it unapproved.
        coordinator.setCommand(id: unapprovedCustom.id, to: "vpn-connect --fast")
        #expect(coordinator.needsApproval(id: unapprovedCustom.id))

        // Explicit approve works and triggers @Observable invalidation; editing to a BiDi string revokes approval.
        let invalidated = LockedFlag()
        withObservationTracking {
            _ = coordinator.needsApproval(id: unapprovedCustom.id)
        } onChange: {
            invalidated.set()
        }
        coordinator.approveCommand(id: unapprovedCustom.id)
        #expect(invalidated.isSet)
        #expect(!coordinator.needsApproval(id: unapprovedCustom.id))
        coordinator.setCommand(id: unapprovedCustom.id, to: "vpn\u{202E}evil")
        #expect(coordinator.needsApproval(id: unapprovedCustom.id))

        // Starting unapproved login pauses, focuses Logins view, and notifies.
        var focusCount = 0
        coordinator.onFocusLoginsViewRequested = { focusCount += 1 }
        coordinator.logIn([unapprovedCustom.id])
        for _ in 0..<40 where coordinator.awaitingApprovalID != unapprovedCustom.id {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.awaitingApprovalID == unapprovedCustom.id)
        #expect(focusCount == 1)
        #expect(notifier.approvalNeeded.map(\.id) == [unapprovedCustom.id])

        // Dismissing ("Not Now") skips cleanly without marking failure.
        coordinator.dismissPendingApproval(id: unapprovedCustom.id)
        for _ in 0..<40 where coordinator.isBatchRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.lastFailures[unapprovedCustom.id] == nil)
        #expect(await terminal.opened.isEmpty)

        // Full approval-to-completion flow: Run It -> Terminal opens -> Done sets loginTime.
        coordinator.logIn([unapprovedCustom.id])
        for _ in 0..<40 where coordinator.awaitingApprovalID != unapprovedCustom.id {
            try? await Task.sleep(for: .milliseconds(25))
        }
        coordinator.approveAndLogIn(unapprovedCustom.id)
        for _ in 0..<40 where coordinator.waitingCustomID != unapprovedCustom.id {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(await terminal.opened == ["vpn\u{202E}evil"])
        coordinator.confirmCustomDone(id: unapprovedCustom.id)
        for _ in 0..<40 where coordinator.isBatchRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.model.state.logins.first { $0.id == unapprovedCustom.id }?.loginTime != nil)
    }

    @MainActor
    @Test func tickRespectsWorkingHoursAndNotifiesOnce() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-tick-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // Monday 2026-12-07 06:00 UTC (before 08:00–17:00 working hours)
        let beforeHours = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 6, minute: 0))!
        let duringHours = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0))!
        let clock = MutableClock(beforeHours)

        let login = Login(
            displayName: "Prod",
            kind: .awsSSOSession(name: "prod"),
            sessionLength: 3600,
            loginTime: beforeHours.addingTimeInterval(-3300))
        let settings = CloudLoginsSettings(
            notificationLeadTime: 1800,
            loginTimeout: 300,
            workingHours: WorkingHours(isOn: true, startMinute: 8 * 60, endMinute: 17 * 60, weekdays: [2]))
        let store = CloudLoginsStore(directory: dir)
        try store.save(CloudLoginsState(logins: [login], settings: settings))

        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let notifier = SpyNotifier()
        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { clock.now() })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { clock.now() }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: notifier,
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { clock.now() })

        await coordinator.start()
        await coordinator.tick(calendar: cal)
        #expect(notifier.expiry.isEmpty)

        clock.set(duringHours)
        await coordinator.tick(calendar: cal)
        #expect(notifier.expiry.count == 1)
        #expect(notifier.expiry[0].map(\.id) == [login.id])

        // Second tick for the same expiry does not re-notify.
        await coordinator.tick(calendar: cal)
        #expect(notifier.expiry.count == 1)
    }

    @MainActor
    @Test func automaticPostExpiryCheckTriggersStillValidAfterWarningWindow() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-stillvalid-\(UUID().uuidString)", isDirectory: true)
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let dbxBin = binDir.appendingPathComponent("databricks")
        try "#!/bin/sh\nexit 0\n".write(to: dbxBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dbxBin.path)
        defer { try? FileManager.default.removeItem(at: dir) }

        let loginAt = Date(timeIntervalSince1970: 1_700_000_000)
        let warningAt = loginAt.addingTimeInterval(3600 - 600) // 10 min before expiry
        let afterExpiry = loginAt.addingTimeInterval(3600 + 60) // 1 min past expiry (>5 min after warningAt)
        let clock = MutableClock(warningAt)

        let login = Login(
            displayName: "Workspace",
            kind: .databricksProfile(name: "ws", accountLevel: false),
            sessionLength: 3600,
            loginTime: loginAt)
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.save(CloudLoginsState(logins: [login]))

        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { clock.now() })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { clock.now() }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { clock.now() })

        let cal = Calendar(identifier: .gregorian)
        await coordinator.start()

        // Warning-window tick checks and notifies.
        await coordinator.tick(calendar: cal)
        #expect(coordinator.model.state.logins[0].lastLiveAnswer?.result == .valid)
        #expect(!isStillValid(coordinator.model.state.logins[0], now: afterExpiry))

        // Post-expiry tick must check again and mark Still valid.
        clock.set(afterExpiry)
        await coordinator.tick(calendar: cal)
        #expect(isStillValid(coordinator.model.state.logins[0], now: afterExpiry))
    }

    @MainActor
    @Test func startingLoginCancelsInFlightCheckAndDiscardsStaleResult() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-cancelcheck-\(UUID().uuidString)", isDirectory: true)
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let dbxBin = binDir.appendingPathComponent("databricks")
        try "#!/bin/sh\nexit 0\n".write(to: dbxBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dbxBin.path)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = MutableClock(now)
        let login = Login(
            displayName: "Workspace",
            kind: .databricksProfile(name: "ws", accountLevel: false),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-100))
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.save(CloudLoginsState(logins: [login]))

        let checkStarted = AsyncStream.makeStream(of: Void.self)
        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = ControllableRunner { _, args, discardsStdout in
            if discardsStdout {
                // Slow live check that would return invalid if not cancelled.
                checkStarted.continuation.yield(())
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { return .cancelled }
                return .exited(code: 1, output: "error getting token: cache: no cached credentials")
            }
            // Fast login command.
            #expect(args.contains("login"))
            return .exited(code: 0, output: "")
        }

        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { clock.now() })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { clock.now() }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { clock.now() })

        await coordinator.start()
        let checkTask = Task { await coordinator.checkNow() }

        // Wait until the live check is actually in flight, then start the login.
        var iterator = checkStarted.stream.makeAsyncIterator()
        _ = await iterator.next()
        clock.set(now.addingTimeInterval(1))
        coordinator.logIn([login.id])

        await checkTask.value
        for _ in 0..<40 where coordinator.isBatchRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }
        // The stale invalid check must have been cancelled/discarded, not applied.
        #expect(coordinator.model.state.logins[0].lastLiveAnswer == nil)
        #expect(!isInvalidated(coordinator.model.state.logins[0]))
    }

    @MainActor
    @Test func externalLogoutMidCheckDiscardsStaleValidResult() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-midlogout-\(UUID().uuidString)", isDirectory: true)
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let gcloudBin = binDir.appendingPathComponent("gcloud")
        try "#!/bin/sh\nexit 0\n".write(to: gcloudBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gcloudBin.path)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = MutableClock(now)
        let login = Login(
            displayName: "GCP",
            kind: .gcloudAccount(account: "dev@example.com"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-100),
            lastGcloudRow: .present(rowID: 1))
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.save(CloudLoginsState(logins: [login]))

        let gcloudReader = MutableGcloudReader(GcloudCredentials(rowIDs: ["dev@example.com": 1], modified: now))
        let checkStarted = AsyncStream.makeStream(of: Void.self)
        let releaseCheck = AsyncStream.makeStream(of: Void.self)
        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = ControllableRunner { _, _, _ in
            checkStarted.continuation.yield(())
            var relIter = releaseCheck.stream.makeAsyncIterator()
            _ = await relIter.next()
            return .exited(code: 0, output: "")
        }

        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { clock.now() })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { clock.now() }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { clock.now() }),
            aws: EmptyAWSReader(),
            gcloud: gcloudReader,
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { clock.now() })

        await coordinator.start()
        let checkTask = Task { await coordinator.checkNow() }

        var startIter = checkStarted.stream.makeAsyncIterator()
        _ = await startIter.next()

        // External logout happens while the live check is still in flight.
        clock.set(now.addingTimeInterval(5))
        gcloudReader.set(GcloudCredentials(rowIDs: [:], modified: now.addingTimeInterval(5)))
        coordinator.refresh()
        #expect(isInvalidated(coordinator.model.state.logins[0]))

        // Release the stale .valid check and verify it does NOT undo the logout.
        releaseCheck.continuation.yield(())
        await checkTask.value
        #expect(isInvalidated(coordinator.model.state.logins[0]))
        #expect(coordinator.model.state.logins[0].lastLiveAnswer == nil)
    }

    @Test func sameSecondNewLoginClearsInvalidationAndLogoutClearsPossibleLogin() {
        let now = Date(timeIntervalSince1970: 1_700_000_000.2)
        var model = LoginsModel(state: CloudLoginsState(logins: [
            Login(displayName: "Dev", kind: .awsSSOSession(name: "dev"), sessionLength: 3600)
        ]))
        let id = model.state.logins[0].id
        model.apply(AWSCacheObservation.possibleLogin(at: now), login: id, now: now)
        #expect(model.possibleLogins[id] != nil)
        model.apply(AWSCacheObservation.loggedOut, login: id, now: now)
        #expect(isInvalidated(model.state.logins[0]))
        #expect(model.possibleLogins[id] == nil)
        model.apply(QueueEvent.succeeded(id: id, at: now.addingTimeInterval(0.3)))
        #expect(!isInvalidated(model.state.logins[0]))
    }

    @Test func formatsHelpers() {
        let locale = Locale(identifier: "en_US")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 14, minute: 30))!
        let earlier = cal.date(from: DateComponents(year: 2020, month: 11, day: 17, hour: 9, minute: 15))!

        #expect(timeLeftText(45, locale: locale) == "<1m")
        #expect(spokenTimeLeftText(45, locale: locale) == "less than a minute")
        #expect(spokenTimeLeftText(3720, locale: locale) == "1 hour, 2 minutes")
        #expect(batchProgressText(BatchProgress(position: 2, total: 5)) == "2 of 5")
        #expect(dayAndTimeAfterAVerbText(earlier, locale: locale, calendar: cal).hasPrefix("on "))
        #expect(liveCheckText(LiveCheckRecord(at: now, result: .valid), now: now, locale: locale, calendar: cal)
            .hasSuffix(" · valid"))
        #expect(liveCheckText(LiveCheckRecord(at: earlier, result: .couldntCheck), now: now, locale: locale, calendar: cal)
            .hasSuffix(" · couldn't check"))
    }

    @MainActor
    @Test func setCommandShortCircuitsWhenNormalizedCommandUnchanged() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-setcmd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        let approvals = MemoryApprovals()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [], fromShell: false))
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { now })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { now }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { now })

        await coordinator.start()
        // A custom command containing a tab (Cc) stays unapproved on add, then gets explicitly approved.
        let login = Login(displayName: "Tool", kind: .custom(command: "echo\thi"), sessionLength: 3600)
        coordinator.addLogin(login)
        #expect(coordinator.needsApproval(id: login.id))
        coordinator.approveCommand(id: login.id)
        #expect(!coordinator.needsApproval(id: login.id))

        // Re-setting the exact same command must short-circuit and preserve explicit approval.
        coordinator.setCommand(id: login.id, to: "echo\thi")
        #expect(!coordinator.needsApproval(id: login.id))

        // Same for nil vs empty string normalization.
        let noCmd = Login(displayName: "Manual", kind: .custom(command: nil), sessionLength: 3600)
        coordinator.addLogin(noCmd)
        coordinator.setCommand(id: noCmd.id, to: "")
        let storedNoCmd = coordinator.model.state.logins.first { $0.id == noCmd.id }
        #expect(storedNoCmd?.kind == .custom(command: nil))
    }

    @MainActor
    @Test func removeLoginCancelsInFlightLiveCheck() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-removelogin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let gcloudBin = binDir.appendingPathComponent("gcloud")
        try "#!/bin/sh\n".write(to: gcloudBin, atomically: true, encoding: .utf8)
        _ = chmod(gcloudBin.path, 0o755)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let login = Login(
            displayName: "GCP",
            kind: .gcloudAccount(account: "dev@example.com"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-100))
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.save(CloudLoginsState(logins: [login]))

        let checkStarted = AsyncStream.makeStream(of: Void.self)
        let wasCancelled = AsyncStream.makeStream(of: Bool.self)
        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = ControllableRunner { _, _, _ in
            checkStarted.continuation.yield(())
            do {
                try await Task.sleep(for: .seconds(10))
                wasCancelled.continuation.yield(false)
                return .exited(code: 0, output: "")
            } catch {
                wasCancelled.continuation.yield(true)
                return .cancelled
            }
        }

        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { now })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { now }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { now })

        await coordinator.start()
        let checkTask = Task { await coordinator.checkNow() }

        var startIter = checkStarted.stream.makeAsyncIterator()
        _ = await startIter.next()

        coordinator.removeLogin(id: login.id)

        var cancelIter = wasCancelled.stream.makeAsyncIterator()
        let cancelled = await cancelIter.next()
        #expect(cancelled == true)
        await checkTask.value
        #expect(coordinator.model.state.logins.isEmpty)
    }

    @MainActor
    @Test func coordinatorPresentationHelpersReflectStateAndApprovalPause() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-pres-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let locale = Locale(identifier: "en_US")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 0))!

        let expired = Login(
            displayName: "prod",
            kind: .awsSSOSession(name: "prod"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-7200))
        let unapproved = Login(
            displayName: "custom-cmd",
            kind: .custom(command: "echo hi\u{200B}"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-7200))
        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.save(CloudLoginsState(logins: [expired, unapproved]))

        let approvals = MemoryApprovals()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let pathResolver = CountingPathResolver(path: ResolvedPath(directories: [], fromShell: false))
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals,
            clock: { now })
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { now }),
            azureChecker: AzureChecker(
                runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader(), clock: { now }),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")),
            clock: { now })

        await coordinator.start()
        #expect(coordinator.actionableDueLoginIDs == [expired.id, unapproved.id])
        #expect(coordinator.loginsCard(locale: locale).tone == .red)
        #expect(coordinator.panelMessages(locale: locale).first?.actionTitle == "Log In to 2 Due")

        try coordinator.setSessionLength(id: expired.id, fieldText: "2", locale: locale)
        #expect(coordinator.model.state.logins[0].sessionLength == 7200)

        // Enqueueing the unapproved custom login pauses on it; its tile shows Not yet approved and keeps Set Timer enabled.
        coordinator.logIn([unapproved.id])
        for _ in 0..<50 where coordinator.awaitingApprovalID != unapproved.id {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.awaitingApprovalID == unapproved.id)
        let tile = coordinator.tile(for: unapproved.id, locale: locale, calendar: cal)
        #expect(tile?.canSetTimer == true)
        #expect(tile?.detail == .notYetApproved(command: "echo hi\\u{200B}"))
        #expect(coordinator.batchCard != nil)
        coordinator.dismissPendingApproval(id: unapproved.id)
    }

    @MainActor
    @Test func hasCheckableLoginsAndBatchAddLogins() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-batch-add-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CloudLoginsStore(directory: dir.appendingPathComponent("pdt", isDirectory: true))
        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals)
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader()),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")))

        await coordinator.start()
        #expect(!coordinator.hasCheckableLogins)

        // Empty batch is a no-op and writes nothing to disk.
        coordinator.addLogins([])
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))

        let aws = Login(displayName: "prod", kind: .awsSSOSession(name: "prod"))
        let duplicateAWS = Login(id: aws.id, displayName: "dup", kind: .awsSSOSession(name: "dup"))
        let invalidAWS = Login(displayName: "bad", kind: .awsSSOSession(name: "-bad"))
        let custom = Login(displayName: "VPN", kind: .custom(command: "vpn up"))
        coordinator.addLogins([aws, duplicateAWS, invalidAWS, custom])

        #expect(coordinator.model.state.logins.map(\.id) == [aws.id, custom.id])
        #expect(!coordinator.needsApproval(id: custom.id))
        #expect(!coordinator.hasCheckableLogins)

        let gcloud = Login(displayName: "dev@example.com", kind: .gcloudAccount(account: "dev@example.com"))
        let dbx = Login(displayName: "ws", kind: .databricksProfile(name: "ws", accountLevel: false))
        coordinator.addLogins([gcloud, dbx])
        #expect(coordinator.model.state.logins.map(\.id) == [aws.id, custom.id, gcloud.id, dbx.id])
        #expect(coordinator.hasCheckableLogins)
    }

    @MainActor
    @Test func unreadableStateWhenSetAsideFailsShowsNoticeAndNeverOverwritesFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-nosetaside-\(UUID().uuidString)", isDirectory: true)
        let storeDir = dir.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let store = CloudLoginsStore(directory: storeDir)
        let original = Data("not-valid-cloud-logins-json".utf8)
        try original.write(to: store.fileURL)
        defer {
            _ = chflags(store.fileURL.path, 0)
            try? FileManager.default.removeItem(at: dir)
        }

        try #require(chflags(store.fileURL.path, UInt32(UF_IMMUTABLE)) == 0)

        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let notifier = SpyNotifier()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals)
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader()),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: notifier,
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: dir.appendingPathComponent("azure")))

        await coordinator.start()
        #expect(coordinator.model.state.logins.isEmpty)
        #expect(coordinator.loadNotice == .notSetAside(file: store.fileURL))
        let messages = coordinator.panelMessages(locale: Locale(identifier: "en_US"))
        #expect(messages.contains { $0.id == CloudLoginsMessage.unreadableStateID && $0.tone == .red })

        // Dismiss must keep the not-set-aside notice visible while saving stays blocked.
        coordinator.dismissLoadNotice()
        #expect(coordinator.loadNotice == .notSetAside(file: store.fileURL))

        // Even once the file becomes writable again, edits and retrySave must not overwrite it.
        try #require(chflags(store.fileURL.path, 0) == 0)
        let login = Login(displayName: "prod", kind: .awsSSOSession(name: "prod"), sessionLength: 3600)
        coordinator.addLogin(login)
        coordinator.rename(id: login.id, to: "prod-renamed")
        coordinator.retrySave()

        #expect(try Data(contentsOf: store.fileURL) == original)
        #expect(coordinator.saveFailure == nil)
        #expect(notifier.saveFailed.isEmpty)
    }

    @MainActor
    @Test func discoverCandidatesExcludesTrackedAzureAccountIgnoringUserCase() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-coord-azure-case-\(UUID().uuidString)", isDirectory: true)
        let azureDir = dir.appendingPathComponent("azure", isDirectory: true)
        try FileManager.default.createDirectory(at: azureDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tenant = "11111111-2222-3333-4444-555555555555"
        let profileJSON = """
        {
          "subscriptions": [
            {
              "tenantId": "\(tenant)",
              "tenantDisplayName": "Contoso Dev",
              "isDefault": true,
              "user": { "name": "dev@example.com", "type": "user" }
            }
          ]
        }
        """
        try Data(profileJSON.utf8).write(to: azureProfileFile(configDirectory: azureDir))

        let store = CloudLoginsStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        let tracked = Login(
            displayName: "Contoso Dev",
            kind: .azureTenant(user: "Dev@Example.com", tenant: tenant))
        try store.save(CloudLoginsState(logins: [tracked]))

        let pathResolver = CountingPathResolver()
        let runner = ControllableRunner { _, _, _ in .exited(code: 0, output: "") }
        let approvals = MemoryApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: MockTerminal(), approvals: approvals)
        let coordinator = Coordinator(
            store: store,
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: EmptyAzureReader()),
            aws: EmptyAWSReader(),
            gcloud: EmptyGcloudReader(),
            azure: EmptyAzureReader(),
            notifier: SpyNotifier(),
            approvals: approvals,
            configPaths: ConfigPaths(
                awsConfig: dir.appendingPathComponent("aws"),
                databricksConfig: dir.appendingPathComponent("dbx"),
                gcloudConfig: dir.appendingPathComponent("gcloud"),
                azureConfig: azureDir))

        await coordinator.start()
        let candidates = await coordinator.discoverCandidates()
        #expect(candidates.azure.isEmpty)
    }
}
