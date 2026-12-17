import GitWork
import PanelKit
import SwiftUI

/// The Git Work second view: lists actionable local Git repositories and linked worktrees with
/// Reveal in Finder, copy actions, and confirmed removal of clean linked worktrees.
struct GitWorkView: View {
    let gitWork: GitWorkMonitor
    let openGitWorkSettings: () -> Void
    @State private var pendingRemoval: WorktreeRemovalPlan?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let error = gitWork.removalError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PanelTone.red.color)
                        .font(.caption)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(PanelTone.red.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Dismiss", action: gitWork.dismissRemovalError)
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PanelTone.red.color.opacity(0.1)))
            }

            content
        }
        .confirmationDialog(
            "Remove Worktree?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { plan in
            Button("Remove Worktree", role: .destructive) {
                pendingRemoval = nil
                gitWork.removeWorktree(plan: plan)
            }
            Button("Cancel", role: .cancel) {
                pendingRemoval = nil
            }
        } message: { plan in
            Text(WorktreeRemovalPlanner.confirmationMessage(for: plan))
        }
    }

    private var header: some View {
        ZStack {
            ListHeader(title: GitWorkCard.title, back: gitWork.hideView)
            HStack(spacing: 8) {
                Spacer()
                if gitWork.isScanning {
                    ProgressView()
                        .controlSize(.small)
                } else if !gitWork.settings.rootFolders.isEmpty {
                    Button(action: gitWork.refreshNow) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Refresh Git repositories")
                    .accessibilityLabel("Refresh Git repositories")
                }
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private var content: some View {
        if gitWork.settings.rootFolders.isEmpty {
            unconfiguredState
        } else if gitWork.scan == nil && gitWork.isScanning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Scanning repositories…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let scan = gitWork.scan {
            if scan.totalRepositoryCount == 0 {
                emptyMessage(
                    title: "No Git repositories found",
                    detail: "No Git repositories found under your configured folders.")
            } else if scan.repositories.isEmpty {
                emptyMessage(
                    title: "All clean",
                    detail: GitWorkText.cleanEmptyState(totalCount: scan.totalRepositoryCount))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(scan.repositories) { repo in
                            repositoryCard(repo)
                        }
                    }
                }
                .frame(maxHeight: 340)

                if let footer = GitWorkText.hiddenCleanFooter(hiddenCount: scan.hiddenCleanCount) {
                    Text(footer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            emptyMessage(
                title: "Not scanned yet",
                detail: "Click Refresh to inspect your configured folders.")
        }
    }

    private var unconfiguredState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No folders configured")
                .font(.subheadline.weight(.medium))
            Text("Choose the parent folders where your Git repositories live to see uncommitted changes, unpushed branches, stashes, and linked worktrees.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add Folders…", action: openGitWorkSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyMessage(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func repositoryCard(_ repo: GitRepositoryRecord) -> some View {
        let main = repo.mainWorktree
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                gitWork.revealInFinder(path: repo.mainPath)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(repo.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if let branchLabel = branchTitle(for: main) {
                            Text(branchLabel)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                        if gitWork.copiedItemID == repo.id {
                            Text("Copied")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(abbreviateHome(repo.mainPath))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    let pills = repositoryPills(for: repo)
                    if !pills.isEmpty {
                        pillWrap(pills)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Reveals repository in Finder")
            .contextMenu {
                Button("Show in Finder") {
                    gitWork.revealInFinder(path: repo.mainPath)
                }
                Button("Copy Path") {
                    gitWork.copyPath(repo.mainPath, itemID: repo.id)
                }
                if let branch = main?.branch, !branch.isEmpty {
                    Button("Copy Branch Name") {
                        gitWork.copyBranch(branch, itemID: repo.id)
                    }
                }
            }

            if !repo.linkedWorktrees.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(repo.linkedWorktrees) { worktree in
                        linkedWorktreeRow(worktree, mainRepoPath: repo.mainPath)
                    }
                }
                .padding(.leading, 10)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.45)))
    }

    private func linkedWorktreeRow(_ worktree: GitWorktreeRecord, mainRepoPath: String) -> some View {
        let isRemoving = gitWork.removingWorktreePaths.contains(worktree.path)

        return HStack(alignment: .top, spacing: 8) {
            Button {
                gitWork.revealInFinder(path: worktree.path)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(URL(fileURLWithPath: worktree.path).lastPathComponent)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if let branchLabel = branchTitle(for: worktree) {
                            Text(branchLabel)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if gitWork.copiedItemID == worktree.id {
                            Text("Copied")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    let pills = worktreePills(for: worktree, includeCleanLabel: true)
                    if !pills.isEmpty {
                        pillWrap(pills)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Reveals worktree in Finder")
            .contextMenu {
                Button("Show in Finder") {
                    gitWork.revealInFinder(path: worktree.path)
                }
                Button("Copy Path") {
                    gitWork.copyPath(worktree.path, itemID: worktree.id)
                }
                if let branch = worktree.branch, !branch.isEmpty {
                    Button("Copy Branch Name") {
                        gitWork.copyBranch(branch, itemID: worktree.id)
                    }
                }
                if let plan = WorktreeRemovalPlanner.plan(worktree: worktree, mainRepoPath: mainRepoPath) {
                    Divider()
                    Button("Remove Worktree…", role: .destructive) {
                        pendingRemoval = plan
                    }
                    .disabled(isRemoving)
                }
            }

            if let plan = WorktreeRemovalPlanner.plan(worktree: worktree, mainRepoPath: mainRepoPath) {
                if isRemoving {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.top, 2)
                } else {
                    Button("Remove…") {
                        pendingRemoval = plan
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Remove clean linked worktree")
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary.opacity(0.35)))
    }

    private struct StatusPill: Identifiable {
        let id: String
        let text: String
        let color: Color
        var help: String?
    }

    private func repositoryPills(for repo: GitRepositoryRecord) -> [StatusPill] {
        var pills: [StatusPill] = []
        if let repoError = repo.error {
            pills.append(
                StatusPill(
                    id: "repo-error",
                    text: repoError == "Timed out" ? "timed out" : "error",
                    color: PanelTone.red.color,
                    help: repoError))
        }
        if let main = repo.mainWorktree {
            pills.append(contentsOf: worktreePills(for: main, includeCleanLabel: false))
        }
        if repo.stashCount > 0 {
            let text = repo.stashCount == 1 ? "1 stash" : "\(repo.stashCount) stashes"
            pills.append(StatusPill(id: "stash", text: text, color: .secondary))
        }
        if !repo.otherUnpushedBranches.isEmpty {
            let count = repo.otherUnpushedBranches.count
            let text = count == 1 ? "+1 branch" : "+\(count) branches"
            let help = repo.otherUnpushedBranches.map { branch in
                if branch.isUpstreamGone { return "\(branch.name) (upstream gone)" }
                if branch.upstream == nil { return "\(branch.name) (no upstream)" }
                return "\(branch.name) (ahead \(branch.aheadCount))"
            }.joined(separator: "\n")
            pills.append(StatusPill(id: "other-branches", text: text, color: PanelTone.yellow.color, help: help))
        }
        return pills
    }

    private func worktreePills(for wt: GitWorktreeRecord, includeCleanLabel: Bool) -> [StatusPill] {
        var pills: [StatusPill] = []
        if let error = wt.error {
            pills.append(
                StatusPill(
                    id: "err-\(wt.id)",
                    text: error == "Timed out" ? "timed out" : "error",
                    color: PanelTone.red.color,
                    help: error))
        }
        if wt.isPrunable {
            pills.append(StatusPill(id: "prunable-\(wt.id)", text: "prunable", color: PanelTone.yellow.color, help: wt.prunableReason))
        }
        if wt.isLocked {
            pills.append(StatusPill(id: "locked-\(wt.id)", text: "locked", color: .secondary, help: wt.lockReason))
        }
        if wt.isBare {
            pills.append(StatusPill(id: "bare-\(wt.id)", text: "bare", color: .secondary))
        }
        if wt.isDirty {
            pills.append(StatusPill(id: "dirty-\(wt.id)", text: "\(wt.dirtyFileCount) dirty", color: PanelTone.yellow.color))
        }
        if wt.statusInspectionSucceeded {
            if wt.isDetached {
                pills.append(StatusPill(id: "detached-\(wt.id)", text: "detached", color: PanelTone.yellow.color))
            } else {
                if wt.aheadCount > 0 {
                    pills.append(StatusPill(id: "ahead-\(wt.id)", text: "ahead \(wt.aheadCount)", color: PanelTone.yellow.color))
                }
                if wt.upstreamGone {
                    pills.append(StatusPill(id: "gone-\(wt.id)", text: "upstream gone", color: PanelTone.yellow.color))
                } else if wt.upstream == nil {
                    pills.append(StatusPill(id: "no-upstream-\(wt.id)", text: "no upstream", color: PanelTone.yellow.color))
                }
            }
        }
        if includeCleanLabel && pills.isEmpty && wt.statusInspectionSucceeded {
            pills.append(StatusPill(id: "clean-\(wt.id)", text: "clean worktree", color: .secondary))
        }
        return pills
    }

    private func pillWrap(_ pills: [StatusPill]) -> some View {
        PillFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
            ForEach(pills) { pill in
                Text(pill.text)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(pill.color)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(pill.color.opacity(0.14)))
                    .help(pill.help ?? "")
            }
        }
    }

    private func branchTitle(for wt: GitWorktreeRecord?) -> String? {
        guard let wt else { return nil }
        if wt.isBare { return nil }
        if wt.isDetached {
            return wt.shortOID.map { "detached@\($0)" } ?? "detached"
        }
        return wt.branch
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~/" + path.dropFirst(home.count + 1)
        }
        return path
    }
}

/// Simple left-aligned wrapping flow layout for status pills inside the 520 pt panel.
private struct PillFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
