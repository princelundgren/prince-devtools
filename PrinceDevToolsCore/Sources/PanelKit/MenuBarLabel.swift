/// The symbol of the status item while a message is up.
let attentionSymbolName = "exclamationmark.triangle.fill"

/// The status item's attention severity when one or more messages are active.
public enum MenuBarAttention: Equatable, Sendable {
    /// Only warning (`.yellow`) messages are active.
    case yellow
    /// At least one `.red` message is active.
    case red
}

/// What the status item shows: a different symbol, not only a colour, while any message is up.
public struct MenuBarLabel: Equatable, Sendable {
    /// The SF Symbol the status item draws, or `nil` for the app's own mark.
    public let symbolName: String?
    /// The attention tone while a message is up, or `nil` when normal.
    public let attention: MenuBarAttention?
    /// True while a message is up.
    public var isAttention: Bool { attention != nil }
    /// What VoiceOver says for the status item.
    public let accessibilityLabel: String
}

/// The status item for the panel's `messages`; its accessibility label names the first one.
/// Renders yellow when only `.yellow` messages are present, and red when any `.red` message is present.
public func menuBarLabel(messages: [PanelMessage]) -> MenuBarLabel {
    guard let first = messages.first else {
        return MenuBarLabel(
            symbolName: nil, attention: nil,
            accessibilityLabel: "PrinceDevTools")
    }
    let attention: MenuBarAttention = messages.contains { $0.tone == .red } ? .red : .yellow
    return MenuBarLabel(
        symbolName: attentionSymbolName, attention: attention,
        accessibilityLabel: "PrinceDevTools: \(first.text)")
}
