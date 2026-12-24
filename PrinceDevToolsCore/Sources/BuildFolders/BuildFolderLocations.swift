/// Where Build Folders reads and moves folders.
public struct BuildFolderLocations: Equatable, Sendable {
    /// As `realpath` gives it.
    public let home: String
    /// Xcode's DerivedData folder, whose direct children are listed.
    public let derivedData: String
    /// The folder that holds the app's own, `<caches>/<bundleIdentifier>`.
    public let caches: String
    /// Names the app's folder in `caches`; `Moving` and `Deleting` are made there.
    public let bundleIdentifier: String

    /// `derivedData` and `caches` default to their places in `home`, and must be below it: one that
    /// isn't, or that is reached through a symbolic link, is neither listed nor moved into.
    public init(home: String, bundleIdentifier: String, derivedData: String? = nil, caches: String? = nil) {
        let resolved = FileSystem.realPath(home) ?? home
        self.home = resolved
        self.bundleIdentifier = bundleIdentifier
        self.derivedData = derivedData ?? resolved + "/Library/Developer/Xcode/DerivedData"
        self.caches = caches ?? resolved + "/Library/Caches"
    }
}
