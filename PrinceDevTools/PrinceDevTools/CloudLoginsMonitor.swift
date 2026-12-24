import AppKit
import CloudLogins
import Observation
import UserNotifications

/// Drives `CloudLogins.Coordinator` with real macOS services: dynamic FSEvents watchers (only for
/// currently tracked CLI kinds), a single deadline timer with App Nap assertion while timed logins
/// are tracked, notification authorization/delivery (deferred until ≥1 login is tracked), and
/// clock/time-zone change handling. Completely idle when zero logins are tracked.
@MainActor
@Observable
final class CloudLoginsMonitor: NSObject, UNUserNotificationCenterDelegate {
    private static let tickTolerance: TimeInterval = 1
    private static let notificationsBannerDismissedKey = "cloudLogins.notificationsBannerDismissed"

    let coordinator: Coordinator
    /// The user's home directory, abbreviated to `~` in Settings config-file notes.
    let homeDirectory: URL
    /// Whether the Logins second view is currently shown in the panel.
    private(set) var isViewShown = false
    /// Whether macOS notification permission is denied (checked only once ≥1 login is tracked).
    private(set) var notificationsAreOff = false
    /// Whether the Logins view closed after showing the Notifications off banner.
    private(set) var isNotificationsBannerDismissed =
        UserDefaults.standard.bool(forKey: CloudLoginsMonitor.notificationsBannerDismissedKey)

    /// Whether the popover panel is open.
    var isPanelShown = false
    /// Whether the Settings window is open.
    var isSettingsShown = false
    /// Opens the panel directly on the Logins second view (invoked on notification body click while running).
    @ObservationIgnored var openLoginsView: (() -> Void)?
    /// Opens the panel on the Build Folders view (invoked on a low-disk notification click while running).
    @ObservationIgnored var openBuildFoldersView: (() -> Void)?
    /// Handles notification responses belonging to Keep Awake (category + action + launch flag).
    @ObservationIgnored var handleKeepAwakeNotification: ((String, String, Bool) -> Bool)?

    @ObservationIgnored private let runner: PosixProcessRunner
    @ObservationIgnored private let awsCacheDirectory: URL
    @ObservationIgnored private var tickTimer: Timer?
    /// Held while a deadline timer is armed so App Nap doesn't delay a windowless menu bar app.
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var awsCacheWatcher: DirectoryWatcher?
    @ObservationIgnored private var gcloudConfigWatcher: DirectoryWatcher?
    @ObservationIgnored private var azureConfigWatcher: DirectoryWatcher?
    @ObservationIgnored private var hasRequestedNotificationAuth = false
    @ObservationIgnored private var launchNotificationID: String?
    @ObservationIgnored private var suppressNextLaunchOpen = false
    @ObservationIgnored private var readyTask: Task<Void, Never>?
    @ObservationIgnored private var systemObservers: [NSObjectProtocol] = []

    override init() {
        let environment = ProcessInfo.processInfo.environment
        let runner = PosixProcessRunner()
        self.runner = runner
        let pathResolver = ShellPathResolver(runner: runner, shell: Self.loginShell(), environment: environment)
        let approvals = UserDefaultsApprovals()
        let queue = LoginQueue(
            runner: runner, pathResolver: pathResolver, terminal: TerminalOpener(), approvals: approvals)
        let home = URL(
            filePath: environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory(),
            directoryHint: .isDirectory)
        homeDirectory = home
        awsCacheDirectory = home.appending(path: ".aws/sso/cache", directoryHint: .isDirectory)
        let configPaths = ConfigPaths.standard(environment: environment)
        let azureProfile = AzureProfileFileReader(configDirectory: configPaths.azureConfig)
        coordinator = Coordinator(
            store: CloudLoginsStore(directory: Self.stateDirectory()),
            queue: queue,
            checker: DatabricksChecker(runner: runner, pathResolver: pathResolver),
            gcloudChecker: GcloudChecker(runner: runner, pathResolver: pathResolver),
            azureChecker: AzureChecker(runner: runner, pathResolver: pathResolver, profile: azureProfile),
            aws: AWSCacheFileReader(cacheDirectory: awsCacheDirectory),
            gcloud: GcloudCredentialsFileReader(configDirectory: configPaths.gcloudConfig),
            azure: azureProfile,
            notifier: SystemNotifier(),
            approvals: approvals,
            configPaths: configPaths,
            clock: Date.init)
        super.init()
        observeClockAndTimeZoneChanges()
        let ready = Task { await coordinator.start() }
        readyTask = ready
        Task {
            await ready.value
            observeTrackedLogins()
            observeWatchKinds()
            if !coordinator.model.state.logins.isEmpty {
                await coordinator.tick(calendar: .current)
            }
            observeTickDeadlines()
        }
    }

