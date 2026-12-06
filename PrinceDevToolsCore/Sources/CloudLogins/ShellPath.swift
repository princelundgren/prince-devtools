import Darwin
import Foundation

/// The directories to search for the CLIs. `fromShell` is false when they are the standard
/// fallback, because the shell wasn't read or the read failed.
public struct ResolvedPath: Equatable, Sendable {
    public let directories: [URL]
    public let fromShell: Bool

    public init(directories: [URL], fromShell: Bool) {
        self.directories = directories
        self.fromShell = fromShell
    }

    /// The first executable regular file called `name` in `directories`.
    public func locate(_ name: String) -> URL? {
        for directory in directories {
            let candidate = directory.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: candidate.path)
            {
                return candidate
            }
        }
        return nil
    }

    /// `base` with `PATH` replaced by `directories`.
    public func childEnvironment(base: [String: String]) -> [String: String] {
        var child = base
        child["PATH"] = directories.map(\.path).joined(separator: ":")
        return child
    }
}

/// Finds the directories to search for the CLIs.
public protocol PathResolving: Sendable {
    /// Resolves `PATH`. When `forceRetry` is `true` (e.g. manual **Check Now**), a previously
    /// cached fallback failure is retried.
    func resolvePath(forceRetry: Bool) async -> ResolvedPath
}

public extension PathResolving {
    func resolvePath() async -> ResolvedPath {
        await resolvePath(forceRetry: false)
    }
}

/// Reads `PATH` lazily from the user's login shell on the first CLI invocation, since a GUI app
/// doesn't inherit Homebrew/mise paths. Allowlists only `/bin/zsh` and `/bin/bash`; any other shell
/// falls back to standard paths. Extracts only `PATH` framed by unique per-invocation sentinels,
/// dropping empty, relative, or world-writable directories. On timeout or a missing sentinel,
/// caches the fallback for the rest of this launch unless `forceRetry: true` is passed (e.g. on
/// manual **Check Now**).
public actor ShellPathResolver: PathResolving {
    public static let readTimeout = Duration.seconds(5)
    public static let allowedShellPaths: Set<String> = ["/bin/zsh", "/bin/bash"]
    public static let fallback = ResolvedPath(
        directories: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .map { URL(fileURLWithPath: $0) },
        fromShell: false)

    private let runner: any ProcessRunning
    private let shell: URL
    private let environment: [String: String]
    private let directoryCheck: @Sendable (String) -> Bool
    private var cached: ResolvedPath?
    private var inFlight: Task<[URL]?, Never>?

    public init(
        runner: any ProcessRunning,
        shell: URL,
        environment: [String: String],
        directoryCheck: @escaping @Sendable (String) -> Bool = ShellPathResolver.isSafePathDirectory
    ) {
        self.runner = runner
        self.shell = shell
        self.environment = environment
        self.directoryCheck = directoryCheck
    }

    public func resolvePath(forceRetry: Bool = false) async -> ResolvedPath {
        if let cached {
            if cached.fromShell || !forceRetry {
                return cached
            }
            self.cached = nil
        }
        guard Self.allowedShellPaths.contains(shell.path) else {
            cached = Self.fallback
            return Self.fallback
        }
        let read: Task<[URL]?, Never>
        if let inFlight {
            read = inFlight
        } else {
            read = Task { [runner, shell, environment, directoryCheck] in
                await Self.readDirectories(
                    runner: runner,
                    shell: shell,
                    environment: environment,
                    directoryCheck: directoryCheck)
            }
            inFlight = read
        }
        let directories = await read.value
        if inFlight == read { inFlight = nil }
        guard let directories else {
            cached = Self.fallback
            return Self.fallback
        }
        let resolved = ResolvedPath(directories: directories, fromShell: true)
        cached = resolved
        return resolved
    }

    /// The first executable file called `name` on the resolved `PATH`.
    public func locate(_ name: String) async -> URL? {
        await resolvePath().locate(name)
    }

    /// `base` with `PATH` replaced by the resolved one.
    public func childEnvironment(base: [String: String]) async -> [String: String] {
        await resolvePath().childEnvironment(base: base)
    }

    /// Returns `true` when `path` is an existing directory that is not world-writable (`S_IWOTH`).
    public static func isSafePathDirectory(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return (st.st_mode & S_IWOTH) == 0
    }

    private static func readDirectories(
        runner: any ProcessRunning,
        shell: URL,
        environment: [String: String],
        directoryCheck: @Sendable (String) -> Bool
    ) async -> [URL]? {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let startMarker = "__PDT_PATH_\(token)__"
        let endMarker = "__PDT_END_\(token)__"
        let script = "printf '\\n\(startMarker)%s\(endMarker)\\n' \"$PATH\""
        let outcome = await runner.run(
            executable: shell,
            arguments: ["-i", "-l", "-c", script],
            environment: environment,
            timeout: readTimeout)
        let output: String
        switch outcome {
        case .exited(_, let text), .signalled(_, let text):
            output = text
        case .timedOut, .cancelled, .launchFailed:
            return nil
        }
        guard let end = output.range(of: endMarker, options: .backwards),
              let start = output.range(of: startMarker, options: .backwards, range: output.startIndex..<end.lowerBound)
        else { return nil }
        let directories = output[start.upperBound..<end.lowerBound]
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0.hasPrefix("/") && directoryCheck($0) }
            .map { URL(fileURLWithPath: $0) }
        return directories.isEmpty ? nil : directories
    }
}
