import Darwin
import Foundation

/// Finds the folders Xcode named itself, leaving out its shared caches and folders a script named.
struct DerivedDataListing {
    let device: dev_t

    func folders(at locations: BuildFolderLocations) throws -> [ListedFolder] {
        guard let directory = FileSystem.openFolder(locations.derivedData, below: locations.home) else { return [] }
        defer { close(directory) }
        guard let path = FileSystem.realPath(locations.derivedData) else { return [] }
        var folders: [ListedFolder] = []
        for entry in FileSystem.entryNames(in: directory) ?? [] {
            try Task.checkCancellation()
            guard let match = entry.wholeMatch(of: /(.+)-[a-z]{28}/),
                  let status = FileStatus(name: entry, in: directory),
                  status.isDirectory, status.identity.device == device
            else { continue }
            folders.append(
                ListedFolder(
                    identity: status.identity,
                    path: path + "/" + entry,
                    name: String(match.1),
                    kind: .derivedData(projectPath: Self.projectPath(of: entry, in: directory))))
        }
        return folders
    }

    private static func projectPath(of name: String, in parent: Int32) -> String? {
        guard let folder = FileSystem.openDirectory(name, in: parent) else { return nil }
        defer { close(folder) }
        guard let data = FileSystem.contents(ofFile: "info.plist", in: folder),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["WorkspacePath"] as? String
    }
}
