import Foundation
import System
import Testing
@testable import BuildFolders

@Suite("Wording")
struct BuildFolderTextTests {
    private let english = Locale(identifier: "en_US")
    private let home = "/home/me"

    private func body(_ folders: [BuildFolder]?) -> String {
        BuildFolderText.lowDiskBody("12 GB free.", scan: folders.map(sampleScan), locale: english)
    }

    @Test("the notification names the two largest folders, with what blocks them")
    func notification() {
        let folders = [
            sampleFolder(blocker: .inUse),
            sampleFolder("web", bytes: 4_000_000_000, inode: 2),
            sampleFolder("old", bytes: 1_000, inode: 3),
        ]

        #expect(body(folders) == "12 GB free. Largest build folders: api (68 GB, in use), web (4 GB).")
    }

    @Test("one folder is named alone")
    func oneFolder() {
        #expect(body([sampleFolder(blocker: .xcodeRunning)])
            == "12 GB free. Largest build folder: api (68 GB, Xcode is building or open).")
    }

    @Test("no scan and no folders add nothing")
    func noFolders() {
        #expect(body(nil) == "12 GB free.")
        #expect(body([]) == "12 GB free.")
    }

    @Test("names are sanitized in the row, the note, the notification and the confirmation")
    func sanitized() {
        let folder = sampleFolder("a\u{202E}b", path: "/home/me/a\nb/target")
        let scan = sampleScan([folder])

        #expect(BuildFolderText.card(scan, isScanning: false, locale: english).detail == "a\u{FFFD}b · 68 GB")
        #expect(BuildFolderText.diskNote(scan, locale: english) == "Largest build folder: a\u{FFFD}b (68 GB)")
        #expect(body([folder]).contains("a\u{FFFD}b"))
        #expect(BuildFolderText.name(folder) == "a\u{FFFD}b")
        #expect(BuildFolderText.confirmationTitle(folder).contains("a\u{FFFD}b"))
        #expect(BuildFolderText.confirmationMessage(folder, locale: english).hasPrefix("/home/me/a\u{FFFD}b/target\n"))
        #expect(BuildFolderText.location(folder, home: home) == "~/a\u{FFFD}b")
    }

    @Test("the row shows the total and the largest folder")
    func card() {
        let scan = sampleScan([sampleFolder(), sampleFolder("web", bytes: 4_000_000_000, inode: 2)])

        let card = BuildFolderText.card(scan, isScanning: true, locale: english)

        #expect(card.value == "72 GB")
        #expect(card.detail == "api · 68 GB")
        #expect(card.accessibilityLabel == "Build Folders, 72 GB, api · 68 GB")
        #expect(!card.isUnknown)
    }

    @Test("the row says when a deletion didn't finish")
    func unfinishedCard() {
        let leftover = BuildFolderLeftover(id: UUID().uuidString, path: "/x", sizeBytes: 1)
        let scan = BuildFolderScan(folders: [], unfinished: [leftover], stranded: [])

        let card = BuildFolderText.card(scan, isScanning: false, locale: english)

        #expect(card.value == "None")
        #expect(card.detail == "Couldn't finish deleting")
    }

    @Test("the row says when a folder was left in Moving")
    func strandedCard() {
        let leftover = BuildFolderLeftover(id: UUID().uuidString, path: "/x", sizeBytes: 1)
        let scan = BuildFolderScan(folders: [], unfinished: [], stranded: [leftover])

        #expect(BuildFolderText.card(scan, isScanning: false, locale: english).detail == "Left in Moving, not deleted")
    }

    @Test("the row before and without folders")
    func emptyCard() {
        #expect(BuildFolderText.card(nil, isScanning: true, locale: english).value == "Scanning…")
        #expect(BuildFolderText.card(nil, isScanning: false, locale: english).value == "Not scanned")
        #expect(BuildFolderText.card(nil, isScanning: false, locale: english).isUnknown)
        #expect(BuildFolderText.card(sampleScan([]), isScanning: false, locale: english).value == "None")
        #expect(BuildFolderText.diskNote(sampleScan([]), locale: english) == nil)
    }

    @Test("a location is the folder that holds the target, or DerivedData's project")
    func location() {
        let nested = sampleFolder(path: "/home/me/code/api/crates/x/target")
        let project = sampleFolder(kind: .derivedData(projectPath: "/elsewhere/App.xcodeproj"))
        let unknown = sampleFolder(kind: .derivedData(projectPath: nil))

        #expect(BuildFolderText.location(nested, home: home) == "~/code/api/crates/x")
        #expect(BuildFolderText.location(project, home: home) == "/elsewhere/App.xcodeproj")
        #expect(BuildFolderText.location(unknown, home: home) == "Project unknown")
        #expect(BuildFolderText.path("/home/mean/x", home: home) == "/home/mean/x")
    }

    @Test("last use is relative to now")
    func lastUsed() {
        let now = Date(timeIntervalSince1970: 1_000_000)

        #expect(BuildFolderText.lastUsed(now - 7_200, now: now) == "Used 2 hr. ago")
        #expect(BuildFolderText.lastUsed(now + 86_400, now: now) == "Used just now")
        #expect(BuildFolderText.lastUsed(.distantPast, now: now) == "Last use unknown")
    }

    @Test("every blocking reason has its words", arguments: zip(BuildFolderBlocker.allCases, [
        "Building", "Xcode is building or open", "In use", "Contains a repository", "Just used", "Couldn't check",
    ]))
    func blockers(blocker: BuildFolderBlocker, words: String) {
        #expect(BuildFolderText.blocker(blocker) == words)
    }

    @Test("every order has its words", arguments: zip(BuildFolderOrder.allCases, ["Size", "Last used"]))
    func orders(order: BuildFolderOrder, words: String) {
        #expect(BuildFolderText.order(order) == words)
    }

    @Test("the confirmation gives the path, the size as a ceiling, what the folder is and what is lost")
    func confirmation() {
        let rust = BuildFolderText.confirmationMessage(sampleFolder(), locale: english)
        let xcode = BuildFolderText.confirmationMessage(
            sampleFolder(kind: .derivedData(projectPath: nil)), locale: english)

        let common = "/home/me/code/api/target\n\nDeleting frees up to 68 GB. The next build starts from scratch.\n\n"
        #expect(rust == common + "Cargo created this folder for build output. Files you put in it yourself are deleted too, but if Git tracks any of them, nothing is deleted.")
        #expect(xcode == common + "Xcode creates this folder for build output. Its test results and logs, and files you put in it yourself, are deleted too.")
    }

    @Test("the empty state says where it looked")
    func emptyState() {
        #expect(BuildFolderText.emptyState(hasGitWorkFolders: true).detail
            == "Nothing was found in your Git Work folders or Xcode's DerivedData.")
        #expect(BuildFolderText.emptyState(hasGitWorkFolders: false).detail == "Nothing was found in Xcode's DerivedData.")
    }

    @Test("each deletion error says why", arguments: [
        (BuildFolderDeletionError.changed, "It changed since the scan."),
        (.blocked(.building), "Checked again just now: building."),
        (.tracked, "Git tracks files inside it."),
        (.gitCheckFailed, "Git couldn't confirm that it tracks nothing inside it."),
        (.unusableCaches, "PrinceDevTools can't use its Moving and Deleting folders in Library/Caches: check that they are folders, not links."),
        (.moveFailed(.permissionDenied), "Moving it aside failed: Permission denied."),
        (.replaced, "Another folder took its place while it was being moved. It was moved back."),
        (.stranded(path: "/home/me/Library/Caches/x/Moving/1"),
         "Moving it couldn't be finished or undone. What was moved is in ~/Library/Caches/x/Moving/1, and nothing deletes it."),
    ])
    func deletionErrors(error: BuildFolderDeletionError, reason: String) {
        let message = BuildFolderText.deletionError(error, folder: sampleFolder(), home: home)

        #expect(message == "Couldn't delete ~/code/api/target. \(reason)")
    }
}
