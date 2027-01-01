import AIUsage
import SwiftUI

/// Settings → AI Usage: refresh interval, warning/critical thresholds, and multi-account
/// configuration for Claude, Kiro, and Gemini (Antigravity).
struct AIUsageSettingsPane: View {
    let aiUsage: AIUsageMonitor

    @State private var newProvider: AIProvider = .claude
    @State private var newLabel = ""
    @State private var newSourcePath = ""

    var body: some View {
        Form {
            Section("Refresh & Thresholds") {
                Stepper(
                    "Refresh every \(aiUsage.settings.refreshIntervalMinutes) min",
                    value: Binding(
                        get: { aiUsage.settings.refreshIntervalMinutes },
                        set: { aiUsage.setRefreshInterval($0) }),
                    in: AIUsageSettings.refreshRange,
                    step: 5)
                Stepper(
                    "Yellow warning at \(aiUsage.settings.warningThresholdPercent) %",
                    value: Binding(
                        get: { aiUsage.settings.warningThresholdPercent },
                        set: { aiUsage.setWarningThreshold($0) }),
                    in: AIUsageSettings.warningRange,
                    step: 5)
                Stepper(
                    "Red alert at \(aiUsage.settings.criticalThresholdPercent) %",
                    value: Binding(
                        get: { aiUsage.settings.criticalThresholdPercent },
                        set: { aiUsage.setCriticalThreshold($0) }),
                    in: max(
                        AIUsageSettings.criticalRange.lowerBound,
                        aiUsage.settings.warningThresholdPercent)...AIUsageSettings.criticalRange.upperBound,
                    step: 5)
                SettingsNote(
                    "AI Usage refreshes on a low-frequency timer while the Mac is awake and raises a panel and menu bar alert when an enabled account crosses these thresholds. No macOS notifications are sent.")
            }

            Section("Accounts") {
                ForEach(aiUsage.settings.accounts) { account in
                    accountRow(account)
                }
                SettingsNote(
                    "Claude is off until you turn it on. It then reads Claude Code's sign-in token and asks Anthropic for your usage, identifying itself as Claude Code. Anthropic's terms restrict other apps from using that sign-in, so turning it on is at your own risk.")
            }

            Section("Add Extra Account") {
                Picker("Provider", selection: $newProvider) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                TextField("Label", text: $newLabel, prompt: Text("e.g. Work"))
                TextField(
                    "Path",
                    text: $newSourcePath,
                    prompt: Text(newProvider.sourcePathPlaceholder))
                HStack {
                    Spacer()
                    Button("Add Account") {
                        aiUsage.addAccount(
                            provider: newProvider,
                            label: newLabel,
                            sourcePath: newSourcePath)
                        newLabel = ""
                        newSourcePath = ""
                    }
                    .disabled(!AIUsageSettings.isValidSourcePath(newSourcePath))
                }
                SettingsNote(
                    "Point Claude to a custom CLAUDE_CONFIG_DIR, Kiro to a custom KIRO_DATA_DIR or data.sqlite3 file, or Gemini (Antigravity) to an OAuth credentials JSON file.")
            }
        }
        .formStyle(.grouped)
    }

    private func accountRow(_ account: AIAccountConfig) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if account.isAutoDiscovered {
                    Text("\(account.provider.displayName) (Default)")
                        .font(.body)
                } else {
                    CommitField(
                        "Account label",
                        text: account.label,
                        prompt: account.provider.shortName,
                        commit: { aiUsage.renameAccount(account.id, label: $0) })
                        .labelsHidden()
                }
                if let path = account.sourcePath {
                    Text("\(account.provider.shortName) · \(path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Auto-discovered local profile")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle(
                "Enable \(AIUsageText.displayTitle(for: account))",
                isOn: Binding(
                    get: { account.isEnabled },
                    set: { aiUsage.setAccountEnabled(account.id, enabled: $0) }))
                .labelsHidden()
            if !account.isAutoDiscovered {
                Button(role: .destructive) {
                    aiUsage.removeAccount(account.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove account")
                .accessibilityLabel("Remove \(AIUsageText.displayTitle(for: account))")
            }
        }
    }
}
