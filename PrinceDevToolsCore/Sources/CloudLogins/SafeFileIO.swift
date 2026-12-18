import Darwin
import Foundation

/// Why a safe file read refused or failed to read a file.
public enum SafeFileReadError: Error, Equatable, Sendable {
    case notFound
    case symlinkRefused
    case notRegularFile
    case foreignOwner
    case tooLarge
    case ioFailure(Int32)
}

/// The bytes and modification date (whole seconds) read from one validated file descriptor.
public struct SafeFileContents: Equatable, Sendable {
    public let data: Data
    public let modified: Date

    public init(data: Data, modified: Date) {
        self.data = data
        self.modified = modified.wholeSeconds
    }
}

/// Default maximum size for state and CLI config files: 1 MiB.
public let defaultSafeFileMaxBytes = 1_048_576

/// Opens `url` once with `O_RDONLY | O_NONBLOCK` (plus `O_NOFOLLOW` when `followSymlinks` is
/// false), validates via `fstat` that it is a regular file owned by `expectedUID` and at most
/// `maxBytes` bytes, and reads directly from the validated file descriptor.
public func readSafeFile(
    at url: URL,
    followSymlinks: Bool,
    maxBytes: Int = defaultSafeFileMaxBytes,
    expectedUID: uid_t = getuid()
) throws(SafeFileReadError) -> SafeFileContents {
    var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
    if !followSymlinks {
        flags |= O_NOFOLLOW
    }
    let fd = open(url.path, flags)
    if fd < 0 {
        let code = errno
        switch code {
        case ENOENT, ENOTDIR: throw .notFound
        case ELOOP: throw .symlinkRefused
        default: throw .ioFailure(code)
        }
    }
    defer { close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0 else {
        throw .ioFailure(errno)
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
        throw .notRegularFile
    }
    guard st.st_uid == expectedUID else {
        throw .foreignOwner
    }
    guard st.st_size >= 0, Int64(st.st_size) <= Int64(maxBytes) else {
        throw .tooLarge
    }

    let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    var data = Data()
    data.reserveCapacity(Int(st.st_size))
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
        let count = buffer.withUnsafeMutableBytes { ptr -> ssize_t in
            read(fd, ptr.baseAddress, ptr.count)
        }
        if count < 0 {
            if errno == EINTR { continue }
            throw .ioFailure(errno)
        }
        if count == 0 { break }
        if data.count + count > maxBytes {
            throw .tooLarge
        }
        data.append(buffer, count: count)
    }
    return SafeFileContents(data: data, modified: modified)
}

/// Verifies with `stat` (following symlinks) that `url` is a regular file owned by `expectedUID`,
/// returning its modification date (whole seconds). Used before opening SQLite `credentials.db`.
public func statSafeRegularFile(
    at url: URL,
    expectedUID: uid_t = getuid()
) throws(SafeFileReadError) -> Date {
    var st = stat()
    guard stat(url.path, &st) == 0 else {
        let code = errno
        switch code {
        case ENOENT, ENOTDIR: throw .notFound
        default: throw .ioFailure(code)
        }
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
        throw .notRegularFile
    }
    guard st.st_uid == expectedUID else {
        throw .foreignOwner
    }
    return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)).wholeSeconds
}

/// Ensures `directory` exists with mode `0700`, refusing symlinks and foreign-owned directories.
public func ensurePrivateDirectory(at directory: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
    guard st.st_uid == getuid() else {
        throw POSIXError(.EACCES)
    }
    if fchmod(fd, 0o700) != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
}

/// Writes `data` atomically to `destination` via a uniquely named `0600` temp file
/// (`<tempPrefix>.<random>.tmp`, retrying on `EEXIST`) in the same directory, flushing it to
/// permanent storage (`F_FULLFSYNC`, with `fsync(2)` fallback when unsupported) before closing and
/// replacing `destination` with `rename(2)`.
public func writeAtomicPrivateFile(data: Data, to destination: URL, tempPrefix: String) throws {
    try writeAtomicPrivateFile(data: data, to: destination, tempPrefix: tempPrefix) { fd in
        try syncFileDescriptor(fd)
    }
}

