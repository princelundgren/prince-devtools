import Darwin
import Foundation

/// What one walk of a build folder found.
struct FolderContents {
    var allocatedBytes: UInt64 = 0
    var newestChange = Date.distantPast
    /// Part of the folder couldn't be read, or is another volume, so the other fields are lower bounds.
    var isIncomplete = false

    /// Walks `path` without following links, counting a hard-linked file once.
    static func read(_ path: String) throws -> FolderContents {
        var contents = FolderContents()
        guard let directory = FileSystem.openDirectory(path) else {
            contents.isIncomplete = true
            return contents
        }
        defer { close(directory) }
        guard let status = FileStatus(descriptor: directory) else {
            contents.isIncomplete = true
            return contents
        }
        contents.count(status)
        var linked: Set<BuildFolderIdentity> = []
        try contents.walk(directory, device: status.identity.device, linked: &linked)
        return contents
    }

    private mutating func count(_ status: FileStatus) {
        allocatedBytes += status.allocatedBytes
        newestChange = max(newestChange, status.modified)
    }

    private mutating func walk(_ directory: Int32, device: dev_t, linked: inout Set<BuildFolderIdentity>) throws {
        try Task.checkCancellation()
        guard let names = FileSystem.entryNames(in: directory) else {
            isIncomplete = true
            return
        }
        for name in names {
            guard let status = FileStatus(name: name, in: directory) else {
                isIncomplete = true
                continue
            }
            guard status.identity.device == device else {
                isIncomplete = true
                continue
            }
            if !status.isDirectory, status.linkCount > 1, !linked.insert(status.identity).inserted { continue }
            count(status)
            guard status.isDirectory else { continue }
            guard let child = FileSystem.openDirectory(name, in: directory, onVolume: device) else {
                isIncomplete = true
                continue
            }
            defer { close(child) }
            try walk(child, device: device, linked: &linked)
        }
    }
}
