import AppKit
import Foundation
import KeepAwake
import notify
import Observation
import ServiceManagement
import UserNotifications

/// Drives `KeepAwake.Controller` with macOS services: privileged `SMAppService.daemon` helper,
/// always-on Darwin `prefschange` observation (zero idle cost), battery/Low Power Mode observers
/// while On, one-shot timers, notifications, and launch-at-login / power-off handling.
@MainActor
@Observable
final class KeepAwakeMonitor {
    private static let prefsChangeKey = "com.apple.system.powermanagement.prefschange"

    private(set) var controller: Controller
    /// Whether the Keep Awake second view is currently shown in the panel.
    private(set) var isViewShown = false
    /// Whether the last helper `keepAwake` or `allowSleep` call failed; cleared on the next success or toggle.
    private(set) var changeFailed = false
    /// Updated once per second while the panel is open and a countdown timer is active.
    private(set) var now = Date()

    /// Opens the panel directly on the Keep Awake second view (invoked on notification body click while running).
    @ObservationIgnored var openKeepAwakeView: (() -> Void)?

    @ObservationIgnored private let store = KeepAwakeStore()
    @ObservationIgnored private let helper = KeepAwakeHelperClient()
    @ObservationIgnored private let power = KeepAwakePowerMonitor()
    @ObservationIgnored private let timers = KeepAwakeTimers()
    @ObservationIgnored private var pendingEvents: [Event] = []
    @ObservationIgnored private var isHandling = false
    @ObservationIgnored private var prefsChangeToken: Int32?
    @ObservationIgnored private var systemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var countdownTimer: Timer?
    @ObservationIgnored private var isPanelShown = false
    @ObservationIgnored private var hasRequestedNotificationAuth = false
    @ObservationIgnored private var preserveChangeFailedOnAdopt = false
    @ObservationIgnored private var sentKeepAwakeInReadFlag = false
    /// `nil` when `kern.bootsessionuuid` couldn't be read at launch.
    @ObservationIgnored private let bootSession = BootSession.current()

    var isOn: Bool { controller.isOn }
    var isProtected: Bool { controller.isProtected }

    init() {
        controller = Controller(state: store.state, preferences: store.preferences, helper: helper.status)
        helper.onReply = { [weak self] call, ok in self?.helperReplied(call, ok: ok) }
        helper.onInterruption = { [weak self] in
            self?.refreshHelperStatus()
            self?.readFlag()
            self?.send(.helperInterrupted)
        }
        helper.onVersionMismatch = { [weak self] in self?.send(.helperOutdated) }
        helper.onStatusChange = { [weak self] status in self?.send(.helper(status)) }
        timers.onBatteryCheck = { [weak self] in self?.batteryCheckDue() }
        timers.onKeepAwakeEnd = { [weak self] in self?.keepAwakeEndDue() }
        timers.onBoundary = { [weak self] boundary in self?.boundaryDue(boundary) }
    }

    func start() {
        observeSystemEvents()
        let flag = SleepFlagReader.read()
        if flag == nil {
            keepAwakeLog.fault("Couldn't read the sleep flag at launch; taking it as off")
        }
        let lastBootSession = store.lastBootSession
        if bootSession == nil {
            keepAwakeLog.fault("Couldn't read kern.bootsessionuuid; taking this launch as the last one's boot")
        }
        let build = Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String
        let info = LaunchInfo(
            flagOn: flag ?? false,
            buildChanged: build != store.lastBuild,
            bootSession: bootSession ?? lastBootSession ?? UUID(),
            lastBootSession: lastBootSession,
            cleanQuit: store.cleanQuit,
            readings: KeepAwakePowerMonitor.readings())
        store.cleanQuit = false
        store.lastBuild = build
        if let bootSession {
            store.lastBootSession = bootSession
        }
        send(.launched(info))
    }

    func toggle() {
        changeFailed = false
        preserveChangeFailedOnAdopt = false
        refreshHelperStatus()
        send(.tapped(KeepAwakePowerMonitor.readings()))
    }

