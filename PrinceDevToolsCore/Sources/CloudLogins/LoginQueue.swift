import Foundation

/// Opens a custom login's command in a Terminal window, for the user to finish there.
public protocol TerminalOpening: Sendable {
    /// Returns once Terminal has the command. Throws `TerminalNotPermitted` when the user has denied
    /// the permission to control Terminal, and any other error when it can't be opened otherwise.
    func open(command: String) async throws
}

/// The user has denied PrinceDevTools the permission to control Terminal.
public struct TerminalNotPermitted: Error, Equatable, Sendable {
    public init() {}
}

/// Why a login in the queue didn't succeed.
public enum LoginFailure: Equatable, Sendable {
    /// The named CLI isn't on the login shell's `PATH`.
    case cliNotFound(String)
    /// The CLI exited with this non-zero status.
    case exitCode(Int32)
    /// The CLI was ended by this signal, not by the queue.
    case signal(Int32)
    /// The login ran past its timeout: the CLI was ended, or a custom login got no Done/approval.
    case timedOut
    /// The user cancelled the run while this login was running or waiting.
    case cancelled
    /// The CLI couldn't be started; the string names it and the system's reason.
    case launchFailed(String)
    /// Terminal couldn't be opened for a custom login; the string is the system's reason.
    case terminalFailed(String)
    /// The user has denied the permission to control Terminal, which a custom login's command needs.
    case terminalNotPermitted
}

extension LoginFailure {
    /// What the login's Failed sub-card says went wrong.
    public var message: String {
        switch self {
        case .cliNotFound(let executable): "\(executable) not found on your login shell's PATH"
        case .exitCode(let code): "The login exited with status \(code)"
        case .signal(let number): "The login was stopped by signal \(number)"
        case .timedOut: "The login timed out"
        case .cancelled: "Cancelled"
        case .launchFailed(let reason), .terminalFailed(let reason): reason
        case .terminalNotPermitted: "PrinceDevTools isn't allowed to control Terminal"
        }
    }
}

/// What the queue reports, in order. A run is the logins started from an idle queue until it is
/// empty again or cancelled; it ends with `.finished`.
public enum QueueEvent: Equatable, Sendable {
    /// The logins waiting to run changed by an enqueue, a removal or a cancel.
    case queued(ids: [UUID], total: Int)
    /// `total` is the logins started plus queued in this run.
    case started(id: UUID, position: Int, total: Int)
    /// `at` is the injected clock's time when the login ended.
    case succeeded(id: UUID, at: Date)
    /// The login ended without signing in. The run goes on to the next login, unless cancelled.
    case failed(id: UUID, reason: LoginFailure)
    /// An unapproved custom login was skipped via **Not Now**; the run moves on without a failure.
    case skipped(id: UUID)
    /// A custom login with an unapproved command paused waiting for **Run It** or **Not Now**.
    case waitingForApproval(id: UUID)
    /// A custom login waits for `confirmCustomDone(id:)`, or its timeout.
    case waitingForDone(id: UUID)
    /// The run is over: the queue emptied or was cancelled.
    case finished
}

