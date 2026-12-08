import Darwin
import Foundation

public enum RestoreAction: Equatable, Sendable {
    case orcaCreate(executable: String, arguments: [String])
    case herdrSend(executable: String, arguments: [String], stripEnvKeys: [String])
    case herdrNewTab(executable: String, arguments: [String])

    public var executable: String {
        switch self {
        case .orcaCreate(let exe, _), .herdrSend(let exe, _, _), .herdrNewTab(let exe, _):
            exe
        }
    }

    public var arguments: [String] {
        switch self {
        case .orcaCreate(_, let args), .herdrSend(_, let args, _), .herdrNewTab(_, let args):
            args
        }
    }

    public var stripEnvKeys: [String] {
        switch self {
        case .herdrSend(_, _, let keys): keys
        case .orcaCreate, .herdrNewTab: []
        }
    }
}

public enum RestorePlanItem: Equatable, Sendable {
    case skipAlreadyLive(SavedSession)
    case skipInvalid(SavedSession, reason: String)
    case skipMissingFolder(SavedSession)
    case skipMissingCLI(SavedSession, toolName: String)
    case run(SavedSession, RestoreAction)
}

public struct RestoreFailure: Equatable, Sendable {
    public let session: SavedSession
    public let message: String

    public init(session: SavedSession, message: String) {
        self.session = session
        self.message = message
    }
}

public struct RestoreSummary: Equatable, Sendable {
    public let restoredCount: Int
    public let skippedLiveCount: Int
    public let failures: [RestoreFailure]

    public init(restoredCount: Int, skippedLiveCount: Int, failures: [RestoreFailure]) {
        self.restoredCount = restoredCount
        self.skippedLiveCount = skippedLiveCount
        self.failures = failures
    }
}

/// Pure, unit-testable restore planner and safe `Process` runner (invoked only on explicit user click).
public enum SessionRestorer {
    public static func isValidSessionID(_ id: String, agent: AgentKind) -> Bool {
        guard !id.isEmpty, id.count <= 128,
              id.rangeOfCharacter(from: .controlCharacters) == nil
        else { return false }
        switch agent {
        case .claude, .antigravity:
            return UUID(uuidString: id) != nil
        case .kiro:
            return !id.hasPrefix("-") && id.unicodeScalars.allSatisfy { scalar in
                (scalar >= "a" && scalar <= "z")
                    || (scalar >= "A" && scalar <= "Z")
                    || (scalar >= "0" && scalar <= "9")
                    || scalar == "_" || scalar == "-"
            }
        }
    }

