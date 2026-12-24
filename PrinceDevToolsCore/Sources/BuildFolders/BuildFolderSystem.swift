import Darwin
import Foundation

/// What Build Folders asks of the machine, replaceable in tests.
struct BuildFolderSystem: Sendable {
    var homeDevice: @Sendable (String) -> dev_t? = { StartupContainer.homeDevice(home: $0) }
    var processes = ProcessTable.live
    var now: @Sendable () -> Date = { Date() }
}
