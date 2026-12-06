import Foundation

public enum TimerState: Equatable, Sendable {
    case ok(remaining: TimeInterval)
    /// Within the notification lead time, and not yet expired.
    case expiring(remaining: TimeInterval)
    case expired
    /// No login time or no session length is known.
    case unknown
}

/// Why Set Timer refused a time. Each `message` is the copy the form shows.
public enum TimerError: Error, Equatable, Sendable {
    /// An Expires In of zero or less, or a Logged In At a session length or more ago.
    case wouldAlreadyBeExpired
    /// A Logged In At after now.
    case inFuture
    /// An Expires In longer than the session length.
    case longerThanSessionLength
    /// A session length longer than `maximumSessionLength`, or not a finite number.
    case sessionLengthTooLong
    /// A session length of zero or less, once rounded down to whole seconds.
    case sessionLengthNotPositive
    /// A session length more than zero but under a minute, once rounded down to whole seconds.
    case sessionLengthUnderAMinute

    public var message: String {
        switch self {
        case .wouldAlreadyBeExpired: "That login would already have expired"
        case .inFuture: "That time is in the future"
        case .longerThanSessionLength: "That's longer than the session length"
        case .sessionLengthTooLong: "A session length can be at most a year"
        case .sessionLengthNotPositive: "A session length must be more than zero"
        case .sessionLengthUnderAMinute: "A session length must be at least a minute"
        }
    }
}

/// The longest session length a login can have: a year.
public let maximumSessionLength: TimeInterval = 365 * 24 * 3600

/// The shortest session length a login can have: a minute, the smallest unit its text shows.
public let minimumSessionLength: TimeInterval = 60

/// `length` rounded down to whole seconds, as a login stores it.
public func checkedSessionLength(_ length: TimeInterval) throws(TimerError) -> TimeInterval {
    let length = length.rounded(.down)
    guard length.isFinite, length <= maximumSessionLength else { throw .sessionLengthTooLong }
    guard length > 0 else { throw .sessionLengthNotPositive }
    guard length >= minimumSessionLength else { throw .sessionLengthUnderAMinute }
    return length
}

/// What Set Timer was told, either way, with the session length it sets.
public enum TimerEntry: Equatable, Sendable {
    /// The login expires this long from now.
    case expiresIn(TimeInterval, sessionLength: TimeInterval)
    /// The login logged in at this time.
    case loggedInAt(Date, sessionLength: TimeInterval)
}

/// A login time and session length that Set Timer accepted, in whole seconds.
public struct TimerSetting: Equatable, Sendable {
    public let loginTime: Date
    public let sessionLength: TimeInterval

    public init(loginTime: Date, sessionLength: TimeInterval) {
        self.loginTime = loginTime
        self.sessionLength = sessionLength
    }

    public var expiry: Date { loginTime.addingTimeInterval(sessionLength) }
}

/// The login time and session length `entry` sets at `now`. Expires In becomes a login time through
/// the session length, so the time left is never stored as the length.
public func timerSetting(for entry: TimerEntry, now: Date) throws(TimerError) -> TimerSetting {
    switch entry {
    case .expiresIn(let expiresIn, let sessionLength):
        let expiresIn = expiresIn.rounded(.down)
        let length = try checkedSessionLength(sessionLength)
        guard expiresIn > 0 else { throw .wouldAlreadyBeExpired }
        guard expiresIn <= length else { throw .longerThanSessionLength }
        return TimerSetting(loginTime: now.addingTimeInterval(expiresIn - length).wholeSeconds, sessionLength: length)
    case .loggedInAt(let loggedInAt, let sessionLength):
        let loggedInAt = loggedInAt.wholeSeconds
        let length = try checkedSessionLength(sessionLength)
        guard loggedInAt <= now else { throw .inFuture }
        guard loggedInAt.addingTimeInterval(length) > now else { throw .wouldAlreadyBeExpired }
        return TimerSetting(loginTime: loggedInAt, sessionLength: length)
    }
}

