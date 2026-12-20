import SessionRestore
import SwiftUI

/// Settings → Sessions: automatic snapshot schedule and optional CLI executable path overrides.
struct SessionsSettingsPane: View {
    let sessions: SessionRestoreMonitor

    var body: some View {
        Form {
            Section("Snapshots") {
                Toggle(
                    "Snapshot running sessions automatically",
                    isOn: Binding(
                        get: { sessions.settings.autoSnapshotEnabled },
                        set: { sessions.setAutoSnapshotEnabled($0) }))

                Stepper(
                    "Every \(sessions.settings.snapshotIntervalMinutes) min",
                    value: Binding(
                        get: { sessions.settings.snapshotIntervalMinutes },
                        set: { sessions.setSnapshotInterval($0) }),
                    in: SessionRestoreSettings.minIntervalMinutes...SessionRestoreSettings.maxIntervalMinutes)
                    .disabled(!sessions.settings.autoSnapshotEnabled)

                SettingsNote(
                    "Snapshots inspect running Claude Code, Kiro CLI, and Antigravity processes in Orca and Herdr.app without spawning subprocesses. Automatic snapshots preserve your saved list when zero sessions are running and merge live sessions after a reboot until prior-boot sessions are restored or replaced with Save Now.")
            }

            Section("Terminal CLI Overrides") {
                CommitField(
                    "orca path",
                    text: sessions.settings.orcaPathOverride,
                    prompt: "/usr/local/bin/orca",
                    commit: { value in
                        sessions.setOrcaPathOverride(value)
                        return true
                    })
                CommitField(
                    "hc path",
                    text: sessions.settings.hcPathOverride,
                    prompt: "~/.local/bin/hc",
                    commit: { value in
                        sessions.setHcPathOverride(value)
                        return true
                    })
                CommitField(
                    "herdr-app path",
                    text: sessions.settings.herdrAppPathOverride,
                    prompt: "~/.local/bin/herdr-app",
                    commit: { value in
                        sessions.setHerdrAppPathOverride(value)
                        return true
                    })
                SettingsNote(
                    "Leave blank to auto-detect from ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, and PATH. Terminal CLIs are invoked only when you click Restore.")
            }
        }
        .formStyle(.grouped)
    }
}
