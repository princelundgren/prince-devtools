import BuildFolders
import CloudLogins
import Foundation
import KeepAwake
import SystemHealth
import UserNotifications

/// Posts Cloud Logins, Keep Awake and low-disk-space notifications and registers their
/// notification categories. Each Cloud Logins notification carries the ids of its logins so
/// notification actions act on them.
struct SystemNotifier: Notifying {
    /// The `userInfo` key holding the notification's login ids, as strings.
    static let loginIDsKey = "loginIDs"
    /// The category of the low-disk-space notification, which has no actions.
    static let lowDiskCategory = "SYSTEM_HEALTH_LOW_DISK"
    private static let expiringCategory = "CLOUD_LOGINS_EXPIRING"
    private static let customDoneCategory = "CLOUD_LOGINS_CUSTOM_DONE"
    private static let approvalNeededCategory = "CLOUD_LOGINS_APPROVAL_NEEDED"
    private static let saveFailedCategory = "CLOUD_LOGINS_SAVE_FAILED"

    /// Registers every category the app posts, with **Log In**, **Done**, **Turn On**, and
    /// **Turn Off** actions. Approval notifications carry no **Run It** action so
    /// clicking the body opens the Logins view beside the escaped command.
    static func registerCategories() {
        let logIn = UNNotificationAction(identifier: NotificationActionID.logIn, title: "Log In", options: [])
        let done = UNNotificationAction(identifier: NotificationActionID.done, title: "Done", options: [])
        let turnOn = UNNotificationAction(identifier: KeepAwakeNotificationID.turnOnAction, title: "Turn On", options: [])
        let turnOff = UNNotificationAction(identifier: KeepAwakeNotificationID.turnOffAction, title: "Turn Off", options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: expiringCategory, actions: [logIn], intentIdentifiers: []),
            UNNotificationCategory(identifier: customDoneCategory, actions: [done], intentIdentifiers: []),
            UNNotificationCategory(identifier: approvalNeededCategory, actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: saveFailedCategory, actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: lowDiskCategory, actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: KeepAwakeNotificationID.scheduleOnCategory, actions: [turnOn], intentIdentifiers: []),
            UNNotificationCategory(identifier: KeepAwakeNotificationID.scheduleOffCategory, actions: [turnOff], intentIdentifiers: []),
            UNNotificationCategory(identifier: KeepAwakeNotificationID.infoCategory, actions: [], intentIdentifiers: []),
        ])
    }

    /// Asks for permission to show alerts and play sounds. Only called once at least one login is
    /// tracked, Keep Awake needs to notify or disk space drops low.
    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func postKeepAwakeNotice(_ notice: Notice) async {
        let model = KeepAwakeText.notificationContent(for: notice)
        await post(title: model.title, body: model.body, category: model.categoryIdentifier)
    }

    /// Posts the notification for a drop to `freeBytes`, naming the largest folders of `scan` if it
    /// arrived in time. Asks for permission first if macOS hasn't been asked yet, and waits for the
    /// answer.
    static func postLowDisk(freeBytes: UInt64, buildFolders scan: BuildFolderScan?) async {
        await requestAuthorization()
        let content = HealthText.lowDiskNotification(freeBytes: freeBytes, locale: .current)
        let body = BuildFolderText.lowDiskBody(content.body, scan: scan, locale: .current)
        await post(title: content.title, body: body, category: lowDiskCategory)
    }

    func postExpiryNotification(logins: [Login]) async {
        let content = expiryNotificationContent(logins, now: Date(), locale: .current)
        await Self.post(title: content.title, body: content.body, category: Self.expiringCategory, ids: content.ids)
    }

    func postCustomDone(login: Login) async {
        let content = customDoneContent(login)
        await Self.post(title: content.title, body: content.body, category: Self.customDoneCategory, ids: [login.id])
    }

    func postApprovalNeeded(login: Login) async {
        let content = customApprovalContent(login)
        await Self.post(title: content.title, body: content.body, category: Self.approvalNeededCategory, ids: [login.id])
    }

    func postSaveFailed(reason: String) async {
        await Self.post(
            title: "Your changes couldn't be saved",
            body: "\(reason)\nThey'll be lost when PrinceDevTools quits.",
            category: Self.saveFailedCategory, ids: [])
    }

    /// A notification that can't be posted, such as when permission is denied, is dropped: the
    /// menu bar still shows the state.
    private static func post(title: String, body: String, category: String, ids: [UUID]? = nil) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category
        if let ids {
            content.userInfo = [loginIDsKey: ids.map(\.uuidString)]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
