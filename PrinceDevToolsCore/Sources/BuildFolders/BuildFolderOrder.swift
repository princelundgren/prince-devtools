import Foundation

/// How the list of build folders is ordered.
public enum BuildFolderOrder: String, CaseIterable, Sendable {
    /// Largest first.
    case size
    /// Longest unused first; folders whose last use is unknown come last.
    case lastUsed

    /// `folders` in this order. Folders last used at the same time go largest first, and equal
    /// sizes by path.
    public func sorted(_ folders: [BuildFolder]) -> [BuildFolder] {
        switch self {
        case .size: folders.sorted(by: Self.isLarger)
        case .lastUsed:
            folders.sorted { first, second in
                guard first.lastUsed != second.lastUsed else { return Self.isLarger(first, second) }
                if first.lastUsed == .distantPast { return false }
                if second.lastUsed == .distantPast { return true }
                return first.lastUsed < second.lastUsed
            }
        }
    }

    private static func isLarger(_ first: BuildFolder, _ second: BuildFolder) -> Bool {
        (second.sizeBytes, first.path) < (first.sizeBytes, second.path)
    }
}
