import Foundation
import Testing
@testable import BuildFolders

@Suite("DerivedData listing and volume")
struct DerivedDataListingTests {
    static let hash = "abcdefghijklmnopqrstuvwxyzab"
    static let root = "Library/Developer/Xcode/DerivedData"

    let tree: TestTree

    init() throws {
        tree = try TestTree()
    }

    private var locations: BuildFolderLocations {
        BuildFolderLocations(home: tree.home, bundleIdentifier: "com.example.app")
    }

    private func folders(device: dev_t? = nil) throws -> [ListedFolder] {
        try DerivedDataListing(device: device ?? tree.device).folders(at: locations)
    }

    @Test("lists Xcode's own folders with their project, and without one when info.plist is missing")
    func ownFolders() throws {
        try tree.file("\(Self.root)/App-\(Self.hash)/info.plist", """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>WorkspacePath</key><string>/code/App.xcodeproj</string></dict></plist>
            """)
        try tree.folder("\(Self.root)/Two-Words-\(Self.hash)")

        let found = try folders()

        #expect(found.map(\.name) == ["App", "Two-Words"])
        #expect(found.map(\.kind) == [
            .derivedData(projectPath: "/code/App.xcodeproj"), .derivedData(projectPath: nil)
        ])
    }

    @Test("gives a folder's path as realpath does, however DerivedData is written")
    func canonicalPath() throws {
        let folder = try tree.folder("\(Self.root)/App-\(Self.hash)")
        let locations = BuildFolderLocations(
            home: tree.home, bundleIdentifier: "com.example.app",
            derivedData: tree.path("Library/Developer//Xcode/DerivedData/"))

        #expect(try DerivedDataListing(device: tree.device).folders(at: locations).map(\.path) == [folder])
    }

    @Test("doesn't take the home folder for a folder below it")
    func homeItself() {
        #expect(FileSystem.openFolder(tree.home + "/", below: tree.home) == nil)
    }

    @Test("leaves out shared caches, chosen names, files and links")
    func otherEntries() throws {
        try tree.folder("\(Self.root)/ModuleCache.noindex")
        try tree.folder("\(Self.root)/ci-build")
        try tree.folder("\(Self.root)/App-\(Self.hash.uppercased())")
        try tree.folder("\(Self.root)/App-\(Self.hash)x")
        try tree.file("\(Self.root)/File-\(Self.hash)")
        try tree.folder("elsewhere")
        try tree.link("\(Self.root)/Link-\(Self.hash)", to: tree.path("elsewhere"))

        #expect(try folders().isEmpty)
    }

    @Test("lists nothing through a link above DerivedData")
    func linkedParent() throws {
        try tree.folder("elsewhere/Xcode/DerivedData/App-\(Self.hash)")
        try tree.link("Library/Developer", to: tree.path("elsewhere"))

        #expect(try folders().isEmpty)
    }

    @Test("lists nothing on another volume")
    func otherVolume() throws {
        try tree.folder("\(Self.root)/App-\(Self.hash)")

        #expect(try folders(device: tree.device &+ 1).isEmpty)
    }

    @Test("opens and makes nothing through a folder on another volume",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach))
    func mountedParent() throws {
        let volume = try TestVolume(at: try tree.folder("Library/Developer"), image: tree.path("volume.dmg"))
        defer { volume.detach() }
        let path = tree.path("Library/Developer/Xcode")

        #expect(FileSystem.openFolder(path, below: tree.home, creating: true) == nil)
        #expect(FileStatus(path: path) == nil)
    }

    @Test("the temporary folder shares the startup disk's APFS container, and /dev doesn't")
    func container() {
        #expect(StartupContainer.homeDevice(home: tree.home) == tree.device)
        #expect(StartupContainer.homeDevice(home: "/dev") == nil)
    }
}
