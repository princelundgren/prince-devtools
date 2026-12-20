import Foundation
import os

/// The helper's state: which connections guard the sleep flag, and the pending idle exit.
///
/// Every piece of state is touched only on `queue`, a serial queue, which is why the type is
/// `@unchecked Sendable`; its methods hop onto it, so calls run in the order they arrive.
public final class HelperService: @unchecked Sendable {
    /// Schedules `work` to run on `queue` after `delay` and returns a closure that cancels it.
    /// Both the scheduler and its returned cancel closure are called only on `queue`.
    public typealias IdleExitScheduler = @Sendable (
        _ queue: DispatchQueue,
        _ delay: DispatchTimeInterval,
        _ work: @escaping @Sendable () -> Void
    ) -> () -> Void

    /// How long the helper waits after its last activity before exiting with no active guards.
    public static let defaultIdleExitDelay: DispatchTimeInterval = .seconds(5)

    private static let log = Logger(subsystem: "com.princelundgren.princedevtools", category: "keep-awake-helper")

    private let queue = DispatchQueue(label: "com.princelundgren.princedevtools.keepawake.helper")
    private let readFlag: @Sendable () -> Bool?
    private let confirmFlag: @Sendable (Bool) -> Bool
    private let setFlag: @Sendable (Bool) -> Bool
    private let idleExitDelay: DispatchTimeInterval
    private let scheduleIdleExit: IdleExitScheduler
    private let onExit: @Sendable () -> Void
    private var book = GuardBook()
    private var activeConnections: Set<Int> = []
    private var lastConnectionID = 0
    private var pendingIdleExit: (() -> Void)?

    /// Creates a helper service with injected sleep-flag I/O, idle-exit scheduling, and exit hooks.
    public init(
        readFlag: @escaping @Sendable () -> Bool? = SleepFlagReader.read,
        confirmFlag: @escaping @Sendable (Bool) -> Bool = { expected in SleepFlagReader.confirm(expected: expected) },
        setFlag: @escaping @Sendable (Bool) -> Bool,
        idleExitDelay: DispatchTimeInterval = HelperService.defaultIdleExitDelay,
        scheduleIdleExit: @escaping IdleExitScheduler = HelperService.defaultIdleExitScheduler,
        onExit: @escaping @Sendable () -> Void
    ) {
        self.readFlag = readFlag
        self.confirmFlag = confirmFlag
        self.setFlag = setFlag
        self.idleExitDelay = idleExitDelay
        self.scheduleIdleExit = scheduleIdleExit
        self.onExit = onExit
    }

    /// Schedules `work` on `queue` after `delay` with a cancellable `DispatchWorkItem`.
    public static func defaultIdleExitScheduler(
        queue: DispatchQueue,
        delay: DispatchTimeInterval,
        work: @escaping @Sendable () -> Void
    ) -> () -> Void {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    /// Clears the flag when `bootFile` holds another boot session than `current` (or one that
    /// won't decode), then stores `current` unless that clear failed, so the next launch retries
    /// it; arms the idle exit, so a launch nobody calls ends. Blocks until done.
    public func runBootCheck(bootFile: BootFile, current: UUID) {
        queue.sync {
            defer { armIdleExit() }
            if BootCheck.isNewBoot(stored: bootFile.read(), current: current) {
                Self.log.notice("New boot session; clearing the sleep flag")
                guard restoreSleep() else {
                    Self.log.fault("Couldn't clear the sleep flag at boot; the next launch retries")
                    return
                }
            }
            do {
                try bootFile.store(current)
            } catch {
                Self.log.fault("Couldn't store the boot session in \(bootFile.file.path, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    /// A new id for an accepted connection, unique for this process's life. Blocks until done.
    public func makeConnectionID() -> Int {
        queue.sync {
            lastConnectionID += 1
            activeConnections.insert(lastConnectionID)
            armIdleExit()
            return lastConnectionID
        }
    }

    /// Replies with `keepAwakeHelperProtocolVersion` and re-arms the idle exit.
    public func protocolVersion(reply: @escaping @Sendable (Int) -> Void) {
        queue.async { [self] in
            cancelIdleExit()
            reply(keepAwakeHelperProtocolVersion)
            armIdleExit()
        }
    }

    /// `KeepAwakeHelperProtocol.keepAwake` for connection `id`.
    public func keepAwake(connection id: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard activeConnections.contains(id) else {
                reply(false)
                armIdleExit()
                return
            }
            cancelIdleExit()
            let flagBefore = readFlag()
            let flagSet = flagBefore == true || setFlag(true)
            let awake = flagSet && confirmFlag(true)
            if awake {
                book.guardConnection(id)
            } else {
                Self.log.error("Couldn't disable sleep for connection \(id)")
                // pmset may have set the flag unguarded; an unreadable one may be another connection's 1.
                if flagBefore == false { restoreSleep() }
            }
            reply(awake)
            armIdleExit()
        }
    }

    /// `KeepAwakeHelperProtocol.allowSleep` for connection `id`.
    public func allowSleep(connection id: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            cancelIdleExit()
            let sleepAllowed = setFlag(false) && confirmFlag(false)
            if !sleepAllowed {
                Self.log.error("Couldn't allow sleep for connection \(id)")
            }
            if sleepAllowed || readFlag() == false {
                _ = book.release(id)
            }
            reply(sleepAllowed)
            armIdleExit()
        }
    }

    /// Connection `id` was interrupted or invalidated: when it was the last guard, sleep is
    /// restored.
    public func connectionEnded(_ id: Int) {
        queue.async { [self] in
            activeConnections.remove(id)
            if book.release(id) {
                Self.log.notice("The last guarding connection ended; restoring sleep")
                restoreSleep()
            }
            armIdleExit()
        }
    }

    /// Restores sleep if any connection guards the flag, then exits. For SIGTERM.
    public func terminate() {
        queue.async { [self] in
            cancelIdleExit()
            if !book.isEmpty {
                Self.log.notice("Terminated while guarding; restoring sleep")
                restoreSleep()
            }
            onExit()
        }
    }

    /// Waits for all work currently queued on the service's serial queue to finish.
    func waitForPendingWork() {
        queue.sync {}
    }

    /// Sets the flag to 0 unless it already reads 0. Returns `true` when it reads 0 afterwards.
    @discardableResult
    private func restoreSleep() -> Bool {
        guard readFlag() != false else { return true }
        let restored = setFlag(false) && confirmFlag(false)
        if !restored {
            Self.log.error("Couldn't restore sleep")
        }
        return restored
    }

    /// Exits after `idleExitDelay` if by then no connection guards the flag;
    /// launchd starts the helper again on the next request.
    private func armIdleExit() {
        pendingIdleExit?()
        pendingIdleExit = scheduleIdleExit(queue, idleExitDelay) { [weak self] in
            guard let self else { return }
            dispatchPrecondition(condition: .onQueue(self.queue))
            guard self.book.isEmpty else { return }
            Self.log.info("Idle; exiting")
            self.onExit()
        }
    }

    private func cancelIdleExit() {
        pendingIdleExit?()
        pendingIdleExit = nil
    }
}