/// The login time plus the session length, or `nil` when either is unknown.
public func expiry(of login: Login) -> Date? {
    guard let loginTime = login.loginTime, let sessionLength = login.sessionLength else { return nil }
    return loginTime.addingTimeInterval(sessionLength)
}

/// Whether the login was found invalid at or after its last login time.
public func isInvalidated(_ login: Login) -> Bool {
    guard let invalidatedAt = login.invalidatedAt else { return false }
    return (login.loginTime ?? .distantPast) <= invalidatedAt
}

/// Whether a login with no session length has been logged in to, and not invalidated since.
public func isLoggedInWithNoLength(_ login: Login) -> Bool {
    login.loginTime != nil && login.sessionLength == nil && !isInvalidated(login)
}

/// Whether an AWS SSO session, gcloud account, Azure tenant or custom login is logged in with no
/// session length, which shows as logged in. A Databricks login asks for its session length instead.
public func isLoggedInWithNoExpiry(_ login: Login) -> Bool {
    if case .databricksProfile = login.kind { return false }
    return isLoggedInWithNoLength(login)
}

/// Whether the login is invalidated because its AWS session, gcloud account or Azure tenant was
/// logged out, for "Logged out".
public func isLoggedOut(_ login: Login) -> Bool {
    guard isInvalidated(login) else { return false }
    switch login.invalidationReason {
    case .loggedOut: return true
    case .foundInvalid: return false
    case nil:
        if case .awsSSOSession = login.kind { return true }
        return false
    }
}

/// Whether a Databricks workspace, gcloud or Azure login's timer has run out while its last check
/// that answered, made at or after that expiry, found it valid.
public func isStillValid(_ login: Login, now: Date) -> Bool {
    switch login.kind {
    case .databricksProfile(_, accountLevel: false), .gcloudAccount, .azureTenant: break
    case .databricksProfile, .awsSSOSession, .custom: return false
    }
    guard !isInvalidated(login), let expiry = expiry(of: login), expiry <= now,
          let answer = login.lastLiveAnswer
    else { return false }
    return answer.result == .valid && answer.at >= expiry
}

/// Computed from absolute times only, so it is right after sleep or a clock change.
/// An invalidated login is `.expired` until a login newer than `invalidatedAt` is recorded.
public func timerState(for login: Login, now: Date, leadTime: TimeInterval) -> TimerState {
    if isInvalidated(login) { return .expired }
    guard let expiry = expiry(of: login) else { return .unknown }
    let remaining = expiry.timeIntervalSince(now)
    if remaining <= 0 { return .expired }
    return remaining <= leadTime ? .expiring(remaining: remaining) : .ok(remaining: remaining)
}

/// Whether the login is due: expiring or expired, and not still valid. An unknown timer isn't due.
public func isDue(_ login: Login, now: Date, leadTime: TimeInterval) -> Bool {
    switch timerState(for: login, now: now, leadTime: leadTime) {
    case .expiring: true
    case .expired: !isStillValid(login, now: now)
    case .ok, .unknown: false
    }
}

/// When an expired login stopped working: its expiry, or when it was invalidated if that came
/// first. `nil` for a login that has neither.
public func expiredAt(_ login: Login) -> Date? {
    let timerExpiry = expiry(of: login)
    guard isInvalidated(login), let invalidatedAt = login.invalidatedAt else { return timerExpiry }
    return min(timerExpiry ?? invalidatedAt, invalidatedAt)
}

/// The logins whose expiry notification is due at `now` and has not yet been sent for their
/// current `expiry(of:)`. Invalidated (logged-out or found-invalid) and still-valid logins are
/// excluded so logout/invalidation never triggers duplicate expiry notifications or a hot tick loop.
public func expiryNotificationsDue(_ logins: [Login], now: Date, leadTime: TimeInterval) -> [Login] {
    logins.filter { login in
        guard !isInvalidated(login),
              let targetExpiry = expiry(of: login),
              isDue(login, now: now, leadTime: leadTime)
        else { return false }
        return login.notifiedForExpiry != targetExpiry
    }
}
