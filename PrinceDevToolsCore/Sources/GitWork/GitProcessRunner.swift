import Darwin
import Foundation
import os

/// Output of one `/usr/bin/git` subprocess invocation.
public struct GitCommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var succeeded: Bool {
        !timedOut && exitCode == 0
    }
}

/// Executes `/usr/bin/git` directly by argument list (injectable for unit tests).
public protocol GitCommandExecuting: Sendable {
    func run(arguments: [String], timeout: Duration) async throws -> GitCommandResult
}

/// Live `/usr/bin/git` runner with asynchronous pipe draining, timeout enforcement, and Swift
/// `Task` cancellation propagation.
public struct LiveGitCommandRunner: GitCommandExecuting {
    public static let gitExecutablePath = "/usr/bin/git"

    private static let sigkillGracePeriod: Duration = .seconds(1)

    public let executablePath: String
    private let inheritedEnvironment: [String: String]

    /// `inheritedEnvironment` is what each child starts from; `GIT_TERMINAL_PROMPT` and `LC_ALL` are
    /// always set on top of it.
    public init(
        executablePath: String = gitExecutablePath,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.executablePath = executablePath
        self.inheritedEnvironment = inheritedEnvironment
    }

    public func run(arguments: [String], timeout: Duration) async throws -> GitCommandResult {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = inheritedEnvironment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let state = RunState(
            stdoutDrain: PipeReader(handle: stdoutPipe.fileHandleForReading),
            stderrDrain: PipeReader(handle: stderrPipe.fileHandleForReading))

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.installContinuation(continuation) else {
                    state.stdoutDrain.close()
                    state.stderrDrain.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                process.terminationHandler = { proc in
                    state.markTerminated(exitCode: proc.terminationStatus)
                }

                do {
                    try process.run()
                } catch {
                    state.stdoutDrain.close()
                    state.stderrDrain.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    state.failLaunch()?.resume(throwing: error)
                    return
                }

                // Close parent copies of write ends so EOF arrives as soon as all writers exit.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()

                let pid = process.processIdentifier

                state.stdoutDrain.start { [weak state] in
                    state?.markStdoutEOF()
                }
                state.stderrDrain.start { [weak state] in
                    state?.markStderrEOF()
                }

                switch state.markLaunched(pid: pid) {
                case .none:
                    break
                case .finish:
                    state.finishIfReady()
                case .terminate(let childPID):
                    Self.terminateWithEscalation(process: process, pid: childPID, state: state)
                case .startTimeout:
                    let timeoutTask = Task.detached(priority: .background) {
                        do {
                            try await Task.sleep(for: timeout)
                        } catch {
                            return
                        }
                        Self.applyStopAction(state.markTimedOut(), process: process, state: state)
                    }
                    if !state.installTimeoutTask(timeoutTask) {
                        timeoutTask.cancel()
                    }
                }
            }
        } onCancel: {
            Self.applyStopAction(state.markCancelled(), process: process, state: state)
        }
    }

    private static func applyStopAction(
        _ action: RunState.StopAction,
        process: Process,
        state: RunState
    ) {
        switch action {
        case .none:
            break
        case .finish:
            state.finishIfReady()
        case .terminate(let childPID):
            Self.terminateWithEscalation(process: process, pid: childPID, state: state)
        }
    }

    private static func terminateWithEscalation(
        process: Process,
        pid: Int32,
        state: RunState
    ) {
        guard process.isRunning else { return }
        process.terminate()
        guard pid > 0 else { return }
        let gracePeriod = sigkillGracePeriod
        let escalationTask = Task.detached(priority: .background) {
            do {
                try await Task.sleep(for: gracePeriod)
            } catch {
                return
            }
            if !state.isTerminated, process.isRunning {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
        if !state.installEscalationTask(escalationTask) {
            escalationTask.cancel()
        }
    }
}

private final class RunState: Sendable {
    enum PostLaunchAction {
        case startTimeout
        case terminate(pid: Int32)
        case finish
        case none
    }

    enum StopAction {
        case none
        case finish
        case terminate(pid: Int32)
    }

    private struct Inner: Sendable {
        var launched = false
        var pid: Int32 = 0
        var cancelled = false
        var timedOut = false
        var terminated = false
        var terminationStarted = false
        var stdoutEOF = false
        var stderrEOF = false
        var exitCode: Int32 = 0
        var continuation: CheckedContinuation<GitCommandResult, any Error>?
        var timeoutTask: Task<Void, Never>?
        var escalationTask: Task<Void, Never>?

        var pipesDrained: Bool { stdoutEOF && stderrEOF }
    }

    let stdoutDrain: PipeReader
    let stderrDrain: PipeReader
    private let lock = OSAllocatedUnfairLock(initialState: Inner())

    init(stdoutDrain: PipeReader, stderrDrain: PipeReader) {
        self.stdoutDrain = stdoutDrain
        self.stderrDrain = stderrDrain
    }

    var isTerminated: Bool {
        lock.withLock { inner in inner.terminated }
    }

    func installContinuation(_ continuation: CheckedContinuation<GitCommandResult, any Error>) -> Bool {
        lock.withLock { inner -> Bool in
            guard !inner.cancelled else { return false }
            inner.continuation = continuation
            return true
        }
    }

    func failLaunch() -> CheckedContinuation<GitCommandResult, any Error>? {
        lock.withLock { inner -> CheckedContinuation<GitCommandResult, any Error>? in
            inner.terminated = true
            inner.stdoutEOF = true
            inner.stderrEOF = true
            let pending = inner.continuation
            inner.continuation = nil
            return pending
        }
    }

    func markLaunched(pid: Int32) -> PostLaunchAction {
        lock.withLock { inner -> PostLaunchAction in
            inner.launched = true
            inner.pid = pid
            guard inner.continuation != nil else { return .none }
            if inner.cancelled {
                if inner.terminated {
                    return .finish
                }
                if !inner.terminationStarted {
                    inner.terminationStarted = true
                    return .terminate(pid: pid)
                }
                return .none
            }
            return .startTimeout
        }
    }

    func installTimeoutTask(_ task: Task<Void, Never>) -> Bool {
        lock.withLock { inner -> Bool in
            guard inner.continuation != nil, !inner.cancelled, !inner.timedOut else { return false }
            inner.timeoutTask = task
            return true
        }
    }

    func installEscalationTask(_ task: Task<Void, Never>) -> Bool {
        lock.withLock { inner -> Bool in
            guard !inner.terminated else { return false }
            inner.escalationTask = task
            return true
        }
    }

    func markTimedOut() -> StopAction {
        lock.withLock { inner -> StopAction in
            guard inner.continuation != nil, !inner.cancelled else { return .none }
            inner.timedOut = true
            if inner.terminated {
                return .finish
            }
            if inner.launched, !inner.terminationStarted {
                inner.terminationStarted = true
                return .terminate(pid: inner.pid)
            }
            return .none
        }
    }

    func markCancelled() -> StopAction {
        lock.withLock { inner -> StopAction in
            inner.cancelled = true
            guard inner.continuation != nil else { return .none }
            if inner.terminated {
                return .finish
            }
            if inner.launched, !inner.terminationStarted {
                inner.terminationStarted = true
                return .terminate(pid: inner.pid)
            }
            return .none
        }
    }

    func markTerminated(exitCode: Int32) {
        let escalation = lock.withLock { inner -> Task<Void, Never>? in
            inner.terminated = true
            inner.exitCode = exitCode
            let task = inner.escalationTask
            inner.escalationTask = nil
            return task
        }
        escalation?.cancel()
        finishIfReady()
    }

    func markStdoutEOF() {
        lock.withLock { inner in
            inner.stdoutEOF = true
        }
        finishIfReady()
    }

    func markStderrEOF() {
        lock.withLock { inner in
            inner.stderrEOF = true
        }
        finishIfReady()
    }

    func finishIfReady() {
        enum Resolution {
            case pending
            case cancelled(CheckedContinuation<GitCommandResult, any Error>, Task<Void, Never>?, Task<Void, Never>?)
            case completed(
                CheckedContinuation<GitCommandResult, any Error>,
                exitCode: Int32,
                timedOut: Bool,
                Task<Void, Never>?,
                Task<Void, Never>?)
        }

        let resolution = lock.withLock { inner -> Resolution in
            guard inner.terminated,
                  inner.pipesDrained || inner.timedOut || inner.cancelled,
                  let cont = inner.continuation
            else {
                return .pending
            }
            inner.continuation = nil
            let timeout = inner.timeoutTask
            inner.timeoutTask = nil
            let escalation = inner.escalationTask
            inner.escalationTask = nil
            if inner.cancelled && !inner.timedOut {
                return .cancelled(cont, timeout, escalation)
            }
            return .completed(cont, exitCode: inner.exitCode, timedOut: inner.timedOut, timeout, escalation)
        }

        switch resolution {
        case .pending:
            break
        case .cancelled(let cont, let timeout, let escalation):
            timeout?.cancel()
            escalation?.cancel()
            stdoutDrain.close()
            stderrDrain.close()
            cont.resume(throwing: CancellationError())
        case .completed(let cont, let exitCode, let timedOut, let timeout, let escalation):
            timeout?.cancel()
            escalation?.cancel()
            stdoutDrain.close()
            stderrDrain.close()
            let result = GitCommandResult(
                exitCode: exitCode,
                stdout: String(decoding: stdoutDrain.collectedData(), as: UTF8.self),
                stderr: String(decoding: stderrDrain.collectedData(), as: UTF8.self),
                timedOut: timedOut)
            cont.resume(returning: result)
        }
    }
}
