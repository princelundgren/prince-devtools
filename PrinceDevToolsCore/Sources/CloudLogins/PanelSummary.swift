import Foundation

/// Tone of the main-panel Logins card, mapped by the app to `PanelTone`.
public enum LoginsCardTone: Equatable, Sendable {
    case notKnown
    case info
    case green
    case yellow
    case red
}

/// The main-panel Logins card's tone, strings, and VoiceOver label.
public struct LoginsCard: Equatable, Sendable {
    public static let title = "Logins"

    public let tone: LoginsCardTone
    public let value: String
    public let detail: String?
    /// `"Logins, <value>[, <detail>]"`.
    public let accessibilityLabel: String

    public init(tone: LoginsCardTone, value: String, detail: String?) {
        self.tone = tone
        self.value = value
        self.detail = detail
        self.accessibilityLabel = ([Self.title, value] + [detail].compactMap { $0 }).joined(separator: ", ")
    }
}

/// Tone of a Cloud Logins message in the main panel's `MessageArea`.
public enum CloudLoginsMessageTone: Equatable, Sendable {
    case yellow
    case red
}

/// One message contributed by Cloud Logins to the main panel's `MessageArea`.
public struct CloudLoginsMessage: Identifiable, Equatable, Sendable {
    public static let dueID = "cloud-logins-due"
    public static let saveFailedID = "cloud-logins-save-failed"
    public static let unreadableStateID = "cloud-logins-unreadable-state"

    public let id: String
    public let tone: CloudLoginsMessageTone
    public let text: String
    public let detail: String?
    /// Direct action button title (`"Log In"` or `"Log In to N Due"`), or `nil` when hidden.
    public let actionTitle: String?
    /// Due logins not currently running or queued, in tracked order, to enqueue when the action runs.
    public let actionLoginIDs: [UUID]

    public init(
        id: String,
        tone: CloudLoginsMessageTone,
        text: String,
        detail: String? = nil,
        actionTitle: String? = nil,
        actionLoginIDs: [UUID] = []
    ) {
        self.id = id
        self.tone = tone
        self.text = text
        self.detail = detail
        self.actionTitle = actionTitle
        self.actionLoginIDs = actionLoginIDs
    }
}

/// The title for a direct **Log In** / **Log In to N Due** button for `count` actionable due logins,
/// or `nil` when `count <= 0`.
public func dueActionTitle(for count: Int) -> String? {
    switch count {
    case ..<1: nil
    case 1: "Log In"
    default: "Log In to \(count) Due"
    }
}

/// Computes the main-panel **Logins** card from current logins, batch progress, active queue IDs,
/// and in-memory failures.
public func loginsCard(
    logins: [Login],
    isLoaded: Bool = true,
    now: Date,
    leadTime: TimeInterval,
    batch: BatchProgress?,
    runningID: UUID?,
    queuedIDs: [UUID],
    failures: [UUID: LoginFailure],
    locale: Locale
) -> LoginsCard {
    guard isLoaded else {
        return LoginsCard(tone: .notKnown, value: "Not known yet", detail: nil)
    }
    if let batch {
        let activeIDs = activeBatchIDs(runningID: runningID, queuedIDs: queuedIDs)
        let idleLogins = logins.filter { !activeIDs.contains($0.id) }
        let tone = batchCardTone(idleLogins: idleLogins, now: now, leadTime: leadTime, failures: failures)
        return LoginsCard(tone: tone, value: "Logging in…", detail: batchProgressText(batch))
    }
    guard !logins.isEmpty else {
        return LoginsCard(tone: .info, value: "None tracked", detail: "Click to set up")
    }

    var expired: [Login] = []
    var expiring: [(login: Login, remaining: TimeInterval)] = []
    var failed: [Login] = []
    var activeCount = 0
    var soonestOKRemaining: TimeInterval?

    for login in logins {
        if failures[login.id] != nil {
            failed.append(login)
        }
        if isStillValid(login, now: now) || isLoggedInWithNoExpiry(login) {
            activeCount += 1
            continue
        }
        switch timerState(for: login, now: now, leadTime: leadTime) {
        case .expired:
            expired.append(login)
        case .expiring(let remaining):
            expiring.append((login, remaining))
        case .ok(let remaining):
            activeCount += 1
            if let current = soonestOKRemaining {
                soonestOKRemaining = min(current, remaining)
            } else {
                soonestOKRemaining = remaining
            }
        case .unknown:
            break
        }
    }

    if !expired.isEmpty {
        var detailParts: [String] = []
        if expired.count == 1 {
            detailParts.append(expired[0].displayName)
        }
        if !expiring.isEmpty {
            detailParts.append("\(expiring.count) expiring")
        }
        let detail = detailParts.isEmpty ? nil : detailParts.joined(separator: ", ")
        return LoginsCard(tone: .red, value: "\(expired.count) expired", detail: detail)
    }

    if !failed.isEmpty {
        var detailParts: [String] = []
        if failed.count == 1 {
            detailParts.append(failed[0].displayName)
        }
        let otherExpiringCount = expiring.count { failures[$0.login.id] == nil }
        if otherExpiringCount > 0 {
            detailParts.append("\(otherExpiringCount) expiring")
        }
        let detail = detailParts.isEmpty ? nil : detailParts.joined(separator: ", ")
        return LoginsCard(tone: .red, value: "\(failed.count) failed", detail: detail)
    }

    if !expiring.isEmpty {
        let soonest = expiring.min { $0.remaining < $1.remaining }!
        let detail = "\(soonest.login.displayName) in \(timeLeftText(soonest.remaining, locale: locale))"
        return LoginsCard(tone: .yellow, value: "\(expiring.count) expiring", detail: detail)
    }

    if activeCount > 0 {
        let detail = soonestOKRemaining.map { "Next in \(timeLeftText($0, locale: locale))" }
        return LoginsCard(tone: .green, value: "\(activeCount) active", detail: detail)
    }

    return LoginsCard(tone: .info, value: "No timers", detail: "\(logins.count) tracked")
}

