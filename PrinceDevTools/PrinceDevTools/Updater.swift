import CloudLogins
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

    @ObservationIgnored private let coordinator: Coordinator
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    /// Sparkle's go-ahead for a relaunch held back while a batch runs.
    @ObservationIgnored private var postponedRelaunch: (() -> Void)?
    /// Waits for the batch to end to invoke `postponedRelaunch`; at most one at a time.
    @ObservationIgnored private var batchWait: Task<Void, Never>?

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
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

    /// Lets Sparkle relaunch, once, as soon as no batch runs, replacing any earlier wait.
    private func relaunchWhenTheBatchEnds() {
        batchWait?.cancel()
        batchWait = Task { [weak self, coordinator] in
            let isBatchRunning = Observations { coordinator.isBatchRunning }
            for await running in isBatchRunning where !running {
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
        batchWait?.cancel()
        batchWait = nil
        postponedRelaunch = nil
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard coordinator.isBatchRunning else { return false }
        updateVersion = item.displayVersionString
        isRelaunchPostponed = true
        postponedRelaunch = installHandler
        relaunchWhenTheBatchEnds()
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