    func pick(_ duration: KeepAwakeDuration) {
        changeFailed = false
        preserveChangeFailedOnAdopt = false
        now = Date()
        refreshHelperStatus()
        send(.picked(duration, KeepAwakePowerMonitor.readings()))
    }

    func updatePreferences(_ preferences: Preferences) {
        send(.preferencesChanged(preferences))
    }

    func registerHelper() {
        helper.register()
    }

    func openLoginItems() {
        helper.openLoginItems()
    }

    func showView() {
        isViewShown = true
        now = Date()
        reconcileCountdownTimer()
    }

    func hideView() {
        isViewShown = false
    }

    func panelOpened() {
        isPanelShown = true
        now = Date()
        refreshHelperStatus()
        readFlag()
        reconcileCountdownTimer()
    }

    func panelClosed() {
        isPanelShown = false
        isViewShown = false
        reconcileCountdownTimer()
    }

    /// Called by `AppDelegate`'s `SystemPowerObserver` on wake.
    func systemDidWake() {
        refreshHelperStatus()
        readFlag()
        send(.woke(KeepAwakePowerMonitor.readings()))
    }

    func terminate() {
        send(.willTerminate)
        store.cleanQuit = true
    }

    /// Handles any notification response whose category belongs to Keep Awake so it never falls
    /// through to Cloud Logins.
    func handleNotification(
        categoryIdentifier: String,
        actionIdentifier: String,
        isLaunchNotification: Bool
    ) -> Bool {
        let isKeepAwakeCategory = categoryIdentifier == KeepAwakeNotificationID.scheduleOnCategory
            || categoryIdentifier == KeepAwakeNotificationID.scheduleOffCategory
            || categoryIdentifier == KeepAwakeNotificationID.infoCategory
        guard isKeepAwakeCategory
            || actionIdentifier == KeepAwakeNotificationID.turnOnAction
            || actionIdentifier == KeepAwakeNotificationID.turnOffAction
        else {
            return false
        }
        switch actionIdentifier {
        case KeepAwakeNotificationID.turnOnAction:
            changeFailed = false
            preserveChangeFailedOnAdopt = false
            refreshHelperStatus()
            send(.notificationAction(turnOn: true, KeepAwakePowerMonitor.readings()))
        case KeepAwakeNotificationID.turnOffAction:
            changeFailed = false
            preserveChangeFailedOnAdopt = false
            refreshHelperStatus()
            send(.notificationAction(turnOn: false, KeepAwakePowerMonitor.readings()))
        case UNNotificationDefaultActionIdentifier:
            if !isLaunchNotification {
                openKeepAwakeView?()
            }
        default:
            break
        }
        return true
    }

    private func refreshHelperStatus() {
        let current = helper.status
        if current != controller.helper {
            send(.helper(current))
        }
    }

    // MARK: - Event loop

    private func send(_ event: Event) {
        if isPanelShown { now = Date() }
        pendingEvents.append(event)
        guard !isHandling else { return }
        isHandling = true
        defer {
            isHandling = false
            reconcileCountdownTimer()
        }
        while !pendingEvents.isEmpty {
            let event = pendingEvents.removeFirst()
            for command in controller.handle(event, now: .now, calendar: .autoupdatingCurrent) {
                perform(command)
            }
        }
    }

