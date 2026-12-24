import Darwin
import Foundation
import GitWork
import os

/// The build folders of one scan.
public struct BuildFolderScan: Equatable, Sendable {
    /// Largest first.
    public let folders: [BuildFolder]
    /// Confirmed deletions that left something in `Deleting` and aren't running now.
    public let unfinished: [BuildFolderLeftover]
    /// Folders left in `Moving`, which nothing deletes: show their paths.
    public let stranded: [BuildFolderLeftover]

    /// The size of ``folders``; leftovers aren't counted.
    public var totalBytes: UInt64 {
        folders.reduce(0) { $0 + $1.sizeBytes }
    }

    /// The `count` largest folders, whether or not they can be deleted now.
    public func largest(_ count: Int) -> [BuildFolder] {
        Array(folders.prefix(count))
    }
}

/// Lists build folders and deletes one on request. Its functions walk the disk: call them from a
/// low-priority task, never wait for them on the main actor.
public final class BuildFolderService: Sendable {
    private static let justUsedInterval: TimeInterval = 3_600

    let locations: BuildFolderLocations
    let system: BuildFolderSystem
    /// The names in `Moving` and `Deleting` that a running deletion owns.
    let inFlight = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Keep one instance: it knows which removals are running.
    public convenience init(locations: BuildFolderLocations) {
        self.init(locations: locations, system: BuildFolderSystem())
    }

    init(locations: BuildFolderLocations, system: BuildFolderSystem) {
        self.locations = locations
        self.system = system
    }

    /// Lists Cargo targets under Git Work's folders and Xcode's DerivedData folders, with size, last
    /// use and what blocks a deletion. Runs no subprocess. With no Git Work folders, only
    /// DerivedData is listed. Throws only `CancellationError`.
    public func scan(gitWork: GitWorkSettings) async throws -> BuildFolderScan {
        var listed: [ListedFolder] = []
        if let device = system.homeDevice(locations.home) {
            listed = try RustListing(device: device)
                .folders(under: gitWork.rootFolders, maxDepth: gitWork.clampedMaxDepth)
            listed += try DerivedDataListing(device: device).folders(at: locations)
        }
        let processes = RunningExecutables(system.processes)
        let folders = try listed.map { try inspect($0, processes: { processes }) }
        let unfinished = try leftovers(in: "Deleting")
        let stranded = try leftovers(in: "Moving")
        try Task.checkCancellation()
        return BuildFolderScan(
            folders: folders.sorted { ($1.sizeBytes, $0.path) < ($0.sizeBytes, $1.path) },
            unfinished: unfinished,
            stranded: stranded)
    }

    /// `processes` is asked after the folder is walked.
    func inspect(
        _ folder: ListedFolder,
        processes: () -> RunningExecutables,
        holding locks: CargoLocks? = nil
    ) throws -> BuildFolder {
        let contents = try FolderContents.read(folder.path, holding: locks)
        return BuildFolder(
            identity: folder.identity,
            path: folder.path,
            name: folder.name,
            kind: folder.kind,
            sizeBytes: contents.allocatedBytes,
            lastUsed: contents.newestChange,
            blocker: blocker(for: folder, contents: contents, processes: processes()))
    }

    private func blocker(
        for folder: ListedFolder,
        contents: FolderContents,
        processes: RunningExecutables
    ) -> BuildFolderBlocker? {
        let isRust = if case .rust = folder.kind { true } else { false }
        if isRust, contents.isBuilding { return .building }
        if !isRust, processes.includesXcode { return .xcodeRunning }
        if processes.runsFrom(folder.path) { return .inUse }
        if isRust, contents.holdsRepository { return .containsRepository }
        if system.now().timeIntervalSince(contents.newestChange) < Self.justUsedInterval { return .justUsed }
        if contents.isIncomplete || !processes.isComplete { return .couldNotCheck }
        return nil
    }
}
