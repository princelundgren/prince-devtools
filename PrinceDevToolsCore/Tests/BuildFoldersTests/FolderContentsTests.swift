import Foundation
import Testing
@testable import BuildFolders

@Suite("Size and last use")
struct FolderContentsTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
    }

    private func setModified(_ date: Date, _ relative: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: tree.path(relative))
    }

    @Test("adds up allocated sizes, counting a hard-linked file once")
    func size() throws {
        try tree.file("target/one", String(repeating: "x", count: 1_000_000))
        let before = try FolderContents.read(tree.path("target"))
        try FileManager.default.linkItem(atPath: tree.path("target/one"), toPath: tree.path("target/two"))

        let after = try FolderContents.read(tree.path("target"))

        #expect(before.allocatedBytes >= 1_000_000)
        #expect(after.allocatedBytes == before.allocatedBytes)
        #expect(!after.isIncomplete)
    }

    @Test("takes the newest modification time of the files and folders")
    func lastUse() throws {
        try tree.file("target/a/old")
        let old = Date(timeIntervalSince1970: 1_000_000)
        let newest = Date(timeIntervalSince1970: 2_000_000)
        try setModified(old, "target/a/old")
        try setModified(newest, "target/a")
        try setModified(old, "target")

        #expect(try FolderContents.read(tree.path("target")).newestChange == newest)
    }

    @Test("counts nothing behind a link")
    func links() throws {
        try tree.file("elsewhere/big", String(repeating: "x", count: 1_000_000))
        try tree.link("target/link", to: tree.path("elsewhere"))

        #expect(try FolderContents.read(tree.path("target")).allocatedBytes < 100_000)
    }

    @Test("counts nothing on another volume, and says so",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach))
    func otherVolume() throws {
        let volume = try TestVolume(at: try tree.folder("target/mounted"), image: tree.path("volume.dmg"))
        defer { volume.detach() }
        try tree.file("target/mounted/big", String(repeating: "x", count: 1_000_000))
        let old = Date(timeIntervalSince1970: 1_000_000)
        try setModified(old, "target")

        let contents = try FolderContents.read(tree.path("target"))

        #expect(contents.isIncomplete)
        #expect(contents.newestChange == old)
        #expect(contents.allocatedBytes < 100_000)
    }

    @Test("says so when part of the folder can't be read")
    func unreadable() throws {
        try tree.file("target/closed/file")
        chmod(tree.path("target/closed"), 0)

        #expect(try FolderContents.read(tree.path("target")).isIncomplete)
    }
}
