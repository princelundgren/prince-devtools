import PanelKit
import SessionRestore
import SwiftUI

/// The Session Restore second view: lists saved agent sessions across Orca and Herdr.app with
/// live/restorable status, Save Now, Restore All, per-session Restore, and Clear Snapshot.
struct SessionsView: View {
    let sessions: SessionRestoreMonitor

    var body: some View {
        let saved = sessions.snapshot?.sessions ?? []
        let restorableCount = saved.filter {
            SessionRestoreText.status(
                for: $0,
                liveSessionIDs: sessions.liveSessionIDs,
                directoryExists: { sessions.existingDirectories.contains($0) }) == .restorable
        }.count

        VStack(alignment: .leading, spacing: 10) {
            header(restorableCount: restorableCount)

            if let banner = sessions.statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if saved.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(saved) { session in
                            sessionRow(session)
                        }
                    }
                }
                .frame(maxHeight: 340)

                footer
            }
        }
    }

    private func header(restorableCount: Int) -> some View {
        ZStack {
            ListHeader(title: SessionsCard.title, back: sessions.hideView)
            HStack(spacing: 8) {
                Spacer()
                if sessions.isRestoring {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Save Now", action: sessions.saveSnapshotNow)
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    if restorableCount > 0 {
                        Button(SessionRestoreText.restoreButtonTitle(restorableCount: restorableCount)) {
                            sessions.restoreAll()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.bottom, 4)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No saved agent sessions")
                .font(.subheadline.weight(.medium))
            Text("Start Claude Code, Kiro CLI, or Antigravity in Orca or Herdr.app and click Save Now (or wait for an automatic snapshot).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sessionRow(_ session: SavedSession) -> some View {
        let status = SessionRestoreText.status(
            for: session,
            liveSessionIDs: sessions.liveSessionIDs,
            directoryExists: { sessions.existingDirectories.contains($0) })

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: session.agent.symbolName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(session.agent.shortName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text("\(SessionRestoreText.terminalLocationLabel(for: session)) · \(abbreviateHome(session.launchDirectory))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            switch status {
            case .live:
                Text("Live")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            case .missingFolder:
                Text("Missing")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PanelTone.yellow.color)
            case .restorable:
                Button("Restore") {
                    sessions.restoreSession(session)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(sessions.isRestoring)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.45)))
    }

    private var footer: some View {
        HStack {
            if let savedAt = sessions.snapshot?.savedAt {
                Text(SessionRestoreText.savedAgeText(savedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Clear Snapshot", role: .destructive, action: sessions.clearSnapshot)
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(sessions.isRestoring)
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
