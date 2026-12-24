import Darwin
import Foundation
import GitWork

/// Finds the folders Cargo built into, without running a subprocess.
struct RustListing {
    static let maxDepth = 5
    private static let tagSignature = "Signature: 8a477f597d28d172789f06886806bc55"
    private static let cargoLine = "# This file is a cache directory tag created by cargo."

    let device: dev_t

    func folders(under rootFolders: [String], maxDepth: Int) throws -> [ListedFolder] {
        var seen: Set<BuildFolderIdentity> = []
        var folders: [ListedFolder] = []
        for (root, name) in Self.roots(under: rootFolders, maxDepth: maxDepth) {
            folders += try self.folders(in: root, name: name).filter { seen.insert($0.identity).inserted }
        }
        return folders
    }

    /// The targets of one repository or linked worktree; `root` as `realpath` gives it.
    func folders(in root: String, name: String) throws -> [ListedFolder] {
        guard FileStatus(path: root + "/.git") != nil, let directory = FileSystem.openDirectory(root) else {
            return []
        }
        defer { close(directory) }
        var folders: [ListedFolder] = []
        try walk(directory, path: root, depth: 1) { identity, path in
            folders.append(ListedFolder(identity: identity, path: path, name: name, kind: .rust(root: root)))
        }
        return folders
    }

    private func walk(
        _ directory: Int32,
        path: String,
        depth: Int,
        found: (BuildFolderIdentity, String) -> Void
    ) throws {
        try Task.checkCancellation()
        for entry in FileSystem.entryNames(in: directory) ?? [] {
            guard let status = FileStatus(name: entry, in: directory), status.isDirectory else { continue }
            // Before the excluded names, which include `target`.
            if entry == "target" {
                if status.identity.device == device, Self.isCargoTarget(entry, in: directory) {
                    found(status.identity, path + "/" + entry)
                }
                continue
            }
            guard depth < Self.maxDepth, !GitWorkDiscovery.excludedDirectoryNames.contains(entry),
                  let child = FileSystem.openDirectory(entry, in: directory)
            else { continue }
            defer { close(child) }
            guard FileStatus(name: ".git", in: child) == nil else { continue }
            try walk(child, path: path + "/" + entry, depth: depth + 1, found: found)
        }
    }

    private static func isCargoTarget(_ name: String, in parent: Int32) -> Bool {
        guard let target = FileSystem.openDirectory(name, in: parent) else { return false }
        defer { close(target) }
        guard let data = FileSystem.contents(ofFile: "CACHEDIR.TAG", in: target) else { return false }
        let tag = String(decoding: data, as: UTF8.self)
        return tag.hasPrefix(tagSignature) && tag.split(whereSeparator: \.isNewline).contains { $0 == cargoLine }
    }

    /// Every repository and linked worktree under the folders, a worktree named after its repository.
    private static func roots(under rootFolders: [String], maxDepth: Int) -> [(String, String)] {
        var order: [String] = []
        var names: [String: String] = [:]
        let repositories = GitWorkDiscovery.discoverCandidateRepositories(
            rootFolders: rootFolders, maxDepth: maxDepth, isCancelled: { Task.isCancelled })
        for repository in repositories.compactMap(FileSystem.realPath) {
            let name = URL(fileURLWithPath: repository).lastPathComponent
            if names[repository] == nil {
                order.append(repository)
                names[repository] = name
            }
            for worktree in linkedWorktrees(of: repository) {
                if names[worktree] == nil { order.append(worktree) }
                names[worktree] = name
            }
        }
        return order.map { ($0, names[$0] ?? "") }
    }

    /// The worktrees named by `.git/worktrees/<id>/gitdir` that still exist.
    private static func linkedWorktrees(of repository: String) -> [String] {
        let administration = repository + "/.git/worktrees"
        guard let directory = FileSystem.openDirectory(administration) else { return [] }
        defer { close(directory) }
        return (FileSystem.entryNames(in: directory) ?? []).compactMap { id in
            guard let entry = FileSystem.openDirectory(id, in: directory) else { return nil }
            defer { close(entry) }
            guard let data = FileSystem.contents(ofFile: "gitdir", in: entry) else { return nil }
            var gitFile = String(decoding: data, as: UTF8.self)
            while gitFile.last?.isNewline == true { gitFile.removeLast() }
            if !gitFile.hasPrefix("/") { gitFile = "\(administration)/\(id)/\(gitFile)" }
            guard gitFile.hasSuffix("/.git"), FileStatus(path: gitFile)?.isRegularFile == true else { return nil }
            return FileSystem.realPath(String(gitFile.dropLast("/.git".count)))
        }
    }
}
