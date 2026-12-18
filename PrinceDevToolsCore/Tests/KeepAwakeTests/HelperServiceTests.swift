import Foundation
import os
import XCTest
@testable import KeepAwake

final class HelperServiceTests: XCTestCase {
    // MARK: - Guard tracking & connection lifecycle

    func testLastGuardEndingRestoresSleepFlag() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()

        XCTAssertTrue(try harness.keepAwake(connection: id))
        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [true])

        harness.connectionEnded(id)

        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])
    }

    func testEndingNonGuardingConnectionDoesNotTouchSleepFlag() {
        let harness = Harness(initialFlag: true)
        let id = harness.service.makeConnectionID()

        harness.connectionEnded(id)

        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [])
    }

    func testLastGuardEndingSkipsWriterWhenFlagAlreadyOff() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        harness.setFlagValue(false)
        harness.connectionEnded(id)

        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true])
    }

    func testSecondGuardKeepsSleepFlagOnWhenFirstEnds() throws {
        let harness = Harness(initialFlag: false)
        let first = harness.service.makeConnectionID()
        let second = harness.service.makeConnectionID()

        XCTAssertTrue(try harness.keepAwake(connection: first))
        XCTAssertTrue(try harness.keepAwake(connection: second))
        XCTAssertEqual(harness.setCalls, [true])

        harness.connectionEnded(first)

        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [true])

        harness.connectionEnded(second)

        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])
    }

    // MARK: - Ended & unknown connections

    func testKeepAwakeForUnknownConnectionRepliesFalseWithoutMutatingFlag() throws {
        let harness = Harness(initialFlag: false)

        XCTAssertFalse(try harness.keepAwake(connection: 99))
        XCTAssertEqual(harness.readCalls, 0)
        XCTAssertEqual(harness.setCalls, [])
        XCTAssertEqual(harness.confirmCalls, [])
        XCTAssertEqual(harness.flag, false)
    }

    func testKeepAwakeForEndedConnectionRepliesFalseWithoutMutatingFlag() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        harness.connectionEnded(id)

        XCTAssertFalse(try harness.keepAwake(connection: id))
        XCTAssertEqual(harness.readCalls, 0)
        XCTAssertEqual(harness.setCalls, [])
        XCTAssertEqual(harness.confirmCalls, [])
        XCTAssertEqual(harness.flag, false)

        // Confirm no stale guard was recorded in the book.
        harness.setFlagValue(true)
        harness.terminate()
        XCTAssertEqual(harness.setCalls, [])
        XCTAssertEqual(harness.flag, true)
    }

    // MARK: - Writer & confirmation failures

    func testFailedWriterRollsBackGuardBookAndUncleanFlag() throws {
        let harness = Harness(initialFlag: false)
        harness.setHandler { disableSleep, state in
            if disableSleep {
                // Simulate pmset flipping the flag before failing or timing out.
                state.flag = true
                return false
            }
            state.flag = false
            return true
        }
        let id = harness.service.makeConnectionID()

        XCTAssertFalse(try harness.keepAwake(connection: id))
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])

        // No stale guard remains: ending the connection does not restore again and idle exit fires.
        harness.setFlagValue(true)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.setCalls, [true, false])
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testFailedConfirmRollsBackFlagAndLeavesNoStaleGuard() throws {
        let harness = Harness(initialFlag: false)
        harness.confirmHandler { expected, state in
            if expected { return false }
            return state.flag == false
        }
        let id = harness.service.makeConnectionID()

        XCTAssertFalse(try harness.keepAwake(connection: id))
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])

        harness.setFlagValue(true)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.setCalls, [true, false])
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testFailedWriterWithUnreadableInitialFlagDoesNotRestoreSleep() throws {
        let harness = Harness(initialFlag: nil)
        harness.setHandler { _, _ in false }
        let id = harness.service.makeConnectionID()

        XCTAssertFalse(try harness.keepAwake(connection: id))
        XCTAssertEqual(harness.setCalls, [true])

        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testAllowSleepReleasesGuardAndClearsFlag() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        XCTAssertTrue(try harness.allowSleep(connection: id))
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])

        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)

        harness.setFlagValue(true)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.setCalls, [true, false])
    }

    func testAllowSleepKeepsGuardWhenWriterFailsAndFlagStaysOn() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        harness.setHandler { _, _ in false }
        XCTAssertFalse(try harness.allowSleep(connection: id))
        XCTAssertEqual(harness.flag, true)

        // Because the guard was kept, ending the connection restores sleep once pmset recovers.
        harness.setHandler(nil)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false, false])
    }

    func testAllowSleepKeepsGuardWhenConfirmFailsAfterWriterSucceeds() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        // Simulate pmset exiting 0 while the flag still reads on.
        harness.setHandler { _, _ in true }
        XCTAssertFalse(try harness.allowSleep(connection: id))
        XCTAssertEqual(harness.confirmCalls, [true, false])
        XCTAssertEqual(harness.flag, true)

        harness.setHandler(nil)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false, false])
    }

    func testAllowSleepReleasesGuardWhenWriterFailsButFlagAlreadyOff() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        harness.setHandler { _, state in
            state.flag = false
            return false
        }
        XCTAssertFalse(try harness.allowSleep(connection: id))
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])

        // Flag already reads off, so the guard was released despite the writer failure.
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)

        harness.setHandler(nil)
        harness.setFlagValue(true)
        harness.connectionEnded(id)
        XCTAssertEqual(harness.setCalls, [true, false])
    }

    // MARK: - Termination (SIGTERM)

    func testTerminateRestoresSleepWhileGuarding() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertTrue(try harness.keepAwake(connection: id))

        harness.terminate()

        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [true, false])
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testTerminateDoesNothingToFlagWhenNotGuarding() {
        let harness = Harness(initialFlag: true)
        _ = harness.service.makeConnectionID()

        harness.terminate()

        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [])
        XCTAssertTrue(harness.isIdleExitCancelled(at: 0))
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)
    }

    // MARK: - Idle exit scheduling & cancelling

    func testIdleExitExitsOnEmptyGuardBookAndSkipsWhileGuarding() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertEqual(harness.idleExitDelay(at: 0), HelperService.defaultIdleExitDelay)

        XCTAssertTrue(try harness.keepAwake(connection: id))
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 0)

        harness.connectionEnded(id)
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testNewRequestsCancelPendingIdleExitBeforeRunning() throws {
        let harness = Harness(initialFlag: false)
        let id = harness.service.makeConnectionID()
        XCTAssertEqual(harness.scheduledIdleExitCount, 1)
        XCTAssertFalse(harness.isIdleExitCancelled(at: 0))

        // protocolVersion cancels the pending idle exit before replying and re-arms after.
        let version = try harness.protocolVersion {
            XCTAssertTrue(harness.isIdleExitCancelled(at: 0))
            XCTAssertEqual(harness.scheduledIdleExitCount, 1)
        }
        XCTAssertEqual(version, keepAwakeHelperProtocolVersion)
        XCTAssertEqual(harness.scheduledIdleExitCount, 2)
        XCTAssertFalse(harness.isIdleExitCancelled(at: 1))

        // keepAwake cancels the pending idle exit before invoking the flag writer.
        let sawCancelledInKeepAwake = OSAllocatedUnfairLock(initialState: false)
        harness.setHandler { disableSleep, state in
            if disableSleep {
                let wasCancelled = state.scheduledIdleExits[1].cancelled && state.scheduledIdleExits.count == 2
                sawCancelledInKeepAwake.withLock { seen in seen = wasCancelled }
            }
            state.flag = disableSleep
            return true
        }
        XCTAssertTrue(try harness.keepAwake(connection: id))
        XCTAssertTrue(sawCancelledInKeepAwake.withLock { seen in seen })
        XCTAssertEqual(harness.scheduledIdleExitCount, 3)

        // allowSleep cancels the pending idle exit before invoking the flag writer.
        let sawCancelledInAllowSleep = OSAllocatedUnfairLock(initialState: false)
        harness.setHandler { disableSleep, state in
            if !disableSleep {
                let wasCancelled = state.scheduledIdleExits[2].cancelled && state.scheduledIdleExits.count == 3
                sawCancelledInAllowSleep.withLock { seen in seen = wasCancelled }
            }
            state.flag = disableSleep
            return true
        }
        XCTAssertTrue(try harness.allowSleep(connection: id))
        XCTAssertTrue(sawCancelledInAllowSleep.withLock { seen in seen })
        XCTAssertEqual(harness.scheduledIdleExitCount, 4)

        // Cancelled idle exits do not fire; the latest idle exit fires on an empty book.
        harness.fireIdleExit(at: 0)
        harness.fireIdleExit(at: 1)
        harness.fireIdleExit(at: 2)
        XCTAssertEqual(harness.exitCount, 0)

        harness.fireIdleExit(at: 3)
        XCTAssertEqual(harness.exitCount, 1)
    }

    func testDefaultIdleExitSchedulerFiresAfterDelay() {
        let exited = DispatchSemaphore(value: 0)
        let service = HelperService(
            readFlag: { false },
            confirmFlag: { _ in true },
            setFlag: { _ in true },
            idleExitDelay: .milliseconds(20),
            onExit: { exited.signal() }
        )

        _ = service.makeConnectionID()

        withExtendedLifetime(service) {
            XCTAssertEqual(exited.wait(timeout: .now() + .seconds(2)), .success)
        }
    }

    func testDefaultIdleExitSchedulerCancelsWorkItem() {
        let queue = DispatchQueue(label: "test.keep-awake-helper.idle-cancel")
        let fired = DispatchSemaphore(value: 0)
        queue.sync {
            let cancel = HelperService.defaultIdleExitScheduler(queue: queue, delay: .milliseconds(30)) {
                fired.signal()
            }
            cancel()
        }

        XCTAssertEqual(fired.wait(timeout: .now() + .milliseconds(100)), .timedOut)
    }

    // MARK: - Boot check

    func testBootCheckClearsFlagOnNewBootAndRetriesWhenClearFails() {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "keepawake-helper-service-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bootFile = BootFile(directory: directory)
        let bootA = UUID()
        let bootB = UUID()

        // Fresh registration (missing boot file) preserves an existing flag for adoption.
        let harness = Harness(initialFlag: true)
        harness.service.runBootCheck(bootFile: bootFile, current: bootA)
        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [])
        XCTAssertEqual(bootFile.read(), .session(bootA))

        // Same boot session does not clear the flag.
        harness.service.runBootCheck(bootFile: bootFile, current: bootA)
        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [])

        // New boot session where clearing fails leaves bootA stored so the next launch retries,
        // and still arms idle exit.
        let priorExits = harness.scheduledIdleExitCount
        harness.setHandler { _, _ in false }
        harness.service.runBootCheck(bootFile: bootFile, current: bootB)
        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.setCalls, [false])
        XCTAssertEqual(bootFile.read(), .session(bootA))
        XCTAssertEqual(harness.scheduledIdleExitCount, priorExits + 1)
        XCTAssertTrue(harness.isIdleExitCancelled(at: priorExits - 1))
        harness.fireLatestIdleExit()
        XCTAssertEqual(harness.exitCount, 1)

        // Confirm failure after the writer returns true also leaves bootA stored for retry.
        harness.setHandler { _, _ in true }
        harness.service.runBootCheck(bootFile: bootFile, current: bootB)
        XCTAssertEqual(harness.flag, true)
        XCTAssertEqual(harness.confirmCalls, [false])
        XCTAssertEqual(harness.setCalls, [false, false])
        XCTAssertEqual(bootFile.read(), .session(bootA))

        // Next launch with bootB succeeds and stores bootB.
        harness.setHandler(nil)
        harness.service.runBootCheck(bootFile: bootFile, current: bootB)
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.confirmCalls, [false, false])
        XCTAssertEqual(harness.setCalls, [false, false, false])
        XCTAssertEqual(bootFile.read(), .session(bootB))

        // Clean reboot when the flag is already off skips the writer and still stores bootC.
        let bootC = UUID()
        harness.service.runBootCheck(bootFile: bootFile, current: bootC)
        XCTAssertEqual(harness.flag, false)
        XCTAssertEqual(harness.setCalls, [false, false, false])
        XCTAssertEqual(bootFile.read(), .session(bootC))
    }
}

