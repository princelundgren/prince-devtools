import Foundation

/// Resolves the `gh` executable path using a shared validator that requires an absolute path
/// resolving symlinks to an executable regular file.
public struct GHExecutableResolver: Sendable {
    public static let defaultStandardPaths = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]

    public let standardPaths: [String]

    public init(standardPaths: [String] = GHExecutableResolver.defaultStandardPaths) {
        self.standardPaths = standardPaths
    }

    /// Validates a single candidate path: must be absolute, and after resolving symlinks must
    /// point to an existing regular file with execute permission.
    public func validateExecutable(at path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }

        let resolved = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().path
        guard resolved.hasPrefix("/") else { return nil }

        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: resolved),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular,
              fileManager.isExecutableFile(atPath: resolved)
        else {
            return nil
        }
        return resolved
    }

    /// Resolves `gh`:
    /// 1. When `override` is non-empty after trimming, validates only that path and returns `nil`
    ///    if invalid (never falling back to auto-detection).
    /// 2. Otherwise checks `standardPaths`, then absolute entries in `environment["PATH"]`.
    public func resolve(
        override: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty {
            return validateExecutable(at: trimmedOverride)
        }

        for candidate in standardPaths {
            if let valid = validateExecutable(at: candidate) {
                return valid
            }
        }

        if let pathEnv = environment["PATH"] {
            for entry in pathEnv.split(separator: ":", omittingEmptySubsequences: true) {
                let directory = String(entry)
                guard directory.hasPrefix("/") else { continue }
                let candidate = (directory as NSString).appendingPathComponent("gh")
                if let valid = validateExecutable(at: candidate) {
                    return valid
                }
            }
        }

        return nil
    }
}
