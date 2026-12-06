/// One item of the status item's right-click menu.
public enum RightClickMenuItem: Equatable, Sendable {
    /// **Log In** when `count == 1`, **Log In to N Due** when `count >= 2`.
    case logInToDue(count: Int)
    case installUpdate(version: String)
    case settings
    case checkForUpdates
    case quit
    case separator

    /// The item's title, in title case; empty for a separator.
    public var title: String {
        switch self {
        case .logInToDue(let count): dueActionTitle(for: count) ?? ""
        case .installUpdate(let version): "Install Update \(version)…"
        case .settings: "Settings…"
        case .checkForUpdates: "Check for Updates…"
        case .quit: "Quit PrinceDevTools"
        case .separator: ""
        }
    }

    /// The key that triggers the item with ⌘, or an empty string for none.
    public var keyEquivalent: String {
        switch self {
        case .settings: ","
        case .quit: "q"
        case .logInToDue, .installUpdate, .checkForUpdates, .separator: ""
        }
    }
}

/// Whether the Logins second view shows the **Log In to N Due** button: when 2 or more due logins
/// are not currently running or queued (hidden when `N == 1` because that single due tile's own
/// **Log In** is visible directly beside it, and hidden when `N == 0`).
public func showsLogInToDue(actionableDueCount: Int) -> Bool {
    actionableDueCount >= 2
}

/// The right-click menu's items, in order. `actionableDueCount` is the number of due logins not
/// currently running or queued (**Log In** when 1, **Log In to N Due** when ≥2, hidden when 0).
/// `updateVersion` is the waiting update's, or `nil`; Install Update is left out once its relaunch
/// is postponed.
public func rightClickMenu(
    actionableDueCount: Int,
    updateVersion: String?,
    isRelaunchPostponed: Bool
) -> [RightClickMenuItem] {
    var actions: [RightClickMenuItem] = []
    if actionableDueCount >= 1 { actions.append(.logInToDue(count: actionableDueCount)) }
    if let updateVersion, !isRelaunchPostponed { actions.append(.installUpdate(version: updateVersion)) }
    if !actions.isEmpty { actions.append(.separator) }
    return actions + [.settings, .separator, .checkForUpdates, .separator, .quit]
}
