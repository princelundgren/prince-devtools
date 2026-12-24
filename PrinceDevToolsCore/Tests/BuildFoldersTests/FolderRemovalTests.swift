import Darwin
import Foundation
import Testing
@testable import BuildFolders

@Suite("Folder removal")
struct FolderRemovalTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
    }

    private func remove(_ name: String) throws -> Bool {
        let directory = try #require(FileSystem.openDirectory(tree.home))
        defer { close(directory) }
        return FolderRemoval.remove(name, in: directory)
    }

    private func exists(_ relative: String) -> Bool {
        FileStatus(path: tree.path(relative)) != nil
    }

    @Test("removes read-only and unreadable folders inside")
    func readOnly() throws {
        try tree.file("doomed/frozen/file")
        try tree.file("doomed/closed/file")
        chmod(tree.path("doomed/frozen"), 0o500)
        chmod(tree.path("doomed/closed"), 0)

        #expect(try remove("doomed"))
        #expect(!exists("doomed"))
    }

    @Test("removes links without touching what they name")
    func links() throws {
        let kept = try tree.file("kept/file")
        chmod(tree.path("kept"), 0o500)
        try tree.link("doomed/folder", to: tree.path("kept"))
        try tree.link("doomed/file", to: kept)

        #expect(try remove("doomed"))
        #expect(!exists("doomed"))
        #expect(exists("kept/file"))
        #expect((FileStatus(path: tree.path("kept"))?.mode ?? 0) & 0o777 == 0o500)
    }

    @Test("removes nothing through a link given as the folder")
    func linkAsFolder() throws {
        try tree.file("kept/file")
        try tree.link("doomed", to: tree.path("kept"))

        #expect(try !remove("doomed"))
        #expect(exists("kept/file"))
    }

    @Test("empties no volume mounted where the folder should be",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach))
    func mountPoint() throws {
        let volume = try TestVolume(at: try tree.folder("doomed"), image: tree.path("volume.dmg"))
        defer { volume.detach() }
        try tree.file("doomed/precious")

        #expect(try !remove("doomed"))
        #expect(exists("doomed/precious"))
    }

    @Test("enters no volume mounted inside the folder",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach))
    func mountInside() throws {
        let volume = try TestVolume(at: try tree.folder("doomed/mounted"), image: tree.path("volume.dmg"))
        defer { volume.detach() }
        try tree.file("doomed/mounted/precious")

        #expect(try !remove("doomed"))
        #expect(exists("doomed/mounted/precious"))
    }

    @Test("says so when something is left, and removes the rest")
    func immutable() throws {
        try tree.file("doomed/stuck")
        try tree.file("doomed/other")
        chflags(tree.path("doomed/stuck"), UInt32(UF_IMMUTABLE))

        #expect(try !remove("doomed"))
        #expect(exists("doomed/stuck"))
        #expect(!exists("doomed/other"))
    }
}
