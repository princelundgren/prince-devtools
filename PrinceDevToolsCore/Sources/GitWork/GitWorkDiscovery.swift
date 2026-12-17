import Foundation

/// Walks user-configured root folders to find candidate Git repositories up to a bounded depth.
public enum GitWorkDiscovery {
    public static let excludedDirectoryNames: Set<String> = [
        ".git",
        "node_modules",
        ".build",
        "DerivedData",
        "target",
        ".venv",
        "venv",
        "vendor",
        "Pods",
        "dist",
        "build",
        ".next",
        ".cache",
        ".Trash"
    ]

    /// Canonicalizes a filesystem path by expanding `~`, resolving symlinks, and standardizing.
    public static func canonicalPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Discovers candidate repository directories under `rootFolders` up to `maxDepth` (clamped to `1...5`).
    /// Depth 0 (each configured root folder itself) is checked for `.git` first.
    public static func discoverCandidateRepositories(
        rootFolders: [String],
        maxDepth: Int,
        fileManager: FileManager = .default,
        isCancelled: () -> Bool = { false }
    ) -> [String] {
        let depthLimit = GitWorkSettings.clampDepth(maxDepth)
        var discovered: [String] = []
        var seen: Set<String> = []

        for rawRoot in rootFolders {
            if isCancelled() { break }
            let trimmed = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let rootPath = canonicalPath(trimmed)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            walk(
                directory: URL(fileURLWithPath: rootPath, isDirectory: true),
                depth: 0,
                maxDepth: depthLimit,
                fileManager: fileManager,
                isCancelled: isCancelled,
                seen: &seen,
                discovered: &discovered)
        }

        return discovered
    }

    private static func walk(
        directory: URL,
        depth: Int,
        maxDepth: Int,
        fileManager: FileManager,
        isCancelled: () -> Bool,
        seen: inout Set<String>,
        discovered: inout [String]
    ) {
        guard !isCancelled() else { return }
        let gitURL = directory.appendingPathComponent(".git", isDirectory: false)
        if fileManager.fileExists(atPath: gitURL.path) {
            let canonical = canonicalPath(directory.path)
            if seen.insert(canonical).inserted {
                discovered.append(canonical)
            }
            return
        }

        guard depth < maxDepth else { return }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: []
        ) else {
            return
        }

        let sortedChildren = children.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for child in sortedChildren {
            if isCancelled() { return }
            let name = child.lastPathComponent
            if excludedDirectoryNames.contains(name) { continue }

            guard let values = try? child.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true,
                  values.isPackage != true,
                  values.isDirectory == true
            else {
                continue
            }

            walk(
                directory: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                fileManager: fileManager,
                isCancelled: isCancelled,
                seen: &seen,
                discovered: &discovered)
        }
    }
}
