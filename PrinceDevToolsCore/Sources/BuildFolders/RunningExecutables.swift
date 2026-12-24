import Darwin
import Foundation
import System
import SystemHealth

struct ProcessTable: Sendable {
    var allPIDs: @Sendable () -> [pid_t]?
    var ownPIDs: @Sendable () -> [pid_t]?
    var executablePath: @Sendable (pid_t) -> Result<String, Errno>

    static let live = ProcessTable(
        allPIDs: {
            let wanted = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
            guard wanted > 0 else { return nil }
            var pids = [pid_t](repeating: 0, count: Int(wanted) / MemoryLayout<pid_t>.stride * 6 / 5 + 1)
            let bytes = pids.withUnsafeMutableBytes {
                proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count))
            }
            // A full buffer may have left processes out.
            guard bytes > 0, Int(bytes) < pids.count * MemoryLayout<pid_t>.stride else { return nil }
            return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride).filter { $0 != 0 }
        },
        ownPIDs: { SystemReader.ownPIDs() },
        executablePath: { pid in
            var path = [UInt8](repeating: 0, count: 4096)
            // An empty path is no error, and would leave an earlier one here.
            errno = 0
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { return .failure(Errno(rawValue: errno)) }
            return .success(String(decoding: path.prefix(Int(length)), as: UTF8.self))
        })
}

/// The executables running at one moment.
struct RunningExecutables {
    private static let xcodeNames: Set<String> = ["Xcode", "xcodebuild", "XCBBuildService", "SWBBuildService"]

    let paths: [String]
    /// `false` when the list, or the path of one of the user's processes, couldn't be read.
    let isComplete: Bool

    init(_ table: ProcessTable) {
        guard let all = table.allPIDs(), let own = table.ownPIDs() else {
            paths = []
            isComplete = false
            return
        }
        let ownPIDs = Set(own)
        var found: [String] = []
        var complete = true
        for pid in Set(all).union(ownPIDs) {
            switch table.executablePath(pid) {
            case .success(let path):
                found.append(FileSystem.realPath(path) ?? path)
            // It exited, or its executable is already gone.
            case .failure(let error) where error == .noSuchProcess || error == .noSuchFileOrDirectory:
                break
            case .failure:
                if ownPIDs.contains(pid) { complete = false }
            }
        }
        paths = found
        isComplete = complete
    }

    var includesXcode: Bool {
        paths.contains { Self.xcodeNames.contains(($0 as NSString).lastPathComponent) }
    }

    func runsFrom(_ folder: String) -> Bool {
        paths.contains { $0.hasPrefix(folder + "/") }
    }
}
