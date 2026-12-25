import CCloudLoginsSQLite
import Darwin
import Foundation
import SystemHealth

public struct HerdrTerminalInfo: Equatable, Sendable {
    public let address: String
    public let whereLabel: String?
    public let spaceName: String?
    public let tabName: String?
    public let spaceID: String?
    public let tabID: String?
    public let isLive: Bool
    public let isIdle: Bool

    public init(
        address: String,
        whereLabel: String? = nil,
        spaceName: String? = nil,
        tabName: String? = nil,
        spaceID: String? = nil,
        tabID: String? = nil,
        isLive: Bool,
        isIdle: Bool
    ) {
        self.address = address
        self.whereLabel = whereLabel
        self.spaceName = spaceName
        self.tabName = tabName
        self.spaceID = spaceID
        self.tabID = tabID
        self.isLive = isLive
        self.isIdle = isIdle
    }
}

public struct SessionDiscoverySource: Sendable {
    /// The user's processes that could be an agent, by command name; `processName` then decides.
    public let candidatePIDs: @Sendable () -> [pid_t]
    public let processName: @Sendable (pid_t) -> String?
    public let procArgs: @Sendable (pid_t) -> ProcArgs?
    public let processCWD: @Sendable (pid_t) -> String?
    public let parentPID: @Sendable (pid_t) -> pid_t?
    public let openVnodePaths: @Sendable (pid_t) -> [String]
    public let homeDirectory: String
    public let readFile: @Sendable (URL) -> Data?
    public let listDirectory: @Sendable (URL) -> [URL]
    public let readAgyTitle: @Sendable (String, URL) -> String?

    public init(
        candidatePIDs: @escaping @Sendable () -> [pid_t],
        processName: @escaping @Sendable (pid_t) -> String?,
        procArgs: @escaping @Sendable (pid_t) -> ProcArgs?,
        processCWD: @escaping @Sendable (pid_t) -> String?,
        parentPID: @escaping @Sendable (pid_t) -> pid_t?,
        openVnodePaths: @escaping @Sendable (pid_t) -> [String],
        homeDirectory: String,
        readFile: @escaping @Sendable (URL) -> Data?,
        listDirectory: @escaping @Sendable (URL) -> [URL],
        readAgyTitle: @escaping @Sendable (String, URL) -> String?
    ) {
        self.candidatePIDs = candidatePIDs
        self.processName = processName
        self.procArgs = procArgs
        self.processCWD = processCWD
        self.parentPID = parentPID
        self.openVnodePaths = openVnodePaths
        self.homeDirectory = homeDirectory
        self.readFile = readFile
        self.listDirectory = listDirectory
        self.readAgyTitle = readAgyTitle
    }

    public static let live = SessionDiscoverySource(
        candidatePIDs: { SystemReader.ownPIDs(whereCommandName: SessionDiscoverer.couldBeAgent(commandName:)) ?? [] },
        processName: SystemReader.processName(of:),
        procArgs: ProcArgsParser.readProcArgs(pid:),
        processCWD: ProcArgsParser.readProcessCWD(pid:),
        parentPID: ProcArgsParser.readParentPID(pid:),
        openVnodePaths: ProcArgsParser.readOpenVnodePaths(pid:),
        homeDirectory: NSHomeDirectory(),
        readFile: { SessionSafeIO.readRegularFile(at: $0) },
        listDirectory: { url in
            (try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles])) ?? []
        },
        readAgyTitle: { id, dbURL in
            SessionDiscoverer.readAgyConversationTitle(conversationID: id, dbURL: dbURL)
        }
    )
}