    /// POSIX single-quote escaping so paths and names are safe inside shell startup commands.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func resumeCommand(for session: SavedSession) -> String? {
        guard isValidSessionID(session.sessionID, agent: session.agent) else { return nil }
        guard session.launchDirectory.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }

        let cdPart = "cd \(shellQuote(session.launchDirectory))"
        switch session.agent {
        case .claude:
            var parts: [String] = []
            if let configDir = session.claudeConfigDir {
                guard configDir.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                parts.append("CLAUDE_CONFIG_DIR=\(shellQuote(configDir))")
            }
            parts.append("claude")
            if let worktreeName = session.worktreeName {
                guard worktreeName.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                parts.append("--worktree")
                parts.append(shellQuote(worktreeName))
            }
            parts.append("--resume")
            parts.append(session.sessionID)
            return "\(cdPart) && \(parts.joined(separator: " "))"

        case .kiro:
            var parts = ["kiro-cli", "chat"]
            if session.trustAllTools {
                parts.append("--trust-all-tools")
            }
            parts.append("--resume-id")
            parts.append(session.sessionID)
            return "\(cdPart) && \(parts.joined(separator: " "))"

        case .antigravity:
            return "\(cdPart) && agy --conversation \(session.sessionID)"
        }
    }

    public static func resumeArgv(for session: SavedSession) -> [String]? {
        guard isValidSessionID(session.sessionID, agent: session.agent) else { return nil }
        guard session.launchDirectory.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        switch session.agent {
        case .claude:
            var argv: [String] = []
            if let configDir = session.claudeConfigDir {
                guard configDir.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                argv.append(contentsOf: ["env", "CLAUDE_CONFIG_DIR=\(configDir)"])
            }
            argv.append("claude")
            if let worktreeName = session.worktreeName {
                guard worktreeName.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                argv.append(contentsOf: ["--worktree", worktreeName])
            }
            argv.append(contentsOf: ["--resume", session.sessionID])
            return argv

        case .kiro:
            var argv = ["kiro-cli", "chat"]
            if session.trustAllTools {
                argv.append("--trust-all-tools")
            }
            argv.append(contentsOf: ["--resume-id", session.sessionID])
            return argv

        case .antigravity:
            return ["agy", "--conversation", session.sessionID]
        }
    }

    public static func planRestore(
        sessions: [SavedSession],
        liveSessionIDs: Set<String>,
        herdrTerminals: [String: HerdrTerminalInfo],
        directoryExists: (String) -> Bool,
        resolveCLI: (String) -> String?
    ) -> [RestorePlanItem] {
        var claimedHerdrHandles: Set<String> = []
        return sessions.map { session in
            if liveSessionIDs.contains(session.id) {
                return .skipAlreadyLive(session)
            }
            guard isValidSessionID(session.sessionID, agent: session.agent) else {
                return .skipInvalid(session, reason: "Invalid session ID")
            }
            guard directoryExists(session.launchDirectory) else {
                return .skipMissingFolder(session)
            }

            switch session.terminal {
            case .orca:
                guard let orcaPath = resolveCLI("orca") else {
                    return .skipMissingCLI(session, toolName: "orca")
                }
                guard let command = resumeCommand(for: session) else {
                    return .skipInvalid(session, reason: "Unsafe path or argument")
                }
                var args = [
                    "terminal", "create",
                    "--worktree", "path:\(session.launchDirectory)",
                ]
                let cleanTitle = sanitizeTitle(session.displayTitle)
                if !cleanTitle.isEmpty {
                    args.append(contentsOf: ["--title", cleanTitle])
                }
                args.append(contentsOf: ["--command", command])
                return .run(session, .orcaCreate(executable: orcaPath, arguments: args))

            case .herdr:
                if !claimedHerdrHandles.contains(session.terminalHandle),
                   let info = herdrTerminals[session.terminalHandle],
                   info.isLive && info.isIdle
                {
                    guard let hcPath = resolveCLI("hc") else {
                        return .skipMissingCLI(session, toolName: "hc")
                    }
                    guard let command = resumeCommand(for: session) else {
                        return .skipInvalid(session, reason: "Unsafe path or argument")
                    }
                    claimedHerdrHandles.insert(session.terminalHandle)
                    return .run(
                        session,
                        .herdrSend(
                            executable: hcPath,
                            arguments: ["send", session.terminalHandle, command],
                            stripEnvKeys: ["HC_TERMINAL_ID"]))
                }

                guard let herdrAppPath = resolveCLI("herdr-app") else {
                    return .skipMissingCLI(session, toolName: "herdr-app")
                }
                guard let argv = resumeArgv(for: session),
                      let payloadJSON = encodeHerdrNewTabPayload(session: session, argv: argv)
                else {
                    return .skipInvalid(session, reason: "Unsafe path or argument")
                }
                return .run(session, .herdrNewTab(executable: herdrAppPath, arguments: ["do", "tab.new", payloadJSON]))
            }
        }
    }

    public static func resolveCLI(
        named name: String,
        settings: SessionRestoreSettings,
        homeDirectory: String = NSHomeDirectory(),
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                && !isDir.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    ) -> String? {
        let override: String
        switch name {
        case "orca": override = settings.orcaPathOverride
        case "hc": override = settings.hcPathOverride
        case "herdr-app": override = settings.herdrAppPathOverride
        default: override = ""
        }
        if let normalized = SessionSafeIO.normalizedAbsolutePath(override), isExecutable(normalized) {
            return normalized
        }

        var searchDirs = [
            "\(homeDirectory)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
        ]
        if let environmentPath {
            for component in environmentPath.split(separator: ":") {
                let dir = String(component)
                if !dir.isEmpty, !searchDirs.contains(dir) {
                    searchDirs.append(dir)
                }
            }
        }
        for dir in searchDirs {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if isExecutable(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Executes a planned restore sequentially via `Process` (never through a shell string).
    public static func execute(
        plan: [RestorePlanItem],
        runProcess: @Sendable (RestoreAction) async -> Result<Void, Error> = SessionRestorer.runAction
    ) async -> RestoreSummary {
        var restored = 0
        var skippedLive = 0
        var failures: [RestoreFailure] = []

        for item in plan {
            switch item {
            case .skipAlreadyLive:
                skippedLive += 1
            case .skipInvalid(let session, let reason):
                failures.append(RestoreFailure(session: session, message: reason))
            case .skipMissingFolder(let session):
                failures.append(RestoreFailure(session: session, message: "Folder not found"))
            case .skipMissingCLI(let session, let toolName):
                failures.append(RestoreFailure(session: session, message: "\(toolName) CLI not found"))
            case .run(let session, let action):
                switch await runProcess(action) {
                case .success:
                    restored += 1
                case .failure(let error):
                    failures.append(RestoreFailure(session: session, message: error.localizedDescription))
                }
            }
        }

        return RestoreSummary(
            restoredCount: restored,
            skippedLiveCount: skippedLive,
            failures: failures)
    }

    public static func runAction(_ action: RestoreAction) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: action.executable)
                process.arguments = action.arguments

                var env = ProcessInfo.processInfo.environment
                for key in action.stripEnvKeys {
                    env.removeValue(forKey: key)
                }
                process.environment = env

                let stderrPipe = Pipe()
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = stderrPipe

                let stderrBuffer = BoundedStderrBuffer(limit: 4096)
                let readHandle = stderrPipe.fileHandleForReading
                let readFD = readHandle.fileDescriptor
                let currentFlags = fcntl(readFD, F_GETFL)
                if currentFlags >= 0 {
                    _ = fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
                }

                let drainQueue = DispatchQueue(label: "com.princedevtools.sessionrestore.stderr")
                let eofGroup = DispatchGroup()
                eofGroup.enter()
                final class LeaveOnce: @unchecked Sendable {
                    private var left = false
                    func leave(_ group: DispatchGroup) {
                        if !left {
                            left = true
                            group.leave()
                        }
                    }
                }
                let eofTracker = LeaveOnce()
                let readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: drainQueue)
                readSource.setEventHandler {
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    let n = Darwin.read(readFD, &chunk, chunk.count)
                    if n > 0 {
                        stderrBuffer.append(Data(chunk[0..<n]))
                    } else if n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN) {
                        eofTracker.leave(eofGroup)
                        readSource.cancel()
                    }
                }
                readSource.setCancelHandler {
                    eofTracker.leave(eofGroup)
                    try? readHandle.close()
                }
                readSource.resume()

                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in
                    exited.signal()
                }

                do {
                    try process.run()
                } catch {
                    readSource.cancel()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(returning: .failure(error))
                    return
                }

                // Close parent's write end so EOF arrives as soon as the child closes stderr.
                try? stderrPipe.fileHandleForWriting.close()

                let waitResult = exited.wait(timeout: .now() + .seconds(15))
                if waitResult == .timedOut {
                    process.terminate()
                    if exited.wait(timeout: .now() + .seconds(1)) == .timedOut && process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                        _ = exited.wait(timeout: .now() + .seconds(1))
                    }
                    readSource.cancel()
                    continuation.resume(returning: .failure(RestoreProcessError.timedOut))
                    return
                }

                process.waitUntilExit()
                _ = eofGroup.wait(timeout: .now() + .milliseconds(250))
                readSource.cancel()

                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(()))
                } else {
                    let errText = String(decoding: stderrBuffer.snapshot(), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let message = errText.isEmpty
                        ? "Exited with status \(process.terminationStatus)"
                        : String(errText.prefix(160))
                    continuation.resume(returning: .failure(RestoreProcessError.failed(message)))
                }
            }
        }
    }

    private final class BoundedStderrBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var data = Data()

        init(limit: Int) {
            self.limit = limit
        }

        func append(_ chunk: Data) {
            lock.lock()
            if data.count < limit {
                data.append(chunk.prefix(limit - data.count))
            }
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            let copy = data
            lock.unlock()
            return copy
        }
    }

    private static func sanitizeTitle(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct HerdrNewTabPayload: Encodable {
        let name: String
        let space: String?
        let folder: String
        let argv: [String]
        let focus: Bool
    }

    private static func encodeHerdrNewTabPayload(session: SavedSession, argv: [String]) -> String? {
        if let spaceID = session.terminalSpaceID,
           spaceID.rangeOfCharacter(from: .controlCharacters) != nil
        {
            return nil
        }
        let payload = HerdrNewTabPayload(
            name: sanitizeTitle(session.displayTitle),
            space: session.terminalSpaceID,
            folder: session.launchDirectory,
            argv: argv,
            focus: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private enum RestoreProcessError: LocalizedError {
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .timedOut: "Timed out waiting for terminal CLI"
            case .failed(let message): message
            }
        }
    }
}
