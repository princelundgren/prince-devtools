import BuildFolders
import PanelKit
import SwiftUI

/// The Build Folders second view: build folders largest or longest unused first, each with a
/// confirmed deletion or the reason it can't be deleted, and the deletions that didn't finish.
struct BuildFoldersView: View {
    let buildFolders: BuildFoldersMonitor
    let openGitWorkSettings: () -> Void
    @State private var pendingDeletion: BuildFolder?
    @AppStorage("buildFolders.order") private var order: BuildFolderOrder = .size

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let error = buildFolders.deletionError {
                errorBanner(error)
            }
            content
            if !buildFolders.hasGitWorkFolders {
                gitWorkLink
            }
        }
        .confirmationDialog(
            pendingDeletion.map(BuildFolderText.confirmationTitle) ?? "",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { folder in
            Button("Delete", role: .destructive) {
                pendingDeletion = nil
                buildFolders.delete(folder)
            }
            Button("Show in Finder") {
                pendingDeletion = nil
                buildFolders.revealInFinder(path: folder.path)
            }
            Button("Cancel", role: .cancel) {
                pendingDeletion = nil
            }
        } message: { folder in
            Text(BuildFolderText.confirmationMessage(folder, locale: .current))
        }
    }

    private var header: some View {
        ZStack {
            ListHeader(title: BuildFolderText.title, back: buildFolders.hideView)
            HStack {
                Spacer()
                if buildFolders.scans.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(action: buildFolders.refreshNow) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Refresh build folders")
                .accessibilityLabel("Refresh build folders")
            }
            .padding(.bottom, 4)
        }
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: PanelTone.red.symbolName)
                .foregroundStyle(PanelTone.red.color)
                .font(.caption)
                .accessibilityHidden(true)
            Text(error)
                .font(.caption)
                .foregroundStyle(PanelTone.red.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Dismiss", action: buildFolders.dismissDeletionError)
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(PanelTone.red.color.opacity(0.1)))
    }

    @ViewBuilder
    private var content: some View {
        if let scan = buildFolders.scans.latest {
            if scan.folders.isEmpty && scan.unfinished.isEmpty && scan.stranded.isEmpty {
                let empty = BuildFolderText.emptyState(hasGitWorkFolders: buildFolders.hasGitWorkFolders)
                VStack(alignment: .leading, spacing: 6) {
                    Text(empty.title)
                        .font(.subheadline.weight(.medium))
                    Text(empty.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if scan.folders.count > 1 { orderPicker }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(scan.unfinished, content: unfinishedRow)
                        ForEach(scan.stranded, content: strandedRow)
                        ForEach(order.sorted(scan.folders), content: folderRow)
                    }
                }
                .frame(maxHeight: 340)
            }
        } else {
            Text(buildFolders.scans.isScanning ? "Scanning build folders…" : "Not scanned yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var orderPicker: some View {
        Picker("Sort by", selection: $order) {
            ForEach(BuildFolderOrder.allCases, id: \.self) { order in
                Text(BuildFolderText.order(order)).tag(order)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .font(.caption)
        .fixedSize()
    }

    private var gitWorkLink: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(BuildFolderText.onlyDerivedData)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Add Folders…", action: openGitWorkSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
        }
    }

    private func folderRow(_ folder: BuildFolder) -> some View {
        card(path: folder.path, itemID: "\(folder.id)") {
            HStack(spacing: 6) {
                Text(BuildFolderText.name(folder))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(BuildFolderText.kind(folder.kind))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.secondary.opacity(0.14)))
                copied("\(folder.id)")
                Spacer(minLength: 4)
                Text(BuildFolderText.size(folder.sizeBytes, locale: .current))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize()
                moreMenu(
                    path: folder.path, itemID: "\(folder.id)",
                    name: "\(BuildFolderText.name(folder)), \(BuildFolderText.location(folder, home: buildFolders.home))")
            }
            pathLine(BuildFolderText.location(folder, home: buildFolders.home))
            HStack(spacing: 8) {
                Text(BuildFolderText.lastUsed(folder.lastUsed, now: Date()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if buildFolders.deletingFolders.contains(folder.id) {
                    busy("Deleting…")
                } else if let blocker = folder.blocker {
                    Text(BuildFolderText.blocker(blocker))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Button("Delete…") {
                        pendingDeletion = folder
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(
                        "Delete \(BuildFolderText.name(folder)), \(BuildFolderText.location(folder, home: buildFolders.home))…")
                }
            }
        }
    }

    private func unfinishedRow(_ leftover: BuildFolderLeftover) -> some View {
        card(path: leftover.path, itemID: leftover.id) {
            leftoverHeader(BuildFolderText.unfinishedTitle, leftover)
            pathLine(BuildFolderText.path(leftover.path, home: buildFolders.home))
            HStack {
                Spacer()
                if buildFolders.retryingLeftovers.contains(leftover.id) {
                    busy("Deleting…")
                } else {
                    Button("Try Again") {
                        buildFolders.retry(leftover)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(
                        "Try again to delete \(BuildFolderText.size(leftover.sizeBytes, locale: .current))")
                }
            }
        }
    }

    private func strandedRow(_ leftover: BuildFolderLeftover) -> some View {
        card(path: leftover.path, itemID: leftover.id) {
            leftoverHeader(BuildFolderText.strandedTitle, leftover)
            Text(BuildFolderText.path(leftover.path, home: buildFolders.home))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func leftoverHeader(_ title: String, _ leftover: BuildFolderLeftover) -> some View {
        HStack(spacing: 6) {
            Image(systemName: PanelTone.yellow.symbolName)
                .font(.caption)
                .foregroundStyle(PanelTone.yellow.color)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
            copied(leftover.id)
            Spacer(minLength: 4)
            Text(BuildFolderText.size(leftover.sizeBytes, locale: .current))
                .font(.subheadline.weight(.semibold))
                .fixedSize()
            moreMenu(
                path: leftover.path, itemID: leftover.id,
                name: BuildFolderText.path(leftover.path, home: buildFolders.home))
        }
    }

    private func card(path: String, itemID: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.45)))
            .contentShape(Rectangle())
            .contextMenu { inspectActions(path: path, itemID: itemID) }
    }

    /// Always visible, so that a folder can be looked at before it is deleted.
    private func moreMenu(path: String, itemID: String, name: String) -> some View {
        Menu {
            inspectActions(path: path, itemID: itemID)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .pointerStyle(.link)
        .fixedSize()
        .accessibilityLabel("More actions for \(name)")
        .help("More actions")
    }

    @ViewBuilder
    private func inspectActions(path: String, itemID: String) -> some View {
        Button("Show in Finder") {
            buildFolders.revealInFinder(path: path)
        }
        Button("Open in Terminal") {
            buildFolders.openInTerminal(path: path)
        }
        Button("Copy Path") {
            buildFolders.copyPath(path, itemID: itemID)
        }
    }

    private func pathLine(_ path: String) -> some View {
        Text(path)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }

    @ViewBuilder
    private func copied(_ itemID: String) -> some View {
        if buildFolders.copiedItemID == itemID {
            Text("Copied")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    private func busy(_ label: String) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
