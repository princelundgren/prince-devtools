import Foundation
import System
import Testing
@testable import BuildFolders

@Suite("Running executables")
struct RunningExecutablesTests {
    @Test("every Xcode process counts", arguments: ["Xcode", "xcodebuild", "XCBBuildService", "SWBBuildService"])
    func xcode(name: String) {
        #expect(RunningExecutables(.running("/somewhere/\(name)")).includesXcode)
    }

    @Test("a program inside a folder runs from it, one in a sibling with a longer name doesn't")
    func wholeComponents() {
        #expect(RunningExecutables(.running("/code/target/debug/app")).runsFrom("/code/target"))
        #expect(!RunningExecutables(.running("/code/target2/debug/app")).runsFrom("/code/target"))
    }

    @Test("a real program running from a folder under /private/tmp is found")
    func realProgram() throws {
        let base = "/private/tmp/buildfolders-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: base + "/target", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: base + "/target/sleep")
        // macOS kills a copy of a system binary that keeps Apple's signature.
        let signing = try Process.run(
            URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-f", "-s", "-", base + "/target/sleep"])
        signing.waitUntilExit()
        let process = try Process.run(URL(fileURLWithPath: base + "/target/sleep"), arguments: ["60"])
        defer {
            process.terminate()
            process.waitUntilExit()
        }

        #expect(RunningExecutables(.live).runsFrom(FileSystem.realPath(base + "/target")!))
        #expect(process.isRunning)
    }

    @Test("a process list that can't be read is incomplete")
    func noProcessList() {
        var table = ProcessTable.none
        table.allPIDs = { nil }

        #expect(!RunningExecutables(table).isComplete)
    }

    @Test("a list of the user's own processes that can't be read is incomplete")
    func noOwnProcessList() {
        var table = ProcessTable.running("/bin/sh")
        table.ownPIDs = { nil }

        #expect(!RunningExecutables(table).isComplete)
    }

    @Test("a process that exited or lost its executable doesn't matter",
          arguments: [Errno.noSuchProcess, .noSuchFileOrDirectory])
    func exited(error: Errno) {
        #expect(RunningExecutables(.failing(error, own: true)).isComplete)
    }

    @Test("any other error matters for the user's own process only")
    func processError() {
        #expect(!RunningExecutables(.failing(.notPermitted, own: true)).isComplete)
        #expect(RunningExecutables(.failing(.notPermitted, own: false)).isComplete)
    }
}

extension ProcessTable {
    static let none = ProcessTable(allPIDs: { [] }, ownPIDs: { [] }, executablePath: { _ in .success("/bin/sh") })

    static func running(_ path: String) -> ProcessTable {
        ProcessTable(allPIDs: { [42] }, ownPIDs: { [42] }, executablePath: { _ in .success(path) })
    }

    static func failing(_ error: Errno, own: Bool) -> ProcessTable {
        ProcessTable(allPIDs: { [42] }, ownPIDs: { own ? [42] : [] }, executablePath: { _ in .failure(error) })
    }
}
