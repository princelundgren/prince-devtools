import Foundation

/// The file holding the last `kern.bootsessionuuid` the helper saw, as its UUID string, in a
/// directory only its owner can enter. The helper, running as root, uses `standard`.
public struct BootFile: Sendable {
    /// `/Library/Application Support/PrinceDevTools/keepawake-boot-session`.
    public static let standard = BootFile(directory: URL(fileURLWithPath: "/Library/Application Support/PrinceDevTools", isDirectory: true))

    public let directory: URL

    /// `keepawake-boot-session` inside `directory`.
    public var file: URL { directory.appending(path: "keepawake-boot-session", directoryHint: .notDirectory) }

    public init(directory: URL) {
        self.directory = directory
    }

    /// `.missing` when no file exists, `.unreadable` when it can't be read, is a symlink, is owned
    /// by another user, or isn't a UUID.
    public func read() -> StoredBoot {
        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        defer { close(dirFD) }
        var dirStat = stat()
        guard fstat(dirFD, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == geteuid()
        else { return .unreadable }

        let fileFD = openat(dirFD, "keepawake-boot-session", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFD >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        defer { close(fileFD) }
        var fileStat = stat()
        guard fstat(fileFD, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == geteuid(),
              fileStat.st_size <= 128
        else { return .unreadable }

        var buffer = [UInt8](repeating: 0, count: Int(fileStat.st_size))
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fileFD, $0.baseAddress, $0.count) }
        guard count >= 0 else { return .unreadable }
        let text = String(decoding: buffer.prefix(count), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: text).map(StoredBoot.session) ?? .unreadable
    }

    /// Writes `session` atomically, creating the directory if needed and leaving it 0700 and the
    /// file 0600. Refuses to follow a symlink or write into a directory owned by another user.
    public func store(_ session: UUID) throws {
        let fileManager = FileManager.default
        let dirPath = directory.path
        if mkdir(dirPath, 0o700) != 0 && errno != EEXIST {
            if errno == ENOENT {
                try fileManager.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
                if mkdir(dirPath, 0o700) != 0 && errno != EEXIST {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        guard fchmod(fd, 0o700) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let tempName = ".keepawake-boot-session.\(UUID().uuidString)"
        let tempFD = openat(fd, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard tempFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var written = false
        defer {
            close(tempFD)
            if !written { unlinkat(fd, tempName, 0) }
        }
        let bytes = Array(session.uuidString.utf8)
        let wrote = bytes.withUnsafeBytes { Darwin.write(tempFD, $0.baseAddress, $0.count) }
        guard wrote == bytes.count else {
            throw NSError(domain: NSPOSIXErrorDomain, code: wrote < 0 ? Int(errno) : Int(EIO))
        }
        guard fsync(tempFD) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard renameat(fd, tempName, fd, "keepawake-boot-session") == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        written = true
    }
}
