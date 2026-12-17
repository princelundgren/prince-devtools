import Foundation
import os
import PullRequests
import Testing

@Suite("PullRequests scheduler, backoff, debounce & poll-token isolation")
@MainActor
struct PullRequestsSchedulerTests {
    final class FakeTimerHandle: PullRequestsTimerHandle {
        private(set) var invalidated = false
        let interval: TimeInterval
        let isRepeating: Bool
        let handler: @MainActor () -> Void

        init(interval: TimeInterval, isRepeating: Bool, handler: @escaping @MainActor () -> Void) {
            self.interval = interval
            self.isRepeating = isRepeating
            self.handler = handler
        }

        func invalidate() {
            invalidated = true
        }

        func fire() {
            guard !invalidated else { return }
            handler()
        }
    }

    @MainActor
    final class FakeTimerScheduler: PullRequestsTimerScheduling {
        private(set) var repeatingTimers: [FakeTimerHandle] = []
        private(set) var oneShotTimers: [FakeTimerHandle] = []

        var activeRepeatingTimer: FakeTimerHandle? {
            repeatingTimers.last { !$0.invalidated }
        }

        var activeOneShotTimer: FakeTimerHandle? {
            oneShotTimers.last { !$0.invalidated }
        }

        func scheduleRepeating(
            interval: TimeInterval,
            tolerance: TimeInterval,
            handler: @escaping @MainActor () -> Void
        ) -> any PullRequestsTimerHandle {
            let handle = FakeTimerHandle(interval: interval, isRepeating: true, handler: handler)
            repeatingTimers.append(handle)
            return handle
        }

        func scheduleOneShot(
            delay: TimeInterval,
            handler: @escaping @MainActor () -> Void
        ) -> any PullRequestsTimerHandle {
            let handle = FakeTimerHandle(interval: delay, isRepeating: false, handler: handler)
            oneShotTimers.append(handle)
            return handle
        }
    }

