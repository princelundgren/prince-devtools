import SwiftUI

/// What an installed update's relaunch is waiting for.
public enum RelaunchHold: Sendable {
    case loginBatch
    case keepAwake
}

/// The update row's label for `version`, naming what holds its relaunch, if anything does.
public func panelFooterUpdateText(version: String, relaunchHold: RelaunchHold?) -> String {
    switch relaunchHold {
    case .loginBatch: "Version \(version) installs after the logins finish"
    case .keepAwake: "Version \(version) installs after Keep Awake is turned off"
    case nil: "Version \(version) is ready"
    }
}

/// The panel's foot: the update row while an update is ready (or its relaunch is held back), then
/// Settings on the left and Quit on the right.
public struct PanelFooter: View {
    private let updateVersion: String?
    private let relaunchHold: RelaunchHold?
    private let viewUpdate: () -> Void
    private let openSettings: () -> Void
    private let quit: () -> Void

    public init(
        updateVersion: String?,
        relaunchHold: RelaunchHold? = nil,
        viewUpdate: @escaping () -> Void,
        openSettings: @escaping () -> Void,
        quit: @escaping () -> Void
    ) {
        self.updateVersion = updateVersion
        self.relaunchHold = relaunchHold
        self.viewUpdate = viewUpdate
        self.openSettings = openSettings
        self.quit = quit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let updateVersion {
                Divider()
                HStack {
                    Text(panelFooterUpdateText(version: updateVersion, relaunchHold: relaunchHold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if relaunchHold == nil {
                        Button("View…", action: viewUpdate)
                    }
                }
            }
            Divider()
            HStack {
                FooterIconButton(title: "Settings…", systemImage: "gear", action: openSettings)
                Spacer()
                FooterIconButton(title: "Quit PrinceDevTools", systemImage: "power", action: quit)
            }
        }
    }
}

/// A plain secondary symbol whose whole 30 pt square takes the click, with its title as the
/// VoiceOver label and help tag.
private struct FooterIconButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityLabel(title)
        .help(title)
    }
}
