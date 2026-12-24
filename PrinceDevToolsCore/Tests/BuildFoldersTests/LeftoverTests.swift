import Darwin
import Foundation
import GitWork
import Testing
@testable import BuildFolders

@Suite("Leftovers")
struct LeftoverTests {
    let tree: TestTree
    let name = UUID().uuidString

    init() throws {
        tree = try TestTree()
    }

    private static let caches = "Library/Caches/com.example.app"

    /// A new one is a relaunch.
    private func service() -> BuildFolderService {
        BuildFolderService(locations: BuildFolderLocations(home: tree.home, bundleIdentifier: "com.example.app"))
    }

    private func scan(_ service: BuildFolderService) async throws -> BuildFolderScan {
        try await service.scan(gitWork: GitWorkSettings())
    }

    private func exists(_ relative: String) -> Bool {
        FileStatus(path: tree.path(relative)) != nil
    }

    @Test("launch clean-up removes what is in Deleting and leaves Moving")
    func launch() async throws {
        try tree.file("\(Self.caches)/Deleting/\(name)/file")
        try tree.file("\(Self.caches)/Deleting/not-a-uuid/file")
        try tree.file("\(Self.caches)/Moving/\(name)/file")

        #expect(await service().removeUnfinished().value)

        #expect(!exists("\(Self.caches)/Deleting/\(name)"))
        #expect(exists("\(Self.caches)/Deleting/not-a-uuid/file"))
        #expect(exists("\(Self.caches)/Moving/\(name)/file"))
        let scan = try await scan(service())
        #expect(scan.unfinished.isEmpty)
        #expect(scan.stranded.map(\.path) == [tree.path("\(Self.caches)/Moving/\(name)")])
    }

    @Test("launch clean-up goes through no link", arguments: [
        "Library/Caches/com.example.app", "Library/Caches/com.example.app/Deleting"
    ])
    func linked(replaced: String) async throws {
        let below = replaced.hasSuffix("Deleting") ? "" : "Deleting/"
        try tree.file("elsewhere/\(below)\(name)/file")
        try tree.link(replaced, to: tree.path("elsewhere"))

        _ = await service().removeUnfinished().value

        #expect(exists("elsewhere/\(below)\(name)/file"))
    }

    @Test("launch clean-up empties no volume mounted on Deleting",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach))
    func mounted() async throws {
        let mountPoint = try tree.folder("\(Self.caches)/Deleting")
        let volume = try TestVolume(at: mountPoint, image: tree.path("volume.dmg"))
        defer { volume.detach() }
        try tree.file("\(Self.caches)/Deleting/\(name)/precious")

        _ = await service().removeUnfinished().value

        #expect(exists("\(Self.caches)/Deleting/\(name)/precious"))
    }

    @Test("a removal that fails stays listed after a refresh and a relaunch, until it succeeds")
    func stuck() async throws {
        try tree.file("\(Self.caches)/Deleting/\(name)/stuck", String(repeating: "x", count: 100_000))
        let stuck = tree.path("\(Self.caches)/Deleting/\(name)/stuck")
        chflags(stuck, UInt32(UF_IMMUTABLE))
        let first = service()

        #expect(await !first.removeUnfinished().value)
        #expect(try await scan(first).unfinished.map(\.id) == [name])
        let leftover = try #require(try await scan(service()).unfinished.first)
        #expect(leftover.sizeBytes >= 100_000)

        chflags(stuck, 0)
        #expect(await first.retry(leftover).value)
        #expect(try await scan(first).unfinished.isEmpty)
    }

    @Test("a folder being removed is neither listed nor removed twice")
    func inFlight() async throws {
        try tree.file("\(Self.caches)/Deleting/\(name)/file")
        let service = service()
        let claimed = name
        service.inFlight.withLock { _ = $0.insert(claimed) }

        #expect(try await scan(service).unfinished.isEmpty)
        _ = await service.removeUnfinished().value
        #expect(exists("\(Self.caches)/Deleting/\(name)/file"))
    }

    @Test("anything left in Moving is listed, a link included")
    func strandedLink() async throws {
        try tree.link("\(Self.caches)/Moving/\(name)", to: tree.path("elsewhere"))

        #expect(try await scan(service()).stranded.map(\.id) == [name])
    }

    @Test("Try Again removes nothing from Moving")
    func retryStranded() async throws {
        try tree.file("\(Self.caches)/Moving/\(name)/file")
        try tree.folder("\(Self.caches)/Deleting")
        let service = service()
        let leftover = try #require(try await scan(service).stranded.first)

        #expect(await !service.retry(leftover).value)
        #expect(exists("\(Self.caches)/Moving/\(name)/file"))
    }
}
