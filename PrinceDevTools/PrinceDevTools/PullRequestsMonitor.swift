import AppKit
import Foundation
import Observation
import os
import PullRequests

/// AppKit/Observation bridge for the Pull Requests tool: persists settings in `UserDefaults`,
/// delegates scheduling/backoff/debounce/sleep-wake to `PullRequestsEngine`, and handles
/// browser-open and clipboard actions.
@MainActor
@Observable
final class PullRequestsMonitor {
    private static let settingsKey = "pullRequestsSettings"
    private static let logger = Logger(subsystem: "com.princelundgren.princedevtools", category: "PullRequests")

    private let defaults: UserDefaults
    private let engine: PullRequestsEngine

    private(set) var isViewShown = false
    private(set) var copiedItemID: String?
    private var copyClearTask: Task<Void, Never>?

    var settings: PullRequestsSettings { engine.settings }
    var scan: PullRequestsScan? { engine.scan }
    var error: PullRequestsError? { engine.error }
    var isRefreshing: Bool { engine.isRefreshing }

    init(
        defaults: UserDefaults = .standard,
        fetcher: any PullRequestsFetching = LivePullRequestsClient()
    ) {
        self.defaults = defaults
        let loaded = Self.loadSettings(from: defaults)
        self.engine = PullRequestsEngine(settings: loaded, fetcher: fetcher)
    }

    func start() {
        engine.start()
    }

    func sleep() {
        engine.sleep()
    }

    func wake() {
        engine.wake()
    }

    func panelOpened() {
        engine.panelOpened()
    }

    func panelClosed() {
        isViewShown = false
    }

    func terminate() {
        engine.terminate()
        copyClearTask?.cancel()
        copyClearTask = nil
    }

    func showView() {
        isViewShown = true
    }

    func hideView() {
        isViewShown = false
    }

    func refreshNow() {
        engine.refreshNow()
    }

    // MARK: - Settings mutations

    func setIncludeAuthored(_ enabled: Bool) {
        var next = settings
        next.includeAuthored = enabled
        applySettings(next)
    }

    func setIncludeReviewRequested(_ enabled: Bool) {
        var next = settings
        next.includeReviewRequested = enabled
        applySettings(next)
    }

    func setIncludeAssigned(_ enabled: Bool) {
        var next = settings
        next.includeAssigned = enabled
        applySettings(next)
    }

    func setAlertOnFailingCI(_ enabled: Bool) {
        var next = settings
        next.alertOnFailingCI = enabled
        applySettings(next)
    }

    func setAlertOnReviewNeeded(_ enabled: Bool) {
        var next = settings
        next.alertOnReviewNeeded = enabled
        applySettings(next)
    }

    func setPollIntervalMinutes(_ minutes: Int) {
        var next = settings
        next.pollIntervalMinutes = PullRequestsSettings.clampPollInterval(minutes)
        applySettings(next)
    }

    func setGHPathOverride(_ path: String) -> Bool {
        var next = settings
        next.ghPathOverride = path.trimmingCharacters(in: .whitespacesAndNewlines)
        applySettings(next)
        return true
    }

    // MARK: - User-initiated actions

    func openInBrowser(_ item: PullRequestItem) {
        guard let url = PullRequestsURLValidator.validatedGitHubURL(item.url) else { return }
        NSWorkspace.shared.open(url)
    }

    func copyLink(_ item: PullRequestItem) {
        copyToPasteboard(item.url)
        flashCopied(itemID: item.id)
    }

    func copyReference(_ item: PullRequestItem) {
        copyToPasteboard(item.reference)
        flashCopied(itemID: item.id)
    }

    // MARK: - Persistence

    private func applySettings(_ next: PullRequestsSettings) {
        let clamped = next.clamped
        saveSettings(clamped)
        engine.updateSettings(clamped)
    }

    private func flashCopied(itemID: String) {
        copiedItemID = itemID
        copyClearTask?.cancel()
        copyClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, self.copiedItemID == itemID else { return }
            self.copiedItemID = nil
        }
    }

    private static func loadSettings(from defaults: UserDefaults) -> PullRequestsSettings {
        guard let stored = defaults.object(forKey: settingsKey) else {
            return PullRequestsSettings()
        }
        guard let data = stored as? Data else {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): stored value is not Data")
            return PullRequestsSettings()
        }
        do {
            return try JSONDecoder().decode(PullRequestsSettings.self, from: data)
        } catch {
            logger.error("Couldn't decode saved \(settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return PullRequestsSettings()
        }
    }

    private func saveSettings(_ settings: PullRequestsSettings) {
        do {
            defaults.set(try JSONEncoder().encode(settings), forKey: Self.settingsKey)
        } catch {
            Self.logger.error("Couldn't save \(Self.settingsKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
