import Darwin
import Foundation

/// Persists the latest non-empty session snapshot to Application Support with `0600` permissions.
/// Automatic snapshots preserve the saved list when zero sessions are live, and merge live
/// sessions across a macOS reboot (`kern.bootsessionuuid`) until all prior-boot sessions have
/// been seen live or the user explicitly replaces or clears the snapshot.
public final class SessionSnapshotStore: Sendable {
    public let fileURL: URL
    public let bootID: String?

    public init(fileURL: URL, bootID: String? = SessionSnapshotStore.currentBootSessionID()) {
        self.fileURL = fileURL
        self.bootID = bootID
    }

    /// Reads the kernel's `kern.bootsessionuuid`, which changes on every reboot, without spawning a
    /// subprocess. Returns `nil` when the sysctl cannot be read or is not a valid UUID.
    public static func currentBootSessionID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        let raw = String(decoding: buffer.prefix(size).prefix { byte in byte != 0 }, as: UTF8.self)
        return UUID(uuidString: raw)?.uuidString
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

    /// Records an automatic snapshot of `sessions`. Preserves the existing snapshot when `sessions`
    /// is empty; across a reboot (or while prior-boot sessions remain unrestored), merges live
    /// sessions with unrestored prior-boot sessions keyed by `SavedSession.id` so partial
    /// post-reboot activity never drops the rest of the restore list.
    @discardableResult
    public func recordSnapshot(
        sessions: [SavedSession],
        seenLiveIDs: Set<String> = [],
        now: Date = Date()
    ) -> SessionSnapshot? {
        let existing = load()
        guard !sessions.isEmpty else {
            return existing
        }

        let priorPendingIDs: Set<String>
        if let existing {
            if existing.bootID != bootID {
                priorPendingIDs = Set(existing.sessions.map(\.id))
            } else {
                priorPendingIDs = Set(existing.pendingPriorBootIDs ?? [])
            }
        } else {
            priorPendingIDs = []
        }

        let mergedSessions: [SavedSession]
        let remainingPendingIDs: [String]?
        if let existing, !priorPendingIDs.isEmpty {
            (mergedSessions, remainingPendingIDs) = Self.merge(
                liveSessions: sessions,
                into: existing,
                priorPendingIDs: priorPendingIDs,
                seenLiveIDs: seenLiveIDs)
        } else {
            mergedSessions = sessions
            remainingPendingIDs = nil
        }

        let snapshot = SessionSnapshot(
            savedAt: now,
            sessions: mergedSessions,
            bootID: bootID,
            pendingPriorBootIDs: remainingPendingIDs)
        return save(snapshot) ? snapshot : existing
    }

    private static func merge(
        liveSessions: [SavedSession],
        into existing: SessionSnapshot,
        priorPendingIDs: Set<String>,
        seenLiveIDs: Set<String>
    ) -> (sessions: [SavedSession], remainingPendingIDs: [String]?) {
        var liveByID: [String: SavedSession] = [:]
        liveByID.reserveCapacity(liveSessions.count)
        for session in liveSessions where liveByID[session.id] == nil {
            liveByID[session.id] = session
        }

        var merged: [SavedSession] = []
        merged.reserveCapacity(existing.sessions.count + liveSessions.count)
        var emittedIDs: Set<String> = []
        var remainingPending: [String] = []

        for old in existing.sessions where !emittedIDs.contains(old.id) {
            if let fresh = liveByID[old.id] {
                merged.append(fresh)
                emittedIDs.insert(old.id)
            } else if priorPendingIDs.contains(old.id), !seenLiveIDs.contains(old.id) {
                merged.append(old)
                emittedIDs.insert(old.id)
                remainingPending.append(old.id)
            }
        }

        for live in liveSessions where !emittedIDs.contains(live.id) {
            merged.append(live)
            emittedIDs.insert(live.id)
        }

        return (merged, remainingPending.isEmpty ? nil : remainingPending)
    }

    /// Explicitly replaces the saved snapshot with `sessions` for the current boot, clearing any
    /// pending prior-boot merge state. Returns `nil` without modifying disk when `sessions` is empty
    /// or the write fails.
    @discardableResult
    public func replaceSnapshot(sessions: [SavedSession], now: Date = Date()) -> SessionSnapshot? {
        guard !sessions.isEmpty else { return nil }
        let snapshot = SessionSnapshot(
            savedAt: now,
            sessions: sessions,
            bootID: bootID,
            pendingPriorBootIDs: nil)
        return save(snapshot) ? snapshot : nil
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
