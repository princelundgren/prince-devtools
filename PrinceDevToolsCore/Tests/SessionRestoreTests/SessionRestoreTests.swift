import CCloudLoginsSQLite
import Foundation
import Testing
@testable import SessionRestore

@Suite("SessionRestore")
struct SessionRestoreTests {
    // MARK: - KERN_PROCARGS2 parsing

    @Test func parsesProcArgs2ArgvAndEnvironment() {
        let buffer = makeProcArgs2Buffer(
            execPath: "/usr/local/bin/agy",
            argv: ["agy", "--conversation=61fe697a-6712-482d-87b5-4769b3f63a94"],
            env: [
                "HOME=/Users/dev",
                "HC_TERMINAL_ID=t12h",
                "CLAUDE_CONFIG_DIR=/Users/dev/.claude-work",
            ])

        let parsed = ProcArgsParser.parseProcArgs2(buffer)
        #expect(parsed?.argv == ["agy", "--conversation=61fe697a-6712-482d-87b5-4769b3f63a94"])
        #expect(parsed?.env["HC_TERMINAL_ID"] == "t12h")
        #expect(parsed?.env["CLAUDE_CONFIG_DIR"] == "/Users/dev/.claude-work")
    }

    @Test func rejectsTruncatedProcArgs2Buffer() {
        #expect(ProcArgsParser.parseProcArgs2([]) == nil)
        #expect(ProcArgsParser.parseProcArgs2([1, 0, 0]) == nil)
    }

    @Test func parsesProcArgs2WhenFinalArgumentIsEmptyString() {
        let buffer = makeProcArgs2Buffer(
            execPath: "/usr/local/bin/claude",
            argv: ["claude", "--append-system-prompt", ""],
            env: [
                "ORCA_TERMINAL_HANDLE=orca-empty-arg",
                "CLAUDE_CONFIG_DIR=/Users/dev/.claude-2",
            ])

        let parsed = ProcArgsParser.parseProcArgs2(buffer)
        #expect(parsed?.argv == ["claude", "--append-system-prompt", ""])
        #expect(parsed?.env["ORCA_TERMINAL_HANDLE"] == "orca-empty-arg")
        #expect(parsed?.env["CLAUDE_CONFIG_DIR"] == "/Users/dev/.claude-2")
    }

    // MARK: - Discovery parsers

    @Test func classifiesAgentProcessNames() {
        #expect(SessionDiscoverer.classifyProcessName("agy") == .antigravity)
        #expect(SessionDiscoverer.classifyProcessName("kiro-cli") == .kiro)
        #expect(SessionDiscoverer.classifyProcessName("kiro-cli-chat") == .kiro)
        #expect(SessionDiscoverer.classifyProcessName("claude") == .claude)
        #expect(SessionDiscoverer.classifyProcessName("2.1.332") == .claude)
        #expect(SessionDiscoverer.classifyProcessName("node") == nil)
        #expect(SessionDiscoverer.classifyProcessName("1.2") == nil)
    }

    @Test func classifiesAgyRenamedByItsUpdater() {
        #expect(SessionDiscoverer.classifyProcessName("agy.1797000000.old") == .antigravity)
        #expect(SessionDiscoverer.classifyProcessName("agy.old") == nil)
        #expect(SessionDiscoverer.classifyProcessName("agy..old") == nil)
        #expect(SessionDiscoverer.classifyProcessName("agy.backup.old") == nil)
        #expect(SessionDiscoverer.classifyProcessName("agy.1797000000.log") == nil)
        #expect(SessionDiscoverer.classifyProcessName("agy.1797000000.old.bak") == nil)
        #expect(SessionDiscoverer.classifyProcessName("foo.1797000000.old") == nil)
    }