private final class Harness: Sendable {
    struct ScheduledIdleExit: Sendable {
        let queue: DispatchQueue
        let delay: DispatchTimeInterval
        let work: @Sendable () -> Void
        var cancelled = false
    }

    struct State: Sendable {
        var flag: Bool?
        var readCalls = 0
        var confirmCalls: [Bool] = []
        var setCalls: [Bool] = []
        var exitCount = 0
        var scheduledIdleExits: [ScheduledIdleExit] = []
        var setHandler: (@Sendable (_ disableSleep: Bool, _ state: inout State) -> Bool)?
        var confirmHandler: (@Sendable (_ expected: Bool, _ state: inout State) -> Bool)?
    }

    private let state: OSAllocatedUnfairLock<State>
    let service: HelperService

    init(initialFlag: Bool?) {
        let state = OSAllocatedUnfairLock(initialState: State(flag: initialFlag))
        self.state = state
        self.service = HelperService(
            readFlag: {
                state.withLock { current in
                    current.readCalls += 1
                    return current.flag
                }
            },
            confirmFlag: { expected in
                state.withLock { current in
                    current.confirmCalls.append(expected)
                    if let confirmHandler = current.confirmHandler {
                        return confirmHandler(expected, &current)
                    }
                    return current.flag == expected
                }
            },
            setFlag: { disableSleep in
                state.withLock { current in
                    current.setCalls.append(disableSleep)
                    if let setHandler = current.setHandler {
                        return setHandler(disableSleep, &current)
                    }
                    current.flag = disableSleep
                    return true
                }
            },
            scheduleIdleExit: { queue, delay, work in
                let index = state.withLock { current -> Int in
                    let idx = current.scheduledIdleExits.count
                    current.scheduledIdleExits.append(
                        ScheduledIdleExit(queue: queue, delay: delay, work: work))
                    return idx
                }
                return {
                    state.withLock { current in
                        current.scheduledIdleExits[index].cancelled = true
                    }
                }
            },
            onExit: {
                state.withLock { current in
                    current.exitCount += 1
                }
            }
        )
    }

