import Foundation

public struct SessionsCard: Equatable, Sendable {
    public static let title = "Sessions"
    public static let symbolName = "rectangle.stack.badge.play"

    public let value: String
    public let detail: String?
    public let restorableCount: Int
    public let accessibilityLabel: String

    public init(value: String, detail: String?, restorableCount: Int, accessibilityLabel: String) {
        self.value = value
        self.detail = detail
        self.restorableCount = restorableCount
        self.accessibilityLabel = accessibilityLabel
    }
}

public enum SessionRestoreText {
    public static func status(
        for session: SavedSession,
        liveSessionIDs: Set<String>,
        directoryExists: (String) -> Bool
    ) -> SessionStatus {
        if liveSessionIDs.contains(session.id) {
            return .live
        }
        return directoryExists(session.launchDirectory) ? .restorable : .missingFolder
    }

    public static func card(
        snapshot: SessionSnapshot?,
        liveSessionIDs: Set<String>,
        directoryExists: (String) -> Bool,
        isRestoring: Bool,
        now: Date = Date()
    ) -> SessionsCard {
        guard let snapshot, !snapshot.sessions.isEmpty else {
            let liveCount = liveSessionIDs.count
            if liveCount > 0 {
                let value = "\(liveCount) live"
                return SessionsCard(
                    value: value,
                    detail: "Not snapshotted yet",
                    restorableCount: 0,
                    accessibilityLabel: "\(SessionsCard.title): \(value), not snapshotted yet")
            }
            return SessionsCard(
                value: "None saved",
                detail: nil,
                restorableCount: 0,
                accessibilityLabel: "\(SessionsCard.title): none saved")
        }

        let restorableCount = snapshot.sessions.filter {
            status(for: $0, liveSessionIDs: liveSessionIDs, directoryExists: directoryExists) == .restorable
        }.count
        let liveSavedCount = snapshot.sessions.filter { liveSessionIDs.contains($0.id) }.count

        if isRestoring {
            return SessionsCard(
                value: "Restoring…",
                detail: savedAgeText(snapshot.savedAt, now: now),
                restorableCount: 0,
                accessibilityLabel: "\(SessionsCard.title): restoring sessions")
        }

        if restorableCount > 0 {
            let value = "\(restorableCount) to restore"
            let detail = savedAgeText(snapshot.savedAt, now: now)
            return SessionsCard(
                value: value,
                detail: detail,
                restorableCount: restorableCount,
                accessibilityLabel: "\(SessionsCard.title): \(value), \(detail)")
        }

        let liveTotal = max(liveSavedCount, liveSessionIDs.count)
        let value = liveTotal > 0 ? "\(liveTotal) live" : "\(snapshot.sessions.count) saved"
        let detail = savedAgeText(snapshot.savedAt, now: now)
        return SessionsCard(
            value: value,
            detail: detail,
            restorableCount: 0,
            accessibilityLabel: "\(SessionsCard.title): \(value), \(detail)")
    }

    public static func savedAgeText(_ date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return "Saved just now"
        }
        let minutes = elapsed / 60
        if minutes < 60 {
            return "Saved \(minutes)m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "Saved \(hours)h ago"
        }
        let days = hours / 24
        return "Saved \(days)d ago"
    }

    public static func restoreButtonTitle(restorableCount: Int) -> String {
        restorableCount == 1 ? "Restore" : "Restore \(restorableCount)"
    }

    public static func terminalLocationLabel(for session: SavedSession) -> String {
        if let space = session.terminalSpaceName, !space.isEmpty {
            return "\(session.terminal.displayName) · \(space)"
        }
        return session.terminal.displayName
    }

    public static func summaryMessage(for summary: RestoreSummary) -> String {
        var parts: [String] = []
        if summary.restoredCount > 0 {
            parts.append("Restored \(summary.restoredCount)")
        }
        if summary.skippedLiveCount > 0 {
            parts.append("\(summary.skippedLiveCount) already running")
        }
        if !summary.failures.isEmpty {
            let first = summary.failures[0].message
            if summary.failures.count == 1 {
                parts.append("1 failed (\(first))")
            } else {
                parts.append("\(summary.failures.count) failed (\(first))")
            }
        }
        return parts.isEmpty ? "Nothing to restore" : parts.joined(separator: " · ")
    }
}
