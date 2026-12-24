import Darwin
import Foundation

extension BuildFolderService {
    /// Deletes a folder the user confirmed. It is moved aside only if it is still the folder that
    /// was scanned, still a build folder, nothing blocks it and, for Cargo, Git tracks nothing in
    /// it. Returns once it is moved; the returned task removes it, is not to be cancelled, and gives
    /// `false` when something is left, which later scans list as unfinished.
    ///
    /// Throws `BuildFolderDeletionError`, or `CancellationError` before anything is moved.
    public func delete(_ folder: BuildFolder) async throws -> Task<Bool, Never> {
        // Asked first, so that nothing slow sits between the checks below and the move.
        if case .rust(let root) = folder.kind {
            try await system.trackedFiles.requireUntracked(folder.path, in: root)
        }
        guard let listed = try relist(folder), listed.identity == folder.identity else {
            throw BuildFolderDeletionError.changed
        }
        let locks = CargoLocks()
        // Held until the folder is moved, so that no build starts in between.
        defer { withExtendedLifetime(locks) {} }
        let current = try inspect(listed, processes: { RunningExecutables(system.processes) }, holding: locks)
        if let blocker = current.blocker { throw BuildFolderDeletionError.blocked(blocker) }
        try Task.checkCancellation()
        return removal(of: try moveToDeleting(listed))
    }

    /// The folder as the listing finds it now.
    private func relist(_ folder: BuildFolder) throws -> ListedFolder? {
        guard let device = system.homeDevice(locations.home) else { return nil }
        let listed: [ListedFolder]
        switch folder.kind {
        case .rust(let root):
            guard FileSystem.realPath(root) == root else { return nil }
            listed = try RustListing(device: device).folders(in: root, name: folder.name)
        case .derivedData:
            listed = try DerivedDataListing(device: device).folders(at: locations)
        }
        return listed.first { $0.path == folder.path }
    }

    /// The folder's new name in `Deleting`, which is marked as in flight.
    private func moveToDeleting(_ folder: ListedFolder) throws -> String {
        guard let moving = openCachesFolder("Moving", creating: true) else {
            throw BuildFolderDeletionError.unusableCaches
        }
        defer { close(moving) }
        guard let deleting = openCachesFolder("Deleting", creating: true) else {
            throw BuildFolderDeletionError.unusableCaches
        }
        defer { close(deleting) }
        let path = folder.path as NSString
        guard let parent = FileSystem.openDirectory(path.deletingLastPathComponent) else {
            throw BuildFolderDeletionError.changed
        }
        defer { close(parent) }

        let name = path.lastPathComponent
        let newName = UUID().uuidString
        let strandedPath = cachesPath("Moving") + "/" + newName
        inFlight.withLock { _ = $0.insert(newName) }
        var isInDeleting = false
        defer {
            if !isInDeleting { inFlight.withLock { _ = $0.remove(newName) } }
        }

        if let error = system.rename(parent, name, moving, newName, 0) {
            throw BuildFolderDeletionError.moveFailed(error)
        }
        // `RENAME_EXCL`, since a plain rename replaces an empty folder.
        func moveBack() -> Bool {
            system.rename(moving, newName, parent, name, UInt32(RENAME_EXCL)) == nil
        }
        guard FileStatus(name: newName, in: moving)?.identity == folder.identity else {
            throw moveBack() ? BuildFolderDeletionError.replaced : .stranded(path: strandedPath)
        }
        if let error = system.rename(moving, newName, deleting, newName, 0) {
            throw moveBack() ? BuildFolderDeletionError.moveFailed(error) : .stranded(path: strandedPath)
        }
        isInDeleting = true
        return newName
    }

    /// Removes `name` from `Deleting` in the background and then takes it out of flight.
    func removal(of name: String) -> Task<Bool, Never> {
        Task.detached(priority: .background) { [self] in
            defer { inFlight.withLock { _ = $0.remove(name) } }
            guard let deleting = openCachesFolder("Deleting") else { return false }
            defer { close(deleting) }
            return FolderRemoval.remove(name, in: deleting)
        }
    }

    func cachesPath(_ folder: String) -> String {
        "\(locations.caches)/\(locations.bundleIdentifier)/\(folder)"
    }

    /// `Moving` or `Deleting`, only when every folder from the home folder down is a real folder.
    /// The caller closes the descriptor.
    func openCachesFolder(_ folder: String, creating: Bool = false) -> Int32? {
        FileSystem.openFolder(cachesPath(folder), below: locations.home, creating: creating)
    }
}
