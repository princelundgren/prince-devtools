import Darwin
import Foundation

/// Cargo locks taken during a walk, held until this is released.
final class CargoLocks {
    private var descriptors: [Int32] = []

    fileprivate func hold(_ descriptor: Int32) {
        descriptors.append(descriptor)
    }

    deinit {
        for descriptor in descriptors { close(descriptor) }
    }
}

/// What one walk of a build folder found.
struct FolderContents {
    var allocatedBytes: UInt64 = 0
    var newestChange = Date.distantPast
    /// Another process holds one of Cargo's locks.
    var isBuilding = false
    var holdsRepository = false
    /// Part of the folder couldn't be read, or is another volume, so the other fields are lower bounds.
    var isIncomplete = false

    /// Walks `path` without following links, counting a hard-linked file once. Each Cargo lock it
    /// can take stays taken as long as `locks` lives, or is released at once without one.
    static func read(_ path: String, holding locks: CargoLocks? = nil) throws -> FolderContents {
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
        try contents.walk(directory, device: status.identity.device, linked: &linked, locks: locks)
        return contents
    }

    private mutating func count(_ status: FileStatus) {
        allocatedBytes += status.allocatedBytes
        newestChange = max(newestChange, status.modified)
    }

    private mutating func walk(
        _ directory: Int32,
        device: dev_t,
        linked: inout Set<BuildFolderIdentity>,
        locks: CargoLocks?
    ) throws {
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
            if name.lowercased() == ".git" { holdsRepository = true }
            guard status.identity.device == device else {
                isIncomplete = true
                continue
            }
            if status.isRegularFile, name.hasPrefix(".cargo-"), name.hasSuffix("lock") {
                tryLock(name, in: directory, locks: locks)
            }
            if !status.isDirectory, status.linkCount > 1, !linked.insert(status.identity).inserted { continue }
            count(status)
            guard status.isDirectory else { continue }
            guard let child = FileSystem.openDirectory(name, in: directory, onVolume: device) else {
                isIncomplete = true
                continue
            }
            defer { close(child) }
            try walk(child, device: device, linked: &linked, locks: locks)
        }
    }

    private mutating func tryLock(_ name: String, in directory: Int32, locks: CargoLocks?) {
        guard let descriptor = FileSystem.openRegularFile(name, in: directory) else {
            isIncomplete = true
            return
        }
        // Exclusive: cargo holds a shared lock while it builds.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { isBuilding = true } else { isIncomplete = true }
            close(descriptor)
            return
        }
        if let locks { locks.hold(descriptor) } else { close(descriptor) }
    }
}
