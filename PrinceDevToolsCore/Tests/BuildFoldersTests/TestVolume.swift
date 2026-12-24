import Foundation
import Testing

/// A small disk image of the test's own, mounted on a folder until ``detach()``.
struct TestVolume {
    /// `false` only where `hdiutil` makes an image and then can't attach it, for tests to skip on.
    static let canAttach: Bool = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("buildfolders-probe-\(UUID().uuidString)", isDirectory: true)
        let mountPoint = folder.appendingPathComponent("volume").path
        let image = folder.appendingPathComponent("volume.dmg").path
        try? FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard create(image) == 0 else { return true }
        guard attach(image, at: mountPoint) == 0 else { return false }
        _ = hdiutil(["detach", "-force", mountPoint])
        return true
    }()

    static let cannotAttach: Comment = "hdiutil can't attach a disk image on this machine"

    private let mountPoint: String

    init(at mountPoint: String, image: String) throws {
        self.mountPoint = mountPoint
        try #require(Self.create(image) == 0)
        try #require(Self.attach(image, at: mountPoint) == 0)
    }

    func detach() {
        #expect(Self.hdiutil(["detach", "-force", mountPoint]) == 0)
    }

    private static func create(_ image: String) -> Int32 {
        hdiutil(["create", "-size", "10m", "-fs", "HFS+", "-volname", "buildfolders", image])
    }

    private static func attach(_ image: String, at mountPoint: String) -> Int32 {
        hdiutil(["attach", "-nobrowse", "-mountpoint", mountPoint, image])
    }

    private static func hdiutil(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
