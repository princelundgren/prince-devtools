import Darwin
import Dispatch
import Foundation

/// How a run of an external process ended.
public enum ProcessOutcome: Equatable, Sendable {
    /// The process exited by itself. `output` is the last 64 KiB of stdout and stderr together
    /// (or stderr alone when stdout was discarded).
    case exited(code: Int32, output: String)
    /// The process was ended by a signal it didn't catch, not by the runner.
    case signalled(signal: Int32, output: String)
    /// The process ran past the timeout and was terminated.
    case timedOut(output: String)
    /// The calling task was cancelled, and the process, if launched, was terminated.
    case cancelled
    /// The process could not be started. The string names the executable and the system's reason.
    case launchFailed(String)
}

public protocol ProcessRunning: Sendable {
    /// Runs `executable` to its end, or until `timeout`. Cancelling the calling task terminates the
    /// child's process group and returns `.cancelled`.
    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome

    /// As `run`, but the child's stdout goes to `/dev/null`, so `output` holds stderr alone:
    /// for a command whose stdout could carry a credential.
    func runDiscardingStandardOutput(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome
}

/// Runs a process via `posix_spawn` with `POSIX_SPAWN_SETPGROUP` (`pgroup = 0`) and
/// `POSIX_SPAWN_CLOEXEC_DEFAULT`. Stdin is `/dev/null`; stdout (unless discarded) and stderr share
/// one pipe drained into a 64 KiB tail buffer. Timeout or cancellation sends `SIGTERM` to the
/// child's process group and `SIGKILL` 2 seconds later, cancelling the `SIGKILL` timer once the
/// child is reaped.
public final class PosixProcessRunner: ProcessRunning {
    private let live = LiveProcesses()
    private let ioQueue = DispatchQueue(label: "com.princedevtools.cloudlogins.process-io", qos: .utility, attributes: .concurrent)

    public init() {}

    /// Sends `SIGKILL` immediately to every process group this runner started that has not yet been
    /// reaped. Intended for `applicationWillTerminate` when no timers will fire afterwards.
    public func killAll() {
        live.killAll()
    }

    public func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome {
        await run(
            executable: executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            keepsStandardOutput: true)
    }

    public func runDiscardingStandardOutput(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome {
        await run(
            executable: executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            keepsStandardOutput: false)
    }

    private func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration,
        keepsStandardOutput: Bool
    ) async -> ProcessOutcome {
        var pipeFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&pipeFDs) == 0 else {
            return .launchFailed("\(executable.lastPathComponent): \(posixErrorMessage(errno))")
        }
        let readFD = pipeFDs[0]
        var writeFD = pipeFDs[1]
        _ = Darwin.fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        if writeFD <= STDERR_FILENO {
            let moved = Darwin.fcntl(writeFD, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
            if moved >= 0 {
                _ = Darwin.close(writeFD)
                writeFD = moved
            }
        }
        let currentFlags = Darwin.fcntl(readFD, F_GETFL)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let box = SpawnedProcessBox(live: live)
        let drain = PipeOutputDrain(fd: readFD, queue: ioQueue)

        let ended: WaitOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                switch box.spawn(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    writeFD: writeFD,
                    keepsStandardOutput: keepsStandardOutput,
                    ioQueue: ioQueue,
                    afterSpawn: {
                        _ = Darwin.close(writeFD)
                        drain.start()
                    },
                    onExit: { status in
                        continuation.resume(returning: .exited(status))
                    })
                {
                case .spawned:
                    box.startTimeout(timeout)
                case .cancelledEarly:
                    _ = Darwin.close(writeFD)
                    continuation.resume(returning: .cancelledBeforeLaunch)
                case .failed(let message):
                    _ = Darwin.close(writeFD)
                    continuation.resume(returning: .launchFailed(message))
                }
            }
        } onCancel: {
            box.stop(.cancelled)
        }

        switch ended {
        case .cancelledBeforeLaunch:
            drain.closeNow()
            return .cancelled
        case .launchFailed(let message):
            drain.closeNow()
            return .launchFailed(message)
        case .exited(let waitStatus):
            if box.stopReason == .cancelled {
                drain.closeNow()
                return .cancelled
            }
            await drain.finish(within: .seconds(1))
            let output = drain.output
            switch box.stopReason {
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .timedOut(output: output)
            case nil:
                if let code = waitExitCode(waitStatus) {
                    return .exited(code: code, output: output)
                }
                if let sig = waitTermSignal(waitStatus) {
                    return .signalled(signal: sig, output: output)
                }
                return .exited(code: -1, output: output)
            }
        }
    }
}

