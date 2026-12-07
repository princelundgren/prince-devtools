import SwiftUI

/// The update row's label for `version`, depending on whether its relaunch waits for a login batch.
public func panelFooterUpdateText(version: String, isRelaunchPostponed: Bool) -> String {
    if isRelaunchPostponed {
        "Version \(version) installs after the logins finish"
    } else {
        "Version \(version) is ready"
    }
}

/// The panel's foot: the update row while an update is ready (or waiting to relaunch after a login
/// batch), then Settings on the left and Quit on the right.
public struct PanelFooter: View {
    private let updateVersion: String?
    private let isRelaunchPostponed: Bool
    private let viewUpdate: () -> Void
    private let openSettings: () -> Void
    private let quit: () -> Void

    public init(
        updateVersion: String?,
        isRelaunchPostponed: Bool = false,
        viewUpdate: @escaping () -> Void,
        openSettings: @escaping () -> Void,
        quit: @escaping () -> Void
    ) {
        self.updateVersion = updateVersion
        self.isRelaunchPostponed = isRelaunchPostponed
        self.viewUpdate = viewUpdate
        self.openSettings = openSettings
        self.quit = quit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let updateVersion {
                Divider()
                HStack {
                    Text(panelFooterUpdateText(version: updateVersion, isRelaunchPostponed: isRelaunchPostponed))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !isRelaunchPostponed {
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
