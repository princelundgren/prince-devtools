import Foundation
import Observation

/// Cancellable timer handle returned by `PullRequestsTimerScheduling`.
@MainActor
public protocol PullRequestsTimerHandle: AnyObject {
    func invalidate()
}

/// Timer scheduling abstraction so `PullRequestsEngine` can be tested deterministically without
/// wall-clock sleeps.
@MainActor
public protocol PullRequestsTimerScheduling {
    func scheduleRepeating(
        interval: TimeInterval,
        tolerance: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any PullRequestsTimerHandle

    func scheduleOneShot(
        delay: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any PullRequestsTimerHandle
}

/// Live `RunLoop.main` timer factory used by the app.
@MainActor
public final class LivePullRequestsTimerScheduler: PullRequestsTimerScheduling {
    private final class FoundationTimerHandle: PullRequestsTimerHandle {
        private var timer: Timer?

        init(timer: Timer) {
            self.timer = timer
        }

        func invalidate() {
            timer?.invalidate()
            timer = nil
        }
    }

    public init() {}

    public func scheduleRepeating(
        interval: TimeInterval,
        tolerance: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any PullRequestsTimerHandle {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { handler() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return FoundationTimerHandle(timer: timer)
    }

    public func scheduleOneShot(
        delay: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any PullRequestsTimerHandle {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { handler() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return FoundationTimerHandle(timer: timer)
    }
}

/// Core scheduling, backoff, debounce, sleep/wake, and poll-token state machine for Pull Requests.
@MainActor
@Observable
public final class PullRequestsEngine {
    /// Minimum elapsed time between panel-open poll attempts.
    public static let panelOpenDebounceSeconds: TimeInterval = 30
    /// Grace delay after system wake before polling, allowing network interfaces to settle.
    public static let wakeGraceSeconds: TimeInterval = 5
    /// Upper bound for exponential backoff on transient failures (30 minutes).
    public static let maxBackoffSeconds: TimeInterval = 30 * 60
    /// Timer tolerance ratio so macOS coalesces background wakeups.
    public static let timerToleranceRatio: Double = 0.1

    private let fetcher: any PullRequestsFetching
    private let scheduler: any PullRequestsTimerScheduling
    private let clock: @Sendable () -> Date

    public private(set) var settings: PullRequestsSettings
    public private(set) var scan: PullRequestsScan?
    public private(set) var error: PullRequestsError?
    public private(set) var isRefreshing = false
    public private(set) var currentBackoffSeconds: TimeInterval?

    private var repeatingTimer: (any PullRequestsTimerHandle)?
    private var wakeGraceTimer: (any PullRequestsTimerHandle)?
    private var pollTask: Task<Void, Never>?
    private var pollToken: UInt64 = 0
    private var lastAttemptAt: Date?
    private var isSleeping = false

    public var isTimerArmed: Bool {
        repeatingTimer != nil
    }

    public var hasPendingWakeGrace: Bool {
        wakeGraceTimer != nil
    }

    public init(
        settings: PullRequestsSettings = PullRequestsSettings(),
        fetcher: any PullRequestsFetching = LivePullRequestsClient(),
        scheduler: any PullRequestsTimerScheduling = LivePullRequestsTimerScheduler(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings.clamped
        self.fetcher = fetcher
        self.scheduler = scheduler
        self.clock = clock
    }

    /// Starts background polling and runs an initial poll if at least one category is enabled.
    public func start() {
        guard !isSleeping, settings.hasEnabledCategory else {
            disarmTimer()
            return
        }
        currentBackoffSeconds = nil
        armTimer(interval: baseIntervalSeconds)
        triggerPoll(cancellingInFlight: true)
    }

    /// Pauses background polling, cancels pending wake grace and any in-flight subprocess.
    public func sleep() {
        isSleeping = true
        disarmTimer()
        cancelWakeGrace()
        cancelInFlightPoll()
    }

    /// Resumes background polling if active and schedules a cancellable 5 s wake grace poll.
    public func wake() {
        isSleeping = false
        cancelWakeGrace()
        guard isActive else { return }
        armTimer(interval: currentBackoffSeconds ?? baseIntervalSeconds)
        wakeGraceTimer = scheduler.scheduleOneShot(delay: Self.wakeGraceSeconds) { [weak self] in
            guard let self else { return }
            self.wakeGraceTimer = nil
            guard !self.isSleeping, self.isActive, !self.isRefreshing else { return }
            self.triggerPoll(cancellingInFlight: false)
        }
    }

    /// Triggers a debounced poll (30 s since last attempt) when the popover opens.
    public func panelOpened() {
        guard !isSleeping, settings.hasEnabledCategory, !isRefreshing else { return }
        let shouldPoll = lastAttemptAt.map {
            clock().timeIntervalSince($0) >= Self.panelOpenDebounceSeconds
        } ?? true
        if shouldPoll {
            cancelWakeGrace()
            triggerPoll(cancellingInFlight: false)
        }
    }

    /// Triggers an immediate manual refresh, cancelling any in-flight poll and ignoring debounce.
    public func refreshNow() {
        guard !isSleeping else { return }
        guard settings.hasEnabledCategory else {
            disarmTimer()
            cancelWakeGrace()
            cancelInFlightPoll()
            scan = nil
            error = nil
            currentBackoffSeconds = nil
            return
        }
        cancelWakeGrace()
        triggerPoll(cancellingInFlight: true)
    }

    /// Applies updated settings, managing timer arm/disarm, backoff reset, and immediate refreshes.
    public func updateSettings(_ next: PullRequestsSettings) {
        let clamped = next.clamped
        let previous = settings
        let categoriesChanged = clamped.includeAuthored != previous.includeAuthored
            || clamped.includeReviewRequested != previous.includeReviewRequested
            || clamped.includeAssigned != previous.includeAssigned
        let overrideChanged = clamped.ghPathOverride != previous.ghPathOverride
        let intervalChanged = clamped.pollIntervalMinutes != previous.pollIntervalMinutes

        settings = clamped

        if !clamped.hasEnabledCategory {
            disarmTimer()
            cancelWakeGrace()
            cancelInFlightPoll()
            scan = nil
            error = nil
            currentBackoffSeconds = nil
            return
        }

        if categoriesChanged || overrideChanged {
            if categoriesChanged, let currentScan = scan {
                var enabledRoles = Set<PullRequestRole>()
                if clamped.includeAuthored { enabledRoles.insert(.authored) }
                if clamped.includeReviewRequested { enabledRoles.insert(.reviewRequested) }
                if clamped.includeAssigned { enabledRoles.insert(.assigned) }

                let pruned = currentScan.pullRequests.compactMap { item -> PullRequestItem? in
                    let remaining = item.roles.intersection(enabledRoles)
                    guard !remaining.isEmpty else { return nil }
                    return PullRequestItem(
                        id: item.id,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        repository: item.repository,
                        author: item.author,
                        isDraft: item.isDraft,
                        updatedAt: item.updatedAt,
                        ciState: item.ciState,
                        reviewDecision: item.reviewDecision,
                        mergeable: item.mergeable,
                        roles: remaining)
                }
                scan = PullRequestsScan(
                    pullRequests: PullRequestItem.sortedByUrgency(pruned),
                    fetchedAt: currentScan.fetchedAt,
                    isTruncated: currentScan.isTruncated,
                    partialWarning: currentScan.partialWarning)
            }
            currentBackoffSeconds = nil
            cancelWakeGrace()
            if !isSleeping {
                if isActive {
                    armTimer(interval: baseIntervalSeconds)
                }
                triggerPoll(cancellingInFlight: true)
            }
        } else if intervalChanged {
            currentBackoffSeconds = nil
            if !isSleeping && isActive {
                armTimer(interval: baseIntervalSeconds)
            }
        }
    }

    /// Cancels timers and any in-flight `gh` subprocess on app termination.
    public func terminate() {
        disarmTimer()
        cancelWakeGrace()
        cancelInFlightPoll()
    }

    // MARK: - Internal helpers

    private var isActive: Bool {
        settings.hasEnabledCategory && !(error?.isInactiveState ?? false)
    }

    private var baseIntervalSeconds: TimeInterval {
        TimeInterval(settings.clampedPollIntervalMinutes * 60)
    }

    private func armTimer(interval: TimeInterval) {
        disarmTimer()
        repeatingTimer = scheduler.scheduleRepeating(
            interval: interval,
            tolerance: interval * Self.timerToleranceRatio
        ) { [weak self] in
            self?.handleTimerTick()
        }
    }

    private func disarmTimer() {
        repeatingTimer?.invalidate()
        repeatingTimer = nil
    }

    private func cancelWakeGrace() {
        wakeGraceTimer?.invalidate()
        wakeGraceTimer = nil
    }

    private func cancelInFlightPoll() {
        pollToken &+= 1
        pollTask?.cancel()
        pollTask = nil
        isRefreshing = false
    }

    private func handleTimerTick() {
        guard !isSleeping, !isRefreshing, isActive else { return }
        triggerPoll(cancellingInFlight: false)
    }

    private func triggerPoll(cancellingInFlight: Bool) {
        if cancellingInFlight {
            cancelInFlightPoll()
        } else if isRefreshing {
            return
        }

        cancelWakeGrace()

        pollToken &+= 1
        let token = pollToken
        lastAttemptAt = clock()
        isRefreshing = true

        let activeSettings = settings
        let now = clock()
        let fetcher = self.fetcher

        pollTask = Task { [weak self] in
            let outcome: PullRequestsParseOutcome
            do {
                outcome = try await fetcher.fetch(settings: activeSettings, now: now)
            } catch is CancellationError {
                return
            } catch {
                outcome = .failure(.failed(error.localizedDescription))
            }

            guard !Task.isCancelled else { return }
            self?.completePoll(token: token, outcome: outcome)
        }
    }

    private func completePoll(token: UInt64, outcome: PullRequestsParseOutcome) {
        guard pollToken == token else { return }
        isRefreshing = false
        pollTask = nil

        guard settings.hasEnabledCategory else { return }

        switch outcome {
        case .success(let newScan):
            scan = newScan
            error = nil
            currentBackoffSeconds = nil
            if !isSleeping {
                armTimer(interval: baseIntervalSeconds)
            }

        case .failure(let err) where err.isInactiveState:
            scan = nil
            error = err
            currentBackoffSeconds = nil
            disarmTimer()
            cancelWakeGrace()

        case .failure(let err):
            error = err
            let previous = currentBackoffSeconds ?? baseIntervalSeconds
            let nextBackoff = min(previous * 2, Self.maxBackoffSeconds)
            currentBackoffSeconds = nextBackoff
            if !isSleeping {
                armTimer(interval: nextBackoff)
            }
        }
    }
}