/// Subprocess-free discovery of running Claude Code, Kiro CLI, and Antigravity (`agy`) sessions
/// in Orca and Herdr.app terminals.
public enum SessionDiscoverer {
    public static func scan(source: SessionDiscoverySource = .live) -> [SavedSession] {
        let homeURL = URL(fileURLWithPath: source.homeDirectory)
        let herdrTerminals = readHerdrTerminals(homeURL: homeURL, readFile: source.readFile)
        let kiroLeases = readKiroLeases(
            homeURL: homeURL,
            listDirectory: source.listDirectory,
            readFile: source.readFile)
        let agyDBURL = homeURL
            .appendingPathComponent(".gemini")
            .appendingPathComponent("antigravity-cli")
            .appendingPathComponent("conversation_summaries.db")

        var byID: [String: SavedSession] = [:]
        let pids = source.candidatePIDs()

        for pid in pids {
            guard let rawName = source.processName(pid) else { continue }
            let lowerName = rawName.lowercased()
            let directAgent = classifyProcessName(lowerName)
            guard directAgent != nil || lowerName == "node" else { continue }

            guard let args = source.procArgs(pid) else { continue }
            let candidateAgent: AgentKind
            if let directAgent {
                candidateAgent = directAgent
            } else if args.argv.contains(where: { $0.lowercased().contains("claude") }) {
                candidateAgent = .claude
            } else {
                continue
            }

            guard let terminalContext = extractTerminalContext(env: args.env, herdrTerminals: herdrTerminals) else {
                continue
            }

            let session: SavedSession?
            switch candidateAgent {
            case .claude:
                session = buildClaudeSession(
                    pid: pid,
                    args: args,
                    terminal: terminalContext,
                    homeURL: homeURL,
                    readFile: source.readFile)
            case .kiro:
                session = buildKiroSession(
                    pid: pid,
                    args: args,
                    terminal: terminalContext,
                    parentPID: source.parentPID(pid),
                    cwd: source.processCWD(pid),
                    kiroLeases: kiroLeases,
                    homeURL: homeURL,
                    listDirectory: source.listDirectory,
                    readFile: source.readFile)
            case .antigravity:
                session = buildAntigravitySession(
                    pid: pid,
                    args: args,
                    terminal: terminalContext,
                    cwd: source.processCWD(pid),
                    openVnodePaths: source.openVnodePaths(pid),
                    agyDBURL: agyDBURL,
                    readAgyTitle: source.readAgyTitle)
            }

            if let session, byID[session.id] == nil {
                byID[session.id] = session
            }
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.terminal.rawValue != rhs.terminal.rawValue {
                return lhs.terminal.rawValue < rhs.terminal.rawValue
            }
            let lhsSpace = lhs.terminalSpaceName ?? ""
            let rhsSpace = rhs.terminalSpaceName ?? ""
            if lhsSpace != rhsSpace {
                return lhsSpace.localizedStandardCompare(rhsSpace) == .orderedAscending
            }
            if lhs.displayTitle != rhs.displayTitle {
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Reads Herdr.app's live terminal map from `~/.local/state/herdr-core/default/terminals.json`.
    public static func readHerdrTerminals(
        homeURL: URL,
        readFile: @Sendable (URL) -> Data?
    ) -> [String: HerdrTerminalInfo] {
        let url = homeURL
            .appendingPathComponent(".local")
            .appendingPathComponent("state")
            .appendingPathComponent("herdr-core")
            .appendingPathComponent("default")
            .appendingPathComponent("terminals.json")
        guard let data = readFile(url) else { return [:] }
        return parseHerdrTerminals(data)
    }

    /// Parses `herdr-core`'s `terminals.json` into a lookup keyed by terminal address (e.g. `"t2f"`).
    public static func parseHerdrTerminals(_ data: Data) -> [String: HerdrTerminalInfo] {
        guard let decoded = try? JSONDecoder().decode(HerdrTerminalsFile.self, from: data),
              let terminals = decoded.terminals
        else { return [:] }

        var result: [String: HerdrTerminalInfo] = [:]
        for entry in terminals.values {
            guard let address = entry.address, !address.isEmpty else { continue }
            let labels = entry.labels ?? [:]
            let whereLabel = trimmedNonEmpty(labels["where"])
            let (spaceName, tabName) = splitWhereLabel(whereLabel)
            let isLive = entry.state == "live"
            let isIdle: Bool
            if !isLive {
                isIdle = false
            } else if let fg = entry.foreground {
                isIdle = fg.pid != nil && entry.pid != nil && fg.pid == entry.pid
            } else {
                isIdle = true
            }
            result[address] = HerdrTerminalInfo(
                address: address,
                whereLabel: whereLabel,
                spaceName: spaceName,
                tabName: tabName ?? trimmedNonEmpty(entry.title),
                spaceID: trimmedNonEmpty(labels["herdr.space"]),
                tabID: trimmedNonEmpty(labels["herdr.tab"]),
                isLive: isLive,
                isIdle: isIdle)
        }
        return result
    }

    // MARK: - Pure parsers (internal/public for unit tests)

    /// Detects whether a process executable name can belong to Claude Code, Kiro CLI, or Antigravity.
    /// Claude Code binaries are often version-numbered (e.g. `2.1.332`) in `~/.local/share/claude/versions/`.
    /// agy's updater renames the binary of a running session to `agy.<number>.old`.
    public static func classifyProcessName(_ lowercasedName: String) -> AgentKind? {
        if lowercasedName == "agy" || isReplacedAgyBinaryName(lowercasedName) {
            return .antigravity
        }
        if lowercasedName == "kiro-cli" || lowercasedName == "kiro-cli-chat" {
            return .kiro
        }
        if lowercasedName == "claude" || isClaudeVersionBinaryName(lowercasedName) {
            return .claude
        }
        return nil
    }

    /// Whether a process with this command name, which the kernel cuts to 16 bytes, could pass
    /// `classifyProcessName` or be a `node` that runs Claude Code. A cut `agy.<number>.old` has lost
    /// its suffix, so any `agy.` name passes.
    public static func couldBeAgent(commandName: String) -> Bool {
        let name = commandName.lowercased()
        return name == "node" || name.hasPrefix("agy.") || classifyProcessName(name) != nil
    }

    private static func isReplacedAgyBinaryName(_ name: String) -> Bool {
        guard name.hasPrefix("agy."), name.hasSuffix(".old") else { return false }
        let number = name.dropFirst("agy.".count).dropLast(".old".count)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    private static func isClaudeVersionBinaryName(_ name: String) -> Bool {
        guard name.first?.isNumber == true else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    public static func parseClaudeWorktree(cwd: String) -> (root: String, name: String)? {
        let marker = "/.claude/worktrees/"
        guard let range = cwd.range(of: marker) else { return nil }
        let root = String(cwd[..<range.lowerBound])
        let rest = String(cwd[range.upperBound...])
        let name = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        guard !root.isEmpty, !name.isEmpty else { return nil }
        return (root: root, name: name)
    }

    public struct ClaudeSessionRecord: Equatable, Sendable {
        public let pid: Int32
        public let sessionID: String
        public let cwd: String
    }

    public static func parseClaudeSessionFile(_ data: Data) -> ClaudeSessionRecord? {
        guard let decoded = try? JSONDecoder().decode(ClaudeSessionJSON.self, from: data),
              let pid = decoded.pid,
              let sessionID = trimmedNonEmpty(decoded.sessionId),
              let cwd = trimmedNonEmpty(decoded.cwd)
        else { return nil }
        return ClaudeSessionRecord(pid: pid, sessionID: sessionID, cwd: cwd)
    }

    public struct KiroLeaseRecord: Equatable, Sendable {
        public let sessionID: String
        public let pid: Int32?
        public let parentPID: Int32?
    }

    public static func parseKiroLeaseFile(_ data: Data, fallbackSessionID: String) -> KiroLeaseRecord? {
        guard let decoded = try? JSONDecoder().decode(KiroLeaseJSON.self, from: data) else { return nil }
        let sessionID = trimmedNonEmpty(decoded.sessionId) ?? fallbackSessionID
        guard !sessionID.isEmpty else { return nil }
        return KiroLeaseRecord(sessionID: sessionID, pid: decoded.pid, parentPID: decoded.parentPid)
    }

    public static func parseKiroSessionTitle(_ data: Data) -> String? {
        guard let decoded = try? JSONDecoder().decode(KiroSessionJSON.self, from: data) else { return nil }
        return trimmedNonEmpty(decoded.title)
    }

    public static func extractKiroResumeID(argv: [String]) -> String? {
        for index in 0..<argv.count {
            let entry = argv[index]
            if entry == "--resume-id", index + 1 < argv.count {
                if let value = trimmedNonEmpty(argv[index + 1]), !value.hasPrefix("-") {
                    return value
                }
            } else if entry.hasPrefix("--resume-id=") {
                if let value = trimmedNonEmpty(String(entry.dropFirst("--resume-id=".count))) {
                    return value
                }
            }
        }
        return nil
    }

    public static func extractAgyConversationID(argv: [String], openVnodePaths: [String]) -> String? {
        for index in 0..<argv.count {
            let entry = argv[index]
            if entry == "--conversation" || entry == "--resume" || entry == "-r", index + 1 < argv.count {
                if let value = trimmedNonEmpty(argv[index + 1]), UUID(uuidString: value) != nil {
                    return value
                }
            } else if entry.hasPrefix("--conversation=") {
                if let value = trimmedNonEmpty(String(entry.dropFirst("--conversation=".count))),
                   UUID(uuidString: value) != nil
                {
                    return value
                }
            } else if entry.hasPrefix("--resume=") {
                if let value = trimmedNonEmpty(String(entry.dropFirst("--resume=".count))),
                   UUID(uuidString: value) != nil
                {
                    return value
                }
            }
        }

        // Prefer `~/.gemini/antigravity-cli/presence/<uuid>.lock`, falling back to `brain/<uuid>`.
        for path in openVnodePaths {
            if let uuid = extractUUIDAfterMarker(path, marker: "/presence/", suffix: ".lock") {
                return uuid
            }
        }
        for path in openVnodePaths {
            if let uuid = extractUUIDAfterMarker(path, marker: "/brain/", suffix: nil) {
                return uuid
            }
        }
        return nil
    }

    /// Reads an Antigravity conversation title read-only from `conversation_summaries.db` with
    /// SQLite defensive mode enabled (failing closed if defensive mode cannot be enabled).
    public static func readAgyConversationTitle(conversationID: String, dbURL: URL) -> String? {
        readAgyConversationTitle(
            conversationID: conversationID,
            dbURL: dbURL,
            enableDefensive: { db in cloud_logins_sqlite_enable_defensive(db) })
    }

    static func readAgyConversationTitle(
        conversationID: String,
        dbURL: URL,
        enableDefensive: (OpaquePointer) -> Int32
    ) -> String? {
        guard SessionSafeIO.isSafeRegularFile(at: dbURL) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        guard enableDefensive(db) == SQLITE_OK else {
            return nil
        }
        sqlite3_busy_timeout(db, 250)

        let query = "SELECT title FROM conversation_summaries WHERE conversation_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, conversationID, -1, transient)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let raw = sqlite3_column_text(stmt, 0)
        else { return nil }
        return trimmedNonEmpty(String(cString: raw))
    }

    // MARK: - Private builders

    private struct TerminalContext {
        let terminal: TerminalKind
        let handle: String
        let tabTitle: String?
        let spaceID: String?
        let spaceName: String?
    }

    private static func extractTerminalContext(
        env: [String: String],
        herdrTerminals: [String: HerdrTerminalInfo]
    ) -> TerminalContext? {
        if let hcID = trimmedNonEmpty(env["HC_TERMINAL_ID"]) {
            let info = herdrTerminals[hcID]
            return TerminalContext(
                terminal: .herdr,
                handle: hcID,
                tabTitle: info?.tabName,
                spaceID: info?.spaceID,
                spaceName: info?.spaceName)
        }
        if let orcaHandle = trimmedNonEmpty(env["ORCA_TERMINAL_HANDLE"]) {
            return TerminalContext(
                terminal: .orca,
                handle: orcaHandle,
                tabTitle: nil,
                spaceID: nil,
                spaceName: nil)
        }
        return nil
    }

    private static func buildClaudeSession(
        pid: pid_t,
        args: ProcArgs,
        terminal: TerminalContext,
        homeURL: URL,
        readFile: @Sendable (URL) -> Data?
    ) -> SavedSession? {
        let defaultConfigDir = homeURL.appendingPathComponent(".claude").standardizedFileURL.path
        let envConfigDir = SessionSafeIO.normalizedAbsolutePath(args.env["CLAUDE_CONFIG_DIR"])
        let configDir = envConfigDir ?? defaultConfigDir
        let customConfigDir = (configDir != defaultConfigDir) ? configDir : nil

        let sessionURL = URL(fileURLWithPath: configDir)
            .appendingPathComponent("sessions")
            .appendingPathComponent("\(pid).json")

        let data: Data
        let resolvedClaudeConfigDir: String?
        if let primaryData = readFile(sessionURL) {
            data = primaryData
            resolvedClaudeConfigDir = customConfigDir
        } else if customConfigDir != nil,
                  let fallbackData = readFile(URL(fileURLWithPath: defaultConfigDir)
                      .appendingPathComponent("sessions")
                      .appendingPathComponent("\(pid).json"))
        {
            data = fallbackData
            resolvedClaudeConfigDir = nil
        } else {
            return nil
        }

        guard let record = parseClaudeSessionFile(data),
              SessionRestorer.isValidSessionID(record.sessionID, agent: .claude)
        else { return nil }

        let worktree = parseClaudeWorktree(cwd: record.cwd)
        return SavedSession(
            agent: .claude,
            sessionID: record.sessionID,
            cwd: record.cwd,
            worktreeRoot: worktree?.root,
            worktreeName: worktree?.name,
            claudeConfigDir: resolvedClaudeConfigDir,
            trustAllTools: false,
            title: nil,
            terminal: terminal.terminal,
            terminalHandle: terminal.handle,
            terminalTabTitle: terminal.tabTitle,
            terminalSpaceID: terminal.spaceID,
            terminalSpaceName: terminal.spaceName)
    }

    private static func buildKiroSession(
        pid: pid_t,
        args: ProcArgs,
        terminal: TerminalContext,
        parentPID: pid_t?,
        cwd: String?,
        kiroLeases: [KiroLeaseRecord],
        homeURL: URL,
        listDirectory: @Sendable (URL) -> [URL],
        readFile: @Sendable (URL) -> Data?
    ) -> SavedSession? {
        let pidInt = Int32(pid)
        let parentInt = parentPID.map { Int32($0) }
        let leaseMatch = kiroLeases.first { $0.pid == pidInt }
            ?? kiroLeases.first { $0.parentPID == pidInt }
            ?? parentInt.flatMap { parent in
                parent > 1 ? kiroLeases.first { $0.pid == parent } : nil
            }

        guard let sessionID = leaseMatch?.sessionID ?? extractKiroResumeID(argv: args.argv),
              SessionRestorer.isValidSessionID(sessionID, agent: .kiro)
        else {
            return nil
        }
        guard let cwd = trimmedNonEmpty(cwd) else { return nil }

        let title = findKiroSessionTitle(
            sessionID: sessionID,
            homeURL: homeURL,
            listDirectory: listDirectory,
            readFile: readFile)
        let trustAllTools = args.argv.contains("--trust-all-tools")

        return SavedSession(
            agent: .kiro,
            sessionID: sessionID,
            cwd: cwd,
            worktreeRoot: nil,
            worktreeName: nil,
            claudeConfigDir: nil,
            trustAllTools: trustAllTools,
            title: title,
            terminal: terminal.terminal,
            terminalHandle: terminal.handle,
            terminalTabTitle: terminal.tabTitle,
            terminalSpaceID: terminal.spaceID,
            terminalSpaceName: terminal.spaceName)
    }

    private static func buildAntigravitySession(
        pid: pid_t,
        args: ProcArgs,
        terminal: TerminalContext,
        cwd: String?,
        openVnodePaths: [String],
        agyDBURL: URL,
        readAgyTitle: @Sendable (String, URL) -> String?
    ) -> SavedSession? {
        guard let conversationID = extractAgyConversationID(argv: args.argv, openVnodePaths: openVnodePaths),
              let cwd = trimmedNonEmpty(cwd)
        else { return nil }

        let title = readAgyTitle(conversationID, agyDBURL)
        return SavedSession(
            agent: .antigravity,
            sessionID: conversationID,
            cwd: cwd,
            worktreeRoot: nil,
            worktreeName: nil,
            claudeConfigDir: nil,
            trustAllTools: false,
            title: title,
            terminal: terminal.terminal,
            terminalHandle: terminal.handle,
            terminalTabTitle: terminal.tabTitle,
            terminalSpaceID: terminal.spaceID,
            terminalSpaceName: terminal.spaceName)
    }

    private static func readKiroLeases(
        homeURL: URL,
        listDirectory: @Sendable (URL) -> [URL],
        readFile: @Sendable (URL) -> Data?
    ) -> [KiroLeaseRecord] {
        let leasesDir = homeURL
            .appendingPathComponent(".kiro")
            .appendingPathComponent("session-leases")
        return listDirectory(leasesDir).compactMap { url in
            guard url.pathExtension == "lease", let data = readFile(url) else { return nil }
            let fallbackID = url.deletingPathExtension().lastPathComponent
            return parseKiroLeaseFile(data, fallbackSessionID: fallbackID)
        }
    }

    private static func findKiroSessionTitle(
        sessionID: String,
        homeURL: URL,
        listDirectory: @Sendable (URL) -> [URL],
        readFile: @Sendable (URL) -> Data?
    ) -> String? {
        let sessionsRoot = homeURL
            .appendingPathComponent(".kiro")
            .appendingPathComponent("sessions")
        for hashDir in listDirectory(sessionsRoot) {
            let sessionFile = hashDir
                .appendingPathComponent(sessionID)
                .appendingPathComponent("session.json")
            if let data = readFile(sessionFile), let title = parseKiroSessionTitle(data) {
                return title
            }
        }
        return nil
    }

    private static func splitWhereLabel(_ label: String?) -> (space: String?, tab: String?) {
        guard let label else { return (nil, nil) }
        let parts = label.components(separatedBy: " / ")
        if parts.count >= 2 {
            let space = trimmedNonEmpty(parts[0])
            let tab = trimmedNonEmpty(parts.dropFirst().joined(separator: " / "))
            return (space, tab)
        }
        return (nil, label)
    }

    private static func extractUUIDAfterMarker(_ path: String, marker: String, suffix: String?) -> String? {
        if let suffix, !path.hasSuffix(suffix) { return nil }
        guard let range = path.range(of: marker) else { return nil }
        var remainder = String(path[range.upperBound...])
        if let slash = remainder.firstIndex(of: "/") {
            remainder = String(remainder[..<slash])
        }
        if let suffix {
            guard remainder.hasSuffix(suffix) else { return nil }
            remainder = String(remainder.dropLast(suffix.count))
        }
        return UUID(uuidString: remainder) != nil ? remainder : nil
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - Decodable DTOs

    private struct HerdrTerminalsFile: Decodable {
        let terminals: [String: HerdrTerminalEntry]?
    }

    private struct HerdrTerminalEntry: Decodable {
        let address: String?
        let title: String?
        let state: String?
        let pid: Int32?
        let labels: [String: String]?
        let foreground: HerdrForeground?
    }

    private struct HerdrForeground: Decodable {
        let pid: Int32?
    }

    private struct ClaudeSessionJSON: Decodable {
        let pid: Int32?
        let sessionId: String?
        let cwd: String?
    }

    private struct KiroLeaseJSON: Decodable {
        let sessionId: String?
        let pid: Int32?
        let parentPid: Int32?
    }

    private struct KiroSessionJSON: Decodable {
        let title: String?
    }
}

/// Safe, bounded local file reading helpers (rejects FIFOs/devices, foreign-owned files, and control chars).
public enum SessionSafeIO {
    public static let maxBytes = 4 * 1024 * 1024 // 4 MiB

    public static func normalizedAbsolutePath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    public static func isSafeRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == getuid()
    }

    public static func readRegularFile(at url: URL, maxBytes: Int = maxBytes) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes)
        else { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { return data }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if data.count + n > maxBytes { return nil }
            data.append(buffer, count: n)
        }
        return nil
    }
}
