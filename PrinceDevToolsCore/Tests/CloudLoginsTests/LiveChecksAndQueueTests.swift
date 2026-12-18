import CloudLogins
import Foundation
import Testing

private struct FixedPathResolver: PathResolving {
    let path: ResolvedPath
    func resolvePath(forceRetry: Bool) async -> ResolvedPath { path }
}

private actor StubProcessRunner: ProcessRunning {
    struct Call: Sendable {
        let executable: URL
        let arguments: [String]
        let discardsStdout: Bool
    }

    private var calls: [Call] = []
    private let handler: @Sendable (Call) async -> ProcessOutcome

    init(handler: @escaping @Sendable (Call) async -> ProcessOutcome) {
        self.handler = handler
    }

    func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> ProcessOutcome {
        let call = Call(executable: executable, arguments: arguments, discardsStdout: false)
        calls.append(call)
        return await handler(call)
    }

    func runDiscardingStandardOutput(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> ProcessOutcome {
        let call = Call(executable: executable, arguments: arguments, discardsStdout: true)
        calls.append(call)
        return await handler(call)
    }

    func recordedCalls() -> [Call] { calls }
}

private final class StubAzureProfileReader: AzureProfileReading, @unchecked Sendable {
    private let lock = NSLock()
    private var profile: AzureProfile?

    init(_ profile: AzureProfile?) {
        self.profile = profile
    }

    func read() -> AzureProfile? { lock.withLock { profile } }
}

private final class InMemoryApprovals: ApprovalStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var digests: [UUID: String] = [:]

    func approvedDigest(for loginID: UUID) -> String? { lock.withLock { digests[loginID] } }
    func approve(loginID: UUID, command: String) { lock.withLock { digests[loginID] = commandDigest(for: command) } }
    func revoke(loginID: UUID) { _ = lock.withLock { digests.removeValue(forKey: loginID) } }
}

private actor StubTerminal: TerminalOpening {
    var openedCommands: [String] = []
    var errorToThrow: (any Error)?

    func setError(_ error: (any Error)?) { errorToThrow = error }

    func open(command: String) async throws {
        openedCommands.append(command)
        if let errorToThrow { throw errorToThrow }
    }
}

