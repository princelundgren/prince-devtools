import Darwin
import Foundation
import GitWork
import os
import System
import Testing
@testable import BuildFolders

@Suite("Deletion")
struct DeletionTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
        try tree.repository("code/app")
        try tree.cargoTarget("code/app/target")
        try tree.file("code/app/target/debug/app")
    }

    private var target: String { tree.path("code/app/target") }
    private var caches: String { tree.path("Library/Caches/com.example.app") }

    private func service(_ change: (inout BuildFolderSystem) -> Void = { _ in }) -> BuildFolderService {
        var system = BuildFolderSystem(
            processes: .none,
            now: { Date().addingTimeInterval(7_200) },
            trackedFiles: TrackedFilesCheck(timeout: TrackedFilesCheck.patience))
        change(&system)
        return BuildFolderService(
            locations: BuildFolderLocations(home: tree.home, bundleIdentifier: "com.example.app"),
            system: system)
    }

    private func scanned(_ path: String? = nil) async throws -> BuildFolder {
        let scan = try await service().scan(gitWork: GitWorkSettings(rootFolders: [tree.path("code")]))
        return try #require(scan.folders.first { $0.path == path ?? target })
    }

    private func error(_ folder: BuildFolder, _ service: BuildFolderService) async -> BuildFolderDeletionError? {
        do {
            _ = try await service.delete(folder).value
            return nil
        } catch {
            return error as? BuildFolderDeletionError
        }
    }

    /// Git that confirms `root` as a worktree's top and runs `script` when asked what it tracks.
    private func fakeGit(_ script: String, root: String) throws -> TrackedFilesCheck {
        let answers = "case \"$*\" in *rev-parse*) echo '\(root)';; *) \(script);; esac"
        let path = try tree.file("fake-git", "#!/bin/sh\n\(answers)\n")
        chmod(path, 0o700)
        return TrackedFilesCheck(gitPath: path, timeout: TrackedFilesCheck.patience)
    }

    private func exists(_ path: String) -> Bool {
        FileStatus(path: path) != nil
    }

    private func contents(_ folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: caches + "/" + folder)) ?? []
    }

    /// Puts another folder where `target` is, keeping the scanned one beside it.
    private static func replace(_ target: String) {
        rename(target, target + ".scanned")
        mkdir(target, 0o700)
        _ = FileManager.default.createFile(atPath: target + "/CACHEDIR.TAG", contents: Data(TestTree.cargoTag.utf8))
    }

    @Test("removes the chosen folder and nothing else")
    func deletes() async throws {
        let kept = try tree.file("code/app/source")
        let outside = try tree.file("outside/file")
        try tree.link("code/app/target/link", to: tree.path("outside"))
        try tree.file("code/app/target/frozen/file")
        chmod(target + "/frozen", 0o500)

        #expect(try await service().delete(scanned()).value)

        #expect(!exists(target))
        #expect(exists(kept) && exists(outside))
        #expect(contents("Moving").isEmpty && contents("Deleting").isEmpty)
    }

    @Test("removes a DerivedData folder, repositories in it included")
    func derivedData() async throws {
        let path = try tree.folder("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab")
        try tree.folder("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/checkout/.git")

        #expect(try await service().delete(scanned(path)).value)

        #expect(!exists(path))
    }

    @Test("leaves a folder replaced after the scan")
    func replacedAfterScan() async throws {
        let folder = try await scanned()
        Self.replace(target)

        #expect(await error(folder, service()) == .changed)
        #expect(exists(target) && exists(target + ".scanned/debug/app"))
    }

    @Test("leaves a folder that lost its tag after the scan")
    func untaggedAfterScan() async throws {
        let folder = try await scanned()
        try FileManager.default.removeItem(atPath: target + "/CACHEDIR.TAG")

        #expect(await error(folder, service()) == .changed)
        #expect(exists(target + "/debug/app"))
    }

    @Test("checks the blockers again")
    func blockedAfterScan() async throws {
        let folder = try await scanned()
        let program = target + "/debug/app"

        let error = await error(folder, service { $0.processes = .running(program) })

        #expect(error == .blocked(.inUse))
        #expect(exists(target))
    }

    @Test("checks the blockers after asking Git")
    func blockedWhileAskingGit() async throws {
        let folder = try await scanned()
        let git = try fakeGit("mkdir -p '\(target)/checkout/.git'", root: tree.path("code/app"))

        let error = await error(folder, service { $0.trackedFiles = git })

        #expect(error == .blocked(.containsRepository))
        #expect(exists(target + "/debug/app"))
    }

    @Test("reads the process list after walking the folder")
    func processesAfterWalk() async throws {
        let lockPath = try tree.file("code/app/target/debug/.cargo-lock", "")
        let descriptor = open(lockPath, O_RDONLY)
        defer { close(descriptor) }
        let folder = try await scanned()
        let wasLocked = OSAllocatedUnfairLock(initialState: false)

        _ = try await service { system in
            system.processes.allPIDs = {
                // The walk takes the lock, so a lock already held shows that it has run.
                wasLocked.withLock { $0 = flock(descriptor, LOCK_SH | LOCK_NB) != 0 }
                return []
            }
        }.delete(folder).value

        #expect(wasLocked.withLock { $0 })
    }

    @Test("leaves a folder whose repository is now reached through a link")
    func linkedRoot() async throws {
        try tree.repository("code/nested/app")
        try tree.cargoTarget("code/nested/app/target")
        let root = tree.path("code/nested/app")
        let folder = try await scanned(root + "/target")
        let nested = tree.path("code/nested")
        let moved = tree.path("code/moved")
        // Linked while Git is asked, which would itself refuse a link that was already there.
        let git = try fakeGit("mv '\(nested)' '\(moved)' && ln -s '\(moved)' '\(nested)'", root: root)

        let error = await error(folder, service { $0.trackedFiles = git })

        #expect(error == .changed)
        #expect(exists(moved + "/app/target"))
    }

    @Test("moves nothing when cancelled after the last check")
    func cancelled() async throws {
        let folder = try await scanned()
        let service = service { system in
            system.processes.allPIDs = {
                withUnsafeCurrentTask { $0?.cancel() }
                return []
            }
        }

        let deletion = Task { try await service.delete(folder) }

        await #expect(throws: CancellationError.self) { _ = try await deletion.value }
        #expect(exists(target + "/debug/app"))
    }

    @Test("asks Git in the worktree that holds the folder")
    func trackedInWorktree() async throws {
        try tree.git(["worktree", "add", "--quiet", tree.path("trees/feature")], in: "code/app")
        try tree.cargoTarget("trees/feature/target")
        try tree.file("trees/feature/target/kept")
        try tree.git(["add", "--force", "target/kept"], in: "trees/feature")
        let folder = try await scanned(tree.path("trees/feature/target"))

        #expect(await error(folder, service()) == .tracked)
        #expect(exists(tree.path("trees/feature/target/kept")))
    }

    @Test("holds Cargo's locks until the folder is moved")
    func locksHeld() async throws {
        let lockPath = try tree.file("code/app/target/debug/.cargo-lock", "")
        let descriptor = open(lockPath, O_RDONLY)
        defer { close(descriptor) }
        let wasFree = OSAllocatedUnfairLock(initialState: [Bool]())

        _ = try await service { system in
            let live = system.rename
            system.rename = { from, name, to, newName, flags in
                wasFree.withLock { $0.append(flock(descriptor, LOCK_SH | LOCK_NB) == 0) }
                return live(from, name, to, newName, flags)
            }
        }.delete(scanned()).value

        #expect(wasFree.withLock { $0.first } == false)
    }

    @Test("moves back a folder that replaced the scanned one just before the move")
    func replacedBeforeMove() async throws {
        let folder = try await scanned()
        let target = target

        let error = await error(folder, service { system in
            let live = system.rename
            system.rename = { from, name, to, newName, flags in
                if name == "target", flags == 0 { Self.replace(target) }
                return live(from, name, to, newName, flags)
            }
        })

        #expect(error == .replaced)
        #expect(exists(target + "/CACHEDIR.TAG") && exists(target + ".scanned/debug/app"))
        #expect(contents("Moving").isEmpty && contents("Deleting").isEmpty)
    }

    @Test("leaves it in Moving when a new folder has taken its path by then")
    func moveBackBlocked() async throws {
        let folder = try await scanned()
        let target = target

        let error = await error(folder, service { system in
            let live = system.rename
            system.rename = { from, name, to, newName, flags in
                if name == "target", flags == 0 {
                    Self.replace(target)
                    defer { mkdir(target, 0o700) }
                    return live(from, name, to, newName, flags)
                }
                return live(from, name, to, newName, flags)
            }
        })

        let stranded = try #require(contents("Moving").first)
        #expect(error == .stranded(path: caches + "/Moving/" + stranded))
        #expect(exists(caches + "/Moving/" + stranded + "/CACHEDIR.TAG"))
        #expect(exists(target) && contents("Deleting").isEmpty)
    }

    @Test("leaves the folder where it was when the move fails")
    func failedRename() async throws {
        let folder = try await scanned()

        let service = service { $0.rename = { _, _, _, _, _ in .notPermitted } }

        let error = await error(folder, service)

        #expect(error == .moveFailed(.notPermitted))
        #expect(exists(target + "/debug/app"))
        #expect(service.inFlight.withLock { $0 }.isEmpty)
    }

    @Test("moves it back when it can't go on to Deleting")
    func failedSecondRename() async throws {
        let folder = try await scanned()
        let calls = OSAllocatedUnfairLock(initialState: 0)

        let error = await error(folder, service { system in
            let live = system.rename
            system.rename = { from, name, to, newName, flags in
                let call = calls.withLock { count in
                    count += 1
                    return count
                }
                return call == 2 ? .notPermitted : live(from, name, to, newName, flags)
            }
        })

        #expect(error == .moveFailed(.notPermitted))
        #expect(exists(target + "/debug/app"))
        #expect(contents("Moving").isEmpty && contents("Deleting").isEmpty)
    }

    @Test("moves nothing when a volume is mounted on Moving or Deleting, or a folder above them",
          .enabled(if: TestVolume.canAttach, TestVolume.cannotAttach),
          arguments: [
              "Library/Caches", "Library/Caches/com.example.app",
              "Library/Caches/com.example.app/Moving", "Library/Caches/com.example.app/Deleting"
          ])
    func mountedCaches(mountPoint: String) async throws {
        let folder = try await scanned()
        let volume = try TestVolume(at: try tree.folder(mountPoint), image: tree.path("volume.dmg"))
        defer { volume.detach() }

        #expect(await error(folder, service()) == .unusableCaches)
        #expect(exists(target + "/debug/app"))
    }

    @Test("moves nothing when Moving or Deleting, or a folder above them, is a link", arguments: [
        "Library/Caches", "Library/Caches/com.example.app",
        "Library/Caches/com.example.app/Moving", "Library/Caches/com.example.app/Deleting"
    ])
    func linkedCaches(replaced: String) async throws {
        let folder = try await scanned()
        try tree.folder("elsewhere")
        try tree.link(replaced, to: tree.path("elsewhere"))

        #expect(await error(folder, service()) == .unusableCaches)
        #expect(exists(target + "/debug/app"))
        #expect(try FileManager.default.subpathsOfDirectory(atPath: tree.path("elsewhere"))
            .allSatisfy { !$0.hasSuffix("app") })
    }
}