private enum WaitOutcome: Sendable {
    case exited(Int32)
    case cancelledBeforeLaunch
    case launchFailed(String)
}

private enum StopReason: Sendable {
    case cancelled
    case timedOut
}

/// Manages the lifecycle of one `posix_spawn`ed child process and its process group behind a lock.
private final class SpawnedProcessBox: @unchecked Sendable {
    enum SpawnResult {
        case spawned
        case cancelledEarly
        case failed(String)
    }

    private enum State {
        case notLaunched
        case running(pid: pid_t, source: DispatchSourceProcess)
        case reaped
        case cancelledEarly
    }

    private let live: LiveProcesses
    private let lock = NSLock()
    private var state: State = .notLaunched
    private var reason: StopReason?
    private var timeoutTask: Task<Void, Never>?
    private var killTask: Task<Void, Never>?

    var stopReason: StopReason? { lock.withLock { reason } }

    init(live: LiveProcesses) {
        self.live = live
    }

    func spawn(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        writeFD: Int32,
        keepsStandardOutput: Bool,
        ioQueue: DispatchQueue,
        afterSpawn: () -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) -> SpawnResult {
        lock.lock()
        if case .cancelledEarly = state {
            lock.unlock()
            return .cancelledEarly
        }

        func fail(_ err: Int32) -> SpawnResult {
            lock.unlock()
            return .failed("\(executable.lastPathComponent): \(posixErrorMessage(err))")
        }

        var fileActions: posix_spawn_file_actions_t?
        let faInitErr = posix_spawn_file_actions_init(&fileActions)
        guard faInitErr == 0 else { return fail(faInitErr) }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var err = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard err == 0 else { return fail(err) }
        if keepsStandardOutput {
            err = posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        } else {
            err = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        }
        guard err == 0 else { return fail(err) }
        err = posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
        guard err == 0 else { return fail(err) }

        var attr: posix_spawnattr_t?
        let attrInitErr = posix_spawnattr_init(&attr)
        guard attrInitErr == 0 else { return fail(attrInitErr) }
        defer { posix_spawnattr_destroy(&attr) }

        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        err = posix_spawnattr_setsigdefault(&attr, &defaultSignals)
        guard err == 0 else { return fail(err) }
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        err = posix_spawnattr_setsigmask(&attr, &emptyMask)
        guard err == 0 else { return fail(err) }

        let flags = Int16(
            POSIX_SPAWN_SETPGROUP
                | POSIX_SPAWN_CLOEXEC_DEFAULT
                | POSIX_SPAWN_SETSIGDEF
                | POSIX_SPAWN_SETSIGMASK)
        err = posix_spawnattr_setflags(&attr, flags)
        guard err == 0 else { return fail(err) }
        err = posix_spawnattr_setpgroup(&attr, 0)
        guard err == 0 else { return fail(err) }

        let argvStrings = [executable.path] + arguments
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        let argv = argvStrings.map { strdup($0) } + [nil]
        let envp = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in argv { free(ptr) }
            for ptr in envp { free(ptr) }
        }

        var pid: pid_t = 0
        let spawnErr = posix_spawn(&pid, executable.path, &fileActions, &attr, argv, envp)
        guard spawnErr == 0, pid > 0 else { return fail(spawnErr) }

        afterSpawn()

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
        state = .running(pid: pid, source: source)
        live.insert(self)

        source.setEventHandler { [weak self] in
            self?.tryReap(onExit: onExit)
        }
        source.resume()
        lock.unlock()

        // If the child exited before the DispatchSource armed, reap it right away.
        tryReap(onExit: onExit)
        return .spawned
    }

    func startTimeout(_ timeout: Duration) {
        lock.withLock {
            guard case .running = state else { return }
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                if !Task.isCancelled { self?.stop(.timedOut) }
            }
        }
    }

    func stop(_ stopReason: StopReason) {
        lock.withLock {
            switch state {
            case .notLaunched:
                if stopReason == .cancelled { state = .cancelledEarly }
            case .running(let pid, _):
                if reason == nil {
                    reason = stopReason
                    _ = Darwin.kill(-pid, SIGTERM)
                    killTask = Task.detached { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        self?.killNow()
                    }
                } else if stopReason == .cancelled {
                    reason = .cancelled
                }
            case .reaped, .cancelledEarly:
                break
            }
        }
    }

    func killNow() {
        lock.withLock {
            if case .running(let pid, _) = state {
                _ = Darwin.kill(-pid, SIGKILL)
            }
        }
    }

    private func tryReap(onExit: @escaping @Sendable (Int32) -> Void) {
        var reapedStatus: Int32?
        lock.withLock {
            guard case .running(let pid, let source) = state else { return }
            var status: Int32 = 0
            while true {
                let result = Darwin.waitpid(pid, &status, WNOHANG)
                if result == pid {
                    state = .reaped
                    timeoutTask?.cancel()
                    timeoutTask = nil
                    killTask?.cancel()
                    killTask = nil
                    source.cancel()
                    live.remove(self)
                    reapedStatus = status
                    break
                } else if result == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    // ECHILD: already reaped or invalid pid — never masquerade as exit code 0.
                    state = .reaped
                    timeoutTask?.cancel()
                    timeoutTask = nil
                    killTask?.cancel()
                    killTask = nil
                    source.cancel()
                    live.remove(self)
                    reapedStatus = -1
                    break
                }
            }
        }
        if let reapedStatus {
            onExit(reapedStatus)
        }
    }
}

