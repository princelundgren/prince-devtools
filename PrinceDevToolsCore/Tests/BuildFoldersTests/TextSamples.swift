import Foundation
@testable import BuildFolders

func sampleFolder(
    _ name: String = "api",
    bytes: UInt64 = 68_000_000_000,
    path: String = "/home/me/code/api/target",
    kind: BuildFolderKind = .rust(root: "/home/me/code/api"),
    blocker: BuildFolderBlocker? = nil,
    inode: ino_t = 1
) -> BuildFolder {
    BuildFolder(
        identity: BuildFolderIdentity(device: 1, inode: inode),
        path: path,
        name: name,
        kind: kind,
        sizeBytes: bytes,
        lastUsed: Date(timeIntervalSince1970: 0),
        blocker: blocker)
}

func sampleScan(_ folders: [BuildFolder]) -> BuildFolderScan {
    BuildFolderScan(folders: folders, unfinished: [], stranded: [])
}
