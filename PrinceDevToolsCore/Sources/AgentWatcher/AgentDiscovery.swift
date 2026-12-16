import Darwin
import Foundation
import SystemHealth

/// Injectable I/O boundary for subprocess-free Agent Watcher discovery.
public struct AgentDiscoverySource: Sendable {
    public let ownPIDs: @Sendable () -> [pid_t]
    public let homeDirectory: String
    public let readFile: @Sendable (URL, Int) -> Data?
    public let listDirectory: @Sendable (URL) -> [URL]
    public let standardizePath: @Sendable (String) -> String
    public let now: @Sendable () -> Date

    public init(
        ownPIDs: @escaping @Sendable () -> [pid_t],
        homeDirectory: String,
        readFile: @escaping @Sendable (URL, Int) -> Data?,
        listDirectory: @escaping @Sendable (URL) -> [URL],
        standardizePath: @escaping @Sendable (String) -> String,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ownPIDs = ownPIDs
        self.homeDirectory = homeDirectory
        self.readFile = readFile
        self.listDirectory = listDirectory
        self.standardizePath = standardizePath
        self.now = now
    }

    public static let live: AgentDiscoverySource = {
        let home = NSHomeDirectory()
        return AgentDiscoverySource(
            ownPIDs: { SystemReader.ownPIDs() ?? [] },
            homeDirectory: home,
            readFile: { url, maxBytes in
                AgentWatcherSafeIO.readRegularFile(at: url, maxBytes: maxBytes)
            },
            listDirectory: { url in
                (try? FileManager.default.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles])) ?? []
            },
            standardizePath: { raw in
                AgentWatcherSafeIO.standardizePath(raw, homeDirectory: home)
            },
            now: { Date() })
    }()
}

/// Subprocess-free discovery, state classification, and deduplication across Herdr.app and
/// standalone Claude Code sessions.
public enum AgentDiscoverer {
    public static func herdrTerminalsURL(homeDirectory: String) -> URL {
        URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent(".local/state/herdr-core/default/terminals.json")
    }

