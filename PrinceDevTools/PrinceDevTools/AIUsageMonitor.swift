import AIUsage
import Foundation
import Observation

/// Owns the live `AIUsage` state, background refresh timer, and Settings persistence for the app.
@Observable
@MainActor
final class AIUsageMonitor {
    /// Minimum age before opening the panel triggers a fresh network fetch.
    private static let panelStaleness: TimeInterval = 60

    private let store = AIUsageSettingsStore()
    private let remoteTransport = AIUsageHTTPClient(trustLoopbackSelfSigned: false)
    private let loopbackTransport = AIUsageHTTPClient(trustLoopbackSelfSigned: true)
    private let claudeFetcher: ClaudeUsageFetcher
    private let kiroFetcher: KiroUsageFetcher
    private let antigravityFetcher: AntigravityUsageFetcher

    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var isSleeping = false
    private var isUnlockingKeychain = false
    private var pendingRefreshAfterUnlock = false

    private(set) var settings: AIUsageSettings
    private(set) var statuses: [AIAccountStatus]
    private(set) var isRefreshing = false
    private(set) var lastRefreshAt: Date?
    private(set) var isViewShown = false

    init() {
        let loaded = store.load()
        self.settings = loaded
        self.statuses = loaded.accounts.map { AIAccountStatus(config: $0) }
        self.claudeFetcher = ClaudeUsageFetcher(transport: remoteTransport)
        self.kiroFetcher = KiroUsageFetcher(transport: remoteTransport)
        self.antigravityFetcher = AntigravityUsageFetcher(
            remoteTransport: remoteTransport,
            loopbackTransport: loopbackTransport)
    }

    func start() {
        scheduleTimer()
        refresh(force: true)
    }

    func sleep() {
        isSleeping = true
        pendingRefreshAfterUnlock = false
        timer?.invalidate()
        timer = nil
        cancelInFlightRefresh()
    }

    func wake() {
        isSleeping = false
        scheduleTimer()
        refresh(force: false)
    }

    func panelOpened() {
        guard !isSleeping else { return }
        let isStale = lastRefreshAt.map { Date().timeIntervalSince($0) >= Self.panelStaleness } ?? true
        if isStale {
            refresh(force: false)
        }
    }

    func panelClosed() {
        isViewShown = false
    }

    func showView() {
        isViewShown = true
    }

    func hideView() {
        isViewShown = false
    }

    func refreshNow() {
        refresh(force: true)
    }

    /// User-initiated Keychain unlock for a Claude or Antigravity account whose Keychain entry
    /// requires one-time approval.
    func unlockKeychain(for accountID: UUID) {
        guard !isSleeping, !isRefreshing, !isUnlockingKeychain,
              let account = settings.accounts.first(where: { $0.id == accountID }),
              account.provider != .kiro
        else { return }
        cancelInFlightRefresh()
        isRefreshing = true
        isUnlockingKeychain = true
        let claude = claudeFetcher
        let antigravity = antigravityFetcher
        refreshTask = Task { [weak self] in
            let (newState, snapshot): (AIAccountState, AIUsageSnapshot?)
            switch account.provider {
            case .claude:
                switch await claude.fetch(account: account, allowKeychainInteraction: true) {
                case .loaded(let snap): (newState, snapshot) = (.loaded, snap)
                case .notConfigured: (newState, snapshot) = (.notConfigured, nil)
                case .needsKeychainAccess: (newState, snapshot) = (.needsKeychainAccess, nil)
                case .needsSignIn(let msg): (newState, snapshot) = (.needsSignIn(msg), nil)
                case .rateLimited(let retryAfter): (newState, snapshot) = (.rateLimited(retryAfter: retryAfter), nil)
                case .error(let msg): (newState, snapshot) = (.error(msg), nil)
                }
            case .antigravity:
                switch await antigravity.fetch(account: account, allowKeychainInteraction: true) {
                case .loaded(let snap): (newState, snapshot) = (.loaded, snap)
                case .notConfigured: (newState, snapshot) = (.notConfigured, nil)
                case .needsKeychainAccess: (newState, snapshot) = (.needsKeychainAccess, nil)
                case .needsSignIn(let msg): (newState, snapshot) = (.needsSignIn(msg), nil)
                case .error(let msg): (newState, snapshot) = (.error(msg), nil)
                }
            case .kiro:
                return
            }
            guard let self else { return }
            self.isUnlockingKeychain = false
            self.isRefreshing = false
            let wasPending = self.pendingRefreshAfterUnlock
            self.pendingRefreshAfterUnlock = false
            guard !Task.isCancelled else {
                if wasPending && !self.isSleeping {
                    self.refresh(force: false)
                }
                return
            }
            if let index = self.statuses.firstIndex(where: { $0.id == accountID }) {
                self.applyOutcome(at: index, state: newState, snapshot: snapshot)
            }
            if snapshot != nil {
                self.lastRefreshAt = Date()
            }
            let shouldRefresh = wasPending
                || self.statuses.contains(where: { $0.config.isEnabled && $0.state == .idle })
            if shouldRefresh && !self.isSleeping {
                self.refresh(force: false)
            }
        }
    }

