import CloudLogins
import Foundation
import Observation
import Sparkle

/// Sparkle's updater, with a scheduled check's update shown as a row in the panel instead of a
/// window that would appear unasked behind other apps. "Check for Updates…" shows Sparkle's window.
/// An installed update's relaunch waits while a Cloud Logins batch runs.
@MainActor
@Observable
final class Updater: NSObject {
    /// The version of the waiting update (found by a scheduled check, or installed with its
    /// relaunch postponed), until Sparkle's update session for it ends.
    private(set) var updateVersion: String?
    /// Whether an installed update's relaunch is postponed until the running login batch ends.
    private(set) var isRelaunchPostponed = false
    /// Whether Sparkle can start an update check or bring a waiting update into focus right now.
    private(set) var canCheckForUpdates = false

    @ObservationIgnored private let coordinator: Coordinator
    @ObservationIgnored private let keepAwake: KeepAwakeMonitor
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    /// Sparkle's go-ahead for a relaunch held back while a batch runs or Keep Awake is on.
    @ObservationIgnored private var postponedRelaunch: (() -> Void)?
    /// Waits for active work to end to invoke `postponedRelaunch`; at most one at a time.
    @ObservationIgnored private var busyWait: Task<Void, Never>?

    init(coordinator: Coordinator, keepAwake: KeepAwakeMonitor) {
        self.coordinator = coordinator
        self.keepAwake = keepAwake
        super.init()
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, change in
            let canCheck = change.newValue
            MainActor.assumeIsolated {
                let next = canCheck ?? updater.canCheckForUpdates
                if let self, self.canCheckForUpdates != next {
                    self.canCheckForUpdates = next
                }
            }
        }
    }

    /// Shows Sparkle's window: the update found, "no update", or the feed's error. For an update
    /// that waits, it brings that update's window forward.
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    /// The app is quitting: a relaunch postponed for the batch doesn't go ahead, so the app stays quit.
    func dropPostponedRelaunch() {
        let wasPostponed = isRelaunchPostponed
        endPostponement()
        isRelaunchPostponed = false
        if wasPostponed { updateVersion = nil }
    }

    /// Lets Sparkle relaunch, once, as soon as no batch runs and Keep Awake is off.
    private func relaunchWhenIdle() {
        busyWait?.cancel()
        busyWait = Task { [weak self, coordinator, keepAwake] in
            let isBusy = Observations { coordinator.isBatchRunning || keepAwake.isOn }
            for await busy in isBusy where !busy {
                guard !Task.isCancelled, let self else { return }
                let relaunch = postponedRelaunch
                let wasPostponed = isRelaunchPostponed
                endPostponement()
                isRelaunchPostponed = false
                if wasPostponed {
                    updateVersion = nil
                    relaunch?()
                }
                return
            }
        }
    }

    private func endPostponement() {
        busyWait?.cancel()
        busyWait = nil
        postponedRelaunch = nil
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard coordinator.isBatchRunning || keepAwake.isOn else { return false }
        updateVersion = item.displayVersionString
        isRelaunchPostponed = true
        postponedRelaunch = installHandler
        relaunchWhenIdle()
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if isRelaunchPostponed {
            isRelaunchPostponed = false
            updateVersion = nil
        }
        endPostponement()
    }
}

extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    /// A check the user started shows Sparkle's window, so only a scheduled check's update waits.
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !state.userInitiated { updateVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() {
        if !isRelaunchPostponed { updateVersion = nil }
    }
}