    /// Records whether the app was launched from a notification click and installs the
    /// `UNUserNotificationCenter` delegate before `applicationDidFinishLaunching` returns, so
    /// launch metadata is populated before any pending launch response can be delivered.
    func applicationDidFinishLaunching(launchNotification: Any?) {
        if let response = launchNotification as? UNNotificationResponse {
            launchNotificationID = response.notification.request.identifier
        } else if launchNotification != nil {
            suppressNextLaunchOpen = true
        }
        UNUserNotificationCenter.current().delegate = self
        SystemNotifier.registerCategories()
    }

    /// Called by `AppDelegate`'s `SystemPowerObserver` on wake (never `NSWorkspace.didWakeNotification`).
    func systemDidWake() {
        guard !coordinator.model.state.logins.isEmpty else { return }
        coordinator.systemDidWake()
        Task { await coordinator.tick(calendar: .current) }
    }

    func showView() {
        isViewShown = true
        coordinator.refresh()
    }

    func hideView() {
        isViewShown = false
    }

    func panelOpened() {
        isPanelShown = true
        if !coordinator.model.state.logins.isEmpty {
            coordinator.refresh()
        }
    }

    func panelClosed() {
        isPanelShown = false
        isViewShown = false
    }

    /// Kills any surviving CLI process groups on quit (`applicationWillTerminate`).
    func killAllProcesses() {
        runner.killAll()
    }

