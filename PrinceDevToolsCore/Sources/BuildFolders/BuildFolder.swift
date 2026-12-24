import Darwin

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

struct ListedFolder: Equatable, Sendable {
    let identity: BuildFolderIdentity
    let path: String
    let name: String
    let kind: BuildFolderKind
}
