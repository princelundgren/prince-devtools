import Darwin
import Foundation

/// What a folder is on disk, whatever its path says: two paths with one identity are one folder.
public struct BuildFolderIdentity: Hashable, Sendable {
    /// `st_dev`; not stable across a restart.
    public let device: dev_t
    /// `st_ino`.
    public let inode: ino_t
}

/// Which tool wrote a build folder.
public enum BuildFolderKind: Equatable, Sendable {
    /// A Cargo `target` folder; `root` is the repository or linked worktree that holds it.
    case rust(root: String)
    /// An Xcode DerivedData folder; `projectPath` is `nil` when its `info.plist` doesn't say.
    case derivedData(projectPath: String?)
}

/// Why a folder can't be deleted now. A folder shows the first that holds, in this order.
public enum BuildFolderBlocker: Int, CaseIterable, Sendable {
    /// Cargo holds one of the folder's locks.
    case building
    /// Xcode or one of its build services runs; blocks every DerivedData folder.
    case xcodeRunning
    /// A running program's executable is inside the folder.
    case inUse
    /// A Cargo target holds a `.git`.
    case containsRepository
    /// Something in it changed within the last hour.
    case justUsed
    /// A process, a lock file or part of the folder couldn't be read, or another volume is mounted
    /// inside it.
    case couldNotCheck
}

/// One build folder as a scan saw it.
public struct BuildFolder: Equatable, Identifiable, Sendable {
    /// The same as ``identity``, so a folder keeps its row across scans.
    public var id: BuildFolderIdentity { identity }

    /// What ``BuildFolderService`` requires to be unchanged before it deletes.
    public let identity: BuildFolderIdentity
    /// As `realpath` gives it.
    public let path: String
    /// The repository's or Xcode project's name, straight from disk: sanitize it before showing it.
    public let name: String
    /// Which tool wrote it, and where its project is.
    public let kind: BuildFolderKind
    /// Allocated bytes; APFS clones share blocks, so deleting can free less.
    public let sizeBytes: UInt64
    /// The newest modification time of anything in it, itself included.
    public let lastUsed: Date
    /// `nil` when the folder could be deleted when it was scanned.
    public let blocker: BuildFolderBlocker?
}

struct ListedFolder: Equatable, Sendable {
    let identity: BuildFolderIdentity
    let path: String
    let name: String
    let kind: BuildFolderKind
}
