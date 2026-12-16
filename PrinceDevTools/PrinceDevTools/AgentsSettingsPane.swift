import AgentWatcher
import SwiftUI

/// Settings → Agents: menu bar attention toggle, optional `herdr-app` override, and extra
/// `CLAUDE_CONFIG_DIR` paths.
struct AgentsSettingsPane: View {
    let agents: AgentWatcherMonitor
    @State private var newConfigDir = ""

    var body: some View {
        Form {
            Section("Attention") {
                Toggle(
                    "Highlight menu bar icon when an agent is waiting",
                    isOn: Binding(
                        get: { agents.settings.showMenuBarAttention },
                        set: { agents.setShowMenuBarAttention($0) }))

                SettingsNote(
                    "Watches Herdr.app (~/.local/state/herdr-core/default/terminals.json) and Claude Code (~/.claude/sessions) using filesystem and process-exit events with no background polling.")
            }

            Section("Herdr CLI Override") {
                CommitField(
                    "herdr-app path",
                    text: agents.settings.herdrAppPathOverride,
                    prompt: "~/.local/bin/herdr-app",
                    commit: { value in
                        agents.setHerdrAppPathOverride(value)
                        return true
                    })
                SettingsNote(
                    "Leave blank to auto-detect from ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, and PATH. Invoked only when you click Focus.")
            }

            Section("Extra Claude Config Directories") {
                if agents.settings.extraClaudeConfigDirs.isEmpty {
                    Text("Only ~/.claude is watched by default.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(agents.settings.extraClaudeConfigDirs, id: \.self) { dir in
                        HStack {
                            Text(dir)
                                .font(.body.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                let updated = agents.settings.extraClaudeConfigDirs.filter { $0 != dir }
                                agents.setExtraClaudeConfigDirs(updated)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                HStack {
                    TextField("CLAUDE_CONFIG_DIR path", text: $newConfigDir, prompt: Text("~/.claude-work"))
                        .onSubmit(addConfigDir)
                    Button("Add", action: addConfigDir)
                        .disabled(newConfigDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                SettingsNote(
                    "Add extra CLAUDE_CONFIG_DIR paths if you run standalone Claude Code profiles outside ~/.claude. Updating the list immediately re-attaches watchers and rescans.")
            }
        }
        .formStyle(.grouped)
    }

    private func addConfigDir() {
        let trimmed = newConfigDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = agents.settings.extraClaudeConfigDirs
        if !updated.contains(trimmed) {
            updated.append(trimmed)
            agents.setExtraClaudeConfigDirs(updated)
        }
        newConfigDir = ""
    }
}
