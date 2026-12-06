import Foundation

/// Login times and session lengths are whole seconds, so one second past a minute's boundary is
/// the first whole second whose time left, rounded down, shows the next minute.
private let pastTheBoundary: TimeInterval = 1

/// Which times the user can see now, which decides how often the app must recompute.
/// Unlike standalone `PrinceClockIn`, `PrinceDevTools` does not run minute ticks while closed for
/// VoiceOver, since its shared status item reads the summary message without a minute countdown.
public enum ShownTimes: Sendable {
    /// Panel and Settings are closed.
    case none
    /// Panel or Settings is open: every tile's time and Set Timer's caption tick each minute.
    case all
}

/// When the app must next recompute, or `nil` when nothing changes until something happens:
/// - `now` while an expiry notification is due and unsent inside working hours;
/// - the next start of `workingHours` when one is due outside them;
/// - else the soonest notification time or expiry after `now`;
/// - with `.all`, also the next minute of every shown countdown / elapsed expiry and the clock.
public func nextTickDeadline(
    _ logins: [Login], now: Date, leadTime: TimeInterval, workingHours: WorkingHours, shown: ShownTimes,
    calendar: Calendar
) -> Date? {
    guard !logins.isEmpty else { return nil }
    var deadlines: [Date] = []
    if !expiryNotificationsDue(logins, now: now, leadTime: leadTime).isEmpty,
       let notifying = workingHours.nextNotifyingTime(onOrAfter: now, calendar: calendar) {
        if notifying <= now { return now }
        deadlines.append(notifying)
    }
    for login in logins {
        guard !isInvalidated(login), let expiry = expiry(of: login) else { continue }
        deadlines += [expiry.addingTimeInterval(-leadTime), expiry]
    }
    if case .all = shown {
        deadlines += logins.compactMap { nextMinuteOfShownTime($0, now: now, leadTime: leadTime) }
        if let minute = calendar.nextDate(after: now, matching: DateComponents(second: 0), matchingPolicy: .nextTime) {
            deadlines.append(minute)
        }
    }
    return deadlines.filter { $0 > now }.min()
}

private func nextMinuteOfShownTime(_ login: Login, now: Date, leadTime: TimeInterval) -> Date? {
    switch timerState(for: login, now: now, leadTime: leadTime) {
    case .ok(let remaining), .expiring(let remaining):
        return expiry(of: login).map { nextMinute(ofTimeLeft: remaining, until: $0) }
    case .expired:
        guard !isLoggedOut(login), !isStillValid(login, now: now), let expiredAt = expiredAt(login) else { return nil }
        return expiredAt.addingTimeInterval(60 * ((now.timeIntervalSince(expiredAt) / 60).rounded(.down) + 1))
    case .unknown:
        return nil
    }
}

private func nextMinute(ofTimeLeft remaining: TimeInterval, until expiry: Date) -> Date {
    expiry.addingTimeInterval(-60 * (remaining / 60).rounded(.down) + pastTheBoundary)
}