    var flag: Bool? { state.withLock { current in current.flag } }
    var readCalls: Int { state.withLock { current in current.readCalls } }
    var confirmCalls: [Bool] { state.withLock { current in current.confirmCalls } }
    var setCalls: [Bool] { state.withLock { current in current.setCalls } }
    var exitCount: Int { state.withLock { current in current.exitCount } }
    var scheduledIdleExitCount: Int { state.withLock { current in current.scheduledIdleExits.count } }

    func setFlagValue(_ value: Bool?) {
        state.withLock { current in current.flag = value }
    }

    func setHandler(_ handler: (@Sendable (_ disableSleep: Bool, _ state: inout State) -> Bool)?) {
        state.withLock { current in current.setHandler = handler }
    }

    func confirmHandler(_ handler: (@Sendable (_ expected: Bool, _ state: inout State) -> Bool)?) {
        state.withLock { current in current.confirmHandler = handler }
    }

    func idleExitDelay(at index: Int) -> DispatchTimeInterval {
        state.withLock { current in current.scheduledIdleExits[index].delay }
    }

    func isIdleExitCancelled(at index: Int) -> Bool {
        state.withLock { current in current.scheduledIdleExits[index].cancelled }
    }

    func protocolVersion(onReply: (@Sendable () -> Void)? = nil) throws -> Int {
        let reply = OSAllocatedUnfairLock<Int?>(initialState: nil)
        service.protocolVersion { version in
            onReply?()
            reply.withLock { slot in slot = version }
        }
        service.waitForPendingWork()
        return try XCTUnwrap(reply.withLock { slot in slot })
    }

    func keepAwake(connection id: Int) throws -> Bool {
        let reply = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        service.keepAwake(connection: id) { awake in
            reply.withLock { slot in slot = awake }
        }
        service.waitForPendingWork()
        return try XCTUnwrap(reply.withLock { slot in slot })
    }

    func allowSleep(connection id: Int) throws -> Bool {
        let reply = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        service.allowSleep(connection: id) { sleepAllowed in
            reply.withLock { slot in slot = sleepAllowed }
        }
        service.waitForPendingWork()
        return try XCTUnwrap(reply.withLock { slot in slot })
    }

    func connectionEnded(_ id: Int) {
        service.connectionEnded(id)
        service.waitForPendingWork()
    }

    func terminate() {
        service.terminate()
        service.waitForPendingWork()
    }

    func fireIdleExit(at index: Int) {
        let entry = state.withLock { current in current.scheduledIdleExits[index] }
        entry.queue.sync {
            let cancelled = state.withLock { current in current.scheduledIdleExits[index].cancelled }
            if !cancelled {
                entry.work()
            }
        }
    }

    func fireLatestIdleExit() {
        let index = state.withLock { current in current.scheduledIdleExits.count - 1 }
        fireIdleExit(at: index)
    }
}