    final class FakeClock: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_765_000_000))
        var now: Date {
            get { lock.withLock { $0 } }
            set { lock.withLock { $0 = newValue } }
        }
        func advance(by seconds: TimeInterval) {
            lock.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    final class ScriptedFetcher: PullRequestsFetching, @unchecked Sendable {
        struct PendingCall {
            let continuation: CheckedContinuation<PullRequestsParseOutcome, any Error>
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())
        struct State {
            var queuedOutcomes: [PullRequestsParseOutcome] = []
            var callCount = 0
            var suspendCalls = false
            var pending: [PendingCall] = []
        }

        var callCount: Int { lock.withLock { $0.callCount } }
        var pendingCount: Int { lock.withLock { $0.pending.count } }

        func enqueue(_ outcome: PullRequestsParseOutcome) {
            lock.withLock { $0.queuedOutcomes.append(outcome) }
        }

        func setSuspendCalls(_ suspend: Bool) {
            lock.withLock { $0.suspendCalls = suspend }
        }

        func resumeNext(with outcome: PullRequestsParseOutcome) {
            let next: PendingCall? = lock.withLock { state in
                guard !state.pending.isEmpty else { return nil }
                return state.pending.removeFirst()
            }
            next?.continuation.resume(returning: outcome)
        }

        func fetch(settings: PullRequestsSettings, now: Date) async throws -> PullRequestsParseOutcome {
            let immediate: PullRequestsParseOutcome? = lock.withLock { state in
                state.callCount += 1
                if state.suspendCalls { return nil }
                if !state.queuedOutcomes.isEmpty {
                    return state.queuedOutcomes.removeFirst()
                }
                return .success(PullRequestsScan(pullRequests: [], fetchedAt: now))
            }
            if let immediate {
                return immediate
            }
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock { state in
                    state.pending.append(PendingCall(continuation: continuation))
                }
            }
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            if !condition() {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    private func sampleScan(at date: Date = Date(timeIntervalSince1970: 1_765_000_000), warning: String? = nil) -> PullRequestsScan {
        PullRequestsScan(
            pullRequests: [
                PullRequestItem(
                    id: "PR_1",
                    number: 1,
                    title: "Fix",
                    url: "https://github.com/acme/app/pull/1",
                    repository: "acme/app",
                    author: "alice",
                    isDraft: false,
                    updatedAt: date,
                    ciState: .success,
                    reviewDecision: .approved,
                    mergeable: .mergeable,
                    roles: [.authored])
            ],
            fetchedAt: date,
            partialWarning: warning)
    }

    @Test("Exponential backoff doubles interval up to 30 min and resets on success or partial response")
    func exponentialBackoffAndReset() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(pollIntervalMinutes: 5),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        // Initial success sets 5 min (300 s) timer.
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.start()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.scan?.pullRequests.count == 1)
        #expect(engine.currentBackoffSeconds == nil)
        #expect(scheduler.activeRepeatingTimer?.interval == 300)

        // 1st transient error: keeps last good scan, backs off to 600 s.
        fetcher.enqueue(.failure(.failed("Offline")))
        scheduler.activeRepeatingTimer?.fire()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.scan?.pullRequests.count == 1)
        #expect(engine.error == .failed("Offline"))
        #expect(engine.currentBackoffSeconds == 600)
        #expect(scheduler.activeRepeatingTimer?.interval == 600)

        // 2nd transient error: backs off to 1200 s.
        fetcher.enqueue(.failure(.rateLimited("Rate limited")))
        scheduler.activeRepeatingTimer?.fire()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.currentBackoffSeconds == 1200)
        #expect(scheduler.activeRepeatingTimer?.interval == 1200)

        // 3rd transient error: capped at 1800 s (30 min).
        fetcher.enqueue(.failure(.failed("Still offline")))
        scheduler.activeRepeatingTimer?.fire()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.currentBackoffSeconds == 1800)
        #expect(scheduler.activeRepeatingTimer?.interval == 1800)

        // Partial GraphQL response resets backoff back to 300 s.
        fetcher.enqueue(.success(sampleScan(at: clock.now, warning: "SAML protected org")))
        scheduler.activeRepeatingTimer?.fire()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == nil)
        #expect(engine.scan?.partialWarning == "SAML protected org")
        #expect(engine.currentBackoffSeconds == nil)
        #expect(scheduler.activeRepeatingTimer?.interval == 300)
    }

    @Test("Disarms timer and clears scan on inactive states, re-arms on recovery into success or transient error")
    func inactiveDisarmAndRecovery() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(pollIntervalMinutes: 5),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        // Start healthy.
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.start()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.isTimerArmed == true)
        #expect(engine.scan != nil)

        // Enter .authRequired: disarms timer and clears scan.
        fetcher.enqueue(.failure(.authRequired))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == .authRequired)
        #expect(engine.scan == nil)
        #expect(engine.isTimerArmed == false)

        // Recovery into transient error re-arms timer with backed-off interval (600 s).
        fetcher.enqueue(.failure(.failed("Temporary DNS error")))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == .failed("Temporary DNS error"))
        #expect(engine.isTimerArmed == true)
        #expect(scheduler.activeRepeatingTimer?.interval == 600)

        // Enter .notInstalled: disarms timer.
        fetcher.enqueue(.failure(.notInstalled))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == .notInstalled)
        #expect(engine.isTimerArmed == false)

        // Recovery into success re-arms timer at base interval (300 s).
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == nil)
        #expect(engine.scan != nil)
        #expect(engine.isTimerArmed == true)
        #expect(scheduler.activeRepeatingTimer?.interval == 300)

        // Disabling all categories disarms timer and clears scan/error.
        engine.updateSettings(PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: false,
            includeAssigned: false))
        #expect(engine.isTimerArmed == false)
        #expect(engine.scan == nil)
        #expect(engine.error == nil)
    }

    @Test("Panel open enforces 30 s debounce while manual refreshNow runs immediately")
    func panelOpenDebounceVsManualRefresh() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.start()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 1)

        // 10 s later: panelOpened is debounced.
        clock.advance(by: 10)
        engine.panelOpened()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 1)

        // Manual refresh runs immediately despite 10 s elapsed.
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 2)

        // 30 s later: panelOpened triggers a poll.
        clock.advance(by: 30)
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.panelOpened()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 3)
    }

    @Test("Sleep pauses timer and wake grace is cancelled by sleep, manual refresh, or disabling categories")
    func sleepAndWakeGraceCancellation() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.start()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 1)

        // Sleep disarms repeating timer.
        engine.sleep()
        #expect(engine.isTimerArmed == false)

        // Wake re-arms repeating timer and schedules 5 s wake grace.
        engine.wake()
        #expect(engine.isTimerArmed == true)
        #expect(engine.hasPendingWakeGrace == true)
        #expect(scheduler.activeOneShotTimer?.interval == 5)

        // Sleeping again cancels wake grace.
        let firstWakeHandle = scheduler.activeOneShotTimer
        engine.sleep()
        #expect(firstWakeHandle?.invalidated == true)
        #expect(engine.hasPendingWakeGrace == false)

        // Wake again, then manual refresh cancels wake grace.
        engine.wake()
        let secondWakeHandle = scheduler.activeOneShotTimer
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(secondWakeHandle?.invalidated == true)
        #expect(fetcher.callCount == 2)

        // Wake again and let wake grace fire.
        engine.sleep()
        engine.wake()
        fetcher.enqueue(.success(sampleScan(at: clock.now)))
        scheduler.activeOneShotTimer?.fire()
        await waitUntil { !engine.isRefreshing }
        #expect(fetcher.callCount == 3)

        // Wake again, then disabling all categories cancels wake grace.
        engine.sleep()
        engine.wake()
        let thirdWakeHandle = scheduler.activeOneShotTimer
        #expect(engine.hasPendingWakeGrace == true)
        engine.updateSettings(PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: false,
            includeAssigned: false))
        #expect(thirdWakeHandle?.invalidated == true)
        #expect(engine.hasPendingWakeGrace == false)
    }

    @Test("Poll-token isolation prevents stale or superseded polls from mutating state")
    func pollTokenIsolation() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        fetcher.setSuspendCalls(true)

        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        // Start poll #1 (suspended).
        engine.start()
        await waitUntil { fetcher.pendingCount == 1 }
        #expect(engine.isRefreshing == true)
        #expect(fetcher.callCount == 1)

        // Supersede with manual refreshNow (poll #2, also suspended).
        engine.refreshNow()
        await waitUntil { fetcher.pendingCount == 2 }
        #expect(engine.isRefreshing == true)
        #expect(fetcher.callCount == 2)

        // Stale poll #1 resolves with an error: must be ignored (no error, no backoff, still refreshing).
        fetcher.resumeNext(with: .failure(.failed("Stale error")))
        await waitUntil { fetcher.pendingCount == 1 }
        await Task.yield()
        #expect(engine.error == nil)
        #expect(engine.currentBackoffSeconds == nil)
        #expect(engine.isRefreshing == true)

        // Poll #2 resolves with a valid scan: updates state cleanly.
        fetcher.resumeNext(with: .success(sampleScan(at: clock.now)))
        await waitUntil { !engine.isRefreshing }
        #expect(engine.isRefreshing == false)
        #expect(engine.scan?.pullRequests.count == 1)
        #expect(engine.error == nil)
    }

    @Test("Disabling a category immediately prunes cached scan and successful refresh re-arms timer")
    func categoryPruningAndTimerRearmOnSuccess() async {
        let clock = FakeClock()
        let scheduler = FakeTimerScheduler()
        let fetcher = ScriptedFetcher()
        let engine = PullRequestsEngine(
            settings: PullRequestsSettings(pollIntervalMinutes: 5),
            fetcher: fetcher,
            scheduler: scheduler,
            clock: { clock.now })

        let authoredOnly = PullRequestItem(
            id: "PR_A",
            number: 1,
            title: "Authored only",
            url: "https://github.com/acme/app/pull/1",
            repository: "acme/app",
            author: "alice",
            isDraft: false,
            updatedAt: clock.now,
            ciState: .failure,
            reviewDecision: .none,
            mergeable: .mergeable,
            roles: [.authored])
        let dualRole = PullRequestItem(
            id: "PR_B",
            number: 2,
            title: "Authored and review requested",
            url: "https://github.com/acme/app/pull/2",
            repository: "acme/app",
            author: "alice",
            isDraft: false,
            updatedAt: clock.now,
            ciState: .success,
            reviewDecision: .reviewRequired,
            mergeable: .mergeable,
            roles: [.authored, .reviewRequested])

        fetcher.enqueue(.success(PullRequestsScan(pullRequests: [authoredOnly, dualRole], fetchedAt: clock.now)))
        engine.start()
        await waitUntil { !engine.isRefreshing }
        #expect(engine.scan?.pullRequests.count == 2)
        let timerAfterStart = scheduler.activeRepeatingTimer

        // Manual refresh succeeds and re-arms the repeating timer so the next tick is a full interval away.
        fetcher.enqueue(.success(PullRequestsScan(pullRequests: [authoredOnly, dualRole], fetchedAt: clock.now)))
        engine.refreshNow()
        await waitUntil { !engine.isRefreshing }
        #expect(timerAfterStart?.invalidated == true)
        #expect(scheduler.activeRepeatingTimer?.interval == 300)

        // Disable includeAuthored while follow-up refresh fails transiently: authored-only PR is pruned immediately
        // and dual-role PR retains only .reviewRequested.
        fetcher.enqueue(.failure(.failed("Offline")))
        engine.updateSettings(PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: true,
            includeAssigned: false,
            pollIntervalMinutes: 5))
        await waitUntil { !engine.isRefreshing }
        #expect(engine.error == .failed("Offline"))
        #expect(engine.scan?.pullRequests.count == 1)
        #expect(engine.scan?.pullRequests.first?.id == "PR_B")
        #expect(engine.scan?.pullRequests.first?.roles == [.reviewRequested])
    }
}
