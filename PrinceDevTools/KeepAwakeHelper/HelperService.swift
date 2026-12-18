import Foundation
import KeepAwake

extension HelperService {
    /// Wires the helper's service to the live IORegistry reader, `pmset` writer, and process exit.
    convenience init() {
        self.init(
            readFlag: SleepFlagReader.read,
            confirmFlag: { expected in SleepFlagReader.confirm(expected: expected) },
            setFlag: SleepFlag.set(disableSleep:),
            onExit: { exit(EXIT_SUCCESS) }
        )
    }
}

/// The object one connection calls: forwards each call to the service with the connection's id.
final class HelperConnection: NSObject, KeepAwakeHelperProtocol {
    private let id: Int
    private let service: HelperService

    init(id: Int, service: HelperService) {
        self.id = id
        self.service = service
    }

    func protocolVersion(reply: @escaping @Sendable (Int) -> Void) {
        service.protocolVersion(reply: reply)
    }

    func keepAwake(reply: @escaping @Sendable (Bool) -> Void) {
        service.keepAwake(connection: id, reply: reply)
    }

    func allowSleep(reply: @escaping @Sendable (Bool) -> Void) {
        service.allowSleep(connection: id, reply: reply)
    }
}

/// Accepts each connection the listener's code-signing requirement already let through, and
/// tells the service when it ends.
final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service: HelperService

    init(service: HelperService) {
        self.service = service
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let id = service.makeConnectionID()
        let service = service
        connection.exportedInterface = NSXPCInterface(with: KeepAwakeHelperProtocol.self)
        connection.exportedObject = HelperConnection(id: id, service: service)
        connection.interruptionHandler = { @Sendable in service.connectionEnded(id) }
        connection.invalidationHandler = { @Sendable in service.connectionEnded(id) }
        connection.resume()
        return true
    }
}
