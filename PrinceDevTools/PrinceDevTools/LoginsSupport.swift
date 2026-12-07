import CloudLogins
import Foundation
import PanelKit
import SwiftUI

/// External links and System Settings panes opened by Cloud Logins UI.
enum LoginsLinks {
    /// The README's "Set up your logins" section, for Settings → Logins' Setup Guide.
    static let setupGuide = URL(string: "https://github.com/princelundgren/prince-devtools#set-up-your-logins")!
    /// System Settings → Notifications → PrinceDevTools.
    static let notificationSettings = URL(
        string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "com.princelundgren.princedevtools")")!
    /// System Settings → Privacy & Security → Automation.
    static let automationSettings = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation")!
}

extension ColourToken {
    var color: Color {
        switch self {
        case .expired: PanelTone.red.color
        case .expiring: PanelTone.yellow.color
        case .loggedIn: PanelTone.green.color
        case .running: PanelColor.running
        }
    }
}

/// Where keyboard focus is in the Logins view, as far as its keys need to know.
enum PanelFocus: Hashable {
    case tile(UUID)
    case textField(UUID, PanelTextField)

    var tile: UUID? {
        if case .tile(let id) = self { id } else { nil }
    }

    var isTextField: Bool {
        if case .textField = self { true } else { false }
    }
}

/// A text field in a tile, of the login it belongs to.
enum PanelTextField: Hashable {
    case hours, minutes, loggedInAt, customHours, sessionLength
}

/// The Logins view's default buttons: the one prominent button, the one Return triggers, and the
/// Set Timer whose Cancel Escape triggers, as the core decides them.
struct PanelDefaults {
    let prominent: ProminentAction?
    let onReturn: ProminentAction?
    let cancelledByEscape: UUID?

    init(keys: PanelKeyContext, openSetTimer: UUID?) {
        prominent = keys.prominent
        onReturn = if case .perform(let action) = panelKeyResponse(to: .returnKey, in: keys) { action } else { nil }
        cancelledByEscape = switch escapeResponse(openSetTimer: openSetTimer, tiles: keys.tiles) {
        case .cancelSetTimer(let id): id
        case .closePanel: nil
        }
    }
}

extension View {
    /// Return triggers this control while `isTarget`.
    func returnKey(_ isTarget: Bool) -> some View {
        keyboardShortcut(isTarget ? .defaultAction : nil)
    }

    /// Escape triggers this control while `isTarget`.
    func escapeKey(_ isTarget: Bool) -> some View {
        keyboardShortcut(isTarget ? .cancelAction : nil)
    }

    /// The view's one prominent button, on the Accent fill, or a bordered one.
    @ViewBuilder func prominent(_ isProminent: Bool) -> some View {
        if isProminent {
            buttonStyle(.borderedProminent).tint(PanelColor.accent)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// A panel tile's frame: its padding and rounded fill, the same for login and preset tiles.
    func tileFrame(_ fill: AnyShapeStyle) -> some View {
        padding(8)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A tile's fill: a tint of `colour`, or a system fill without one, a step stronger while the
/// pointer is on a tile a click logs in.
func tileFill(colour: ColourToken?, isHovered: Bool) -> AnyShapeStyle {
    guard let colour else {
        return isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary)
    }
    return AnyShapeStyle(colour.color.opacity(isHovered ? 0.16 : 0.1))
}

/// A tile's first line as a control: the label alone, dimmed while pressed or disabled.
struct TileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.5)
    }
}

/// The visible Log In on a due tile, or under the pointer on any tile a click logs in.
struct LogInLabel: View {
    let isProminent: Bool

    var body: some View {
        Text("Log In")
            .bold(isProminent)
            .foregroundStyle(.primary)
    }
}
