import Darwin
import Foundation

/// Persists the latest non-empty session snapshot to Application Support with `0600` permissions.
/// Automatic snapshots never overwrite an existing non-empty snapshot when zero sessions are live.
public final class SessionSnapshotStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("PrinceDevTools", isDirectory: true)
            .appendingPathComponent("session-snapshot.json")
    }

    public func load() -> SessionSnapshot? {
        guard let data = SessionSafeIO.readRegularFile(at: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SessionSnapshot.self, from: data)
    }

    /// Saves `sessions` when non-empty; preserves the existing snapshot when `sessions` is empty so
    /// a post-reboot auto-snapshot never wipes the user's restore list.
    @discardableResult
    public func recordSnapshot(sessions: [SavedSession], now: Date = Date()) -> SessionSnapshot? {
        guard !sessions.isEmpty else {
            return load()
        }
        let snapshot = SessionSnapshot(savedAt: now, sessions: sessions)
        return save(snapshot) ? snapshot : load()
    }

    @discardableResult
    public func save(_ snapshot: SessionSnapshot) -> Bool {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return false }

        let tmpURL = dir.appendingPathComponent(".session-snapshot.\(UUID().uuidString).tmp")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let written: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let n = write(fd, base.advanced(by: offset), remaining)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
                remaining -= n
            }
            return true
        }
        _ = close(fd)
        guard written else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        if rename(tmpURL.path, fileURL.path) != 0 {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        return true
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