private final class LiveProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var boxes: [ObjectIdentifier: SpawnedProcessBox] = [:]

    func insert(_ box: SpawnedProcessBox) {
        lock.withLock { boxes[ObjectIdentifier(box)] = box }
    }

    func remove(_ box: SpawnedProcessBox) {
        lock.withLock { _ = boxes.removeValue(forKey: ObjectIdentifier(box)) }
    }

    func killAll() {
        let current = lock.withLock { Array(boxes.values) }
        for box in current { box.killNow() }
    }
}

/// Drains a non-blocking pipe file descriptor into a 64 KiB tail buffer using a read DispatchSource.
private final class PipeOutputDrain: @unchecked Sendable {
    private static let keptBytes = 64 * 1024

    private let fd: Int32
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var closed = false
    private var buffer = Data()
    private var waiter: CheckedContinuation<Void, Never>?

    var output: String {
        lock.withLock {
            let tail = buffer.count > Self.keptBytes ? buffer.suffix(Self.keptBytes) : buffer
            return String(decoding: tail, as: UTF8.self)
        }
    }

    init(fd: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.queue = queue
    }

    func start() {
        lock.withLock {
            guard !closed, source == nil else { return }
            let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            readSource.setEventHandler { [weak self] in
                self?.readAvailable()
            }
            readSource.setCancelHandler { [fd] in
                _ = Darwin.close(fd)
            }
            source = readSource
            readSource.resume()
        }
    }

    func closeNow() {
        let continuationToResume: CheckedContinuation<Void, Never>? = lock.withLock {
            closeLocked()
        }
        continuationToResume?.resume()
    }

    /// Waits for EOF on the pipe, or closes it after `deadline` if a descendant still holds it open.
    func finish(within deadline: Duration) async {
        // Perform one non-blocking drain pass in case buffered bytes are already ready.
        readAvailable()
        if lock.withLock({ closed }) { return }
        let deadlineTask = Task {
            try? await Task.sleep(for: deadline)
            closeNow()
        }
        await withCheckedContinuation { continuation in
            let alreadyClosed = lock.withLock {
                if !closed { waiter = continuation }
                return closed
            }
            if alreadyClosed { continuation.resume() }
        }
        deadlineTask.cancel()
    }

    private func readAvailable() {
        var temp = [UInt8](repeating: 0, count: 4096)
        let continuationToResume: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !closed else { return nil }
            while true {
                let count = Darwin.read(fd, &temp, temp.count)
                if count > 0 {
                    buffer.append(contentsOf: temp[0..<count])
                    if buffer.count >= Self.keptBytes * 2 {
                        buffer = Data(buffer.suffix(Self.keptBytes))
                    }
                } else if count == 0 {
                    return closeLocked()
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return nil
                } else {
                    return closeLocked()
                }
            }
        }
        continuationToResume?.resume()
    }

    private func closeLocked() -> CheckedContinuation<Void, Never>? {
        guard !closed else { return nil }
        closed = true
        if let source {
            source.cancel()
            self.source = nil
        } else {
            _ = Darwin.close(fd)
        }
        let w = waiter
        waiter = nil
        return w
    }
}

private func waitExitCode(_ status: Int32) -> Int32? {
    // WIFEXITED: (status & 0x7f) == 0; WEXITSTATUS: (status >> 8) & 0xff
    guard (status & 0x7f) == 0 else { return nil }
    return (status >> 8) & 0xff
}

private func waitTermSignal(_ status: Int32) -> Int32? {
    // WIFSIGNALED: (status & 0x7f) != 0 && (status & 0x7f) != 0x7f
    let sig = status & 0x7f
    guard sig != 0, sig != 0x7f else { return nil }
    return sig
}

private func posixErrorMessage(_ code: Int32) -> String {
    if let cString = strerror(code) {
        return String(cString: cString)
    }
    return "errno \(code)"
}
