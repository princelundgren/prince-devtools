import CloudLogins
import Foundation
import Observation
import PanelKit
import Sparkle

/// Sparkle's updater, with a scheduled check's update shown as a row in the panel instead of a
/// window that would appear unasked behind other apps. "Check for Updates…" shows Sparkle's window.
/// An installed update's relaunch waits while a Cloud Logins batch runs or Keep Awake is on.
@MainActor
@Observable
final class Updater: NSObject {
    /// The version of the waiting update (found by a scheduled check, or installed with its
    /// relaunch postponed), until Sparkle's update session for it ends.
    private(set) var updateVersion: String?
    /// What an installed update's postponed relaunch waits for, or `nil` when none is postponed.
    private(set) var relaunchHold: RelaunchHold?
    /// Whether an installed update's relaunch is postponed.
    var isRelaunchPostponed: Bool { relaunchHold != nil }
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

    /// The app is quitting: a postponed relaunch doesn't go ahead, so the app stays quit.
    func dropPostponedRelaunch() {
        let wasPostponed = isRelaunchPostponed
        endPostponement()
        if wasPostponed { updateVersion = nil }
    }

    /// Lets Sparkle relaunch, once, as soon as no batch runs and Keep Awake is off.
    private func relaunchWhenIdle() {
        busyWait?.cancel()
        busyWait = Task { [weak self, coordinator, keepAwake] in
            let holds = Observations { Self.hold(coordinator: coordinator, keepAwake: keepAwake) }
            for await hold in holds {
                guard !Task.isCancelled, let self, isRelaunchPostponed else { return }
                if let hold {
                    relaunchHold = hold
                } else {
                    let relaunch = postponedRelaunch
                    endPostponement()
                    updateVersion = nil
                    relaunch?()
                    return
                }
            }
        }
    }

    /// Keep Awake comes first: it ends only when turned off.
    private static func hold(coordinator: Coordinator, keepAwake: KeepAwakeMonitor) -> RelaunchHold? {
        if keepAwake.isOn { .keepAwake } else if coordinator.isBatchRunning { .loginBatch } else { nil }
    }

    private func endPostponement() {
        busyWait?.cancel()
        busyWait = nil
        postponedRelaunch = nil
        relaunchHold = nil
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard let hold = Self.hold(coordinator: coordinator, keepAwake: keepAwake) else { return false }
        updateVersion = item.displayVersionString
        relaunchHold = hold
        postponedRelaunch = installHandler
        relaunchWhenIdle()
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if isRelaunchPostponed { updateVersion = nil }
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
