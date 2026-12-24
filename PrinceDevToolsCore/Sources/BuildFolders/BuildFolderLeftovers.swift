import Darwin
import Foundation

/// A folder that a deletion moved and didn't finish.
public struct BuildFolderLeftover: Equatable, Identifiable, Sendable {
    /// Its name in `Moving` or `Deleting`.
    public let id: String
    public let path: String
    public let sizeBytes: UInt64
}

extension BuildFolderService {
    /// Try Again: removes one of a scan's `unfinished` folders in the background. The task gives
    /// `false` when something is left, or when the folder is already being removed.
    public func retry(_ leftover: BuildFolderLeftover) -> Task<Bool, Never> {
        guard claim(leftover.id) else { return Task { false } }
        return removal(of: leftover.id)
    }

    /// Removes, in the background, everything that confirmed deletions left in `Deleting`; call it
    /// at launch. `Moving` is never touched. The task gives `false` when something is left.
    @discardableResult
    public func removeUnfinished() -> Task<Bool, Never> {
        let removals = entries(of: "Deleting").filter(claim).map(removal(of:))
        return Task(priority: .background) {
            var isAllRemoved = true
            for removal in removals {
                let isRemoved = await removal.value
                isAllRemoved = isAllRemoved && isRemoved
            }
            return isAllRemoved
        }
    }

    func leftovers(in folder: String) throws -> [BuildFolderLeftover] {
        // Both sides of the listing: a deletion claims its name before the folder appears.
        let claimedBefore = inFlight.withLock { $0 }
        let names = entries(of: folder)
        let claimed = claimedBefore.union(inFlight.withLock { $0 })
        return try names.filter { !claimed.contains($0) }.compactMap { name in
            let path = cachesPath(folder) + "/" + name
            guard FileStatus(path: path) != nil else { return nil }
            return BuildFolderLeftover(id: name, path: path, sizeBytes: try FolderContents.read(path).allocatedBytes)
        }
    }

    /// What a deletion put in `folder`, named by a UUID; empty unless `folder` is real.
    private func entries(of folder: String) -> [String] {
        guard let directory = openCachesFolder(folder) else { return [] }
        defer { close(directory) }
        return (FileSystem.entryNames(in: directory) ?? []).filter { UUID(uuidString: $0) != nil }
    }

    private func claim(_ name: String) -> Bool {
        UUID(uuidString: name) != nil && inFlight.withLock { $0.insert(name).inserted }
    }
}