private func makeFakeBinDir(executables: [String]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pdt-fakebin-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for name in executables {
        let file = dir.appendingPathComponent(name)
        try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    return dir
}

@Suite("Live checks and LoginQueue")
struct LiveChecksAndQueueTests {
    @Test func loginCommandsAndValidation() {
        #expect(loginCommand(for: .awsSSOSession(name: "dev"))
            == LoginCommand(executable: "aws", arguments: ["sso", "login", "--sso-session=dev"]))
        #expect(loginCommand(for: .databricksProfile(name: "ws", accountLevel: false))
            == LoginCommand(executable: "databricks", arguments: ["auth", "login", "--profile=ws"]))
        #expect(loginCommand(for: .gcloudAccount(account: "dev@example.com#custom.dom"))
            == LoginCommand(executable: "gcloud", arguments: ["auth", "login", "--force", "--no-activate", "--account=dev@example.com"]))
        #expect(loginCommand(for: .azureTenant(user: "dev@example.com", tenant: "example.com"))
            == LoginCommand(executable: "az", arguments: ["login", "--tenant=example.com", "--allow-no-subscriptions"]))
        #expect(loginCommand(for: .custom(command: "echo hi")) == nil)
        #expect(loginCommand(for: .awsSSOSession(name: "--injected")) == nil)
    }

    @Test func databricksAndGcloudChecksCooldownAndBypass() async throws {
        let binDir = try makeFakeBinDir(executables: ["databricks", "gcloud"])
        defer { try? FileManager.default.removeItem(at: binDir) }
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = StubProcessRunner { call in
            if call.executable.lastPathComponent == "databricks" {
                return .exited(code: 1, output: "error getting token: cache: no cached credentials")
            }
            return .exited(code: 1, output: "ERROR: invalid_grant")
        }
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let dbx = DatabricksChecker(runner: runner, pathResolver: pathResolver, clock: { now })
        #expect(await dbx.check(profile: "acct", accountLevel: true, loginRunning: false) == .skipped)
        #expect(await dbx.check(profile: "ws", accountLevel: false, loginRunning: true) == .skipped)
        #expect(await dbx.check(profile: "ws", accountLevel: false, loginRunning: false) == .invalid)
        #expect(await dbx.check(profile: "ws", accountLevel: false, loginRunning: false) == .skipped)
        #expect(await dbx.check(profile: "ws", accountLevel: false, loginRunning: false, bypassCooldown: true) == .invalid)

        let gcloud = GcloudChecker(runner: runner, pathResolver: pathResolver, clock: { now })
        #expect(await gcloud.check(account: "dev@example.com", loginRunning: false) == .invalid)

        let calls = await runner.recordedCalls()
        #expect(calls.allSatisfy { $0.discardsStdout })
        #expect(calls.count == 3)
    }

    @Test func azureCheckDefaultUserAndEntraPrefixGuard() async throws {
        let binDir = try makeFakeBinDir(executables: ["az"])
        defer { try? FileManager.default.removeItem(at: binDir) }
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let account = AzureAccount(user: "Dev@Example.com", tenant: "example.com")
        let profile = AzureProfile(
            subscriptions: [
                AzureSubscription(
                    account: AzureAccount(user: "dev@example.com", tenant: "example.com"),
                    isDefault: true)
            ],
            modified: nil)

        // AADSTS700084 must NOT match AADSTS70008.
        let runner = StubProcessRunner { _ in .exited(code: 1, output: "AADSTS700084: unrelated") }
        let azure = AzureChecker(
            runner: runner, pathResolver: pathResolver, profile: StubAzureProfileReader(profile))
        #expect(await azure.check(account: account, loginRunning: false) == .couldntCheck)

        // Exact Entra reauth code AADSTS70008 must return .invalid.
        let invalidRunner = StubProcessRunner { _ in .exited(code: 1, output: "AADSTS70008: refresh token expired") }
        let azureInvalid = AzureChecker(
            runner: invalidRunner, pathResolver: pathResolver, profile: StubAzureProfileReader(profile))
        #expect(await azureInvalid.check(account: account, loginRunning: false) == .invalid)

        // Different default user skips without invoking az.
        let otherAccount = AzureAccount(user: "other@example.com", tenant: "example.com")
        #expect(await azure.check(account: otherAccount, loginRunning: false) == .skipped)
        #expect(await runner.recordedCalls().count == 1)
    }

    @Test func azureCheckCooldownIgnoresUserCase() async throws {
        let binDir = try makeFakeBinDir(executables: ["az"])
        defer { try? FileManager.default.removeItem(at: binDir) }
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = StubProcessRunner { _ in .exited(code: 0, output: "") }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let profile = AzureProfile(
            subscriptions: [
                AzureSubscription(
                    account: AzureAccount(user: "dev@example.com", tenant: "example.com"),
                    isDefault: true)
            ],
            modified: nil)

        let azure = AzureChecker(
            runner: runner,
            pathResolver: pathResolver,
            profile: StubAzureProfileReader(profile),
            clock: { now })

        let mixed = AzureAccount(user: "Dev@Example.com", tenant: "example.com")
        let lower = AzureAccount(user: "dev@example.com", tenant: "example.com")
        #expect(await azure.check(account: mixed, loginRunning: false) == .valid)
        #expect(await azure.check(account: lower, loginRunning: false) == .skipped)
        #expect(await runner.recordedCalls().count == 1)
        #expect(await azure.check(account: lower, loginRunning: false, bypassCooldown: true) == .valid)
        #expect(await runner.recordedCalls().count == 2)
    }

    @Test func loginQueuePausesForUnapprovedCustomCommandAndMovesOn() async throws {
        let binDir = try makeFakeBinDir(executables: ["aws"])
        defer { try? FileManager.default.removeItem(at: binDir) }
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [binDir], fromShell: true))
        let runner = StubProcessRunner { _ in .exited(code: 0, output: "aws ok") }
        let terminal = StubTerminal()
        let approvals = InMemoryApprovals()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: terminal, approvals: approvals,
            clock: { now })

        let custom = Login(displayName: "VPN", kind: .custom(command: "vpn-login"))
        let aws = Login(displayName: "Dev", kind: .awsSSOSession(name: "dev"))

        let collected = Task<[QueueEvent], Never> {
            var events: [QueueEvent] = []
            for await event in queue.events {
                events.append(event)
                if case .waitingForApproval(let id) = event {
                    // User clicks "Not Now"
                    await queue.confirmApproval(id: id, approved: false)
                }
                if case .finished = event { break }
            }
            return events
        }

        await queue.enqueue([custom, aws], timeout: 10)
        let events = await collected.value

        #expect(events.contains(.waitingForApproval(id: custom.id)))
        #expect(events.contains(.skipped(id: custom.id)))
        #expect(events.contains(.succeeded(id: aws.id, at: now)))
        #expect(await terminal.openedCommands.isEmpty)
        #expect(await queue.lastOutput(id: aws.id) == "aws ok")
    }

    @Test func loginQueueApprovedCustomAndTerminalNotPermitted() async {
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [], fromShell: true))
        let runner = StubProcessRunner { _ in .exited(code: 0, output: "") }
        let terminal = StubTerminal()
        await terminal.setError(TerminalNotPermitted())
        let approvals = InMemoryApprovals()

        let custom = Login(displayName: "VPN", kind: .custom(command: "vpn-login"))
        approvals.approve(loginID: custom.id, command: "vpn-login")

        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: terminal, approvals: approvals)
        let collected = Task<[QueueEvent], Never> {
            var events: [QueueEvent] = []
            for await event in queue.events {
                events.append(event)
                if case .finished = event { break }
            }
            return events
        }

        await queue.enqueue([custom], timeout: 10)
        let events = await collected.value
        #expect(events.contains(.failed(id: custom.id, reason: .terminalNotPermitted)))
        #expect(LoginFailure.terminalNotPermitted.message == "PrinceDevTools isn't allowed to control Terminal")
    }

    @Test func loginQueueTimeoutAndCancel() async {
        let pathResolver = FixedPathResolver(path: ResolvedPath(directories: [], fromShell: true))
        let runner = StubProcessRunner { _ in .exited(code: 0, output: "") }
        let terminal = StubTerminal()
        let approvals = InMemoryApprovals()

        // 1. Custom login without command times out while waiting for Done.
        let custom1 = Login(displayName: "Manual", kind: .custom(command: nil))
        let queue1 = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: terminal, approvals: approvals)
        let timedOutEvents = Task<[QueueEvent], Never> {
            var events: [QueueEvent] = []
            for await event in queue1.events {
                events.append(event)
                if case .finished = event { break }
            }
            return events
        }
        await queue1.enqueue([custom1], timeout: 0.1)
        let events1 = await timedOutEvents.value
        #expect(events1.contains(.waitingForDone(id: custom1.id)))
        #expect(events1.contains(.failed(id: custom1.id, reason: .timedOut)))

        // 2. Cancel All clears queued logins and cancels the running one.
        let custom2 = Login(displayName: "First", kind: .custom(command: nil))
        let custom3 = Login(displayName: "Second", kind: .custom(command: nil))
        let queue2 = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: terminal, approvals: approvals)
        let cancelEvents = Task<[QueueEvent], Never> {
            var events: [QueueEvent] = []
            for await event in queue2.events {
                events.append(event)
                if case .waitingForDone = event {
                    await queue2.cancel()
                }
                if case .finished = event { break }
            }
            return events
        }
        await queue2.enqueue([custom2, custom3], timeout: 10)
        let events2 = await cancelEvents.value
        #expect(events2.contains(.failed(id: custom2.id, reason: .cancelled)))
        #expect(!events2.contains(.started(id: custom3.id, position: 2, total: 2)))
    }

    @MainActor
    @Test func directoryWatcherFiltersFileNamesRestartsOnRootChangeAndStops() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var changes = 0
        let watcher = DirectoryWatcher(directory: dir, fileNames: ["target.json"]) {
            changes += 1
        }
        defer { watcher.stop() }

        // Allow FSEvents stream to register before writing.
        try await Task.sleep(for: .milliseconds(200))
        try "ignored".write(to: dir.appendingPathComponent("other.json"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(changes == 0)

        try "hit".write(to: dir.appendingPathComponent("target.json"), atomically: true, encoding: .utf8)

        for _ in 0..<40 where changes == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(changes >= 1)

        // Root-change (remove & recreate directory) triggers callback and restarts stream.
        let beforeRoot = changes
        try FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for _ in 0..<40 where changes == beforeRoot {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(changes > beforeRoot)

        // Confirm the restarted stream observes subsequent writes to the recreated directory.
        let afterRoot = changes
        try await Task.sleep(for: .milliseconds(200))
        try "after-root".write(to: dir.appendingPathComponent("target.json"), atomically: true, encoding: .utf8)
        for _ in 0..<40 where changes == afterRoot {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(changes > afterRoot)

        // After stop(), no further callbacks arrive.
        watcher.stop()
        let afterStop = changes
        try "after-stop".write(to: dir.appendingPathComponent("target.json"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(changes == afterStop)
    }
}
