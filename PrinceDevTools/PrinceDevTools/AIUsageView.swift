import AIUsage
import PanelKit
import SwiftUI

/// The AI Usage second view: per-account quota bars for Claude, Kiro, and Gemini (Antigravity),
/// with a manual Refresh button and a quiet empty/unconfigured state.
struct AIUsageView: View {
    let aiUsage: AIUsageMonitor
    let openAIUsageSettings: () -> Void

    var body: some View {
        let anyEnabled = aiUsage.statuses.contains { $0.config.isEnabled }
        let visible = aiUsage.statuses.filter {
            $0.config.isEnabled
                && ($0.lastSnapshot != nil || $0.state != .notConfigured || !$0.config.isAutoDiscovered)
        }
        let claudeEnabled = aiUsage.statuses.contains { $0.config.provider == .claude && $0.config.isEnabled }
        VStack(alignment: .leading, spacing: 10) {
            header

            if !anyEnabled {
                emptyState(
                    title: "AI Usage is turned off",
                    detail: "Enable an account in Settings to track usage.",
                    buttonTitle: "Open Settings…")
            } else if visible.isEmpty {
                emptyState(
                    title: "No signed-in AI accounts",
                    detail: claudeEnabled
                        ? "Sign in to Claude Code, Kiro CLI, or Antigravity, or add an account in Settings."
                        : "Sign in to Kiro CLI or Antigravity, or turn on Claude in Settings.",
                    buttonTitle: "Open Settings…")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(visible) { status in
                            accountCard(status)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
    }

    private var header: some View {
        ZStack {
            ListHeader(title: AIUsageCard.title, back: aiUsage.hideView)
            HStack {
                Spacer()
                if aiUsage.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 6)
                } else {
                    Button(action: aiUsage.refreshNow) {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .padding(.trailing, 6)
                    .help("Refresh AI usage")
                    .accessibilityLabel("Refresh AI usage")
                }
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func accountCard(_ status: AIAccountStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: status.config.provider.symbolName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(AIUsageText.displayTitle(for: status.config))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if let plan = status.lastSnapshot?.planName {
                    Text(plan)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let snapshot = status.lastSnapshot, !snapshot.windows.isEmpty {
                ForEach(snapshot.windows) { window in
                    windowRow(window)
                }
            }

            if status.state == .needsKeychainAccess {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Keychain access is needed to read \(status.config.provider.shortName)'s OAuth token.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Keychain Access") {
                        aiUsage.unlockKeychain(for: status.id)
                    }
                    .controlSize(.small)
                    .disabled(aiUsage.isRefreshing)
                }
            } else if let note = statusNote(for: status) {
                Text(note.text)
                    .font(.caption)
                    .foregroundStyle(note.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.45)))
    }

    private func windowRow(_ window: AIUsageWindow) -> some View {
        let tone = panelTone(aiUsage.settings.tone(for: window.usedPercent))
        let pct = Int(window.usedPercent.rounded())
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.label)
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(pct) %")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(tone == .green ? Color.primary : tone.color)
            }
            ProgressView(value: window.usedPercent, total: 100)
                .tint(tone.color)
                .controlSize(.small)
                .accessibilityHidden(true)
            if window.detail != nil || window.resetsAt != nil {
                HStack {
                    if let detail = window.detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let resetsAt = window.resetsAt,
                       let countdown = AIUsageText.resetCountdown(until: resetsAt)
                    {
                        Text(countdown)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func statusNote(for status: AIAccountStatus) -> (text: String, color: Color)? {
        switch status.state {
        case .idle, .loading:
            return status.lastSnapshot == nil ? ("Checking…", .secondary) : nil
        case .loaded:
            return status.lastSnapshot?.windows.isEmpty == true ? ("No quota windows reported.", .secondary) : nil
        case .notConfigured:
            guard !status.config.isAutoDiscovered else { return nil }
            if let path = status.config.sourcePath, !path.isEmpty {
                return ("No credentials found at \(path).", .secondary)
            }
            return ("No credentials found.", .secondary)
        case .needsKeychainAccess:
            return nil
        case .needsSignIn(let message):
            return (message, PanelTone.yellow.color)
        case .rateLimited(let retryAfter):
            if let retryAfter, let countdown = AIUsageText.retryCountdown(until: retryAfter) {
                return ("Rate limited · \(countdown)", PanelTone.yellow.color)
            }
            return ("Rate limited by provider.", PanelTone.yellow.color)
        case .error(let message):
            return (message, PanelTone.red.color)
        }
    }

    private func emptyState(title: String, detail: String, buttonTitle: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(buttonTitle, action: openAIUsageSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}
