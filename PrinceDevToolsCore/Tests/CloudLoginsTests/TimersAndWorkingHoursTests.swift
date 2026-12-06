import CloudLogins
import Foundation
import Testing

@Suite("Timers, working hours, and tick deadlines")
struct TimersAndWorkingHoursTests {
    @Test("checkedSessionLength enforces 1 min to 1 year")
    func sessionLengthBounds() throws {
        #expect(try checkedSessionLength(60) == 60)
        #expect(try checkedSessionLength(maximumSessionLength) == maximumSessionLength)
        #expect(throws: TimerError.sessionLengthNotPositive) { _ = try checkedSessionLength(0) }
        #expect(throws: TimerError.sessionLengthUnderAMinute) { _ = try checkedSessionLength(59) }
        #expect(throws: TimerError.sessionLengthTooLong) { _ = try checkedSessionLength(maximumSessionLength + 1) }
    }

    @Test("timerSetting converts expiresIn and loggedInAt accurately")
    func timerSettingConversion() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let s1 = try timerSetting(for: .expiresIn(3600, sessionLength: 8 * 3600), now: now)
        #expect(s1.loginTime == now.addingTimeInterval(-7 * 3600))
        #expect(s1.expiry == now.addingTimeInterval(3600))

        #expect(throws: TimerError.longerThanSessionLength) {
            _ = try timerSetting(for: .expiresIn(9 * 3600, sessionLength: 8 * 3600), now: now)
        }
        #expect(throws: TimerError.inFuture) {
            _ = try timerSetting(for: .loggedInAt(now.addingTimeInterval(60), sessionLength: 3600), now: now)
        }
    }

    @Test("isStillValid excludes expired Databricks/gcloud/Azure logins with valid post-expiry check from due")
    func stillValidHandling() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = t0.addingTimeInterval(3600)
        let now = expiry.addingTimeInterval(300)

        let dbWorkspace = Login(
            displayName: "dev",
            kind: .databricksProfile(name: "dev", accountLevel: false),
            sessionLength: 3600,
            loginTime: t0,
            lastLiveAnswer: LiveCheckRecord(at: expiry.addingTimeInterval(60), result: .valid)
        )
        #expect(isStillValid(dbWorkspace, now: now))
        #expect(!isDue(dbWorkspace, now: now, leadTime: 1800))

        let dbAccount = Login(
            displayName: "acct",
            kind: .databricksProfile(name: "acct", accountLevel: true),
            sessionLength: 3600,
            loginTime: t0,
            lastLiveAnswer: LiveCheckRecord(at: expiry.addingTimeInterval(60), result: .valid)
        )
        #expect(!isStillValid(dbAccount, now: now))
        #expect(isDue(dbAccount, now: now, leadTime: 1800))
    }

    @Test("WorkingHours handles midnight-spanning shifts and DST spring-forward")
    func workingHoursMidnightAndDST() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))

        // 22:00 to 06:00 Monday (weekday 2) -> allows Tuesday 03:00
        let overnight = WorkingHours(isOn: true, startMinute: 22 * 60, endMinute: 6 * 60, weekdays: [2])
        let tue3am = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3, minute: 0)))
        let tue7am = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 7, minute: 0)))
        #expect(overnight.allowsNotifying(at: tue3am, calendar: utc))
        #expect(!overnight.allowsNotifying(at: tue7am, calendar: utc))

        // Europe/Stockholm DST spring-forward: 2026-03-29 02:00 does not exist
        var sthlm = Calendar(identifier: .gregorian)
        sthlm.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let dstHours = WorkingHours(isOn: true, startMinute: 2 * 60 + 30, endMinute: 10 * 60, weekdays: [1, 2])
        let beforeDST = try #require(sthlm.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 1, minute: 0)))
        let next = try #require(dstHours.nextNotifyingTime(onOrAfter: beforeDST, calendar: sthlm))
        #expect(dstHours.allowsNotifying(at: next, calendar: sthlm))
    }

    @Test("nextTickDeadline returns nil for zero tracked logins and schedules notification start outside working hours")
    func tickDeadlineBehavior() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 7, minute: 0)))

        #expect(nextTickDeadline([], now: now, leadTime: 1800, workingHours: WorkingHours(), shown: .none, calendar: utc) == nil)

        let expiredLogin = Login(
            displayName: "prod",
            kind: .awsSSOSession(name: "prod"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-4000)
        )
        let hours = WorkingHours(isOn: true, startMinute: 9 * 60, endMinute: 17 * 60, weekdays: [2])
        let expected9am = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0)))
        let deadline = nextTickDeadline([expiredLogin], now: now, leadTime: 1800, workingHours: hours, shown: .none, calendar: utc)
        #expect(deadline == expected9am)

        // Expiring login at 07:10 still schedules its 07:10 expiry transition before 09:00
        let expiringLogin = Login(
            displayName: "staging",
            kind: .awsSSOSession(name: "staging"),
            sessionLength: 3600,
            loginTime: now.addingTimeInterval(-3000)
        )
        let expected0710 = now.addingTimeInterval(600)
        let expiringDeadline = nextTickDeadline([expiringLogin], now: now, leadTime: 1800, workingHours: hours, shown: .none, calendar: utc)
        #expect(expiringDeadline == expected0710)
    }

    @Test("expiryNotificationsDue excludes invalidated/logged-out and already-notified logins")
    func expiryNotificationsDueFiltering() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let exp = t0.addingTimeInterval(3600)
        let now = exp.addingTimeInterval(-600)

        let due = Login(displayName: "due", kind: .awsSSOSession(name: "due"), sessionLength: 3600, loginTime: t0)
        let alreadyNotified = Login(
            displayName: "notified", kind: .awsSSOSession(name: "notified"),
            sessionLength: 3600, loginTime: t0, notifiedForExpiry: exp
        )
        let loggedOutNoLength = Login(
            displayName: "out", kind: .awsSSOSession(name: "out"),
            sessionLength: nil, loginTime: t0, invalidatedAt: now, invalidationReason: .loggedOut
        )
        let loggedOutAfterNotified = Login(
            displayName: "out2", kind: .awsSSOSession(name: "out2"),
            sessionLength: 3600, loginTime: t0, invalidatedAt: now, invalidationReason: .loggedOut,
            notifiedForExpiry: exp
        )

        let result = expiryNotificationsDue(
            [due, alreadyNotified, loggedOutNoLength, loggedOutAfterNotified],
            now: now, leadTime: 1800
        )
        #expect(result.map(\.displayName) == ["due"])
    }
}
