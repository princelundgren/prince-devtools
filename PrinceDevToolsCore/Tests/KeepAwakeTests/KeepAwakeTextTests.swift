import XCTest
@testable import KeepAwake

final class KeepAwakeTextTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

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

    func testBootFileStoreRejectsSymlinkDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BootFileSymlink-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appending(path: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let link = root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let bootFile = BootFile(directory: link)
        XCTAssertThrowsError(try bootFile.store(UUID()))
    }
}
