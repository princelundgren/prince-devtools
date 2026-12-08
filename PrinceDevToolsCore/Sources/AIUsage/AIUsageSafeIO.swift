import Darwin
import Foundation

/// Safe, bounded file-reading helpers for local credential and SQLite files:
/// rejects FIFOs/devices, foreign-owned files, control characters in paths, and oversized payloads.
enum AIUsageSafeIO {
    static let maxCredentialBytes = 1_048_576 // 1 MiB

    /// Validates a user-supplied custom path: rejects control characters, expands `~`, requires an
    /// absolute path, and normalizes trailing slashes.
    static func normalizedAbsolutePath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    /// Rejects empty strings or tokens containing control characters / newlines before they enter
    /// HTTP headers.
    static func sanitizeHeaderToken(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return trimmed
    }

    /// Verifies that `url` resolves to a regular file owned by the current user.
    static func isSafeRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == getuid()
    }

    /// Opens `url` non-blocking, verifies `S_IFREG`, current-user ownership, and `st_size <= maxBytes`,
    /// then reads up to `maxBytes` bytes.
    static func readRegularFile(at url: URL, maxBytes: Int = maxCredentialBytes) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes)
        else { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { return data }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if data.count + n > maxBytes { return nil }
            data.append(buffer, count: n)
        }
        return nil
    }
}
