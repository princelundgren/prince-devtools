import Darwin
import Foundation
import GitWork
import Testing
@testable import BuildFolders

@Suite("Blocking reasons")
struct BlockerTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
        try tree.repository("code/app")
        try tree.cargoTarget("code/app/target")
    }

    private var target: String { tree.path("code/app/target") }

    /// A scan two hours from now, so that nothing counts as just used unless a test says so.
    private func scan(processes: ProcessTable = .none, age: TimeInterval = 7_200) async throws -> BuildFolderScan {
        let system = BuildFolderSystem(processes: processes, now: { Date().addingTimeInterval(age) })
        let service = BuildFolderService(
            locations: BuildFolderLocations(home: tree.home, bundleIdentifier: "com.example.app"),
            system: system)
        return try await service.scan(gitWork: GitWorkSettings(rootFolders: [tree.path("code")]))
    }

    private func blockers(processes: ProcessTable = .none, age: TimeInterval = 7_200) async throws
        -> [BuildFolderBlocker?] {
        try await scan(processes: processes, age: age).folders.map(\.blocker)
    }

    /// Holds a lock as a build does, from another open file description.
    private func lock(_ path: String, _ operation: Int32 = LOCK_SH) throws -> Int32 {
        let descriptor = open(path, O_RDONLY)
        // Non-blocking, so that a leaked lock fails the test instead of hanging it.
        try #require(flock(descriptor, operation | LOCK_NB) == 0)
        return descriptor
    }

    private func addDerivedData() throws {
        try tree.folder("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab")
    }

    @Test("an old, idle folder has no blocker")
    func unblocked() async throws {
        #expect(try await blockers() == [nil])
    }

    @Test("a lock held at any depth, shared or not, is a build", arguments: [LOCK_SH, LOCK_EX])
    func building(operation: Int32) async throws {
        try tree.file("code/app/target/triple/debug/.cargo-build-lock", "")
        let held = try lock(target + "/triple/debug/.cargo-build-lock", operation)
        defer { close(held) }

        #expect(try await blockers() == [.building])
    }

    @Test("a free lock file doesn't block, and a scan leaves it free")
    func freeLock() async throws {
        try tree.file("code/app/target/debug/.cargo-lock", "")

        #expect(try await blockers() == [nil])

        let descriptor = try lock(target + "/debug/.cargo-lock", LOCK_EX)
        close(descriptor)
    }

    @Test("a named pipe or a link named like a lock neither hangs nor blocks")
    func pipeAndLink() async throws {
        try tree.file("elsewhere/lock", "")
        let held = try lock(tree.path("elsewhere/lock"), LOCK_EX)
        defer { close(held) }
        try #require(mkfifo(target + "/.cargo-lock", 0o600) == 0)
        try tree.link("code/app/target/.cargo-build-lock", to: tree.path("elsewhere/lock"))

        #expect(try await blockers() == [nil])
    }

    @Test("a lock file that can't be opened couldn't be checked")
    func unreadableLock() async throws {
        try tree.file("code/app/target/.cargo-lock", "")
        chmod(target + "/.cargo-lock", 0)

        #expect(try await blockers() == [.couldNotCheck])
    }

    @Test("part of the folder that can't be read couldn't be checked")
    func unreadableFolder() async throws {
        try tree.file("code/app/target/closed/file")
        chmod(target + "/closed", 0)

        #expect(try await blockers() == [.couldNotCheck])
    }

    @Test("Xcode blocks DerivedData and no Cargo target")
    func xcode() async throws {
        try addDerivedData()

        let folders = try await scan(processes: .running("/somewhere/Xcode")).folders

        #expect(folders.first { $0.path == target }?.blocker == nil)
        #expect(folders.first { $0.path != target }?.blocker == .xcodeRunning)
    }

    @Test("a program inside the folder is in use")
    func inUse() async throws {
        #expect(try await blockers(processes: .running(target + "/debug/app")) == [.inUse])
    }

    @Test("a repository inside a Cargo target blocks it", arguments: [".git", ".GIT"])
    func repositoryInside(name: String) async throws {
        try tree.folder("code/app/target/checkout/\(name)")

        #expect(try await blockers() == [.containsRepository])
    }

    @Test("a change within the last hour blocks")
    func justUsed() async throws {
        #expect(try await blockers(age: 3_500) == [.justUsed])
        #expect(try await blockers(age: 3_700) == [nil])
    }

    @Test("a process list that can't be read couldn't be checked")
    func noProcessList() async throws {
        var table = ProcessTable.none
        table.allPIDs = { nil }

        #expect(try await blockers(processes: table) == [.couldNotCheck])
    }

    @Test("the first reason that holds wins")
    func order() async throws {
        try tree.folder("code/app/target/checkout/.git")
        try tree.file("code/app/target/.cargo-lock", "")
        let inside = ProcessTable.running(target + "/app")

        #expect(try await blockers(processes: inside, age: 0) == [.inUse])
        let held = try lock(target + "/.cargo-lock")
        defer { close(held) }
        #expect(try await blockers(processes: inside, age: 0) == [.building])
    }

    @Test("folders come largest first, and the largest can be picked")
    func largest() async throws {
        for (name, size) in [("small", 10_000), ("large", 2_000_000), ("middle", 500_000)] {
            try tree.repository("code/\(name)")
            try tree.cargoTarget("code/\(name)/target")
            try tree.file("code/\(name)/target/data", String(repeating: "x", count: size))
        }

        let scan = try await scan()

        #expect(scan.largest(2).map(\.name) == ["large", "middle"])
        #expect(scan.totalBytes == scan.folders.reduce(0) { $0 + $1.sizeBytes })
    }

    @Test("lists nothing when the volume can't be shown to share the startup container")
    func noContainer() async throws {
        let service = BuildFolderService(
            locations: BuildFolderLocations(home: tree.home, bundleIdentifier: "com.example.app"),
            system: BuildFolderSystem(homeDevice: { _ in nil }))

        let scan = try await service.scan(gitWork: GitWorkSettings(rootFolders: [tree.path("code")]))

        #expect(scan.folders.isEmpty)
    }
}
