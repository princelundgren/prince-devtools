import Foundation
import KeepAwake
import os
import ServiceManagement

let keepAwakeLog = Logger(subsystem: "com.princelundgren.princedevtools", category: "keep-awake")

enum KeepAwakeHelperCall: Sendable {
    case keepAwake
    case allowSleep
    /// `keepAwake` again for a run already on, after the helper was interrupted.
    case reguard
}

/// Calls run one at a time, in the order sent, each on a connection whose helper reported this
/// build's protocol version. Every call ends in exactly one `onReply`, failed when the helper
/// hasn't answered within `replyDeadline`.
@MainActor
final class KeepAwakeHelperClient {
    private typealias Ticket = SerialCallQueue<KeepAwakeHelperCall>.Ticket
    /// Backoff delays when `register()` transiently throws EPERM right after `unregister` completes.
    private static let reregisterBackoff: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1)]

    /// Above the helper's 10 s limit on `pmset`. XPC reports no error while launchd fails to
    /// start the helper, so nothing else ends such a call.
    private static let replyDeadline: Duration = .seconds(20)

    var onReply: @MainActor (KeepAwakeHelperCall, _ ok: Bool) -> Void = { _, _ in }
    /// The helper process exited, or its connection was invalidated; the next call relaunches
    /// the helper, through a new connection after an invalidation.
    var onInterruption: @MainActor () -> Void = {}
    /// The helper reports another protocol version. Its call fails; re-registering is the
    /// caller's decision.
    var onVersionMismatch: @MainActor () -> Void = {}
    var onStatusChange: @MainActor (HelperStatus) -> Void = { _ in }

    private let service = SMAppService.daemon(plistName: "\(keepAwakeHelperMachService).plist")
    private var calls = SerialCallQueue<KeepAwakeHelperCall>()
    private var connection: NSXPCConnection?
    /// Tells the current connection's handlers from those of one already replaced.
    private var connectionNumber = 0
    private var versionConfirmed = false
    private var retriedTicketNumber: Int?
    private var deadlineTask: Task<Void, Never>?
    private var isReregistering = false
    private var reregisterTask: Task<Void, Never>?

    var status: HelperStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .notRegistered
        @unknown default: .notRegistered
        }
    }

    func send(_ call: KeepAwakeHelperCall) {
        if let ticket = calls.enqueue(call) {
            start(ticket)
        }
    }

    func register() {
        do {
            try service.register()
        } catch {
            keepAwakeLog.error("Couldn't register the Keep Awake helper: \(error, privacy: .public)")
        }
        onStatusChange(status)
    }

    /// Unregisters the helper, which ends a running one, then registers it again. Does nothing
    /// while a re-registration is under way.
    func reregister() {
        guard !isReregistering else { return }
        isReregistering = true
        service.unregister { @Sendable [weak self] error in
            Self.onMain { self?.unregistered(error) }
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func unregistered(_ error: (any Error)?) {
        if let error {
            keepAwakeLog.error("Couldn't unregister the Keep Awake helper: \(error, privacy: .public)")
        }
        reregisterTask?.cancel()
        reregisterTask = Task { [weak self] in
            await self?.registerAfterUnregister()
        }
    }

    /// Calls `register()`, retrying with bounded backoff if launchd transiently returns
    /// `SMAppServiceErrorDomain Code=1` (EPERM) while the daemon is still tearing down.
    private func registerAfterUnregister() async {
        defer {
            isReregistering = false
            reregisterTask = nil
            onStatusChange(status)
        }
        for attempt in 0...Self.reregisterBackoff.count {
            do {
                try service.register()
                return
            } catch {
                let nsError = error as NSError
                let isTransientEPERM = nsError.domain == SMAppServiceErrorDomain
                    && nsError.code == Int(EPERM)
                    && service.status == .notRegistered
                if isTransientEPERM, attempt < Self.reregisterBackoff.count {
                    try? await Task.sleep(for: Self.reregisterBackoff[attempt])
                    guard !Task.isCancelled else { return }
                    continue
                }
                keepAwakeLog.error("Couldn't re-register the Keep Awake helper: \(error, privacy: .public)")
                return
            }
        }
    }

    /// Runs `body` on the main actor in the order XPC called its handlers (the interruption after
    /// every reply): the main queue is serial and FIFO, where a `Task` each has no start order.
    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    private func start(_ ticket: Ticket) {
        deadlineTask = Task { [weak self] in
            // The suspending clock, so that a sleeping Mac doesn't use up the helper's time.
            try? await Task.sleep(for: Self.replyDeadline, clock: .suspending)
            guard !Task.isCancelled else { return }
            self?.gaveUp(on: ticket)
        }
        let connection = connection ?? makeConnection()
        if versionConfirmed {
            perform(ticket, on: connection)
        } else {
            confirmVersion(on: connection, before: ticket)
        }
    }

    private func makeConnection() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: keepAwakeHelperMachService, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: KeepAwakeHelperProtocol.self)
        connectionNumber += 1
        let number = connectionNumber
        connection.interruptionHandler = { @Sendable [weak self] in
            Self.onMain { self?.interrupted(connection: number) }
        }
        connection.invalidationHandler = { @Sendable [weak self] in
            Self.onMain { self?.invalidated(connection: number) }
        }
        connection.activate()
        self.connection = connection
        versionConfirmed = false
        return connection
    }

    private func confirmVersion(on connection: NSXPCConnection, before ticket: Ticket) {
        let number = connectionNumber
        proxy(on: connection, for: ticket)?.protocolVersion { @Sendable [weak self] version in
            Self.onMain { self?.versionReplied(version, connection: number, before: ticket) }
        }
    }

    private func versionReplied(_ version: Int, connection number: Int, before ticket: Ticket) {
        guard let connection, number == connectionNumber else {
            finish(ticket, ok: false)
            return
        }
        guard version == keepAwakeHelperProtocolVersion else {
            keepAwakeLog.error("The Keep Awake helper speaks protocol \(version), this app \(keepAwakeHelperProtocolVersion)")
            connection.invalidate()
            self.connection = nil
            onVersionMismatch()
            finish(ticket, ok: false)
            return
        }
        versionConfirmed = true
        perform(ticket, on: connection)
    }

    private func perform(_ ticket: Ticket, on connection: NSXPCConnection) {
        guard let helper = proxy(on: connection, for: ticket) else { return }
        let reply: @Sendable (Bool) -> Void = { [weak self] ok in
            Self.onMain { self?.finish(ticket, ok: ok) }
        }
        switch ticket.call {
        case .keepAwake, .reguard: helper.keepAwake(reply: reply)
        case .allowSleep: helper.allowSleep(reply: reply)
        }
    }

    private func proxy(on connection: NSXPCConnection, for ticket: Ticket) -> KeepAwakeHelperProtocol? {
        // Explicit @Sendable closure prevents Swift 6 main-actor isolation traps when XPC invokes
        // the error handler on its internal queue (e.g. after Login Items approval is revoked).
        let number = connectionNumber
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
            keepAwakeLog.error("The Keep Awake helper didn't reply: \(error, privacy: .public)")
            let nsError = error as NSError
            let isInterrupted = nsError.domain == NSCocoaErrorDomain && nsError.code == NSXPCConnectionInterrupted
            Self.onMain { self?.handleProxyError(for: ticket, connection: number, isInterrupted: isInterrupted) }
        }
        guard let helper = proxy as? KeepAwakeHelperProtocol else {
            keepAwakeLog.fault("The Keep Awake helper's proxy doesn't conform to KeepAwakeHelperProtocol")
            finish(ticket, ok: false)
            return nil
        }
        return helper
    }

    /// Retries a ticket once if the helper exited on its idle timer right as the call was sent.
    private func handleProxyError(for ticket: Ticket, connection number: Int, isInterrupted: Bool) {
        if isInterrupted,
           retriedTicketNumber != ticket.number,
           let connection, number == connectionNumber {
            retriedTicketNumber = ticket.number
            versionConfirmed = false
            confirmVersion(on: connection, before: ticket)
            return
        }
        finish(ticket, ok: false)
    }

    /// Drops the connection too, so the unanswered message can't reach a helper that starts later.
    private func gaveUp(on ticket: Ticket) {
        keepAwakeLog.error("The Keep Awake helper didn't answer in time")
        connection?.invalidate()
        connection = nil
        versionConfirmed = false
        finish(ticket, ok: false)
    }

    /// Ends `ticket` once, whichever of its reply, error handler and deadline comes first, then
    /// starts the next call.
    private func finish(_ ticket: Ticket, ok: Bool) {
        guard calls.complete(ticket) else { return }
        deadlineTask?.cancel()
        deadlineTask = nil
        if retriedTicketNumber == ticket.number {
            retriedTicketNumber = nil
        }
        let next = calls.running
        onReply(ticket.call, ok)
        if let next {
            start(next)
        }
    }

    private func interrupted(connection number: Int) {
        guard connection != nil, number == connectionNumber else { return }
        keepAwakeLog.notice("The Keep Awake helper was interrupted")
        versionConfirmed = false
        onInterruption()
    }

    private func invalidated(connection number: Int) {
        guard connection != nil, number == connectionNumber else { return }
        keepAwakeLog.notice("The Keep Awake helper connection was invalidated; the next call opens a new one")
        self.connection = nil
        versionConfirmed = false
        onInterruption()
    }
}
