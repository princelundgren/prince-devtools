import Foundation

/// Summary rendered on the main panel's AI Usage `ToolRowView`.
public struct AIUsageCard: Equatable, Sendable {
    public static let title = "AI Usage"
    public static let symbolName = "sparkles"

    public let tone: AIUsageTone
    public let value: String
    public let detail: String?
    public let accessibilityLabel: String

    public init(tone: AIUsageTone, value: String, detail: String?, accessibilityLabel: String) {
        self.tone = tone
        self.value = value
        self.detail = detail
        self.accessibilityLabel = accessibilityLabel
    }
}

/// An attention message raised in the main panel's `MessageArea` and menu bar icon when an
/// enabled account's usage crosses warning or critical thresholds.
public struct AIUsageMessage: Equatable, Sendable, Identifiable {
    public let id: String
    public let tone: AIUsageTone
    public let text: String
    public let detail: String?

    public init(id: String, tone: AIUsageTone, text: String, detail: String?) {
        self.id = id
        self.tone = tone
        self.text = text
        self.detail = detail
    }
}

/// Pure formatting and threshold evaluation for `AIUsage`.
public enum AIUsageText {
    public static func card(
        statuses: [AIAccountStatus],
        settings: AIUsageSettings,
        isRefreshing: Bool
    ) -> AIUsageCard {
        let enabled = statuses.filter(\.config.isEnabled)
        guard !enabled.isEmpty else {
            return AIUsageCard(
                tone: .info,
                value: "Off",
                detail: nil,
                accessibilityLabel: "AI Usage, all accounts disabled")
        }

        let snapshots = enabled.compactMap(\.lastSnapshot)
        if let peak = highestSnapshotWindow(in: snapshots) {
            let pct = Int(peak.window.usedPercent.rounded())
            let tone = settings.tone(for: peak.window.usedPercent)
            let value = "\(pct) % max"
            let detail: String
            if tone == .red || tone == .yellow {
                let prefix = peak.snapshot.provider.shortName
                detail = peak.window.label.hasPrefix(prefix)
                    ? peak.window.label
                    : "\(prefix) · \(peak.window.label)"
            } else {
                detail = snapshots.count == 1 ? peak.snapshot.provider.shortName : "\(snapshots.count) active"
            }
            return AIUsageCard(
                tone: tone,
                value: value,
                detail: detail,
                accessibilityLabel: "AI Usage, \(value), \(detail)")
        }

        if isRefreshing || enabled.contains(where: { $0.state == .loading || $0.state == .idle }) {
            return AIUsageCard(
                tone: .notKnown,
                value: "Checking…",
                detail: nil,
                accessibilityLabel: "AI Usage, checking")
        }

        if enabled.contains(where: { $0.state == .needsKeychainAccess }) {
            return AIUsageCard(
                tone: .info,
                value: "Unlock",
                detail: nil,
                accessibilityLabel: "AI Usage, Keychain access needed")
        }

        if enabled.contains(where: { if case .needsSignIn = $0.state { true } else { false } }) {
            return AIUsageCard(
                tone: .yellow,
                value: "Sign in",
                detail: nil,
                accessibilityLabel: "AI Usage, sign in required")
        }

        if enabled.allSatisfy({ $0.state == .notConfigured }) {
            return AIUsageCard(
                tone: .info,
                value: "Not set up",
                detail: nil,
                accessibilityLabel: "AI Usage, no accounts configured")
        }

        return AIUsageCard(
            tone: .notKnown,
            value: "Unavailable",
            detail: nil,
            accessibilityLabel: "AI Usage, unavailable")
    }

    public static func messages(
        statuses: [AIAccountStatus],
        settings: AIUsageSettings,
        now: Date = Date()
    ) -> [AIUsageMessage] {
        var result: [AIUsageMessage] = []
        for status in statuses where status.config.isEnabled {
            guard let snapshot = status.lastSnapshot, let peak = snapshot.peakWindow else { continue }
            let tone = settings.tone(for: peak.usedPercent)
            guard tone == .yellow || tone == .red else { continue }
            let pct = Int(peak.usedPercent.rounded())
            let accountTitle = displayTitle(for: status.config)
            let text = "\(accountTitle) (\(peak.label)) is at \(pct) %"
            let detail = peak.resetsAt.flatMap { resetCountdown(until: $0, now: now) }
            result.append(AIUsageMessage(
                id: "aiUsage.\(status.id.uuidString)",
                tone: tone,
                text: text,
                detail: detail))
        }
        return result
    }

    public static func displayTitle(for account: AIAccountConfig) -> String {
        let trimmed = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty
            || trimmed.caseInsensitiveCompare("Default") == .orderedSame
            || trimmed.caseInsensitiveCompare(account.provider.shortName) == .orderedSame
            || trimmed.caseInsensitiveCompare(account.provider.displayName) == .orderedSame
        {
            return account.provider.displayName
        }
        return "\(account.provider.shortName) · \(trimmed)"
    }

    public static func resetCountdown(until resetDate: Date, now: Date = Date()) -> String? {
        formatCountdown(until: resetDate, now: now, prefix: "Resets in", soon: "Resets soon")
    }

    public static func retryCountdown(until retryDate: Date, now: Date = Date()) -> String? {
        formatCountdown(until: retryDate, now: now, prefix: "Retry in", soon: "Retrying soon")
    }

    private static func formatCountdown(until targetDate: Date, now: Date, prefix: String, soon: String) -> String? {
        let interval = targetDate.timeIntervalSince(now)
        guard interval.isFinite else { return nil }
        guard interval > 0 else { return soon }
        let minutesDouble = ceil(interval / 60)
        guard minutesDouble < Double(Int.max) else { return nil }
        let totalMinutes = Int(minutesDouble)
        if totalMinutes < 60 {
            return "\(prefix) \(totalMinutes)m"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours < 24 {
            return minutes == 0 ? "\(prefix) \(hours)h" : "\(prefix) \(hours)h \(minutes)m"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours == 0 ? "\(prefix) \(days)d" : "\(prefix) \(days)d \(remHours)h"
    }

    private static func highestSnapshotWindow(
        in snapshots: [AIUsageSnapshot]
    ) -> (snapshot: AIUsageSnapshot, window: AIUsageWindow)? {
        var best: (snapshot: AIUsageSnapshot, window: AIUsageWindow)?
        for snapshot in snapshots {
            guard let peak = snapshot.peakWindow else { continue }
            if best == nil || peak.usedPercent > best!.window.usedPercent {
                best = (snapshot, peak)
            }
        }
        return best
    }
}
