import XCTest
@testable import KeepAwake

final class KeepAwakeTextTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()
    private let english = Locale(identifier: "en_US")

    private func date(
        year: Int, month: Int, day: Int, hour: Int, minute: Int = 0, second: Int = 0, calendar: Calendar? = nil
    ) -> Date {
        let cal = calendar ?? self.calendar
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func formattedTime(_ date: Date, calendar: Calendar? = nil) -> String {
        let cal = calendar ?? self.calendar
        return date.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: english, calendar: cal, timeZone: cal.timeZone))
    }

    private func weekdayController(
        start: TimeOfDay = TimeOfDay(hour: 9, minute: 0),
        end: TimeOfDay = TimeOfDay(hour: 18, minute: 0)
    ) -> Controller {
        let window = ScheduleWindow(start: start, end: end, weekdays: [2, 3, 4, 5, 6], mode: .automatic)
        return Controller(state: ControllerState(), preferences: Preferences(schedule: window), helper: .enabled)
    }

    func testOffCardIsNeutralWithNoAlert() {
        let controller = Controller(state: ControllerState(), preferences: Preferences(), helper: .notRegistered)
        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: Date(timeIntervalSince1970: 0), calendar: calendar)

        XCTAssertEqual(card.value, "Off")
        XCTAssertEqual(card.tone, .info)
        XCTAssertNil(card.detail)
        XCTAssertNil(KeepAwakeText.alert(controller: controller, changeFailed: false))
    }

    func testProtectedAwakeCardIsGreenWithNoAlert() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = ControllerState(flagOn: true, guarded: true, origin: .manualWithTimer, timerEnd: now.addingTimeInterval(3660))
        let controller = Controller(state: state, preferences: Preferences(), helper: .enabled)

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar)

        XCTAssertEqual(card.value, "On")
        XCTAssertEqual(card.tone, .green)
        XCTAssertEqual(card.detail, "Off in 1:01")
        XCTAssertNil(KeepAwakeText.alert(controller: controller, changeFailed: false))
    }

    func testUnguardedAwakeCardIsYellowAndRaisesApprovalAlert() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = ControllerState(flagOn: true, guarded: false, origin: .adopted)
        let controller = Controller(state: state, preferences: Preferences(), helper: .requiresApproval)

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar)

        XCTAssertEqual(card.value, "On")
        XCTAssertEqual(card.tone, .yellow)
        XCTAssertEqual(card.detail, "Approve in Login Items")
        XCTAssertEqual(KeepAwakeText.alert(controller: controller, changeFailed: false), .approveHelper(isOn: true))
    }

    func testChangeFailureTurnsCardRedAndRaisesAlert() {
        let controller = Controller(state: ControllerState(), preferences: Preferences(), helper: .enabled)
        let card = KeepAwakeText.card(controller: controller, changeFailed: true, now: Date(timeIntervalSince1970: 0), calendar: calendar)

        XCTAssertEqual(card.tone, .red)
        XCTAssertEqual(card.detail, "Couldn't change sleep")
        XCTAssertEqual(KeepAwakeText.alert(controller: controller, changeFailed: true), .changeFailed)
    }

    func testCountdownFormatsHoursAndSubHourMinutes() {
        XCTAssertEqual(KeepAwakeText.formatCountdown(remaining: 5_400), "1:30")
        XCTAssertEqual(KeepAwakeText.formatCountdown(remaining: 95), "1:35")
        XCTAssertEqual(KeepAwakeText.formatCountdown(remaining: 0), "0:00")
    }

    func testSleepFlagConfirmRetriesUntilExpectedMatches() {
        var reads: [Bool?] = [false, false, true]
        var sleeps = 0
        let confirmed = SleepFlagReader.confirm(
            expected: true,
            maxAttempts: 5,
            pollInterval: 0.001,
            read: { reads.isEmpty ? true : reads.removeFirst() },
            sleep: { _ in sleeps += 1 })

        XCTAssertTrue(confirmed)
        XCTAssertEqual(sleeps, 2)
    }

    func testSleepFlagConfirmReturnsFalseWhenExhausted() {
        var sleeps = 0
        let confirmed = SleepFlagReader.confirm(
            expected: true,
            maxAttempts: 3,
            pollInterval: 0.001,
            read: { false },
            sleep: { _ in sleeps += 1 })

        XCTAssertFalse(confirmed)
        XCTAssertEqual(sleeps, 2)
    }

    func testHelperInterruptedWhileKeepAwakeInFlightDoesNotQueueReguard() {
        var controller = Controller(state: ControllerState(), preferences: Preferences(), helper: .enabled)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let tapCommands = controller.handle(.tapped(Readings(power: nil, lowPowerMode: false)), now: now, calendar: calendar)
        XCTAssertTrue(tapCommands.contains(.keepAwake))

        // Interruption arrives before the in-flight keepAwake call's error reply.
        let interruptCommands = controller.handle(.helperInterrupted, now: now, calendar: calendar)
        XCTAssertFalse(interruptCommands.contains(.reguard))
    }

    func testUnguardedAwakeWithUnregisteredHelperRaisesRegisterHelperAlert() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = ControllerState(flagOn: true, guarded: false, origin: .adopted)
        let controller = Controller(state: state, preferences: Preferences(), helper: .notRegistered)

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar)
        XCTAssertEqual(card.detail, "Helper not registered")
        XCTAssertEqual(KeepAwakeText.alert(controller: controller, changeFailed: false), .registerHelper)
    }

    func testNotifyOnlyScheduleDoesNotShowAutoOnCopy() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = ScheduleWindow(
            start: TimeOfDay(hour: 9, minute: 0),
            end: TimeOfDay(hour: 18, minute: 0),
            weekdays: [1, 2, 3, 4, 5, 6, 7],
            mode: .notify)
        let controller = Controller(state: ControllerState(), preferences: Preferences(schedule: window), helper: .enabled)

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar)
        XCTAssertNil(card.detail)
        XCTAssertEqual(KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: now, calendar: calendar), "Off")
    }

    func testAutomaticScheduleStartTodayOmitsWeekday() {
        let controller = weekdayController()
        let now = date(year: 2026, month: 12, day: 18, hour: 8)
        let expectedTime = formattedTime(date(year: 2026, month: 12, day: 18, hour: 9))

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)
        let status = KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)

        XCTAssertEqual(card.detail, "On at \(expectedTime)")
        XCTAssertEqual(status, "Auto-on at \(expectedTime)")
    }

    func testAutomaticScheduleStartTomorrowWithinOneDayOmitsWeekday() {
        let controller = weekdayController()
        let now = date(year: 2026, month: 12, day: 21, hour: 19)
        let expectedTime = formattedTime(date(year: 2026, month: 12, day: 22, hour: 9))

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)
        let status = KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)

        XCTAssertEqual(card.detail, "On at \(expectedTime)")
        XCTAssertEqual(status, "Auto-on at \(expectedTime)")
    }

    func testAutomaticScheduleStartOnFridayEveningIncludesMondayWeekday() {
        let controller = weekdayController()
        let now = date(year: 2026, month: 12, day: 18, hour: 19)
        let expectedTime = formattedTime(date(year: 2026, month: 12, day: 21, hour: 9))

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)
        let status = KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)

        XCTAssertEqual(card.detail, "On Mon at \(expectedTime)")
        XCTAssertEqual(status, "Auto-on Mon at \(expectedTime)")
    }

    func testAutomaticScheduleStartTomorrowMoreThanOneDayAwayIncludesWeekday() {
        let controller = weekdayController()
        let now = date(year: 2026, month: 12, day: 20, hour: 8)
        let expectedTime = formattedTime(date(year: 2026, month: 12, day: 21, hour: 9))

        let card = KeepAwakeText.card(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)
        let status = KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: now, calendar: calendar, locale: english)

        XCTAssertEqual(card.detail, "On Mon at \(expectedTime)")
        XCTAssertEqual(status, "Auto-on Mon at \(expectedTime)")
    }

    func testAutomaticScheduleStartAtExactOneDayBoundarySwitchesWeekday() {
        let controller = weekdayController()
        let expectedTime = formattedTime(date(year: 2026, month: 12, day: 21, hour: 9))

        let exactOneDayBefore = date(year: 2026, month: 12, day: 20, hour: 9, minute: 0)
        XCTAssertEqual(
            KeepAwakeText.card(controller: controller, changeFailed: false, now: exactOneDayBefore, calendar: calendar, locale: english).detail,
            "On Mon at \(expectedTime)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: exactOneDayBefore, calendar: calendar, locale: english),
            "Auto-on Mon at \(expectedTime)")

        let sameMinuteWithSeconds = date(year: 2026, month: 12, day: 20, hour: 9, minute: 0, second: 30)
        XCTAssertEqual(
            KeepAwakeText.card(controller: controller, changeFailed: false, now: sameMinuteWithSeconds, calendar: calendar, locale: english).detail,
            "On Mon at \(expectedTime)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: sameMinuteWithSeconds, calendar: calendar, locale: english),
            "Auto-on Mon at \(expectedTime)")

        let justUnderOneDayBefore = date(year: 2026, month: 12, day: 20, hour: 9, minute: 1)
        XCTAssertEqual(
            KeepAwakeText.card(controller: controller, changeFailed: false, now: justUnderOneDayBefore, calendar: calendar, locale: english).detail,
            "On at \(expectedTime)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: justUnderOneDayBefore, calendar: calendar, locale: english),
            "Auto-on at \(expectedTime)")
    }

    func testAutomaticScheduleWeekdayUsesCalendarTimeZone() {
        var utcMinus11 = Calendar(identifier: .gregorian)
        utcMinus11.timeZone = TimeZone(secondsFromGMT: -11 * 3600)!
        let lateController = weekdayController(start: TimeOfDay(hour: 21, minute: 0), end: TimeOfDay(hour: 23, minute: 0))
        let lateNow = date(year: 2026, month: 12, day: 18, hour: 23, minute: 30, calendar: utcMinus11)
        let lateExpected = formattedTime(date(year: 2026, month: 12, day: 21, hour: 21, calendar: utcMinus11), calendar: utcMinus11)

        XCTAssertEqual(
            KeepAwakeText.card(controller: lateController, changeFailed: false, now: lateNow, calendar: utcMinus11, locale: english).detail,
            "On Mon at \(lateExpected)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: lateController, changeFailed: false, now: lateNow, calendar: utcMinus11, locale: english),
            "Auto-on Mon at \(lateExpected)")

        var utcPlus12 = Calendar(identifier: .gregorian)
        utcPlus12.timeZone = TimeZone(secondsFromGMT: 12 * 3600)!
        let earlyController = weekdayController(start: TimeOfDay(hour: 1, minute: 0), end: TimeOfDay(hour: 3, minute: 0))
        let earlyNow = date(year: 2026, month: 12, day: 18, hour: 3, minute: 30, calendar: utcPlus12)
        let earlyExpected = formattedTime(date(year: 2026, month: 12, day: 21, hour: 1, calendar: utcPlus12), calendar: utcPlus12)

        XCTAssertEqual(
            KeepAwakeText.card(controller: earlyController, changeFailed: false, now: earlyNow, calendar: utcPlus12, locale: english).detail,
            "On Mon at \(earlyExpected)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: earlyController, changeFailed: false, now: earlyNow, calendar: utcPlus12, locale: english),
            "Auto-on Mon at \(earlyExpected)")
    }

    func testAutomaticScheduleOneDayBoundaryUsesCalendarDayAcrossDST() {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        let sundayWindow = ScheduleWindow(
            start: TimeOfDay(hour: 9, minute: 0),
            end: TimeOfDay(hour: 18, minute: 0),
            weekdays: [1],
            mode: .automatic)
        let controller = Controller(
            state: ControllerState(),
            preferences: Preferences(schedule: sundayWindow),
            helper: .enabled)

        let springNow = date(year: 2026, month: 3, day: 7, hour: 8, minute: 30, calendar: newYork)
        let springExpected = formattedTime(date(year: 2026, month: 3, day: 8, hour: 9, calendar: newYork), calendar: newYork)
        XCTAssertEqual(
            KeepAwakeText.card(controller: controller, changeFailed: false, now: springNow, calendar: newYork, locale: english).detail,
            "On Sun at \(springExpected)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: springNow, calendar: newYork, locale: english),
            "Auto-on Sun at \(springExpected)")

        let fallNow = date(year: 2026, month: 10, day: 31, hour: 9, minute: 30, calendar: newYork)
        let fallExpected = formattedTime(date(year: 2026, month: 11, day: 1, hour: 9, calendar: newYork), calendar: newYork)
        XCTAssertEqual(
            KeepAwakeText.card(controller: controller, changeFailed: false, now: fallNow, calendar: newYork, locale: english).detail,
            "On at \(fallExpected)")
        XCTAssertEqual(
            KeepAwakeText.statusLine(controller: controller, changeFailed: false, now: fallNow, calendar: newYork, locale: english),
            "Auto-on at \(fallExpected)")
    }
}