/// Runs logins one at a time, in the order they were enqueued. CLI logins run directly through
/// `runner`; custom logins with a command re-verify per-Mac approval immediately before sending
/// the Apple event, pausing on unapproved commands until the user chooses **Run It** or **Not Now**.
public actor LoginQueue {
    private struct Pending {
        let login: Login
        let timeout: TimeInterval
    }

    private struct Running {
        let loginID: UUID
        let task: Task<Void, Never>
        var isCancelled = false
    }

    private enum DoneOutcome {
        case done, timedOut, cancelled
    }

    private enum ApprovalOutcome {
        case approved, notNow, timedOut, cancelled
    }

    private struct WaitingForDone {
        let loginID: UUID
        let token: UUID
        let continuation: CheckedContinuation<DoneOutcome, Never>
    }

    private struct WaitingForApproval {
        let loginID: UUID
        let token: UUID
        let continuation: CheckedContinuation<ApprovalOutcome, Never>
    }

    /// Every event, in order. There is one stream per queue, for one consumer.
    public nonisolated let events: AsyncStream<QueueEvent>

    private let continuation: AsyncStream<QueueEvent>.Continuation
    private let runner: any ProcessRunning
    private let pathResolver: any PathResolving
    private let terminal: any TerminalOpening
    private let approvals: any ApprovalStoring
    private let clock: @Sendable () -> Date

    private var pending: [Pending] = []
    private var running: Running?
    private var isRunCancelled = false
    private var startedInRun = 0
    private var waitingForDone: WaitingForDone?
    private var waitingForApproval: WaitingForApproval?
    private var outputs: [UUID: String] = [:]

    public init(
        runner: any ProcessRunning,
        pathResolver: any PathResolving,
        terminal: any TerminalOpening,
        approvals: any ApprovalStoring,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        (events, continuation) = AsyncStream.makeStream(of: QueueEvent.self)
        self.runner = runner
        self.pathResolver = pathResolver
        self.terminal = terminal
        self.approvals = approvals
        self.clock = clock
    }

    deinit {
        continuation.finish()
    }

    /// Adds `logins` to the end of the queue and starts the first if none is running. A login
    /// already queued, or running and not cancelled, is skipped. `timeout` is in seconds.
    public func enqueue(_ logins: [Login], timeout: TimeInterval) {
        let before = pending.count
        for login in logins where !isQueuedOrRunning(login.id) {
            pending.append(Pending(login: login, timeout: timeout))
        }
        if pending.count != before { emitQueued() }
        if running == nil { startNext() }
    }

    /// Clears the queue and ends the running login. Does nothing when no login is running.
    public func cancel() {
        guard running != nil else { return }
        if !pending.isEmpty {
            pending.removeAll()
            emitQueued()
        }
        isRunCancelled = true
        cancelRunning()
    }

    /// Removes login `id` from the queue, clears its cached output, or cancels it if currently
    /// running (moving on to the next).
    public func remove(id: UUID) {
        outputs[id] = nil
        let before = pending.count
        pending.removeAll { $0.login.id == id }
        if pending.count != before { emitQueued() }
        guard running?.loginID == id else { return }
        cancelRunning()
    }

    /// The user's **Done** for a custom login. Does nothing unless that login is waiting for it.
    public func confirmCustomDone(id: UUID) {
        endWaitForDone(with: .done) { $0.loginID == id }
    }

    /// The user's **Run It** (`approved: true`) or **Not Now** (`approved: false`) for a custom
    /// login paused for command approval.
    public func confirmApproval(id: UUID, approved: Bool) {
        endWaitForApproval(with: approved ? .approved : .notNow) { $0.loginID == id }
    }

    /// The output of the login's last run, if that run produced any. Kept in memory only.
    public func lastOutput(id: UUID) -> String? {
        outputs[id]
    }

    private func isQueuedOrRunning(_ id: UUID) -> Bool {
        pending.contains { $0.login.id == id } || (running?.loginID == id && running?.isCancelled == false)
    }

    private func cancelRunning() {
        running?.isCancelled = true
        running?.task.cancel()
        endWaitForApproval(with: .cancelled) { _ in true }
        endWaitForDone(with: .cancelled) { _ in true }
    }

    private func startNext() {
        guard !pending.isEmpty else { return }
        let next = pending.removeFirst()
        startedInRun += 1
        let id = next.login.id
        emit(.started(id: id, position: startedInRun, total: startedInRun + pending.count))
        running = Running(loginID: id, task: Task { await run(next) })
    }

    private func run(_ next: Pending) async {
        let id = next.login.id
        outputs[id] = nil
        let result = await perform(next.login, timeout: next.timeout)
        emit(result)
        running = nil
        if isRunCancelled || pending.isEmpty {
            emit(.finished)
            isRunCancelled = false
            startedInRun = 0
        }
        startNext()
    }

    private func perform(_ login: Login, timeout: TimeInterval) async -> QueueEvent {
        if case .custom(let rawCommand) = login.kind {
            let command = rawCommand.flatMap { $0.isEmpty ? nil : $0 }
            return await performCustom(id: login.id, command: command, timeout: timeout)
        }
        guard let command = loginCommand(for: login.kind) else {
            return .failed(id: login.id, reason: .launchFailed("Invalid CLI identifier for login"))
        }
        return await performCLI(id: login.id, command: command, timeout: timeout)
    }

    private func performCLI(
        id: UUID,
        command: LoginCommand,
        timeout: TimeInterval
    ) async -> QueueEvent {
        if Task.isCancelled { return .failed(id: id, reason: .cancelled) }
        let path = await pathResolver.resolvePath()
        if Task.isCancelled { return .failed(id: id, reason: .cancelled) }
        guard let executable = path.locate(command.executable) else {
            return .failed(id: id, reason: .cliNotFound(command.executable))
        }
        let environment = path.childEnvironment(base: ProcessInfo.processInfo.environment)
        let outcome = await runner.run(
            executable: executable,
            arguments: command.arguments,
            environment: environment,
            timeout: .seconds(timeout))
        switch outcome {
        case .exited(0, let output):
            outputs[id] = output.isEmpty ? nil : output
            return .succeeded(id: id, at: clock())
        case .exited(let code, let output):
            outputs[id] = output.isEmpty ? nil : output
            return .failed(id: id, reason: .exitCode(code))
        case .signalled(let signal, let output):
            outputs[id] = output.isEmpty ? nil : output
            return .failed(id: id, reason: .signal(signal))
        case .timedOut(let output):
            outputs[id] = output.isEmpty ? nil : output
            return .failed(id: id, reason: .timedOut)
        case .cancelled:
            return .failed(id: id, reason: .cancelled)
        case .launchFailed(let message):
            return .failed(id: id, reason: .launchFailed(message))
        }
    }

    /// One timeout covers approval wait (if unapproved), opening Terminal, and waiting for Done.
    private func performCustom(
        id: UUID,
        command: String?,
        timeout: TimeInterval
    ) async -> QueueEvent {
        let deadline = ContinuousClock.now + .seconds(timeout)
        if Task.isCancelled { return .failed(id: id, reason: .cancelled) }
        if let command {
            let expectedDigest = commandDigest(for: command)
            if approvals.approvedDigest(for: id) != expectedDigest {
                switch await waitForApproval(id: id, until: deadline) {
                case .approved: break
                case .notNow: return .skipped(id: id)
                case .timedOut: return .failed(id: id, reason: .timedOut)
                case .cancelled: return .failed(id: id, reason: .cancelled)
                }
                if Task.isCancelled { return .failed(id: id, reason: .cancelled) }
                // Re-verify per-Mac approval immediately before sending the Apple event.
                guard approvals.approvedDigest(for: id) == expectedDigest else {
                    return .skipped(id: id)
                }
            }
            switch await openTerminal(command: command, until: deadline) {
            case .opened: break
            case .failed(let reason): return .failed(id: id, reason: reason)
            }
            if Task.isCancelled { return .failed(id: id, reason: .cancelled) }
        }
        switch await waitForDone(id: id, until: deadline) {
        case .done: return .succeeded(id: id, at: clock())
        case .timedOut: return .failed(id: id, reason: .timedOut)
        case .cancelled: return .failed(id: id, reason: .cancelled)
        }
    }

    private enum OpenOutcome: Sendable {
        case opened
        case failed(LoginFailure)
    }

    private func openTerminal(
        command: String,
        until deadline: ContinuousClock.Instant
    ) async -> OpenOutcome {
        let first = FirstOutcome<OpenOutcome>()
        let opening = Task { [terminal] in
            do {
                try await terminal.open(command: command)
                first.offer(.opened)
            } catch is TerminalNotPermitted {
                first.offer(.failed(.terminalNotPermitted))
            } catch {
                first.offer(.failed(.terminalFailed(error.localizedDescription)))
            }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            first.offer(.failed(.timedOut))
        }
        let outcome = await withTaskCancellationHandler {
            await first.value
        } onCancel: {
            first.offer(.failed(.cancelled))
        }
        opening.cancel()
        timer.cancel()
        return outcome
    }

    private func waitForApproval(id: UUID, until deadline: ContinuousClock.Instant) async -> ApprovalOutcome {
        let token = UUID()
        let timer = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
            endWaitForApproval(with: .timedOut) { $0.token == token }
        }
        defer { timer.cancel() }
        emit(.waitingForApproval(id: id))
        return await withCheckedContinuation { continuation in
            waitingForApproval = WaitingForApproval(loginID: id, token: token, continuation: continuation)
        }
    }

    private func endWaitForApproval(with outcome: ApprovalOutcome, if matches: (WaitingForApproval) -> Bool) {
        guard let waiting = waitingForApproval, matches(waiting) else { return }
        waitingForApproval = nil
        waiting.continuation.resume(returning: outcome)
    }

    private func waitForDone(id: UUID, until deadline: ContinuousClock.Instant) async -> DoneOutcome {
        let token = UUID()
        let timer = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
            endWaitForDone(with: .timedOut) { $0.token == token }
        }
        defer { timer.cancel() }
        emit(.waitingForDone(id: id))
        return await withCheckedContinuation { continuation in
            waitingForDone = WaitingForDone(loginID: id, token: token, continuation: continuation)
        }
    }

    private func endWaitForDone(with outcome: DoneOutcome, if matches: (WaitingForDone) -> Bool) {
        guard let waiting = waitingForDone, matches(waiting) else { return }
        waitingForDone = nil
        waiting.continuation.resume(returning: outcome)
    }

    private func emitQueued() {
        let total = isRunCancelled ? startedInRun : startedInRun + pending.count
        emit(.queued(ids: pending.map(\.login.id), total: total))
    }

    private func emit(_ event: QueueEvent) {
        continuation.yield(event)
    }
}

/// The first value offered to it, for one waiter; later offers are ignored.
private final class FirstOutcome<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Value?
    private var waiter: CheckedContinuation<Value, Never>?

    var value: Value {
        get async {
            await withCheckedContinuation { continuation in
                let ready: Value? = lock.withLock {
                    if result == nil { waiter = continuation }
                    return result
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }

    func offer(_ value: Value) {
        let waiting: CheckedContinuation<Value, Never>? = lock.withLock {
            guard result == nil else { return nil }
            result = value
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(returning: value)
    }
}
