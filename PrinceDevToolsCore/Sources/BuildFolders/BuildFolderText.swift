import Foundation
import TextSanitizing

/// The first page's **Build Folders** row.
public struct BuildFolderCard: Equatable, Sendable {
    public let value: String
    public let detail: String?
    public let accessibilityLabel: String
    /// No scan has finished yet.
    public let isUnknown: Bool
}

/// Build Folders' wording. Names and paths from disk come out sanitized; numbers are formatted for
/// `locale`; the words are English. `home` is abbreviated to `~`.
public enum BuildFolderText {
    /// The row's and the view's title.
    public static let title = "Build Folders"
    /// The row's SF Symbol.
    public static let symbolName = "hammer"

    /// The total size, with the largest folder as detail, or what a deletion
    /// left behind; `isScanning` words a missing scan.
    public static func card(_ scan: BuildFolderScan?, isScanning: Bool, locale: Locale) -> BuildFolderCard {
        let value: String
        var detail: String?
        if let scan {
            if let largest = scan.folders.first {
                value = size(scan.totalBytes, locale: locale)
                detail = "\(name(largest)) · \(size(largest.sizeBytes, locale: locale))"
            } else {
                value = "None"
            }
            if !scan.unfinished.isEmpty {
                detail = unfinishedTitle
            } else if !scan.stranded.isEmpty {
                detail = strandedTitle
            }
        } else {
            value = isScanning ? "Scanning…" : "Not scanned"
        }
        let label = ([title, value] + [detail].compactMap { $0 }).joined(separator: ", ")
        return BuildFolderCard(value: value, detail: detail, accessibilityLabel: label, isUnknown: scan == nil)
    }

    /// The folder's repository or project name.
    public static func name(_ folder: BuildFolder) -> String {
        DisplayText.sanitized(folder.name)
    }

    /// Decimal units, as Finder counts.
    public static func size(_ bytes: UInt64, locale: Locale) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(locale))
    }

    /// The tool that wrote it.
    public static func kind(_ kind: BuildFolderKind) -> String {
        switch kind {
        case .rust: "Rust"
        case .derivedData: "DerivedData"
        }
    }

    /// Where the folder belongs: the folder that holds a Cargo target, or DerivedData's project.
    public static func location(_ folder: BuildFolder, home: String) -> String {
        switch folder.kind {
        case .rust:
            path((folder.path as NSString).deletingLastPathComponent, home: home)
        case .derivedData(let projectPath):
            projectPath.map { path($0, home: home) } ?? "Project unknown"
        }
    }

    /// `path` as shown.
    public static func path(_ path: String, home: String) -> String {
        let shown = path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return DisplayText.sanitized(shown)
    }

    /// The name of `order` in the list's switch.
    public static func order(_ order: BuildFolderOrder) -> String {
        switch order {
        case .size: "Size"
        case .lastUsed: "Last used"
        }
    }

    /// How long before `now` the folder was used, abbreviated; `.distantPast` is unknown, and a time
    /// after `now` counts as now.
    public static func lastUsed(_ date: Date, now: Date) -> String {
        if date == .distantPast { return "Last use unknown" }
        if now.timeIntervalSince(date) < 60 { return "Used just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .short
        return "Used \(formatter.localizedString(for: date, relativeTo: now))"
    }

    /// The reason a row shows in place of its button.
    public static func blocker(_ blocker: BuildFolderBlocker) -> String {
        switch blocker {
        case .building: "Building"
        case .xcodeRunning: "Xcode is building or open"
        case .inUse: "In use"
        case .containsRepository: "Contains a repository"
        case .justUsed: "Just used"
        case .couldNotCheck: "Couldn't check"
        }
    }

    /// The question the deletion's confirmation asks.
    public static func confirmationTitle(_ folder: BuildFolder) -> String {
        "Delete the \(kind(folder.kind)) build folder of “\(name(folder))”?"
    }

    /// The full path, the most that can be freed, what the folder is and what is lost.
    public static func confirmationMessage(_ folder: BuildFolder, locale: Locale) -> String {
        let contents = switch folder.kind {
        case .rust:
            "Cargo created this folder for build output. Files you put in it yourself are deleted too, but if Git tracks any of them, nothing is deleted."
        case .derivedData:
            "Xcode creates this folder for build output. Its test results and logs, and files you put in it yourself, are deleted too."
        }
        return [
            DisplayText.sanitized(folder.path),
            "Deleting frees up to \(size(folder.sizeBytes, locale: locale)). The next build starts from scratch.",
            contents,
        ].joined(separator: "\n\n")
    }

    /// Why `folder` wasn't deleted.
    public static func deletionError(_ error: any Error, folder: BuildFolder, home: String) -> String {
        let prefix = "Couldn't delete \(path(folder.path, home: home))."
        guard let error = error as? BuildFolderDeletionError else {
            return "\(prefix) \(DisplayText.sanitized(error.localizedDescription))"
        }
        let reason = switch error {
        case .changed: "It changed since the scan."
        case .blocked(let blocker): "Checked again just now: \(inSentence(blocker))."
        case .tracked: "Git tracks files inside it."
        case .gitCheckFailed: "Git couldn't confirm that it tracks nothing inside it."
        case .unusableCaches:
            "PrinceDevTools can't use its Moving and Deleting folders in Library/Caches: check that they are folders, not links."
        case .moveFailed(let errno): "Moving it aside failed: \(errno)."
        case .replaced: "Another folder took its place while it was being moved. It was moved back."
        case .stranded(let stranded):
            "Moving it couldn't be finished or undone. What was moved is in \(path(stranded, home: home)), and nothing deletes it."
        }
        return "\(prefix) \(reason)"
    }

    /// Heads a deletion that left something in `Deleting`.
    public static let unfinishedTitle = "Couldn't finish deleting"
    /// Heads a folder left in `Moving`.
    public static let strandedTitle = "Left in Moving, not deleted"
    /// Shown while Git Work has no folders.
    public static let onlyDerivedData =
        "Only Xcode DerivedData is listed. Add folders in Git Work to list Rust targets."

    /// What an empty list says.
    public static func emptyState(hasGitWorkFolders: Bool) -> (title: String, detail: String) {
        let places = hasGitWorkFolders ? "your Git Work folders or Xcode's DerivedData" : "Xcode's DerivedData"
        return ("No build folders", "Nothing was found in \(places).")
    }

    /// The note under the health strip while the disk is low; `nil` without folders.
    public static func diskNote(_ scan: BuildFolderScan?, locale: Locale) -> String? {
        guard let folder = scan?.folders.first else { return nil }
        return "Largest build folder: \(summary(folder, locale: locale))"
    }

    /// The low-space notification's body: `body`, then the two largest folders when `scan` has any.
    public static func lowDiskBody(_ body: String, scan: BuildFolderScan?, locale: Locale) -> String {
        let largest = scan?.largest(2) ?? []
        guard !largest.isEmpty else { return body }
        let noun = largest.count == 1 ? "folder" : "folders"
        let folders = largest.map { summary($0, locale: locale) }.joined(separator: ", ")
        return "\(body) Largest build \(noun): \(folders)."
    }

    private static func summary(_ folder: BuildFolder, locale: Locale) -> String {
        let details = [size(folder.sizeBytes, locale: locale)] + [folder.blocker.map(inSentence)].compactMap { $0 }
        return "\(name(folder)) (\(details.joined(separator: ", ")))"
    }

    private static func inSentence(_ reason: BuildFolderBlocker) -> String {
        let words = blocker(reason)
        return reason == .xcodeRunning ? words : words.prefix(1).lowercased() + words.dropFirst()
    }
}
