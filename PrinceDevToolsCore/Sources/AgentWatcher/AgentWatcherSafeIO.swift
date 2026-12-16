import Darwin
import Foundation

public struct FileIdentity: Equatable, Hashable, Sendable {
    public let device: dev_t
    public let inode: ino_t

    public init(device: dev_t, inode: ino_t) {
        self.device = device
        self.inode = inode
    }
}

/// Safe local file helpers: refuses symlinks (`O_NOFOLLOW`), non-regular files, and oversized files.
public enum AgentWatcherSafeIO {
    public static let herdrMaxBytes = 4 * 1024 * 1024
    public static let claudeSessionMaxBytes = 1024 * 1024

    public static func readRegularFile(at url: URL, maxBytes: Int) -> Data? {
        guard url.isFileURL else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size >= 0, st.st_size <= off_t(maxBytes) else { return nil }

        let size = Int(st.st_size)
        if size == 0 { return Data() }

        var data = Data(count: size)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            while offset < size {
                let n = Darwin.read(fd, base.advanced(by: offset), size - offset)
                if n > 0 {
                    offset += n
                } else if n == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard ok else { return nil }
        if offset < size {
            data.removeSubrange(offset..<size)
        }
        return data
    }

    public static func fileIdentity(atPath path: String) -> FileIdentity? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
    }

    /// Expands a leading `~`, trims whitespace, resolves symlinks, and strips trailing slashes.
    public static func standardizePath(_ raw: String, homeDirectory: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded: String
        if trimmed == "~" {
            expanded = homeDirectory
        } else if trimmed.hasPrefix("~/") {
            expanded = homeDirectory + "/" + trimmed.dropFirst(2)
        } else {
            expanded = trimmed
        }
        let resolved = URL(fileURLWithPath: expanded)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        if resolved.count > 1, resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }
}
