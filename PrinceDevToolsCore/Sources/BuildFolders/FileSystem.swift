import Darwin
import Foundation

// Every open here refuses a symbolic link as the last component.

struct FileStatus: Sendable {
    let identity: BuildFolderIdentity
    let mode: mode_t
    let linkCount: nlink_t
    let allocatedBytes: UInt64
    let modified: Date

    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    var isRegularFile: Bool { mode & S_IFMT == S_IFREG }

    init(_ status: stat) {
        identity = BuildFolderIdentity(device: status.st_dev, inode: status.st_ino)
        mode = status.st_mode
        linkCount = status.st_nlink
        allocatedBytes = UInt64(status.st_blocks) * 512
        modified = Date(
            timeIntervalSince1970: TimeInterval(status.st_mtimespec.tv_sec)
                + TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    init?(path: String) {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        self.init(status)
    }

    init?(name: String, in directory: Int32) {
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        self.init(status)
    }

    init?(descriptor: Int32) {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return nil }
        self.init(status)
    }
}

enum FileSystem {
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The caller closes the descriptor.
    static func openDirectory(_ name: String, in directory: Int32 = AT_FDCWD) -> Int32? {
        let descriptor = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return descriptor < 0 ? nil : descriptor
    }

    /// `nil` also when the folder that was opened is on another volume. The caller closes the descriptor.
    static func openDirectory(_ name: String, in directory: Int32, onVolume device: dev_t) -> Int32? {
        guard let descriptor = openDirectory(name, in: directory) else { return nil }
        guard FileStatus(descriptor: descriptor)?.identity.device == device else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Opens `path` below `home` one folder at a time; `nil` when `path` isn't below `home`, or a
    /// folder on the way is a link or on another volume than `home`. With `creating`, a missing
    /// folder is made. The caller closes the descriptor.
    static func openFolder(_ path: String, below home: String, creating: Bool = false) -> Int32? {
        guard path.hasPrefix(home + "/") else { return nil }
        let names = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        guard !names.isEmpty, !names.contains(".."), !names.contains("."), var folder = openDirectory(home) else {
            return nil
        }
        guard let device = FileStatus(descriptor: folder)?.identity.device else {
            close(folder)
            return nil
        }
        for name in names {
            if creating { mkdirat(folder, name, 0o700) }
            let child = openDirectory(name, in: folder, onVolume: device)
            close(folder)
            guard let child else { return nil }
            folder = child
        }
        return folder
    }

    /// The caller closes the descriptor. `O_NONBLOCK` because opening a named pipe would hang.
    static func openRegularFile(_ name: String, in directory: Int32 = AT_FDCWD) -> Int32? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard FileStatus(descriptor: descriptor)?.isRegularFile == true else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    static func contents(ofFile name: String, in directory: Int32, limit: Int = 65_536) -> Data? {
        guard let descriptor = openRegularFile(name, in: directory) else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try? handle.read(upToCount: limit) ?? Data()
    }

    /// The names in `directory`, sorted, or `nil` when it can't be read to the end.
    static func entryNames(in directory: Int32) -> [String]? {
        guard let own = openDirectory(".", in: directory) else { return nil }
        guard let stream = fdopendir(own) else {
            close(own)
            return nil
        }
        defer { closedir(stream) }

        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else { break }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return errno == 0 ? names.sorted() : nil
    }
}
