import Darwin

enum FolderRemoval {
    /// Removes `name` in `directory` with everything in it, never following a link or entering a
    /// volume other than `directory`'s, and making read-only folders inside it writable first. `false` when
    /// anything is left.
    static func remove(_ name: String, in directory: Int32) -> Bool {
        // The volume `directory` is on, not the entry's, which may be a mount point.
        guard let status = FileStatus(name: name, in: directory), status.isDirectory,
              let parent = FileStatus(descriptor: directory)
        else { return false }
        return removeFolder(name, in: directory, status: status, device: parent.identity.device)
    }

    private static func removeFolder(_ name: String, in parent: Int32, status: FileStatus, device: dev_t) -> Bool {
        guard status.identity.device == device else { return false }
        if status.mode & S_IRWXU != S_IRWXU {
            fchmodat(parent, name, (status.mode & 0o7777) | S_IRWXU, AT_SYMLINK_NOFOLLOW)
        }
        guard let folder = FileSystem.openDirectory(name, in: parent, onVolume: device) else { return false }
        defer { close(folder) }
        guard let entries = FileSystem.entryNames(in: folder) else { return false }
        var isEmptied = true
        for entry in entries {
            guard let child = FileStatus(name: entry, in: folder) else {
                isEmptied = false
                continue
            }
            let isRemoved = child.isDirectory
                ? removeFolder(entry, in: folder, status: child, device: device)
                : unlinkat(folder, entry, 0) == 0
            isEmptied = isEmptied && isRemoved
        }
        return isEmptied && unlinkat(parent, name, AT_REMOVEDIR) == 0
    }
}