    private func cancelInFlightRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        for index in statuses.indices where statuses[index].state == .loading {
            statuses[index].state = statuses[index].lastSnapshot == nil ? .idle : .loaded
        }
    }

    // MARK: - Settings mutations

    func setRefreshInterval(_ minutes: Int) {
        var next = settings
        next.refreshIntervalMinutes = minutes
        applySettings(next, reschedule: true, triggerRefresh: false)
    }

    func setWarningThreshold(_ percent: Int) {
        var next = settings
        next.warningThresholdPercent = percent
        applySettings(next, reschedule: false, triggerRefresh: false)
    }

    func setCriticalThreshold(_ percent: Int) {
        var next = settings
        next.criticalThresholdPercent = percent
        applySettings(next, reschedule: false, triggerRefresh: false)
    }

    func setAccountEnabled(_ id: UUID, enabled: Bool) {
        var next = settings
        guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { return }
        next.accounts[index].isEnabled = enabled
        applySettings(next, reschedule: false, triggerRefresh: enabled)
    }

    func renameAccount(_ id: UUID, label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var next = settings
        guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { return false }
        next.accounts[index].label = trimmed
        applySettings(next, reschedule: false, triggerRefresh: false)
        return true
    }

    func addAccount(provider: AIProvider, label: String, sourcePath: String?) {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = AIAccountConfig(
            provider: provider,
            label: trimmedLabel.isEmpty ? provider.shortName : trimmedLabel,
            isEnabled: true,
            isAutoDiscovered: false,
            sourcePath: (trimmedPath?.isEmpty == false) ? trimmedPath : nil)
        var next = settings
        next.accounts.append(account)
        applySettings(next, reschedule: false, triggerRefresh: true)
    }

    func removeAccount(_ id: UUID) {
        var next = settings
        next.accounts.removeAll { $0.id == id && !$0.isAutoDiscovered }
        applySettings(next, reschedule: false, triggerRefresh: false)
    }

    // MARK: - Refresh engine

    private func applySettings(_ next: AIUsageSettings, reschedule: Bool, triggerRefresh: Bool) {
        let clamped = next.clamped
        settings = clamped
        store.save(clamped)

        let existingByID = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        statuses = clamped.accounts.map { account in
            if let existing = existingByID[account.id] {
                return AIAccountStatus(config: account, state: existing.state, lastSnapshot: existing.lastSnapshot)
            }
            return AIAccountStatus(config: account)
        }

        if reschedule && !isSleeping {
            scheduleTimer()
        }
        if triggerRefresh && !isSleeping {
            refresh(force: false, restartIfRefreshing: true)
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(settings.refreshIntervalMinutes * 60)
        let scheduled = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(force: false) }
        }
        scheduled.tolerance = interval * 0.1
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }

    private func refresh(force: Bool, restartIfRefreshing: Bool = false) {
        guard !isSleeping else { return }
        if isUnlockingKeychain {
            pendingRefreshAfterUnlock = true
            return
        }
        if !force, !restartIfRefreshing, isRefreshing { return }
        cancelInFlightRefresh()

        let accountsToFetch = settings.accounts.filter(\.isEnabled)
        guard !accountsToFetch.isEmpty else {
            isRefreshing = false
            return
        }

        let now = Date()
        let currentByID = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let eligible = accountsToFetch.filter { account in
            if force { return true }
            if case .rateLimited(let retryAfter) = currentByID[account.id]?.state,
               let retryAfter, retryAfter > now
            {
                return false
            }
            return true
        }
        guard !eligible.isEmpty else { return }

        isRefreshing = true
        for account in eligible {
            if let index = statuses.firstIndex(where: { $0.id == account.id }),
               statuses[index].state == .idle
            {
                statuses[index].state = .loading
            }
        }

        let claude = claudeFetcher
        let kiro = kiroFetcher
        let antigravity = antigravityFetcher

        refreshTask = Task { [weak self] in
            var results: [(UUID, AIAccountState, AIUsageSnapshot?)] = []
            await withTaskGroup(of: (UUID, AIAccountState, AIUsageSnapshot?).self) { group in
                for account in eligible {
                    group.addTask {
                        switch account.provider {
                        case .claude:
                            switch await claude.fetch(account: account, allowKeychainInteraction: false) {
                            case .loaded(let snapshot): return (account.id, .loaded, snapshot)
                            case .notConfigured: return (account.id, .notConfigured, nil)
                            case .needsKeychainAccess: return (account.id, .needsKeychainAccess, nil)
                            case .needsSignIn(let msg): return (account.id, .needsSignIn(msg), nil)
                            case .rateLimited(let retryAfter): return (account.id, .rateLimited(retryAfter: retryAfter), nil)
                            case .error(let msg): return (account.id, .error(msg), nil)
                            }
                        case .kiro:
                            switch await kiro.fetch(account: account) {
                            case .loaded(let snapshot): return (account.id, .loaded, snapshot)
                            case .notConfigured: return (account.id, .notConfigured, nil)
                            case .needsSignIn(let msg): return (account.id, .needsSignIn(msg), nil)
                            case .error(let msg): return (account.id, .error(msg), nil)
                            }
                        case .antigravity:
                            switch await antigravity.fetch(account: account, allowKeychainInteraction: false) {
                            case .loaded(let snapshot): return (account.id, .loaded, snapshot)
                            case .notConfigured: return (account.id, .notConfigured, nil)
                            case .needsKeychainAccess: return (account.id, .needsKeychainAccess, nil)
                            case .needsSignIn(let msg): return (account.id, .needsSignIn(msg), nil)
                            case .error(let msg): return (account.id, .error(msg), nil)
                            }
                        }
                    }
                }
                for await outcome in group {
                    results.append(outcome)
                }
            }
            guard !Task.isCancelled, let self else { return }
            for (id, newState, snapshot) in results {
                guard let index = self.statuses.firstIndex(where: { $0.id == id }) else { continue }
                self.applyOutcome(at: index, state: newState, snapshot: snapshot)
            }
            let anyFailedWithError = results.contains {
                if case .error = $0.1 { return true }
                return false
            }
            let anyLoaded = results.contains { $0.1 == .loaded }
            if !anyFailedWithError || anyLoaded {
                self.lastRefreshAt = Date()
            }
            self.isRefreshing = false
        }
    }

    private func applyOutcome(at index: Int, state newState: AIAccountState, snapshot: AIUsageSnapshot?) {
        statuses[index].state = newState
        if let snapshot {
            statuses[index].lastSnapshot = snapshot
        } else {
            switch newState {
            case .notConfigured, .needsSignIn, .needsKeychainAccess:
                statuses[index].lastSnapshot = nil
            case .idle, .loading, .loaded, .rateLimited, .error:
                break
            }
        }
    }
}