/// Computes the messages Cloud Logins contributes to the Logins card and menu bar attention icon:
/// 1. One due summary message when ≥1 login is due (expiring, expired or logged out), carrying a
///    direct **Log In** / **Log In to N Due** action for due logins not currently running or queued.
/// 2. A red `"Couldn't read cloud logins"` message when `cloud-logins.json` was unreadable and
///    couldn't be set aside, so changes aren't saved in this session.
/// 3. A red `"Couldn't save cloud logins"` message when saving `cloud-logins.json` failed.
public func cloudLoginsMessages(
    logins: [Login],
    now: Date,
    leadTime: TimeInterval,
    runningID: UUID?,
    queuedIDs: [UUID],
    saveFailure: String?,
    loadNotice: LoadNotice? = nil,
    locale: Locale
) -> [CloudLoginsMessage] {
    var messages: [CloudLoginsMessage] = []
    let activeIDs = activeBatchIDs(runningID: runningID, queuedIDs: queuedIDs)

    var expiredCount = 0
    var expiringCount = 0
    var dueLogins: [Login] = []
    var singleExpiringRemaining: TimeInterval?

    for login in logins {
        guard isDue(login, now: now, leadTime: leadTime) else { continue }
        dueLogins.append(login)
        switch timerState(for: login, now: now, leadTime: leadTime) {
        case .expired:
            expiredCount += 1
        case .expiring(let remaining):
            expiringCount += 1
            singleExpiringRemaining = remaining
        case .ok, .unknown:
            break
        }
    }

    if !dueLogins.isEmpty {
        let tone: CloudLoginsMessageTone = expiredCount > 0 ? .red : .yellow
        let text: String
        if dueLogins.count == 1 {
            let login = dueLogins[0]
            if expiredCount == 1 {
                text = isLoggedOut(login) ? "\(login.displayName) logged out" : "\(login.displayName) expired"
            } else {
                let remaining = singleExpiringRemaining ?? 0
                text = "\(login.displayName) expiring in \(timeLeftText(remaining, locale: locale))"
            }
        } else if expiredCount > 0, expiringCount > 0 {
            text = "\(expiredCount) expired, \(expiringCount) expiring"
        } else if expiredCount > 0 {
            text = "\(expiredCount) cloud logins expired"
        } else {
            text = "\(expiringCount) cloud logins expiring"
        }
        let actionableIDs = dueLogins.filter { !activeIDs.contains($0.id) }.map(\.id)
        messages.append(
            CloudLoginsMessage(
                id: CloudLoginsMessage.dueID,
                tone: tone,
                text: text,
                detail: nil,
                actionTitle: dueActionTitle(for: actionableIDs.count),
                actionLoginIDs: actionableIDs))
    }

    if case .notSetAside = loadNotice {
        messages.append(
            CloudLoginsMessage(
                id: CloudLoginsMessage.unreadableStateID,
                tone: .red,
                text: "Couldn't read cloud logins",
                detail: "Couldn't set the file aside; changes won't be saved in this session."))
    }

    if saveFailure != nil {
        messages.append(
            CloudLoginsMessage(
                id: CloudLoginsMessage.saveFailedID,
                tone: .red,
                text: "Couldn't save cloud logins",
                detail: "Changes will be lost when PrinceDevTools quits."))
    }

    return messages
}

private func activeBatchIDs(runningID: UUID?, queuedIDs: [UUID]) -> Set<UUID> {
    var ids = Set(queuedIDs)
    if let runningID { ids.insert(runningID) }
    return ids
}

private func batchCardTone(
    idleLogins: [Login],
    now: Date,
    leadTime: TimeInterval,
    failures: [UUID: LoginFailure]
) -> LoginsCardTone {
    var hasExpiring = false
    for login in idleLogins {
        if failures[login.id] != nil { return .red }
        if isStillValid(login, now: now) || isLoggedInWithNoExpiry(login) { continue }
        switch timerState(for: login, now: now, leadTime: leadTime) {
        case .expired: return .red
        case .expiring: hasExpiring = true
        case .ok, .unknown: break
        }
    }
    return hasExpiring ? .yellow : .info
}