func writeAtomicPrivateFile(
    data: Data,
    to destination: URL,
    tempPrefix: String,
    sync: (Int32) throws -> Void
) throws {
    let directory = destination.deletingLastPathComponent()
    try ensurePrivateDirectory(at: directory)

    let (fd, tempURL) = try createUniquePrivateFile(in: directory, prefix: tempPrefix, suffix: ".tmp")
    var fdOpen = true
    do {
        try writeAll(data, to: fd)
        try sync(fd)
        fdOpen = false
        if close(fd) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if rename(tempURL.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    } catch {
        if fdOpen { _ = close(fd) }
        _ = unlink(tempURL.path)
        throw error
    }
}

/// Flushes written file data to permanent storage via `F_FULLFSYNC`, falling back to `fsync(2)`
/// only when the filesystem reports `F_FULLFSYNC` unsupported (`ENOTSUP`, `EOPNOTSUPP`, `ENOTTY`,
/// `EINVAL`).
func syncFileDescriptor(
    _ fd: Int32,
    fullSync: (Int32) -> Int32 = { Darwin.fcntl($0, F_FULLFSYNC) },
    fallbackSync: (Int32) -> Int32 = { Darwin.fsync($0) }
) throws {
    while true {
        if fullSync(fd) != -1 {
            return
        }
        let code = errno
        if code == EINTR { continue }
        if code == ENOTSUP || code == EOPNOTSUPP || code == ENOTTY || code == EINVAL {
            break
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    while true {
        if fallbackSync(fd) == 0 {
            return
        }
        let code = errno
        if code == EINTR { continue }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

/// Creates a new uniquely named `0600` file in `directory` using
/// `open(..., O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0600)`, retrying on `EEXIST`.
func createUniquePrivateFile(
    in directory: URL,
    prefix: String,
    suffix: String,
    maxAttempts: Int = 64
) throws -> (fd: Int32, url: URL) {
    for _ in 0..<maxAttempts {
        let token = String(format: "%08x", UInt32.random(in: .min ... .max))
        let candidate = directory.appending(path: "\(prefix).\(token)\(suffix)", directoryHint: .notDirectory)
        let fd = open(candidate.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            return (fd, candidate)
        }
        if errno == EEXIST { continue }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    throw POSIXError(.EEXIST)
}

/// Removes stale `<prefix>.*.tmp` files from `directory` without following a symlink on `directory`
/// or touching another user's directory or other tools' files.
public func removeStaleTempFiles(in directory: URL, prefix: String) {
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_uid == getuid() else {
        _ = close(fd)
        return
    }
    guard let dir = fdopendir(fd) else {
        _ = close(fd)
        return
    }
    defer { closedir(dir) }
    let leading = "\(prefix)."
    let suffix = ".tmp"
    while let entry = readdir(dir) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                String(cString: $0)
            }
        }
        if name.count > leading.count + suffix.count, name.hasPrefix(leading), name.hasSuffix(suffix) {
            _ = unlinkat(dirfd(dir), name, 0)
        }
    }
}

/// Atomically moves `source` to a unique timestamped backup in `directory` via
/// `renamex_np(..., RENAME_EXCL)` (retrying on `EEXIST`), hardening permissions via `fchmod(0600)`
/// only when the moved entry is a regular file (never dereferencing symlinks or mutating
/// directories).
func setAsidePrivateFile(
    from source: URL,
    in directory: URL,
    stamp: String
) -> URL? {
    guard (try? ensurePrivateDirectory(at: directory)) != nil else { return nil }
    let prefix = "cloud-logins-\(stamp)"
    for _ in 0..<64 {
        let token = String(format: "%08x", UInt32.random(in: .min ... .max))
        let backup = directory.appending(path: "\(prefix).\(token).json.bak", directoryHint: .notDirectory)
        if renamex_np(source.path, backup.path, UInt32(RENAME_EXCL)) == 0 {
            let fd = open(backup.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd >= 0 {
                var st = stat()
                if fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    _ = fchmod(fd, 0o600)
                }
                _ = close(fd)
            }
            return backup
        }
        if errno == EEXIST { continue }
        return nil
    }
    return nil
}

private func writeAll(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
            let written = write(fd, base.advanced(by: offset), raw.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            offset += written
        }
    }
}
