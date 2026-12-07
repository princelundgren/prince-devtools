import CloudLogins
import Foundation
import KeepAwake
import UserNotifications

/// Posts Cloud Logins notifications and registers shared notification categories for Cloud Logins
/// and Keep Awake. Each Cloud Logins notification carries the ids of its logins so notification
/// actions act on them.
struct SystemNotifier: Notifying {
    /// The `userInfo` key holding the notification's login ids, as strings.
    static let loginIDsKey = "loginIDs"
    private static let expiringCategory = "CLOUD_LOGINS_EXPIRING"
    private static let customDoneCategory = "CLOUD_LOGINS_CUSTOM_DONE"
    private static let approvalNeededCategory = "CLOUD_LOGINS_APPROVAL_NEEDED"
    private static let saveFailedCategory = "CLOUD_LOGINS_SAVE_FAILED"

    /// Registers every category Cloud Logins and Keep Awake post, with **Log In**, **Done**,
    /// **Turn On**, and **Turn Off** actions. Approval notifications carry no **Run It** action so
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
            UNNotificationCategory(identifier: KeepAwakeNotificationID.scheduleOnCategory, actions: [turnOn], intentIdentifiers: []),
            UNNotificationCategory(identifier: KeepAwakeNotificationID.scheduleOffCategory, actions: [turnOff], intentIdentifiers: []),
            UNNotificationCategory(identifier: KeepAwakeNotificationID.infoCategory, actions: [], intentIdentifiers: []),
        ])
    }

    /// Asks for permission to show alerts and play sounds. Only called once at least one login is
    /// tracked or Keep Awake needs to notify.
    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func postExpiryNotification(logins: [Login]) async {
        let content = expiryNotificationContent(logins, now: Date(), locale: .current)
        await post(title: content.title, body: content.body, category: Self.expiringCategory, ids: content.ids)
    }

    func postCustomDone(login: Login) async {
        let content = customDoneContent(login)
        await post(title: content.title, body: content.body, category: Self.customDoneCategory, ids: [login.id])
    }

    func postApprovalNeeded(login: Login) async {
        let content = customApprovalContent(login)
        await post(title: content.title, body: content.body, category: Self.approvalNeededCategory, ids: [login.id])
    }

    func postSaveFailed(reason: String) async {
        await post(
            title: "Your changes couldn't be saved",
            body: "\(reason)\nThey'll be lost when PrinceDevTools quits.",
            category: Self.saveFailedCategory, ids: [])
    }

    /// A notification that can't be posted, such as when permission is denied, is dropped: the
    /// menu bar still shows the state.
    private func post(title: String, body: String, category: String, ids: [UUID]) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = [Self.loginIDsKey: ids.map(\.uuidString)]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