    /// The kernel cuts a command name to 16 bytes, so `agy.<number>.old` arrives without its suffix.
    @Test(arguments: ["claude", "Claude", "2.1.332", "node", "kiro-cli", "kiro-cli-chat", "agy", "agy.179792546267"])
    func scansProcessesThatCouldBeAgents(commandName: String) {
        #expect(SessionDiscoverer.couldBeAgent(commandName: commandName))
    }

    @Test(arguments: ["", "zsh", "agyx", "nodejs", "claude-helper", "1.2", "Finder"])
    func skipsProcessesThatCannotBeAgents(commandName: String) {
        #expect(!SessionDiscoverer.couldBeAgent(commandName: commandName))
    }

    @Test func parsesClaudeWorktreePath() {
        let wt = SessionDiscoverer.parseClaudeWorktree(
            cwd: "/Users/dev/src/app/.claude/worktrees/fix-login")
        #expect(wt?.root == "/Users/dev/src/app")
        #expect(wt?.name == "fix-login")
        #expect(SessionDiscoverer.parseClaudeWorktree(cwd: "/Users/dev/src/app") == nil)
    }

    @Test func extractsAgyConversationIDFromArgvAndPresenceLock() {
        let uuid = "7a327910-0042-42f0-95f7-89cee3f0de61"
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy", "--conversation=\(uuid)"],
                openVnodePaths: []) == uuid)
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy", "--resume", uuid],
                openVnodePaths: []) == uuid)
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy"],
                openVnodePaths: [
                    "/Users/dev/.gemini/antigravity-cli/presence/\(uuid).lock",
                ]) == uuid)
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy"],
                openVnodePaths: [
                    "/Users/dev/.gemini/antigravity-cli/brain/\(uuid)/scratch",
                ]) == uuid)
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy", "--resume", "latest"],
                openVnodePaths: [
                    "/Users/dev/.gemini/antigravity-cli/presence/\(uuid).lock",
                ]) == uuid)
        #expect(
            SessionDiscoverer.extractAgyConversationID(
                argv: ["agy"],
                openVnodePaths: ["/Users/dev/.gemini/antigravity-cli/presence/not-a-uuid.lock"]) == nil)
    }

    @Test func extractsKiroResumeIDFromArgv() {
        #expect(
            SessionDiscoverer.extractKiroResumeID(
                argv: ["kiro-cli", "chat", "--resume-id", "sess_abc123"]) == "sess_abc123")
        #expect(
            SessionDiscoverer.extractKiroResumeID(
                argv: ["kiro-cli", "--resume-id=sess_xyz789"]) == "sess_xyz789")
        #expect(SessionDiscoverer.extractKiroResumeID(argv: ["kiro-cli", "chat"]) == nil)
    }

    @Test func parsesHerdrTerminalsJSON() {
        let json = """
        {
          "terminals": {
            "1": {
              "address": "t2f",
              "state": "live",
              "pid": 1000,
              "labels": {
                "where": "my-space / My Tab",
                "herdr.space": "sp123",
                "herdr.tab": "tb456"
              },
              "foreground": { "pid": 1000 }
            },
            "2": {
              "address": "t3a",
              "state": "live",
              "pid": 2000,
              "labels": { "where": "other / Busy Tab" },
              "foreground": { "pid": 2500 }
            },
            "3": {
              "address": "t4b",
              "state": "finished",
              "pid": 3000
            }
          }
        }
        """
        let map = SessionDiscoverer.parseHerdrTerminals(Data(json.utf8))
        #expect(map["t2f"]?.spaceName == "my-space")
        #expect(map["t2f"]?.tabName == "My Tab")
        #expect(map["t2f"]?.spaceID == "sp123")
        #expect(map["t2f"]?.isLive == true)
        #expect(map["t2f"]?.isIdle == true)

        #expect(map["t3a"]?.isLive == true)
        #expect(map["t3a"]?.isIdle == false)

        #expect(map["t4b"]?.isLive == false)
        #expect(map["t4b"]?.isIdle == false)
    }

    @Test func readsAgyConversationTitleFromSQLite() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-restore-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT ""
        );
        INSERT INTO conversation_summaries (conversation_id, title)
        VALUES ('61fe697a-6712-482d-87b5-4769b3f63a94', 'Build Session Restore');
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let title = SessionDiscoverer.readAgyConversationTitle(
            conversationID: "61fe697a-6712-482d-87b5-4769b3f63a94",
            dbURL: dbURL)
        #expect(title == "Build Session Restore")
        #expect(SessionDiscoverer.readAgyConversationTitle(conversationID: "missing", dbURL: dbURL) == nil)
    }

    @Test func fullDiscoveryScanFindsAllThreeAgentsAcrossOrcaAndHerdr() {
        let claudeUUID = "11111111-1111-4111-8111-111111111111"
        let agyUUID = "22222222-2222-4222-8222-222222222222"
        let kiroID = "sess_kiro42"
        let home = "/Users/dev"

        let files: [String: Data] = [
            "\(home)/.local/state/herdr-core/default/terminals.json": Data("""
            {"terminals":{"1":{"address":"t10","state":"live","pid":500,"labels":{"where":"dev / Agent Tab","herdr.space":"sp1","herdr.tab":"tb1"},"foreground":{"pid":102}}}}
            """.utf8),
            "\(home)/.claude-alt/sessions/101.json": Data("""
            {"pid":101,"sessionId":"\(claudeUUID)","cwd":"/Users/dev/repo/.claude/worktrees/feat-x"}
            """.utf8),
            "\(home)/.kiro/session-leases/\(kiroID).lease": Data("""
            {"sessionId":"\(kiroID)","pid":103,"parentPid":100}
            """.utf8),
            "\(home)/.kiro/sessions/hash1/\(kiroID)/session.json": Data("""
            {"title":"Fix CI pipeline"}
            """.utf8),
        ]

        let source = SessionDiscoverySource(
            candidatePIDs: { [101, 102, 103, 104] },
            processName: { pid in
                switch pid {
                case 101: "2.1.332"
                case 102: "agy"
                case 103: "kiro-cli-chat"
                case 104: "agy" // no terminal env -> ignored
                default: nil
                }
            },
            procArgs: { pid in
                switch pid {
                case 101: ProcArgs(argv: ["claude"], env: ["ORCA_TERMINAL_HANDLE": "orca-1", "CLAUDE_CONFIG_DIR": "\(home)/.claude-alt"])
                case 102: ProcArgs(argv: ["agy"], env: ["HC_TERMINAL_ID": "t10"])
                case 103: ProcArgs(argv: ["kiro-cli", "chat", "--trust-all-tools"], env: ["ORCA_TERMINAL_HANDLE": "orca-2"])
                case 104: ProcArgs(argv: ["agy"], env: [:])
                default: nil
                }
            },
            processCWD: { pid in
                switch pid {
                case 102: "/Users/dev/proj-a"
                case 103: "/Users/dev/proj-b"
                default: nil
                }
            },
            parentPID: { _ in 100 },
            openVnodePaths: { pid in
                pid == 102 ? ["\(home)/.gemini/antigravity-cli/presence/\(agyUUID).lock"] : []
            },
            homeDirectory: home,
            readFile: { url in files[url.path] },
            listDirectory: { url in
                if url.path == "\(home)/.kiro/session-leases" {
                    return [URL(fileURLWithPath: "\(home)/.kiro/session-leases/\(kiroID).lease")]
                }
                if url.path == "\(home)/.kiro/sessions" {
                    return [URL(fileURLWithPath: "\(home)/.kiro/sessions/hash1")]
                }
                return []
            },
            readAgyTitle: { id, _ in id == agyUUID ? "Design Session Restore" : nil }
        )

        let sessions = SessionDiscoverer.scan(source: source)
        #expect(sessions.count == 3)

        let claude = sessions.first { $0.agent == .claude }
        #expect(claude?.sessionID == claudeUUID)
        #expect(claude?.worktreeRoot == "/Users/dev/repo")
        #expect(claude?.worktreeName == "feat-x")
        #expect(claude?.claudeConfigDir == "\(home)/.claude-alt")
        #expect(claude?.terminal == .orca)

        let agy = sessions.first { $0.agent == .antigravity }
        #expect(agy?.sessionID == agyUUID)
        #expect(agy?.title == "Design Session Restore")
        #expect(agy?.terminal == .herdr)
        #expect(agy?.terminalSpaceName == "dev")
        #expect(agy?.terminalTabTitle == "Agent Tab")

        let kiro = sessions.first { $0.agent == .kiro }
        #expect(kiro?.sessionID == kiroID)
        #expect(kiro?.title == "Fix CI pipeline")
        #expect(kiro?.trustAllTools == true)
        #expect(kiro?.terminal == .orca)
    }

    // MARK: - Snapshot store

    @Test func snapshotStorePersistsAndNeverClobbersWithEmptyScan() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-restore-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SessionSnapshotStore(fileURL: dir.appendingPathComponent("session-snapshot.json"))
        let sample = SavedSession(
            agent: .antigravity,
            sessionID: "22222222-2222-4222-8222-222222222222",
            cwd: "/Users/dev/app",
            title: "Work",
            terminal: .herdr,
            terminalHandle: "t1")

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let saved = store.recordSnapshot(sessions: [sample], now: t1)
        #expect(saved?.sessions == [sample])
        #expect(store.load()?.sessions == [sample])

        // Post-reboot empty scan must preserve the existing snapshot.
        let t2 = Date(timeIntervalSince1970: 1_700_000_600)
        let afterEmpty = store.recordSnapshot(sessions: [], now: t2)
        #expect(afterEmpty?.sessions == [sample])
        #expect(afterEmpty?.savedAt == t1)

        store.clear()
        #expect(store.load() == nil)
    }

    // MARK: - Restore planner & shell quoting

    @Test func shellQuotesPathsSafely() {
        #expect(SessionRestorer.shellQuote("/Users/dev/my app") == "'/Users/dev/my app'")
        #expect(SessionRestorer.shellQuote("o'brien") == "'o'\\''brien'")
    }

    @Test func validatesSessionIDs() {
        #expect(SessionRestorer.isValidSessionID("11111111-1111-4111-8111-111111111111", agent: .claude))
        #expect(!SessionRestorer.isValidSessionID("not-a-uuid; rm -rf /", agent: .claude))
        #expect(SessionRestorer.isValidSessionID("22222222-2222-4222-8222-222222222222", agent: .antigravity))
        #expect(SessionRestorer.isValidSessionID("sess_123-abc", agent: .kiro))
        #expect(!SessionRestorer.isValidSessionID("sess_123; echo hi", agent: .kiro))
    }

    @Test func plansOrcaAndHerdrInPlaceVsNewTabAndSkipsLive() {
        let claudeLive = SavedSession(
            agent: .claude,
            sessionID: "11111111-1111-4111-8111-111111111111",
            cwd: "/Users/dev/live",
            terminal: .orca,
            terminalHandle: "o1")
        let claudeOrca = SavedSession(
            agent: .claude,
            sessionID: "22222222-2222-4222-8222-222222222222",
            cwd: "/Users/dev/repo/.claude/worktrees/my-wt",
            worktreeRoot: "/Users/dev/repo",
            worktreeName: "my-wt",
            claudeConfigDir: "/Users/dev/.claude-2",
            title: "My WT",
            terminal: .orca,
            terminalHandle: "o2")
        let agyHerdrIdle = SavedSession(
            agent: .antigravity,
            sessionID: "33333333-3333-4333-8333-333333333333",
            cwd: "/Users/dev/proj",
            title: "AGY Tab",
            terminal: .herdr,
            terminalHandle: "t5",
            terminalSpaceID: "sp1")
        let kiroHerdrGone = SavedSession(
            agent: .kiro,
            sessionID: "sess_99",
            cwd: "/Users/dev/proj",
            trustAllTools: true,
            title: "Kiro Tab",
            terminal: .herdr,
            terminalHandle: "t99",
            terminalSpaceID: "sp2")
        let missingDir = SavedSession(
            agent: .antigravity,
            sessionID: "44444444-4444-4444-8444-444444444444",
            cwd: "/Users/dev/deleted",
            terminal: .orca,
            terminalHandle: "o3")

        let plan = SessionRestorer.planRestore(
            sessions: [claudeLive, claudeOrca, agyHerdrIdle, kiroHerdrGone, missingDir],
            liveSessionIDs: [claudeLive.id],
            herdrTerminals: [
                "t5": HerdrTerminalInfo(address: "t5", isLive: true, isIdle: true),
            ],
            directoryExists: { $0 != "/Users/dev/deleted" },
            resolveCLI: { "/usr/local/bin/\($0)" })

        #expect(plan.count == 5)
        #expect(plan[0] == .skipAlreadyLive(claudeLive))

        if case .run(_, .orcaCreate(let exe, let args)) = plan[1] {
            #expect(exe == "/usr/local/bin/orca")
            #expect(args.contains("path:/Users/dev/repo"))
            #expect(args.contains("My WT"))
            let cmd = args.last ?? ""
            #expect(cmd.contains("CLAUDE_CONFIG_DIR='/Users/dev/.claude-2'"))
            #expect(cmd.contains("--worktree 'my-wt' --resume 22222222-2222-4222-8222-222222222222"))
        } else {
            Issue.record("Expected orcaCreate for claudeOrca")
        }

        if case .run(_, .herdrSend(let exe, let args, let strip)) = plan[2] {
            #expect(exe == "/usr/local/bin/hc")
            #expect(args[0] == "send")
            #expect(args[1] == "t5")
            #expect(args[2] == "cd '/Users/dev/proj' && agy --conversation 33333333-3333-4333-8333-333333333333")
            #expect(strip == ["HC_TERMINAL_ID"])
        } else {
            Issue.record("Expected herdrSend for idle Herdr terminal")
        }

        if case .run(_, .herdrNewTab(let exe, let args)) = plan[3] {
            #expect(exe == "/usr/local/bin/herdr-app")
            #expect(args[0] == "do")
            #expect(args[1] == "tab.new")
            #expect(args[2].contains("\"kiro-cli\""))
            #expect(args[2].contains("\"--trust-all-tools\""))
            #expect(args[2].contains("\"sess_99\""))
            #expect(args[2].contains("\"sp2\""))
        } else {
            Issue.record("Expected herdrNewTab when Herdr terminal is gone")
        }

        #expect(plan[4] == .skipMissingFolder(missingDir))
    }

    // MARK: - Presentation text

    @Test func formatsCardWordingForRestorableAndLiveStates() {
        let s1 = SavedSession(
            agent: .claude,
            sessionID: "11111111-1111-4111-8111-111111111111",
            cwd: "/Users/dev/a",
            terminal: .orca,
            terminalHandle: "o1")
        let s2 = SavedSession(
            agent: .antigravity,
            sessionID: "22222222-2222-4222-8222-222222222222",
            cwd: "/Users/dev/b",
            terminal: .herdr,
            terminalHandle: "t1")
        let now = Date(timeIntervalSince1970: 1_700_000_300)
        let snapshot = SessionSnapshot(savedAt: Date(timeIntervalSince1970: 1_700_000_000), sessions: [s1, s2])

        let restorableCard = SessionRestoreText.card(
            snapshot: snapshot,
            liveSessionIDs: [],
            directoryExists: { _ in true },
            isRestoring: false,
            now: now)
        #expect(restorableCard.value == "2 to restore")
        #expect(restorableCard.detail == "Saved 5m ago")
        #expect(restorableCard.restorableCount == 2)

        let liveCard = SessionRestoreText.card(
            snapshot: snapshot,
            liveSessionIDs: [s1.id, s2.id],
            directoryExists: { _ in true },
            isRestoring: false,
            now: now)
        #expect(liveCard.value == "2 live")
        #expect(liveCard.restorableCount == 0)
    }

    @Test func siblingKiroLeasesSharingParentPIDResolveIndependently() {
        let home = "/Users/dev"
        let files: [String: Data] = [
            "\(home)/.kiro/session-leases/sess_a.lease": Data("""
            {"sessionId":"sess_a","pid":201,"parentPid":100}
            """.utf8),
            "\(home)/.kiro/session-leases/sess_b.lease": Data("""
            {"sessionId":"sess_b","pid":202,"parentPid":100}
            """.utf8),
        ]
        let source = SessionDiscoverySource(
            candidatePIDs: { [201, 202] },
            processName: { _ in "kiro-cli-chat" },
            procArgs: { pid in
                ProcArgs(argv: ["kiro-cli", "chat"], env: ["ORCA_TERMINAL_HANDLE": "o-\(pid)"])
            },
            processCWD: { _ in "/Users/dev/repo" },
            parentPID: { _ in 100 },
            openVnodePaths: { _ in [] },
            homeDirectory: home,
            readFile: { files[$0.path] },
            listDirectory: { url in
                guard url.path == "\(home)/.kiro/session-leases" else { return [] }
                return [
                    URL(fileURLWithPath: "\(home)/.kiro/session-leases/sess_a.lease"),
                    URL(fileURLWithPath: "\(home)/.kiro/session-leases/sess_b.lease"),
                ]
            },
            readAgyTitle: { _, _ in nil })

        let sessions = SessionDiscoverer.scan(source: source)
        #expect(Set(sessions.map(\.sessionID)) == ["sess_a", "sess_b"])
    }

    @Test func discoversNodeLaunchedClaudeCodeByArgv() {
        let uuid = "55555555-5555-4555-8555-555555555555"
        let home = "/Users/dev"
        let files: [String: Data] = [
            "\(home)/.claude/sessions/301.json": Data("""
            {"pid":301,"sessionId":"\(uuid)","cwd":"/Users/dev/web"}
            """.utf8),
        ]
        let source = SessionDiscoverySource(
            candidatePIDs: { [301, 302] },
            processName: { _ in "node" },
            procArgs: { pid in
                if pid == 301 {
                    return ProcArgs(
                        argv: ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"],
                        env: ["ORCA_TERMINAL_HANDLE": "o-node"])
                }
                return ProcArgs(argv: ["node", "server.js"], env: ["ORCA_TERMINAL_HANDLE": "o-other"])
            },
            processCWD: { _ in "/Users/dev/web" },
            parentPID: { _ in 100 },
            openVnodePaths: { _ in [] },
            homeDirectory: home,
            readFile: { files[$0.path] },
            listDirectory: { _ in [] },
            readAgyTitle: { _, _ in nil })

        let sessions = SessionDiscoverer.scan(source: source)
        #expect(sessions.count == 1)
        #expect(sessions[0].agent == .claude)
        #expect(sessions[0].sessionID == uuid)
    }

    @Test func herdrForegroundWithMissingPIDFailsSafeToNotIdle() {
        let json = """
        {
          "terminals": {
            "1": {
              "address": "t8",
              "state": "live",
              "pid": 1000,
              "foreground": {}
            }
          }
        }
        """
        let map = SessionDiscoverer.parseHerdrTerminals(Data(json.utf8))
        #expect(map["t8"]?.isLive == true)
        #expect(map["t8"]?.isIdle == false)
    }

    @Test func planRestoreClaimsEachIdleHerdrHandleAtMostOnce() {
        let s1 = SavedSession(
            agent: .antigravity,
            sessionID: "11111111-1111-4111-8111-111111111111",
            cwd: "/Users/dev/a",
            terminal: .herdr,
            terminalHandle: "t5")
        let s2 = SavedSession(
            agent: .antigravity,
            sessionID: "22222222-2222-4222-8222-222222222222",
            cwd: "/Users/dev/b",
            terminal: .herdr,
            terminalHandle: "t5")

        let plan = SessionRestorer.planRestore(
            sessions: [s1, s2],
            liveSessionIDs: [],
            herdrTerminals: ["t5": HerdrTerminalInfo(address: "t5", isLive: true, isIdle: true)],
            directoryExists: { _ in true },
            resolveCLI: { "/usr/local/bin/\($0)" })

        #expect(plan.count == 2)
        if case .run(_, .herdrSend) = plan[0] {} else {
            Issue.record("Expected first session on shared handle to use herdrSend")
        }
        if case .run(_, .herdrNewTab) = plan[1] {} else {
            Issue.record("Expected second session on shared handle to fall back to herdrNewTab")
        }
    }

    @Test func rejectsLeadingDashKiroIDAndControlCharsInPaths() {
        #expect(!SessionRestorer.isValidSessionID("--help", agent: .kiro))
        #expect(!SessionRestorer.isValidSessionID("-r", agent: .kiro))

        let badCWD = SavedSession(
            agent: .antigravity,
            sessionID: "11111111-1111-4111-8111-111111111111",
            cwd: "/Users/dev/bad\npath",
            terminal: .herdr,
            terminalHandle: "t1")
        #expect(SessionRestorer.resumeArgv(for: badCWD) == nil)
        #expect(SessionRestorer.resumeCommand(for: badCWD) == nil)
    }

    @Test func executeRestoreSummarizesOutcomesAndFormatsMessage() async {
        let s1 = SavedSession(
            agent: .antigravity,
            sessionID: "11111111-1111-4111-8111-111111111111",
            cwd: "/Users/dev/a",
            terminal: .orca,
            terminalHandle: "o1")
        let s2 = SavedSession(
            agent: .antigravity,
            sessionID: "22222222-2222-4222-8222-222222222222",
            cwd: "/Users/dev/b",
            terminal: .orca,
            terminalHandle: "o2")
        let s3 = SavedSession(
            agent: .antigravity,
            sessionID: "33333333-3333-4333-8333-333333333333",
            cwd: "/Users/dev/c",
            terminal: .orca,
            terminalHandle: "o3")
        let s4 = SavedSession(
            agent: .antigravity,
            sessionID: "44444444-4444-4444-8444-444444444444",
            cwd: "/Users/dev/d",
            terminal: .orca,
            terminalHandle: "o4")

        struct DummyError: LocalizedError {
            var errorDescription: String? { "boom" }
        }

        let plan: [RestorePlanItem] = [
            .run(s1, .orcaCreate(executable: "/usr/local/bin/orca", arguments: ["terminal", "create"])),
            .skipAlreadyLive(s2),
            .skipMissingCLI(s3, toolName: "orca"),
            .run(s4, .orcaCreate(executable: "/usr/local/bin/fail", arguments: [])),
        ]

        let summary = await SessionRestorer.execute(plan: plan) { action in
            action.executable.hasSuffix("fail") ? .failure(DummyError()) : .success(())
        }
        #expect(summary.restoredCount == 1)
        #expect(summary.skippedLiveCount == 1)
        #expect(summary.failures.count == 2)
        #expect(SessionRestoreText.summaryMessage(for: summary)
            == "Restored 1 · 1 already running · 2 failed (orca CLI not found)")
    }

    @Test func resolveCLIRespectsOverridesSearchOrderAndRejectsDirectories() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-restore-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Default predicate must reject a directory even though directories have +x on macOS.
        let fakeToolDir = tempDir.appendingPathComponent("fake-cli-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeToolDir, withIntermediateDirectories: true)
        let dirOverride = SessionRestoreSettings(orcaPathOverride: tempDir.path)
        let resolvedOrca = SessionRestorer.resolveCLI(
            named: "orca",
            settings: dirOverride,
            homeDirectory: tempDir.path,
            environmentPath: "")
        #expect(resolvedOrca != tempDir.path)
        #expect(SessionRestorer.resolveCLI(
            named: "fake-cli-dir",
            settings: SessionRestoreSettings(),
            homeDirectory: tempDir.path,
            environmentPath: tempDir.path) == nil)

        // Override wins over search dirs when executable.
        let overrideSettings = SessionRestoreSettings(orcaPathOverride: "/custom/bin/orca")
        #expect(SessionRestorer.resolveCLI(
            named: "orca",
            settings: overrideSettings,
            homeDirectory: "/Users/dev",
            environmentPath: "/opt/extra",
            isExecutable: { $0 == "/custom/bin/orca" || $0 == "/opt/homebrew/bin/orca" }) == "/custom/bin/orca")

        // Falls back to environment PATH when not in standard dirs.
        let defaultSettings = SessionRestoreSettings()
        #expect(SessionRestorer.resolveCLI(
            named: "hc",
            settings: defaultSettings,
            homeDirectory: "/Users/dev",
            environmentPath: "/opt/custom/bin",
            isExecutable: { $0 == "/opt/custom/bin/hc" }) == "/opt/custom/bin/hc")
    }

    @Test func settingsClampIntervalAndRoundTripUserDefaults() {
        let suiteName = "SessionRestoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let low = SessionRestoreSettings(autoSnapshotEnabled: false, snapshotIntervalMinutes: 0)
        #expect(low.snapshotIntervalMinutes == SessionRestoreSettings.minIntervalMinutes)

        let high = SessionRestoreSettings(
            autoSnapshotEnabled: false,
            snapshotIntervalMinutes: 99,
            orcaPathOverride: " /usr/local/bin/orca ")
        #expect(high.snapshotIntervalMinutes == SessionRestoreSettings.maxIntervalMinutes)
        #expect(high.orcaPathOverride == "/usr/local/bin/orca")

        high.save(to: defaults)
        let loaded = SessionRestoreSettings.load(from: defaults)
        #expect(loaded == high)
    }

    @Test func runActionCapturesStderrAndStripsEnvironmentKeys() async {
        let ok = await SessionRestorer.runAction(
            .orcaCreate(executable: "/usr/bin/true", arguments: []))
        if case .failure(let error) = ok {
            Issue.record("Expected success from /usr/bin/true, got \(error)")
        }

        let failed = await SessionRestorer.runAction(
            .orcaCreate(executable: "/bin/sh", arguments: ["-c", "printf 'bad cli\\n' >&2; exit 2"]))
        if case .failure(let error) = failed {
            #expect(error.localizedDescription == "bad cli")
        } else {
            Issue.record("Expected failure with captured stderr")
        }

        let stripped = await SessionRestorer.runAction(
            .herdrSend(
                executable: "/bin/sh",
                arguments: ["-c", "test -z \"${HOME:-}\""],
                stripEnvKeys: ["HOME"]))
        if case .failure(let error) = stripped {
            Issue.record("Expected HOME to be stripped, got \(error)")
        }
    }

    // MARK: - Helpers

    private func makeProcArgs2Buffer(execPath: String, argv: [String], env: [String]) -> [UInt8] {
        var bytes: [UInt8] = []
        var argc = Int32(argv.count)
        withUnsafeBytes(of: &argc) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: execPath.utf8)
        bytes.append(contentsOf: [0, 0, 0])
        for arg in argv {
            bytes.append(contentsOf: arg.utf8)
            bytes.append(0)
        }
        for entry in env {
            bytes.append(contentsOf: entry.utf8)
            bytes.append(0)
        }
        bytes.append(0)
        return bytes
    }
}