    private func perform(_ command: Command) {
        switch command {
        case .registerHelper:
            helper.register()
        case .reregisterHelper:
            helper.reregister()
        case .openLoginItems:
            helper.openLoginItems()
        case .keepAwake:
            sentKeepAwakeInReadFlag = true
            helper.send(.keepAwake)
        case .allowSleep:
            helper.send(.allowSleep)
        case .reguard:
            helper.send(.reguard)
        case .observePower(true):
            power.start(
                onSourceChange: { [weak self] in self?.powerSourceChanged() },
                onLowPowerModeChange: { [weak self] on in self?.send(.lowPowerMode(on)) })
            sendPower { .power($0) }
        case .observePower(false):
            power.stop()
        case .holdActivity(let hold):
            timers.holdActivity(hold)
        case .armBatteryCheck(let seconds):
            timers.armBatteryCheck(in: seconds)
        case .armTimer(let end):
            timers.armKeepAwakeEnd(at: end)
        case .armBoundary(let boundary):
            timers.armBoundary(boundary)
        case .notify(let notice):
            if notice == .couldNotChange {
                changeFailed = true
            }
            Task { await Self.postNotification(notice) }
        case .requestNotificationAuthorization:
            guard !hasRequestedNotificationAuth else { return }
            hasRequestedNotificationAuth = true
            Task { await SystemNotifier.requestAuthorization() }
        case .setLaunchAtLogin(let enabled):
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                keepAwakeLog.error("Couldn't set launch at login to \(enabled): \(error, privacy: .public)")
            }
        case .installUpdate:
            // Updater observes `isOn` directly for Sparkle's postponed relaunch.
            break
        case .save:
            store.save(controller.state, controller.preferences)
        }
    }

    // MARK: - Observers

    private func observeSystemEvents() {
        var token: Int32 = 0
        let status = notify_register_dispatch(Self.prefsChangeKey, &token, .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.readFlag() }
        }
        if status == NOTIFY_STATUS_OK {
            prefsChangeToken = token
        } else {
            keepAwakeLog.error("Couldn't watch powermanagement prefschange: notify status \(status)")
        }

        let clockNames: [Notification.Name] = [.NSSystemClockDidChange, .NSSystemTimeZoneDidChange]
        for name in clockNames {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.send(.clockChanged(KeepAwakePowerMonitor.readings()))
                }
            }
            systemObservers.append(observer)
        }

        let powerOff = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.willPowerOff() }
        }
        systemObservers.append(powerOff)

        let becameActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHelperStatus() }
        }
        systemObservers.append(becameActive)
    }

    private func reconcileCountdownTimer() {
        let needsTick = isPanelShown && controller.isOn && controller.state.timerEnd != nil
        if needsTick {
            guard countdownTimer == nil else { return }
            now = Date()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.now = Date() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            countdownTimer = timer
        } else {
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
    }

    private func readFlag() {
        guard let flag = SleepFlagReader.read() else {
            keepAwakeLog.error("Couldn't read the sleep flag")
            return
        }
        send(.flagRead(flag))
    }

    private func sendPower(_ event: (PowerSnapshot) -> Event) {
        guard let power = KeepAwakePowerMonitor.power() else { return }
        send(event(power))
    }

    private func helperReplied(_ call: KeepAwakeHelperCall, ok: Bool) {
        if ok {
            if preserveChangeFailedOnAdopt && call == .keepAwake {
                preserveChangeFailedOnAdopt = false
            } else {
                changeFailed = false
                preserveChangeFailedOnAdopt = false
            }
        }
        if call == .reguard && !ok {
            keepAwakeLog.error("Couldn't guard the flag again after the helper was interrupted")
            send(.guardLost)
        } else {
            if !ok {
                changeFailed = true
            }
            send(.helperReplied(ok: ok))
        }
        sentKeepAwakeInReadFlag = false
        readFlag()
        if call == .allowSleep && !ok {
            preserveChangeFailedOnAdopt = sentKeepAwakeInReadFlag
        }
    }

    private func powerSourceChanged() {
        readFlag()
        sendPower { .power($0) }
    }

    private func batteryCheckDue() {
        readFlag()
        sendPower { .batteryCheckDue($0) }
    }

    private func keepAwakeEndDue() {
        readFlag()
        send(.timerFired)
    }

    private func boundaryDue(_ boundary: Boundary) {
        refreshHelperStatus()
        readFlag()
        send(.boundary(boundary, KeepAwakePowerMonitor.readings()))
    }

    private func willPowerOff() {
        guard let bootSession else {
            keepAwakeLog.error("No boot session to record at power-off")
            return
        }
        send(.willPowerOff(bootSession: bootSession))
    }

    private static func postNotification(_ notice: Notice) async {
        let model = KeepAwakeText.notificationContent(for: notice)
        let content = UNMutableNotificationContent()
        content.title = model.title
        content.body = model.body
        content.sound = .default
        content.categoryIdentifier = model.categoryIdentifier
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
