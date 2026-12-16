import Darwin
import Foundation

public struct AgentFocusAction: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

public enum AgentFocusError: Error, Equatable, Sendable {
    case invalidAddress
    case missingCLI
    case launchFailed(String)
    case timedOut
    case nonZeroExit(Int32, String)

    public var userMessage: String {
        switch self {
        case .invalidAddress:
            "Cannot focus terminal: invalid address."
        case .missingCLI:
            "herdr-app not found. Set its path in Settings → Agents."
        case .launchFailed(let detail):
            "Couldn't launch herdr-app: \(detail)"
        case .timedOut:
            "herdr-app timed out while focusing the terminal."
        case .nonZeroExit(_, let detail):
            detail.isEmpty ? "herdr-app couldn't focus that terminal." : detail
        }
    }
}

/// Validates Herdr terminal addresses and builds direct `herdr-app` focus invocations.
public enum AgentFocusPlanner {
    /// Matches `^[A-Za-z0-9._][A-Za-z0-9._-]*$` (non-empty, max 128 chars, no leading `-`).
    public static func isValidAddress(_ address: String) -> Bool {
        guard !address.isEmpty, address.count <= 128 else { return false }
        let scalars = Array(address.unicodeScalars)
        guard let first = scalars.first, isAllowedFirstScalar(first) else { return false }
        return scalars.dropFirst().allSatisfy(isAllowedBodyScalar)
    }

    private static func isAllowedFirstScalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z")
            || (scalar >= "a" && scalar <= "z")
            || (scalar >= "0" && scalar <= "9")
            || scalar == "." || scalar == "_"
    }

    private static func isAllowedBodyScalar(_ scalar: UnicodeScalar) -> Bool {
        isAllowedFirstScalar(scalar) || scalar == "-"
    }

    public static func resolveHerdrApp(
        override: String,
        homeDirectory: String = NSHomeDirectory(),
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = defaultIsExecutable
    ) -> String? {
        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty {
            let expanded = AgentWatcherSafeIO.standardizePath(trimmedOverride, homeDirectory: homeDirectory)
            return isExecutable(expanded) ? expanded : nil
        }

        var candidates = [
            homeDirectory + "/.local/bin/herdr-app",
            "/opt/homebrew/bin/herdr-app",
            "/usr/local/bin/herdr-app",
            "/usr/bin/herdr-app",
        ]
        if let pathEnv {
            for dir in pathEnv.split(separator: ":") where dir.hasPrefix("/") {
                candidates.append(String(dir) + "/herdr-app")
            }
        }

        var seen: Set<String> = []
        for candidate in candidates where seen.insert(candidate).inserted {
            if isExecutable(candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func planFocus(
        address: String,
        settings: AgentWatcherSettings,
        homeDirectory: String = NSHomeDirectory(),
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = defaultIsExecutable
    ) -> Result<AgentFocusAction, AgentFocusError> {
        guard isValidAddress(address) else { return .failure(.invalidAddress) }
        guard let executable = resolveHerdrApp(
            override: settings.herdrAppPathOverride,
            homeDirectory: homeDirectory,
            pathEnv: pathEnv,
            isExecutable: isExecutable)
        else { return .failure(.missingCLI) }

        return .success(AgentFocusAction(
            executable: executable,
            arguments: ["do", "agent.focus", "--terminal", address]))
    }

    public static func defaultIsExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }
}

/// Runs a planned `AgentFocusAction` directly by executable and argument list (never via shell).
public enum AgentFocusRunner {
    public static func run(
        _ action: AgentFocusAction,
        timeoutSeconds: TimeInterval = 5
    ) -> Result<Void, AgentFocusError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: action.executable)
        process.arguments = action.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        process.standardError = stderrPipe

        let stderrBox = LockedData()
        let readFD = stderrPipe.fileHandleForReading.fileDescriptor
        let currentFlags = fcntl(readFD, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }
        let readSource = DispatchSource.makeReadSource(
            fileDescriptor: readFD,
            queue: DispatchQueue.global(qos: .utility))
        let drainDone = DispatchSemaphore(value: 0)
        readSource.setEventHandler { [weak readSource] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    stderrBox.append(buffer.prefix(count), limit: 16_384)
                } else if count == 0 {
                    readSource?.cancel()
                    return
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else {
                    readSource?.cancel()
                    return
                }
            }
        }
        readSource.setCancelHandler {
            try? stderrPipe.fileHandleForReading.close()
            drainDone.signal()
        }

        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }

        do {
            try process.run()
        } catch {
            try? stderrPipe.fileHandleForWriting.close()
            readSource.resume()
            readSource.cancel()
            _ = drainDone.wait(timeout: .now() + .seconds(1))
            return .failure(.launchFailed(error.localizedDescription))
        }

        try? stderrPipe.fileHandleForWriting.close()
        readSource.resume()

        let waitResult = terminated.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            process.terminate()
            if terminated.wait(timeout: .now() + .milliseconds(300)) == .timedOut {
                let pid = process.processIdentifier
                if pid > 0 {
                    kill(pid, SIGKILL)
                    _ = terminated.wait(timeout: .now() + .milliseconds(300))
                }
            }
            readSource.cancel()
            _ = drainDone.wait(timeout: .now() + .seconds(1))
            return .failure(.timedOut)
        }

        if drainDone.wait(timeout: .now() + .seconds(1)) == .timedOut {
            readSource.cancel()
            _ = drainDone.wait(timeout: .now() + .seconds(1))
        }
        if process.terminationStatus == 0 {
            return .success(())
        }
        let message = String(decoding: stderrBox.snapshot(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(.nonZeroExit(process.terminationStatus, message))
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ bytes: ArraySlice<UInt8>, limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - data.count
        guard remaining > 0 else { return }
        data.append(contentsOf: bytes.prefix(remaining))
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
