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

    /// `.missing` when no file exists, `.unreadable` when it can't be read or isn't a UUID.
    public func read() -> StoredBoot {
        let contents: Data
        do {
            contents = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        let text = String(decoding: contents, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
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
        try Data(session.uuidString.utf8).write(to: file, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