    /// Reads notification permission when at least one login is tracked. Turning notifications back
    /// on clears a previous banner dismissal so turning them off again surfaces it once more.
    func refreshNotificationPermission() async {
        guard !coordinator.model.state.logins.isEmpty else {
            notificationsAreOff = false
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAreOff = settings.authorizationStatus == .denied
        if !notificationsBannerStaysDismissed(isNotificationsBannerDismissed, notificationsAreOff: notificationsAreOff) {
            isNotificationsBannerDismissed = false
            UserDefaults.standard.removeObject(forKey: Self.notificationsBannerDismissedKey)
        }
    }

    /// The Logins view's banners, highest priority first (at most two).
    var panelBanners: [Banner] {
        CloudLogins.panelBanners(
            loadNotice: coordinator.loadNotice,
            saveFailure: coordinator.saveFailure,
            notificationsAreOff: notificationsAreOff,
            isNotificationsBannerDismissed: isNotificationsBannerDismissed)
    }

    func dismissNotificationsBanner() {
        isNotificationsBannerDismissed = true
        UserDefaults.standard.set(true, forKey: Self.notificationsBannerDismissedKey)
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let categoryIdentifier = response.notification.request.content.categoryIdentifier
        let actionIdentifier = response.actionIdentifier
        let requestIdentifier = response.notification.request.identifier
        let loginIDs = response.notification.request.content.userInfo[SystemNotifier.loginIDsKey] as? [String] ?? []
        await handleNotificationAction(
            categoryIdentifier: categoryIdentifier,
            actionIdentifier: actionIdentifier,
            requestIdentifier: requestIdentifier,
            loginIDs: loginIDs)
    }

    // MARK: Private

    private func handleNotificationAction(
        categoryIdentifier: String,
        actionIdentifier: String,
        requestIdentifier: String,
        loginIDs: [String]
    ) async {
        let isLaunchNotification: Bool
        if launchNotificationID == requestIdentifier {
            launchNotificationID = nil
            isLaunchNotification = true
        } else if suppressNextLaunchOpen {
            suppressNextLaunchOpen = false
            isLaunchNotification = true
        } else {
            isLaunchNotification = false
        }
        if categoryIdentifier == SystemNotifier.lowDiskCategory {
            if actionIdentifier == UNNotificationDefaultActionIdentifier, !isLaunchNotification { openBuildFoldersView?() }
            return
        }
        if handleKeepAwakeNotification?(categoryIdentifier, actionIdentifier, isLaunchNotification) == true {
            return
        }
        await readyTask?.value
        let tracked = Set(coordinator.model.state.logins.map(\.id))
        switch notificationAction(actionIdentifier: actionIdentifier, loginIDs: loginIDs) {
        case .logIn(let ids):
            let stillTracked = ids.filter(tracked.contains)
            if !stillTracked.isEmpty { coordinator.logIn(stillTracked) }
        case .customDone(let id):
            if tracked.contains(id) { coordinator.confirmCustomDone(id: id) }
        case .openLoginsView:
            guard !isLaunchNotification else { return }
            openLoginsView?()
        case nil:
            break
        }
    }

    private var shownTimes: ShownTimes {
        (isPanelShown || isSettingsShown) ? .all : .none
    }

    /// Requests notification authorization once the first login is tracked.
    private func observeTrackedLogins() {
        Task { [weak self] in
            let hasLogins = Observations { [weak self] in
                !(self?.coordinator.model.state.logins.isEmpty ?? true)
            }
            for await tracked in hasLogins {
                guard let self else { return }
                if tracked {
                    if !self.hasRequestedNotificationAuth {
                        self.hasRequestedNotificationAuth = true
                        await SystemNotifier.requestAuthorization()
                    }
                    await self.refreshNotificationPermission()
                } else {
                    self.notificationsAreOff = false
                }
            }
        }
    }

    /// Reconciles FSEvents watchers dynamically so only directories of currently tracked kinds are
    /// watched, and zero streams exist when zero logins are tracked.
    private func observeWatchKinds() {
        Task { [weak self] in
            let kinds = Observations { [weak self] in
                self?.coordinator.trackedWatchKinds ?? TrackedWatchKinds(hasAWS: false, hasGcloud: false, hasAzure: false)
            }
            for await tracked in kinds {
                self?.reconcileWatchers(for: tracked)
            }
        }
    }

    private func reconcileWatchers(for kinds: TrackedWatchKinds) {
        if kinds.hasAWS {
            if awsCacheWatcher == nil {
                awsCacheWatcher = DirectoryWatcher(directory: awsCacheDirectory) { [weak self] in
                    Task { await self?.coordinator.tick(calendar: .current) }
                }
            }
        } else {
            awsCacheWatcher?.stop()
            awsCacheWatcher = nil
        }

        if kinds.hasGcloud {
            if gcloudConfigWatcher == nil {
                gcloudConfigWatcher = DirectoryWatcher(
                    directory: coordinator.configPaths.gcloudConfig,
                    fileNames: gcloudCredentialsFileNames
                ) { [weak self] in
                    Task { await self?.coordinator.tick(calendar: .current) }
                }
            }
        } else {
            gcloudConfigWatcher?.stop()
            gcloudConfigWatcher = nil
        }

        if kinds.hasAzure {
            if azureConfigWatcher == nil {
                azureConfigWatcher = DirectoryWatcher(
                    directory: coordinator.configPaths.azureConfig,
                    fileNames: azureProfileFileNames
                ) { [weak self] in
                    Task { await self?.coordinator.tick(calendar: .current) }
                }
            }
        } else {
            azureConfigWatcher?.stop()
            azureConfigWatcher = nil
        }
    }

    private func observeTickDeadlines() {
        Task { [weak self] in
            let deadlines = Observations { [weak self] in
                self.flatMap { $0.coordinator.nextTickDeadline(shown: $0.shownTimes, calendar: .current) }
            }
            for await deadline in deadlines {
                self?.armTick(at: deadline)
            }
        }
    }

    private func armTick(at deadline: Date?) {
        tickTimer?.invalidate()
        tickTimer = nil
        guard let deadline else {
            if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
            return
        }
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Timing cloud logins and notifying before they expire")
        }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.coordinator.tick(calendar: .current) }
        }
        timer.tolerance = Self.tickTolerance
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func observeClockAndTimeZoneChanges() {
        let names: [Notification.Name] = [.NSSystemClockDidChange, .NSSystemTimeZoneDidChange]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.coordinator.model.state.logins.isEmpty else { return }
                    await self.coordinator.tick(calendar: .current)
                }
            }
            systemObservers.append(token)
        }
    }

    /// The user's login shell from the user database, since a GUI app may not have `SHELL`.
    private static func loginShell() -> URL {
        guard let entry = getpwuid(getuid()), let rawShell = entry.pointee.pw_shell else {
            return URL(filePath: "/bin/zsh")
        }
        let path = String(cString: rawShell)
        return URL(filePath: path.isEmpty ? "/bin/zsh" : path)
    }

    private static func stateDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: "PrinceDevTools", directoryHint: .isDirectory)
    }
}
