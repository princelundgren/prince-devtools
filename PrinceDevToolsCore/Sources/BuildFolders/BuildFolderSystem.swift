import Darwin
import Foundation
import System

/// What Build Folders asks of the machine, replaceable in tests.
struct BuildFolderSystem: Sendable {
    var homeDevice: @Sendable (String) -> dev_t? = { StartupContainer.homeDevice(home: $0) }
    var processes = ProcessTable.live
    var now: @Sendable () -> Date = { Date() }
    var trackedFiles = TrackedFilesCheck()
    /// `renameatx_np`, giving the error.
    var rename: @Sendable (Int32, String, Int32, String, UInt32) -> Errno? = { from, name, to, newName, flags in
        renameatx_np(from, name, to, newName, flags) == 0 ? nil : Errno(rawValue: errno)
    }
}
