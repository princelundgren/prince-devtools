import AgentWatcher
import Darwin
import Foundation
import Testing

@Suite("AgentWatcher")
struct AgentWatcherTests {
    private static let home = "/Users/example"
    private static let herdrPath = "/Users/example/.local/state/herdr-core/default/terminals.json"
    private static let defaultClaudeSessions = "/Users/example/.claude/sessions"

    private func makeSource(
        ownPIDs: [pid_t] = [],
        files: [String: Data] = [:],
        now: Date = Date(timeIntervalSince1970: 1_777_000_000)
    ) -> AgentDiscoverySource {
        AgentDiscoverySource(
            ownPIDs: { ownPIDs },
            homeDirectory: Self.home,
            readFile: { url, maxBytes in
                guard let data = files[url.path], data.count <= maxBytes else { return nil }
                return data
            },
            listDirectory: { dirURL in
                let prefix = dirURL.path.hasSuffix("/") ? dirURL.path : dirURL.path + "/"
                return files.keys
                    .filter { path in
                        guard path.hasPrefix(prefix) else { return false }
                        let rest = path.dropFirst(prefix.count)
                        return !rest.contains("/")
                    }
                    .sorted()
                    .map { URL(fileURLWithPath: $0) }
            },
            standardizePath: { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return "" }
                let expanded: String
                if trimmed == "~" {
                    expanded = Self.home
                } else if trimmed.hasPrefix("~/") {
                    expanded = Self.home + "/" + trimmed.dropFirst(2)
                } else {
                    expanded = trimmed
                }
                if expanded.count > 1, expanded.hasSuffix("/") {
                    return String(expanded.dropLast())
                }
                return expanded
            },
            now: { now })
    }

    // MARK: - Herdr parsing

    @Test("Herdr terminals.json maps all documented states and skips dead/unknown entries")
    func herdrStateMappings() {
        let json = """
        {
          "terminals": {
            "t1": {"address": "t1", "state": "live", "status": {"state": "permission", "app": "claude-code", "msg": "Allow Bash"}, "status_ms": 1777000001000, "labels": {"where": "app / main"}},
            "t2": {"address": "t2", "state": "live", "status": {"state": "blocked", "app": "antigravity", "msg": "Needs input"}, "status_ms": 1777000002000},
            "t3": {"address": "t3", "state": "live", "status": {"state": "waiting", "app": "kiro"}, "status_ms": 1777000003000},
            "t4": {"address": "t4", "state": "live", "status": {"state": "asking", "app": "codex"}, "status_ms": 1777000004000},
            "t5": {"address": "t5", "state": "live", "status": {"state": "needs_input", "app": "qwen"}, "status_ms": 1777000005000},
            "t6": {"address": "t6", "state": "live", "status": {"state": "error", "app": "claude-code", "msg": "Crash"}, "status_ms": 1777000006000},
            "t7": {"address": "t7", "state": "live", "status": {"state": "working", "app": "antigravity"}, "status_ms": 1777000007000},
            "t8": {"address": "t8", "state": "live", "status": {"state": "done", "app": "antigravity"}, "status_ms": 1777000008000},
            "t9": {"address": "t9", "state": "live", "status": {"state": "idle", "app": "antigravity"}, "status_ms": 1777000009000},
            "t10": {"address": "t10", "state": "exited", "status": {"state": "waiting", "app": "claude-code"}},
            "t11": {"address": "t11", "state": "live", "status": {"state": "unknown_state", "app": "claude-code"}},
            "t12": {"address": "t12", "state": "live"}
          }
        }
        """
        let scan = AgentDiscoverer.scan(source: makeSource(files: [Self.herdrPath: Data(json.utf8)]))
        #expect(scan.sessions.count == 9)

        let byID = Dictionary(uniqueKeysWithValues: scan.sessions.map { ($0.id, $0) })
        #expect(byID["herdr:t1"]?.state == .waiting)
        #expect(byID["herdr:t1"]?.agentLabel == "Claude Code")
        #expect(byID["herdr:t1"]?.locationLabel == "app / main")
        #expect(byID["herdr:t2"]?.state == .waiting)
        #expect(byID["herdr:t2"]?.agentLabel == "Antigravity")
        #expect(byID["herdr:t3"]?.state == .waiting)
        #expect(byID["herdr:t3"]?.agentLabel == "Kiro")
        #expect(byID["herdr:t4"]?.state == .waiting)
        #expect(byID["herdr:t4"]?.agentLabel == "Codex")
        #expect(byID["herdr:t5"]?.state == .waiting)
        #expect(byID["herdr:t5"]?.agentLabel == "Qwen")
        #expect(byID["herdr:t6"]?.state == .error)
        #expect(byID["herdr:t7"]?.state == .working)
        #expect(byID["herdr:t8"]?.state == .done)
        #expect(byID["herdr:t9"]?.state == .idle)
        #expect(byID["herdr:t10"] == nil)
        #expect(byID["herdr:t11"] == nil)
        #expect(byID["herdr:t12"] == nil)
    }

    @Test("Malformed Herdr JSON returns empty scan safely")
    func malformedHerdrJSON() {
        let scan = AgentDiscoverer.scan(source: makeSource(files: [Self.herdrPath: Data("{bad json".utf8)]))
        #expect(scan.sessions.isEmpty)
    }

    // MARK: - Safe I/O

    @Test("AgentWatcherSafeIO rejects symlinks and oversized files")
    func safeIORejectsSymlinksAndOversizedFiles() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-watcher-safeio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let regular = tmp.appendingPathComponent("regular.json")
        try Data("{\"ok\":true}".utf8).write(to: regular)
        #expect(AgentWatcherSafeIO.readRegularFile(at: regular, maxBytes: 1024) != nil)
        #expect(AgentWatcherSafeIO.readRegularFile(at: regular, maxBytes: 4) == nil)

        let link = tmp.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
        #expect(AgentWatcherSafeIO.readRegularFile(at: link, maxBytes: 1024) == nil)
    }

    // MARK: - Standalone Claude Code parsing

    @Test("Claude session parsing handles waiting/busy/shell/idle, parkedJobId, missing status, and dead PIDs")
    func claudeSessionParsing() {
        let files: [String: Data] = [
            "\(Self.defaultClaudeSessions)/101.json": Data("""
            {"pid":101,"sessionId":"s1","cwd":"/Users/example/repo-a","name":"Fix tests","status":"waiting","waitingFor":"approve Bash","statusUpdatedAt":1777000010000,"parkedJobId":""}
            """.utf8),
            "\(Self.defaultClaudeSessions)/102.json": Data("""
            {"pid":102,"sessionId":"s2","cwd":"/Users/example/repo-b","status":"busy","statusUpdatedAt":1777000009000,"parkedJobId":null}
            """.utf8),
            "\(Self.defaultClaudeSessions)/103.json": Data("""
            {"pid":103,"sessionId":"s3","cwd":"/Users/example/repo-c","status":"shell","statusUpdatedAt":1777000008000}
            """.utf8),
            "\(Self.defaultClaudeSessions)/104.json": Data("""
            {"pid":104,"sessionId":"s4","cwd":"/Users/example/repo-d","status":"idle","updatedAt":1777000007000}
            """.utf8),
            "\(Self.defaultClaudeSessions)/105.json": Data("""
            {"pid":105,"sessionId":"s5","cwd":"/Users/example/repo-e"}
            """.utf8),
            "\(Self.defaultClaudeSessions)/106.json": Data("""
            {"pid":106,"sessionId":"s6","cwd":"/Users/example/repo-f","status":"waiting","parkedJobId":"job-123"}
            """.utf8),
            "\(Self.defaultClaudeSessions)/999.json": Data("""
            {"pid":999,"sessionId":"s9","cwd":"/Users/example/dead","status":"waiting"}
            """.utf8),
        ]

        let scan = AgentDiscoverer.scan(source: makeSource(ownPIDs: [101, 102, 103, 104, 105, 106], files: files))
        #expect(scan.sessions.count == 4)
        #expect(scan.watchedClaudePIDs == Set([101, 102, 103, 104, 105, 106]))

        let byID = Dictionary(uniqueKeysWithValues: scan.sessions.map { ($0.id, $0) })
        #expect(byID["claude:101"]?.state == .waiting)
        #expect(byID["claude:101"]?.statusMessage == "approve Bash")
        #expect(byID["claude:101"]?.title == "Fix tests")
        #expect(byID["claude:102"]?.state == .working)
        #expect(byID["claude:103"]?.state == .working)
        #expect(byID["claude:104"]?.state == .idle)
        #expect(byID["claude:105"] == nil)
        #expect(byID["claude:106"] == nil)
        #expect(byID["claude:999"] == nil)
    }

    @Test("Duplicate CLAUDE_CONFIG_DIR entries are standardized and deduplicated")
    func deduplicateClaudeConfigDirs() {
        let settings = AgentWatcherSettings(
            showMenuBarAttention: true,
            herdrAppPathOverride: "",
            extraClaudeConfigDirs: ["~/.claude/", "/Users/example/.claude", "~/.claude-alt/"])
        let files: [String: Data] = [
            "\(Self.defaultClaudeSessions)/201.json": Data("""
            {"pid":201,"cwd":"/Users/example/repo","status":"waiting","waitingFor":"approve Edit"}
            """.utf8),
            "/Users/example/.claude-alt/sessions/202.json": Data("""
            {"pid":202,"cwd":"/Users/example/repo2","status":"busy"}
            """.utf8),
        ]

        let source = makeSource(ownPIDs: [201, 202], files: files)
        let dirs = AgentDiscoverer.claudeConfigDirectories(
            settings: settings,
            homeDirectory: Self.home,
            standardizePath: source.standardizePath)
        #expect(dirs == ["/Users/example/.claude", "/Users/example/.claude-alt"])

        let scan = AgentDiscoverer.scan(settings: settings, source: source)
        #expect(scan.sessions.count == 2)
    }

    // MARK: - Deduplication and enrichment

    @Test("PID match merges Claude into Herdr, enriches waitingFor/name, and preserves pre-dedup watched PID")
    func pidDeduplicationAndEnrichment() {
        let herdrJSON = """
        {
          "terminals": {
            "t7": {
              "address": "t7",
              "state": "live",
              "status": {"state": "working", "app": "claude-code", "msg": "Running tests"},
              "status_ms": 1777000001000,
              "labels": {"where": "work / api"},
              "foreground": {"pid": 500, "cwd": "/Users/example/api"}
            }
          }
        }
        """
        let claudeJSON = """
        {
          "pid": 500,
          "sessionId": "sid-500",
          "cwd": "/Users/example/api",
          "name": "API refactor",
          "status": "waiting",
          "waitingFor": "approve Bash",
          "statusUpdatedAt": 1777000005000
        }
        """
        let scan = AgentDiscoverer.scan(
            source: makeSource(
                ownPIDs: [500],
                files: [
                    Self.herdrPath: Data(herdrJSON.utf8),
                    "\(Self.defaultClaudeSessions)/500.json": Data(claudeJSON.utf8),
                ]))

        #expect(scan.sessions.count == 1)
        #expect(scan.watchedClaudePIDs.contains(500))
        let session = scan.sessions[0]
        #expect(session.id == "herdr:t7")
        #expect(session.source == .herdr(address: "t7"))
        #expect(session.state == .waiting)
        #expect(session.title == "API refactor")
        #expect(session.locationLabel == "work / api")
        #expect(session.statusMessage == "approve Bash")
        #expect(session.statusUpdatedAt == Date(timeIntervalSince1970: 1_777_000_005))
    }

    @Test("Stale Claude waitingFor is not shown when Claude is working and Herdr status.msg is empty")
    func staleWaitingForNotShownWhenClaudeNotWaiting() {
        let herdrJSON = """
        {
          "terminals": {
            "t8": {
              "address": "t8",
              "state": "live",
              "status": {"state": "working", "app": "claude-code"},
              "foreground": {"pid": 501, "cwd": "/Users/example/api"}
            }
          }
        }
        """
        let claudeJSON = """
        {"pid":501,"cwd":"/Users/example/api","status":"busy","waitingFor":"stale prompt"}
        """
        let scan = AgentDiscoverer.scan(
            source: makeSource(
                ownPIDs: [501],
                files: [
                    Self.herdrPath: Data(herdrJSON.utf8),
                    "\(Self.defaultClaudeSessions)/501.json": Data(claudeJSON.utf8),
                ]))
        #expect(scan.sessions.count == 1)
        #expect(scan.sessions[0].state == .working)
        #expect(scan.sessions[0].statusMessage == nil)
    }

    @Test("Claude urgency promotion clears stale Herdr status.msg when waitingFor is absent")
    func claudePromotionClearsStaleHerdrMessage() {
        let herdrJSON = """
        {
          "terminals": {
            "t9": {
              "address": "t9",
              "state": "live",
              "status": {"state": "working", "app": "claude-code", "msg": "Running tests"},
              "foreground": {"pid": 502, "cwd": "/Users/example/api"}
            }
          }
        }
        """
        let claudeJSON = """
        {"pid":502,"cwd":"/Users/example/api","status":"waiting"}
        """
        let scan = AgentDiscoverer.scan(
            source: makeSource(
                ownPIDs: [502],
                files: [
                    Self.herdrPath: Data(herdrJSON.utf8),
                    "\(Self.defaultClaudeSessions)/502.json": Data(claudeJSON.utf8),
                ]))
        #expect(scan.sessions.count == 1)
        #expect(scan.sessions[0].state == .waiting)
        #expect(scan.sessions[0].statusMessage == nil)
    }

    @Test("1-to-1 standardized cwd fallback merges, while ambiguous multi-session cwd and empty cwd stay separate")
    func cwdFallbackDeduplication() {
        let herdrJSON = """
        {
          "terminals": {
            "t1": {"address": "t1", "state": "live", "status": {"state": "working", "app": "claude-code"}, "foreground": {"pid": 9001, "cwd": "/Users/example/unique/"}},
            "t2": {"address": "t2", "state": "live", "status": {"state": "working", "app": "claude-code"}, "foreground": {"pid": 9002, "cwd": "/Users/example/shared"}},
            "t3": {"address": "t3", "state": "live", "status": {"state": "working", "app": "claude-code"}}
          }
        }
        """
        let files: [String: Data] = [
            Self.herdrPath: Data(herdrJSON.utf8),
            "\(Self.defaultClaudeSessions)/601.json": Data("""
            {"pid":601,"cwd":"/Users/example/unique","name":"Unique session","status":"busy"}
            """.utf8),
            "\(Self.defaultClaudeSessions)/602.json": Data("""
            {"pid":602,"cwd":"/Users/example/shared","status":"busy"}
            """.utf8),
            "\(Self.defaultClaudeSessions)/603.json": Data("""
            {"pid":603,"cwd":"/Users/example/shared","status":"waiting","waitingFor":"approve"}
            """.utf8),
            "\(Self.defaultClaudeSessions)/604.json": Data("""
            {"pid":604,"cwd":"","status":"idle"}
            """.utf8),
        ]

        let scan = AgentDiscoverer.scan(source: makeSource(ownPIDs: [601, 602, 603, 604], files: files))
        let ids = Set(scan.sessions.map(\.id))
        // t1 merged with 601; t2 stays separate from 602 & 603 (ambiguous 1-to-2); t3 stays separate from 604 (empty cwd).
        #expect(ids == Set(["herdr:t1", "herdr:t2", "herdr:t3", "claude:602", "claude:603", "claude:604"]))
        let merged = scan.sessions.first { $0.id == "herdr:t1" }
        #expect(merged?.title == "Unique session")
    }

    // MARK: - Sorting

    @Test("Sessions sort by urgency, recency, title, and stable ID deterministically")
    func urgencyAndDeterministicSorting() {
        let herdrJSON = """
        {
          "terminals": {
            "t-b": {"address": "t-b", "state": "live", "name": "Same", "status": {"state": "idle", "app": "antigravity"}},
            "t-a": {"address": "t-a", "state": "live", "name": "Same", "status": {"state": "idle", "app": "antigravity"}},
            "t-done": {"address": "t-done", "state": "live", "status": {"state": "done", "app": "antigravity"}, "status_ms": 1777000020000},
            "t-work-old": {"address": "t-work-old", "state": "live", "status": {"state": "working", "app": "antigravity"}, "status_ms": 1777000010000},
            "t-work-new": {"address": "t-work-new", "state": "live", "status": {"state": "working", "app": "antigravity"}, "status_ms": 1777000030000},
            "t-err": {"address": "t-err", "state": "live", "status": {"state": "error", "app": "antigravity"}},
            "t-wait": {"address": "t-wait", "state": "live", "status": {"state": "permission", "app": "claude-code"}}
          }
        }
        """
        let scan = AgentDiscoverer.scan(source: makeSource(files: [Self.herdrPath: Data(herdrJSON.utf8)]))
        #expect(scan.sessions.map(\.id) == [
            "herdr:t-wait",
            "herdr:t-err",
            "herdr:t-work-new",
            "herdr:t-work-old",
            "herdr:t-done",
            "herdr:t-a",
            "herdr:t-b",
        ])
    }

    // MARK: - Text & Menu bar attention

    @Test("AgentWatcherText formats card states and gates menu bar attention messages")
    func textAndMenuBarAttention() {
        #expect(AgentWatcherText.card(sessions: []).value == "None running")
        #expect(AgentWatcherText.card(sessions: []).tone == .info)

        let waiting1 = makeSession(id: "1", title: "api", state: .waiting, message: "approve Bash")
        let waiting2 = makeSession(id: "2", title: "web", state: .waiting, message: nil)
        let err1 = makeSession(id: "3", title: "cli", state: .error, message: nil)
        let err2 = makeSession(id: "4", title: "ops", state: .error, message: nil)
        let work1 = makeSession(id: "5", title: "docs", state: .working, message: nil)
        let idle1 = makeSession(id: "6", title: "misc", state: .idle, message: nil)

        let waitCard = AgentWatcherText.card(sessions: [waiting1, work1])
        #expect(waitCard.value == "1 waiting")
        #expect(waitCard.detail == "api: approve Bash")
        #expect(waitCard.tone == .yellow)

        let oneErr = AgentWatcherText.card(sessions: [err1, work1])
        #expect(oneErr.value == "1 error")
        #expect(oneErr.tone == .yellow)

        let twoErr = AgentWatcherText.card(sessions: [err1, err2])
        #expect(twoErr.value == "2 errors")
        #expect(twoErr.tone == .yellow)

        let workCard = AgentWatcherText.card(sessions: [work1, idle1])
        #expect(workCard.value == "1 working")
        #expect(workCard.detail == "2 total")
        #expect(workCard.tone == .info)

        let idleCard = AgentWatcherText.card(sessions: [idle1])
        #expect(idleCard.value == "1 idle")
        #expect(idleCard.tone == .info)

        let enabled = AgentWatcherSettings(showMenuBarAttention: true)
        let disabled = AgentWatcherSettings(showMenuBarAttention: false)
        #expect(AgentWatcherText.messages(sessions: [waiting1], settings: enabled).first?.text == "1 agent waiting for input")
        #expect(AgentWatcherText.messages(sessions: [waiting1, waiting2], settings: enabled).first?.text == "2 agents waiting for input")
        #expect(AgentWatcherText.messages(sessions: [waiting1], settings: disabled).isEmpty)
        #expect(AgentWatcherText.messages(sessions: [err1, work1], settings: enabled).isEmpty)
    }

    // MARK: - Focus planner & runner

    @Test("AgentFocusPlanner validates addresses and builds herdr-app argv")
    func focusPlannerValidationAndArgv() {
        #expect(AgentFocusPlanner.isValidAddress("t7"))
        #expect(AgentFocusPlanner.isValidAddress("term_1.main-2"))
        #expect(!AgentFocusPlanner.isValidAddress(""))
        #expect(!AgentFocusPlanner.isValidAddress("-t7"))
        #expect(!AgentFocusPlanner.isValidAddress("--terminal"))
        #expect(!AgentFocusPlanner.isValidAddress("t7; rm -rf /"))
        #expect(!AgentFocusPlanner.isValidAddress("t 7"))
        #expect(!AgentFocusPlanner.isValidAddress(String(repeating: "a", count: 129)))

        let planned = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: .default,
            homeDirectory: Self.home,
            pathEnv: "/usr/bin",
            isExecutable: { $0 == "/Users/example/.local/bin/herdr-app" })
        #expect(planned == .success(AgentFocusAction(
            executable: "/Users/example/.local/bin/herdr-app",
            arguments: ["do", "agent.focus", "--terminal", "t7"])))

        let missing = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: .default,
            homeDirectory: Self.home,
            pathEnv: "",
            isExecutable: { _ in false })
        #expect(missing == .failure(.missingCLI))

        let invalid = AgentFocusPlanner.planFocus(
            address: "-bad",
            settings: .default,
            homeDirectory: Self.home,
            pathEnv: "",
            isExecutable: { _ in true })
        #expect(invalid == .failure(.invalidAddress))

        let validOverride = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: AgentWatcherSettings(herdrAppPathOverride: "~/custom/bin/herdr-app"),
            homeDirectory: Self.home,
            pathEnv: "/usr/bin",
            isExecutable: { $0 == "/Users/example/custom/bin/herdr-app" || $0 == "/Users/example/.local/bin/herdr-app" })
        #expect(validOverride == .success(AgentFocusAction(
            executable: "/Users/example/custom/bin/herdr-app",
            arguments: ["do", "agent.focus", "--terminal", "t7"])))

        let invalidOverride = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: AgentWatcherSettings(herdrAppPathOverride: "~/missing/herdr-app"),
            homeDirectory: Self.home,
            pathEnv: "/usr/bin",
            isExecutable: { $0 == "/Users/example/.local/bin/herdr-app" })
        #expect(invalidOverride == .failure(.missingCLI))

        let pathFallback = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: .default,
            homeDirectory: Self.home,
            pathEnv: "/opt/custom/bin:/usr/bin",
            isExecutable: { $0 == "/opt/custom/bin/herdr-app" })
        #expect(pathFallback == .success(AgentFocusAction(
            executable: "/opt/custom/bin/herdr-app",
            arguments: ["do", "agent.focus", "--terminal", "t7"])))

        let ignoresRelativePath = AgentFocusPlanner.planFocus(
            address: "t7",
            settings: .default,
            homeDirectory: Self.home,
            pathEnv: ".:bin:/opt/custom/bin",
            isExecutable: { $0 == "./herdr-app" || $0 == "bin/herdr-app" })
        #expect(ignoresRelativePath == .failure(.missingCLI))
    }

    @Test("AgentWatcherText.elapsedText formats future, seconds, minutes, hours, and days")
    func elapsedTextBoundaries() {
        let now = Date(timeIntervalSince1970: 1_777_000_000)
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(30), now: now) == "just now")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-59), now: now) == "just now")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-60), now: now) == "1m ago")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-3599), now: now) == "59m ago")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-3600), now: now) == "1h ago")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-86_399), now: now) == "23h ago")
        #expect(AgentWatcherText.elapsedText(since: now.addingTimeInterval(-86_400), now: now) == "1d ago")
    }

    @Test("AgentFocusRunner runs direct executables, captures stderr, and enforces timeout")
    func focusRunnerExecutesDirectly() {
        let ok = AgentFocusRunner.run(AgentFocusAction(executable: "/usr/bin/true", arguments: []), timeoutSeconds: 2)
        if case .failure(let error) = ok {
            Issue.record("Expected success, got \(error)")
        }

        let fail = AgentFocusRunner.run(
            AgentFocusAction(executable: "/bin/sh", arguments: ["-c", "echo boom >&2; exit 2"]),
            timeoutSeconds: 2)
        if case .failure(.nonZeroExit(let code, let detail)) = fail {
            #expect(code == 2)
            #expect(detail == "boom")
        } else {
            Issue.record("Expected nonZeroExit with stderr, got \(fail)")
        }

        let timedOut = AgentFocusRunner.run(
            AgentFocusAction(executable: "/bin/sleep", arguments: ["5"]),
            timeoutSeconds: 0.2)
        if case .failure(.timedOut) = timedOut {
        } else {
            Issue.record("Expected timedOut, got \(timedOut)")
        }
    }

    @Test("AgentWatcherSettings decodes partial JSON preserving present fields, defaults missing keys, round-trips, and rejects wrong types")
    func settingsPartialDecodeAndRoundTrip() throws {
        let partial = Data("""
        {
          "showMenuBarAttention": false,
          "extraClaudeConfigDirs": ["/Users/example/.claude-alt"]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(AgentWatcherSettings.self, from: partial)
        #expect(decoded.showMenuBarAttention == false)
        #expect(decoded.herdrAppPathOverride == "")
        #expect(decoded.extraClaudeConfigDirs == ["/Users/example/.claude-alt"])

        let empty = try JSONDecoder().decode(AgentWatcherSettings.self, from: Data("{}".utf8))
        #expect(empty == .default)

        let full = AgentWatcherSettings(
            showMenuBarAttention: false,
            herdrAppPathOverride: "/Users/example/bin/herdr-app",
            extraClaudeConfigDirs: ["/Users/example/.claude-work"])
        let encoded = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(AgentWatcherSettings.self, from: encoded)
        #expect(roundTripped == full)

        let badType = Data(#"{"showMenuBarAttention": "yes"}"#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(AgentWatcherSettings.self, from: badType)
        }
    }

    private func makeSession(id: String, title: String, state: AgentState, message: String?) -> AgentSession {
        AgentSession(
            id: id,
            source: .herdr(address: "t\(id)"),
            agentApp: "claude-code",
            agentLabel: "Claude Code",
            title: title,
            locationLabel: "space / tab",
            cwd: "/Users/example/\(title)",
            sessionID: nil,
            state: state,
            statusMessage: message,
            statusUpdatedAt: nil)
    }
}
