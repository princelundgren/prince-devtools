import Darwin
import Foundation
@testable import BuildFolders

/// A home folder of real files inside the temporary folder, removed with the instance.
final class TestTree {
    static let cargoTag = """
        Signature: 8a477f597d28d172789f06886806bc55
        # This file is a cache directory tag created by cargo.
        # For information about cache directory tags see https://bford.info/cachedir/

        """

    let home: String
    private let base: String

    init() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("buildfolders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        base = FileSystem.realPath(temporary.path)!
        home = base + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    deinit {
        // Tests leave read-only and immutable entries behind.
        Self.run("/usr/bin/chflags", ["-R", "nouchg", base])
        Self.run("/bin/chmod", ["-R", "u+rwX", base])
        try? FileManager.default.removeItem(atPath: base)
    }

    var device: dev_t { FileStatus(path: home)!.identity.device }

    func path(_ relative: String) -> String { home + "/" + relative }

    @discardableResult
    func folder(_ relative: String) throws -> String {
        let path = path(relative)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @discardableResult
    func file(_ relative: String, _ contents: String = "x") throws -> String {
        let path = path(relative)
        try folder((relative as NSString).deletingLastPathComponent)
        try contents.write(toFile: path, atomically: false, encoding: .utf8)
        return path
    }

    func link(_ relative: String, to destination: String) throws {
        try folder((relative as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: path(relative), withDestinationPath: destination)
    }

    @discardableResult
    func cargoTarget(_ relative: String, tag: String = TestTree.cargoTag) throws -> String {
        try file(relative + "/CACHEDIR.TAG", tag)
        return path(relative)
    }

    func git(_ arguments: [String], in relative: String) throws {
        let status = Self.run(
            "/usr/bin/git",
            ["-C", path(relative), "-c", "user.name=t", "-c", "user.email=t@example.com",
             "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments)
        guard status == 0 else { throw CocoaError(.executableLoad) }
    }

    /// A repository with one commit.
    func repository(_ relative: String) throws {
        try folder(relative)
        try git(["init", "--quiet"], in: relative)
        try git(["commit", "--quiet", "--allow-empty", "-m", "start"], in: relative)
    }

    @discardableResult
    private static func run(_ executable: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
