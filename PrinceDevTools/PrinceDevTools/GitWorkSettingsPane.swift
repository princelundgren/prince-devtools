import AppKit
import GitWork
import SwiftUI

/// Settings → Git Work: root folders to scan, maximum scan depth, and other-branch checking.
struct GitWorkSettingsPane: View {
    let gitWork: GitWorkMonitor

    var body: some View {
        Form {
            Section("Root Folders") {
                if gitWork.settings.rootFolders.isEmpty {
                    Text("No folders configured. Add a parent folder containing your Git repositories.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(gitWork.settings.rootFolders, id: \.self) { folder in
                        HStack {
                            Text(folder)
                                .font(.body.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                gitWork.removeRootFolder(folder)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Button("Add Folder…", action: chooseFolders)

                SettingsNote(
                    "Git Work scans only the folders you add here and runs /usr/bin/git only while the menu bar panel is open. Zero background polling and zero network fetches.")
            }

            Section("Scanning") {
                Stepper(
                    "Max scan depth: \(gitWork.settings.clampedMaxDepth)",
                    value: Binding(
                        get: { gitWork.settings.clampedMaxDepth },
                        set: { gitWork.setMaxDepth($0) }),
                    in: GitWorkSettings.minDepth...GitWorkSettings.maxAllowedDepth)

                Toggle(
                    "Check other local branches",
                    isOn: Binding(
                        get: { gitWork.settings.checkOtherBranches },
                        set: { gitWork.setCheckOtherBranches($0) }))

                SettingsNote(
                    "Each added folder is always checked itself first; max scan depth (1–5) sets how many subfolder levels deep to search while skipping symlinks and common build directories.")
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders containing Git repositories to inspect."
        guard panel.runModal() == .OK else { return }
        gitWork.addRootFolders(panel.urls.map(\.path))
    }
}
