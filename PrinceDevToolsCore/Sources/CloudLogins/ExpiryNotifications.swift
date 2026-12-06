import Foundation
import UserNotifications

/// One grouped notification for logins that entered their notification window.
public struct ExpiryNotificationContent: Equatable, Sendable {
    public let title: String
    public let body: String
    /// The logins the notification's **Log In** action starts, in order.
    public let ids: [UUID]

    public init(title: String, body: String, ids: [UUID]) {
        self.title = title
        self.body = body
        self.ids = ids
    }
}

/// A notification's title and body.
public struct NotificationText: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// One login is named in the title; several are counted in the title and listed in the body.
public func expiryNotificationContent(_ logins: [Login], now: Date, locale: Locale) -> ExpiryNotificationContent {
    let ids = logins.map(\.id)
    if logins.count == 1, let login = logins.first {
        return ExpiryNotificationContent(
            title: "\(login.displayName) \(describe(login, now: now, locale: locale))",
            body: "Log in to renew it.",
            ids: ids)
    }
    let lines = logins.map { "\($0.displayName): \(describe($0, now: now, locale: locale))" }
    return ExpiryNotificationContent(
        title: "\(logins.count) logins need logging in",
        body: lines.joined(separator: "\n"),
        ids: ids)
}

/// Notification for a custom login waiting for the user's **Done**.
public func customDoneContent(_ login: Login) -> NotificationText {
    if case .custom(command: let command) = login.kind, let command, !command.isEmpty {
        return NotificationText(
            title: "\(login.displayName) is waiting in Terminal",
            body: "Finish the login there, then click Done.")
    }
    return NotificationText(
        title: "\(login.displayName) is waiting for you",
        body: "Log in your own way, then click Done.")
}

/// Notification for an unapproved custom command pausing a login/batch. Carries no **Run It**
/// action; clicking the body opens the panel on the Logins view beside the escaped command.
public func customApprovalContent(_ login: Login) -> NotificationText {
    NotificationText(
        title: "\(login.displayName) needs approval",
        body: "Open PrinceDevTools to review and run its command.")
}

/// Identifiers of the notification buttons the app registers.
public enum NotificationActionID {
    /// **Log In**, on an expiry notification.
    public static let logIn = "cloudLogins.logIn"
    /// **Done**, on a custom login waiting for the user.
    public static let done = "cloudLogins.customDone"
}

/// What the user asked for by clicking a notification or one of its buttons.
public enum NotificationAction: Equatable, Sendable {
    case logIn([UUID])
    case customDone(UUID)
    /// The notification body itself was clicked: open the panel on the Logins second view.
    case openLoginsView
}

/// Translates a notification response into an action. Clicking the notification body opens the
/// Logins view without running anything; dismissing returns `nil`.
public func notificationAction(actionIdentifier: String, loginIDs: [String]) -> NotificationAction? {
    let ids = loginIDs.compactMap(UUID.init(uuidString:))
    switch actionIdentifier {
    case NotificationActionID.logIn:
        return ids.isEmpty ? nil : .logIn(ids)
    case NotificationActionID.done:
        return ids.first.map(NotificationAction.customDone)
    case UNNotificationDefaultActionIdentifier:
        return .openLoginsView
    default:
        return nil
    }
}

private func describe(_ login: Login, now: Date, locale: Locale) -> String {
    switch timerState(for: login, now: now, leadTime: 0) {
    case .ok(let remaining), .expiring(let remaining):
        "expires in \(timeLeftText(remaining, locale: locale))"
    case .expired:
        "expired"
    case .unknown:
        "has no timer"
    }
}
