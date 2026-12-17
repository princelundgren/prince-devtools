import Darwin
import Foundation
import os

/// Output of one `gh` subprocess invocation.
public struct GHCommandResult: Equatable, Sendable {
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

/// Executes `gh` directly by executable URL and argument list (injectable for unit tests).
public protocol GHCommandExecuting: Sendable {
    func run(executablePath: String, arguments: [String], timeout: Duration) async throws -> GHCommandResult
}

/// Live `gh` runner with asynchronous pipe draining, timeout enforcement, and Swift `Task`
/// cancellation propagation.
public struct LiveGHCommandRunner: GHCommandExecuting {
    public init() {}

    public func run(executablePath: String, arguments: [String], timeout: Duration) async throws -> GHCommandResult {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["LC_ALL"] = "C"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        final class State: Sendable {
            struct Inner {
                var stdout = Data()
                var stderr = Data()
                var launched = false
                var cancelled = false
                var timedOut = false
                var terminated = false
                var pipesDrained = false
                var exitCode: Int32 = 0
                var continuation: CheckedContinuation<GHCommandResult, any Error>?
            }
            let lock = OSAllocatedUnfairLock(initialState: Inner())

            func finishIfReady() {
                let outcome: (CheckedContinuation<GHCommandResult, any Error>, Result<GHCommandResult, any Error>)? =
                    lock.withLock { inner in
                        guard inner.terminated, inner.pipesDrained, let cont = inner.continuation else {
                            return nil
                        }
                        inner.continuation = nil
                        if inner.cancelled && !inner.timedOut {
                            return (cont, .failure(CancellationError()))
                        }
                        let result = GHCommandResult(
                            exitCode: inner.exitCode,
                            stdout: String(decoding: inner.stdout, as: UTF8.self),
                            stderr: String(decoding: inner.stderr, as: UTF8.self),
                            timedOut: inner.timedOut)
                        return (cont, .success(result))
                    }
                if let (cont, result) = outcome {
                    cont.resume(with: result)
                }
            }
        }

        let state = State()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldAbortBeforeLaunch = state.lock.withLock { inner -> Bool in
                    if inner.cancelled { return true }
                    inner.continuation = continuation
                    return false
                }
                if shouldAbortBeforeLaunch {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let timeoutTask = Task.detached(priority: .background) {
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    let pidToTerminate = state.lock.withLock { inner -> Int32? in
                        guard !inner.terminated, !inner.cancelled else { return nil }
                        inner.timedOut = true
                        return inner.launched ? process.processIdentifier : nil
                    }
                    if let pid = pidToTerminate {
                        Self.terminateWithEscalation(process: process, pid: pid) {
                            state.lock.withLock { !$0.terminated }
                        }
                    }
                }

                process.terminationHandler = { proc in
                    state.lock.withLock { inner in
                        inner.terminated = true
                        inner.exitCode = proc.terminationStatus
                    }
                    timeoutTask.cancel()
                    state.finishIfReady()
                }

                do {
                    try process.run()
                } catch {
                    timeoutTask.cancel()
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    let cont = state.lock.withLock { inner -> CheckedContinuation<GHCommandResult, any Error>? in
                        inner.terminated = true
                        inner.pipesDrained = true
                        let c = inner.continuation
                        inner.continuation = nil
                        return c
                    }
                    cont?.resume(throwing: error)
                    return
                }

                // Close parent copies of write ends so EOF arrives as soon as the child exits.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()

                let pidToTerminateMidLaunch = state.lock.withLock { inner -> Int32? in
                    inner.launched = true
                    return (inner.cancelled || inner.timedOut) ? process.processIdentifier : nil
                }
                if let pid = pidToTerminateMidLaunch {
                    Self.terminateWithEscalation(process: process, pid: pid) {
                        state.lock.withLock { !$0.terminated }
                    }
                }

                let drainGroup = DispatchGroup()
                let readQueue = DispatchQueue.global(qos: .utility)

                drainGroup.enter()
                readQueue.async {
                    let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? stdoutPipe.fileHandleForReading.close()
                    state.lock.withLock { $0.stdout = data }
                    drainGroup.leave()
                }

                drainGroup.enter()
                readQueue.async {
                    let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? stderrPipe.fileHandleForReading.close()
                    state.lock.withLock { $0.stderr = data }
                    drainGroup.leave()
                }

                drainGroup.notify(queue: readQueue) {
                    state.lock.withLock { $0.pipesDrained = true }
                    state.finishIfReady()
                }
            }
        } onCancel: {
            let pidToTerminate = state.lock.withLock { inner -> Int32? in
                inner.cancelled = true
                return (inner.launched && !inner.terminated) ? process.processIdentifier : nil
            }
            if let pid = pidToTerminate {
                Self.terminateWithEscalation(process: process, pid: pid) {
                    state.lock.withLock { !$0.terminated }
                }
            }
        }
    }

    private static func terminateWithEscalation(
        process: Process,
        pid: Int32,
        isStillRunning: @escaping @Sendable () -> Bool
    ) {
        guard process.isRunning else { return }
        process.terminate()
        guard pid > 0 else { return }
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(1))
            if isStillRunning(), process.isRunning {
                _ = kill(pid, SIGKILL)
            }
        }
    }
}