    public static func claudeConfigDirectories(
        settings: AgentWatcherSettings,
        homeDirectory: String,
        standardizePath: (String) -> String
    ) -> [String] {
        let rawList = [homeDirectory + "/.claude"] + settings.extraClaudeConfigDirs
        var seen: Set<String> = []
        var result: [String] = []
        for raw in rawList {
            let normalized = standardizePath(raw)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    public static func scan(
        settings: AgentWatcherSettings = .default,
        source: AgentDiscoverySource = .live
    ) -> AgentWatcherScan {
        let now = source.now()
        let livePIDs = Set(source.ownPIDs())
        var watchedFiles: [String] = []

        let herdrURL = herdrTerminalsURL(homeDirectory: source.homeDirectory)
        let herdrRecords: [HerdrRecord]
        if let data = source.readFile(herdrURL, AgentWatcherSafeIO.herdrMaxBytes) {
            watchedFiles.append(herdrURL.path)
            herdrRecords = parseHerdrTerminals(data: data, standardizePath: source.standardizePath)
        } else {
            herdrRecords = []
        }

        let configDirs = claudeConfigDirectories(
            settings: settings,
            homeDirectory: source.homeDirectory,
            standardizePath: source.standardizePath)
        let claudeResult = scanClaudeSessions(
            configDirs: configDirs,
            livePIDs: livePIDs,
            source: source)
        watchedFiles.append(contentsOf: claudeResult.watchedFiles)

        let merged = mergeAndSort(herdr: herdrRecords, claude: claudeResult.records)
        return AgentWatcherScan(
            sessions: merged,
            watchedClaudePIDs: claudeResult.livePIDs,
            watchedFilePaths: watchedFiles,
            scannedAt: now)
    }

    // MARK: - Herdr.app parsing

    private struct HerdrRecord {
        let address: String
        let app: String
        let state: AgentState
        let message: String?
        let statusUpdatedAt: Date?
        let whereLabel: String?
        let name: String?
        let foregroundPID: pid_t?
        let cwd: String?
        let standardizedCWD: String
    }

    private struct HerdrFileDTO: Decodable {
        let terminals: [String: HerdrTerminalDTO]?
    }

    private struct HerdrTerminalDTO: Decodable {
        let address: String?
        let name: String?
        let state: String?
        let cwd: String?
        let last_cwd: String?
        let status: HerdrStatusDTO?
        let status_ms: Double?
        let labels: [String: String]?
        let foreground: HerdrForegroundDTO?
    }

    private struct HerdrStatusDTO: Decodable {
        let state: String?
        let app: String?
        let msg: String?
    }

    private struct HerdrForegroundDTO: Decodable {
        let pid: Int32?
        let cwd: String?
    }

    static func classifyHerdrState(_ raw: String?) -> AgentState? {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty
        else { return nil }
        switch normalized {
        case "permission", "blocked", "waiting", "asking", "needs_input":
            return .waiting
        case "error":
            return .error
        case "working":
            return .working
        case "done":
            return .done
        case "idle":
            return .idle
        default:
            return nil
        }
    }

    private static func parseHerdrTerminals(
        data: Data,
        standardizePath: (String) -> String
    ) -> [HerdrRecord] {
        guard let decoded = try? JSONDecoder().decode(HerdrFileDTO.self, from: data),
              let terminals = decoded.terminals
        else { return [] }

        var records: [HerdrRecord] = []
        for (key, dto) in terminals.sorted(by: { $0.key < $1.key }) {
            guard dto.state == "live",
                  let status = dto.status,
                  let state = classifyHerdrState(status.state)
            else { continue }

            let address = nonEmpty(dto.address) ?? key
            guard !address.isEmpty else { continue }
            let app = nonEmpty(status.app) ?? "agent"
            let rawCWD = nonEmpty(dto.foreground?.cwd) ?? nonEmpty(dto.last_cwd) ?? nonEmpty(dto.cwd)
            let standardizedCWD = rawCWD.map(standardizePath) ?? ""
            let updatedAt = dto.status_ms.flatMap(millisecondsToDate)
            let fgPID: pid_t? = dto.foreground?.pid.flatMap { $0 > 0 ? pid_t($0) : nil }

            records.append(HerdrRecord(
                address: address,
                app: app,
                state: state,
                message: nonEmpty(status.msg),
                statusUpdatedAt: updatedAt,
                whereLabel: nonEmpty(dto.labels?["where"]),
                name: nonEmpty(dto.name),
                foregroundPID: fgPID,
                cwd: rawCWD,
                standardizedCWD: standardizedCWD))
        }
        return records
    }

    // MARK: - Standalone Claude Code parsing

    private struct ClaudeRecord {
        let pid: pid_t
        let sessionID: String?
        let cwd: String?
        let standardizedCWD: String
        let name: String?
        let state: AgentState
        let waitingFor: String?
        let statusUpdatedAt: Date?
    }

    private struct ClaudeSessionDTO: Decodable {
        let pid: Int32?
        let sessionId: String?
        let cwd: String?
        let name: String?
        let status: String?
        let waitingFor: String?
        let statusUpdatedAt: Double?
        let updatedAt: Double?
        let parkedJobId: String?
    }

    static func classifyClaudeState(_ raw: String?) -> AgentState? {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty
        else { return nil }
        switch normalized {
        case "waiting":
            return .waiting
        case "busy", "shell":
            return .working
        case "idle":
            return .idle
        default:
            return nil
        }
    }

    private struct ClaudeScanResult {
        let records: [ClaudeRecord]
        let livePIDs: Set<pid_t>
        let watchedFiles: [String]
    }

    private static func scanClaudeSessions(
        configDirs: [String],
        livePIDs: Set<pid_t>,
        source: AgentDiscoverySource
    ) -> ClaudeScanResult {
        var byPID: [pid_t: ClaudeRecord] = [:]
        var foundPIDs: Set<pid_t> = []
        var watchedFiles: [String] = []

        for configDir in configDirs {
            let sessionsDir = URL(fileURLWithPath: configDir).appendingPathComponent("sessions")
            let files = source.listDirectory(sessionsDir)
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            for fileURL in files {
                let stem = fileURL.deletingPathExtension().lastPathComponent
                guard let filenamePID = Int32(stem), filenamePID > 0 else { continue }
                let pid = pid_t(filenamePID)
                guard livePIDs.contains(pid) else { continue }

                foundPIDs.insert(pid)

                guard byPID[pid] == nil,
                      let data = source.readFile(fileURL, AgentWatcherSafeIO.claudeSessionMaxBytes)
                else { continue }
                watchedFiles.append(fileURL.path)

                guard let dto = try? JSONDecoder().decode(ClaudeSessionDTO.self, from: data)
                else { continue }

                if let parked = dto.parkedJobId, !parked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                guard let state = classifyClaudeState(dto.status) else { continue }
                if let jsonPID = dto.pid, jsonPID > 0, pid_t(jsonPID) != pid {
                    continue
                }

                let rawCWD = nonEmpty(dto.cwd)
                let standardizedCWD = rawCWD.map(source.standardizePath) ?? ""
                let updatedAt = (dto.statusUpdatedAt ?? dto.updatedAt).flatMap(millisecondsToDate)

                byPID[pid] = ClaudeRecord(
                    pid: pid,
                    sessionID: nonEmpty(dto.sessionId),
                    cwd: rawCWD,
                    standardizedCWD: standardizedCWD,
                    name: nonEmpty(dto.name),
                    state: state,
                    waitingFor: nonEmpty(dto.waitingFor),
                    statusUpdatedAt: updatedAt)
            }
        }

        return ClaudeScanResult(
            records: Array(byPID.values),
            livePIDs: foundPIDs,
            watchedFiles: watchedFiles)
    }

    // MARK: - Deduplication, enrichment, and sorting

    private static func mergeAndSort(herdr: [HerdrRecord], claude: [ClaudeRecord]) -> [AgentSession] {
        var matchedClaudeByHerdrIndex: [Int: ClaudeRecord] = [:]
        var matchedClaudeIndices: Set<Int> = []

        // Pass 1: exact foreground PID match.
        var claudeIndexByPID: [pid_t: Int] = [:]
        for (index, record) in claude.enumerated() {
            claudeIndexByPID[record.pid] = index
        }
        for (hIndex, hRecord) in herdr.enumerated() {
            if let fgPID = hRecord.foregroundPID, let cIndex = claudeIndexByPID[fgPID],
               !matchedClaudeIndices.contains(cIndex)
            {
                matchedClaudeByHerdrIndex[hIndex] = claude[cIndex]
                matchedClaudeIndices.insert(cIndex)
            }
        }

        // Pass 2: strict 1-to-1 unmatched non-empty standardized cwd match for claude-code Herdr terminals.
        var unmatchedHerdrByCWD: [String: [Int]] = [:]
        for (hIndex, hRecord) in herdr.enumerated() where matchedClaudeByHerdrIndex[hIndex] == nil {
            let app = hRecord.app.lowercased()
            guard app == "claude-code" || app == "claude", !hRecord.standardizedCWD.isEmpty else { continue }
            unmatchedHerdrByCWD[hRecord.standardizedCWD, default: []].append(hIndex)
        }
        var unmatchedClaudeByCWD: [String: [Int]] = [:]
        for (cIndex, cRecord) in claude.enumerated() where !matchedClaudeIndices.contains(cIndex) {
            guard !cRecord.standardizedCWD.isEmpty else { continue }
            unmatchedClaudeByCWD[cRecord.standardizedCWD, default: []].append(cIndex)
        }
        for (cwd, hIndices) in unmatchedHerdrByCWD where hIndices.count == 1 {
            if let cIndices = unmatchedClaudeByCWD[cwd], cIndices.count == 1 {
                let hIndex = hIndices[0]
                let cIndex = cIndices[0]
                matchedClaudeByHerdrIndex[hIndex] = claude[cIndex]
                matchedClaudeIndices.insert(cIndex)
            }
        }

        var sessions: [AgentSession] = []
        sessions.reserveCapacity(herdr.count + (claude.count - matchedClaudeIndices.count))

        for (hIndex, hRecord) in herdr.enumerated() {
            let matchedClaude = matchedClaudeByHerdrIndex[hIndex]
            let state: AgentState
            if let matchedClaude {
                state = matchedClaude.state.urgencyRank < hRecord.state.urgencyRank
                    ? matchedClaude.state : hRecord.state
            } else {
                state = hRecord.state
            }

            let message: String?
            if let matchedClaude, matchedClaude.state.urgencyRank < hRecord.state.urgencyRank {
                message = matchedClaude.state == .waiting ? matchedClaude.waitingFor : nil
            } else if let matchedClaude, matchedClaude.state == .waiting, hRecord.message == nil {
                message = matchedClaude.waitingFor
            } else {
                message = hRecord.message
            }

            let updatedAt = newestDate(hRecord.statusUpdatedAt, matchedClaude?.statusUpdatedAt)
            let cwd = hRecord.cwd ?? matchedClaude?.cwd
            let title = matchedClaude?.name
                ?? hRecord.whereLabel
                ?? hRecord.name
                ?? folderBasename(cwd)
                ?? hRecord.address
            let locationLabel = hRecord.whereLabel ?? folderBasename(cwd) ?? "Herdr"

            sessions.append(AgentSession(
                id: "herdr:\(hRecord.address)",
                source: .herdr(address: hRecord.address),
                agentApp: hRecord.app,
                agentLabel: AgentWatcherText.displayAgentLabel(for: hRecord.app),
                title: title,
                locationLabel: locationLabel,
                cwd: cwd,
                sessionID: matchedClaude?.sessionID,
                state: state,
                statusMessage: message,
                statusUpdatedAt: updatedAt))
        }

        for (cIndex, cRecord) in claude.enumerated() where !matchedClaudeIndices.contains(cIndex) {
            let title = cRecord.name ?? folderBasename(cRecord.cwd) ?? "Claude Code"
            let locationLabel = folderBasename(cRecord.cwd) ?? "Standalone"
            let message = cRecord.state == .waiting ? cRecord.waitingFor : nil

            sessions.append(AgentSession(
                id: "claude:\(cRecord.pid)",
                source: .claudeStandalone(pid: cRecord.pid),
                agentApp: "claude-code",
                agentLabel: AgentWatcherText.displayAgentLabel(for: "claude-code"),
                title: title,
                locationLabel: locationLabel,
                cwd: cRecord.cwd,
                sessionID: cRecord.sessionID,
                state: cRecord.state,
                statusMessage: message,
                statusUpdatedAt: cRecord.statusUpdatedAt))
        }

        return sessions.sorted { lhs, rhs in
            if lhs.state.urgencyRank != rhs.state.urgencyRank {
                return lhs.state.urgencyRank < rhs.state.urgencyRank
            }
            switch (lhs.statusUpdatedAt, rhs.statusUpdatedAt) {
            case (let l?, let r?) where l != r:
                return l > r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func folderBasename(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty || last == "/" ? path : last
    }

    private static func millisecondsToDate(_ ms: Double) -> Date? {
        guard ms.isFinite, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000.0)
    }

    private static func newestDate(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case (let d1?, let d2?): max(d1, d2)
        case (let d1?, nil): d1
        case (nil, let d2?): d2
        case (nil, nil): nil
        }
    }
}
