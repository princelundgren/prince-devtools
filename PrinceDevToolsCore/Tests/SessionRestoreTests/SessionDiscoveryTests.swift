import CCloudLoginsSQLite
import Foundation
import Testing
@testable import SessionRestore

@Suite("SessionDiscovery")
struct SessionDiscoveryTests {
    // MARK: - Claude config directory resolution

    @Test func recordsCustomClaudeConfigDirWhenSessionReadFromCustomDir() throws {
        let home = "/Users/dev"
        let customDir = "\(home)/.claude-alt"
        let customSessionID = "11111111-1111-4111-8111-111111111111"
        let defaultSessionID = "22222222-2222-4222-8222-222222222222"

        let source = makeClaudeSource(
            home: home,
            claudeConfigDirEnv: customDir,
            files: [
                "\(customDir)/sessions/401.json": claudeSessionJSON(
                    pid: 401,
                    sessionID: customSessionID,
                    cwd: "/Users/dev/project-custom"),
                "\(home)/.claude/sessions/401.json": claudeSessionJSON(
                    pid: 401,
                    sessionID: defaultSessionID,
                    cwd: "/Users/dev/project-default"),
            ])

        let sessions = SessionDiscoverer.scan(source: source)
        try #require(sessions.count == 1)
        #expect(sessions[0].sessionID == customSessionID)
        #expect(sessions[0].cwd == "/Users/dev/project-custom")
        #expect(sessions[0].claudeConfigDir == customDir)
        #expect(SessionRestorer.resumeCommand(for: sessions[0])
            == "cd '/Users/dev/project-custom' && CLAUDE_CONFIG_DIR='\(customDir)' claude --resume \(customSessionID)")
        #expect(SessionRestorer.resumeArgv(for: sessions[0])
            == ["env", "CLAUDE_CONFIG_DIR=\(customDir)", "claude", "--resume", customSessionID])
    }

    @Test func recordsNilClaudeConfigDirWhenFallingBackToDefaultDir() throws {
        let home = "/Users/dev"
        let customDir = "\(home)/.claude-alt"
        let sessionID = "33333333-3333-4333-8333-333333333333"

        let source = makeClaudeSource(
            home: home,
            claudeConfigDirEnv: customDir,
            files: [
                "\(home)/.claude/sessions/401.json": claudeSessionJSON(
                    pid: 401,
                    sessionID: sessionID,
                    cwd: "/Users/dev/project"),
            ])

        let sessions = SessionDiscoverer.scan(source: source)
        try #require(sessions.count == 1)
        #expect(sessions[0].sessionID == sessionID)
        #expect(sessions[0].claudeConfigDir == nil)
        #expect(SessionRestorer.resumeCommand(for: sessions[0])
            == "cd '/Users/dev/project' && claude --resume \(sessionID)")
        #expect(SessionRestorer.resumeArgv(for: sessions[0])
            == ["claude", "--resume", sessionID])
    }

    @Test func doesNotFallBackWhenCustomClaudeSessionFileExistsButIsCorrupt() {
        let home = "/Users/dev"
        let customDir = "\(home)/.claude-alt"
        let defaultSessionID = "44444444-4444-4444-8444-444444444444"

        let source = makeClaudeSource(
            home: home,
            claudeConfigDirEnv: customDir,
            files: [
                "\(customDir)/sessions/401.json": Data("{not valid json".utf8),
                "\(home)/.claude/sessions/401.json": claudeSessionJSON(
                    pid: 401,
                    sessionID: defaultSessionID,
                    cwd: "/Users/dev/project"),
            ])

        let sessions = SessionDiscoverer.scan(source: source)
        #expect(sessions.isEmpty)
    }

    @Test func recordsNilClaudeConfigDirWhenUnsetOrEqualToDefaultDir() throws {
        let home = "/Users/dev"
        let sessionID = "55555555-5555-4555-8555-555555555555"
        let files: [String: Data] = [
            "\(home)/.claude/sessions/401.json": claudeSessionJSON(
                pid: 401,
                sessionID: sessionID,
                cwd: "/Users/dev/project"),
        ]

        let unsetSessions = SessionDiscoverer.scan(
            source: makeClaudeSource(home: home, claudeConfigDirEnv: nil, files: files))
        try #require(unsetSessions.count == 1)
        #expect(unsetSessions[0].sessionID == sessionID)
        #expect(unsetSessions[0].claudeConfigDir == nil)

        let explicitDefaultSessions = SessionDiscoverer.scan(
            source: makeClaudeSource(home: home, claudeConfigDirEnv: "\(home)/.claude/", files: files))
        try #require(explicitDefaultSessions.count == 1)
        #expect(explicitDefaultSessions[0].sessionID == sessionID)
        #expect(explicitDefaultSessions[0].claudeConfigDir == nil)
    }

    // MARK: - Antigravity SQLite title reader

    @Test func readAgyConversationTitleEnablesDefensiveModeAndFailsClosedOnError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-discovery-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let conversationID = "61fe697a-6712-482d-87b5-4769b3f63a94"
        let dbURL = dir.appendingPathComponent("conversation_summaries.db")
        try createAgySummariesDB(at: dbURL, rows: [
            (conversationID, "Harden SQLite Reader"),
            ("77777777-7777-4777-8777-777777777777", "   "),
        ])

        #expect(
            SessionDiscoverer.readAgyConversationTitle(
                conversationID: conversationID,
                dbURL: dbURL) == "Harden SQLite Reader")
        #expect(
            SessionDiscoverer.readAgyConversationTitle(
                conversationID: "77777777-7777-4777-8777-777777777777",
                dbURL: dbURL) == nil)

        var defensiveCalls = 0
        let titleWithSpy = SessionDiscoverer.readAgyConversationTitle(
            conversationID: conversationID,
            dbURL: dbURL,
            enableDefensive: { db in
                defensiveCalls += 1
                return cloud_logins_sqlite_enable_defensive(db)
            })
        #expect(defensiveCalls == 1)
        #expect(titleWithSpy == "Harden SQLite Reader")

        let titleWhenDefensiveFails = SessionDiscoverer.readAgyConversationTitle(
            conversationID: conversationID,
            dbURL: dbURL,
            enableDefensive: { _ in SQLITE_ERROR })
        #expect(titleWhenDefensiveFails == nil)
    }

    @Test func readAgyConversationTitleReturnsNilForMalformedOrNonRegularFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-discovery-bad-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let malformedURL = dir.appendingPathComponent("corrupt.db")
        try Data("not a sqlite database".utf8).write(to: malformedURL)

        let conversationID = "61fe697a-6712-482d-87b5-4769b3f63a94"
        #expect(SessionDiscoverer.readAgyConversationTitle(conversationID: conversationID, dbURL: malformedURL) == nil)
        #expect(SessionDiscoverer.readAgyConversationTitle(conversationID: conversationID, dbURL: dir) == nil)
        #expect(
            SessionDiscoverer.readAgyConversationTitle(
                conversationID: conversationID,
                dbURL: dir.appendingPathComponent("missing.db")) == nil)
    }

    // MARK: - Helpers

    private func createAgySummariesDB(at url: URL, rows: [(id: String, title: String)]) throws {
        var rawDB: OpaquePointer?
        defer { sqlite3_close(rawDB) }
        try #require(sqlite3_open(url.path, &rawDB) == SQLITE_OK)
        let db = try #require(rawDB)

        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT ''
        );
        """
        try #require(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)

        let insertSQL = "INSERT INTO conversation_summaries (conversation_id, title) VALUES (?, ?);"
        var rawStmt: OpaquePointer?
        defer { sqlite3_finalize(rawStmt) }
        try #require(sqlite3_prepare_v2(db, insertSQL, -1, &rawStmt, nil) == SQLITE_OK)
        let stmt = try #require(rawStmt)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, row.id, -1, transient)
            sqlite3_bind_text(stmt, 2, row.title, -1, transient)
            try #require(sqlite3_step(stmt) == SQLITE_DONE)
        }
    }

    private func makeClaudeSource(
        home: String,
        claudeConfigDirEnv: String?,
        files: [String: Data]
    ) -> SessionDiscoverySource {
        var env = ["ORCA_TERMINAL_HANDLE": "orca-1"]
        if let claudeConfigDirEnv {
            env["CLAUDE_CONFIG_DIR"] = claudeConfigDirEnv
        }
        let capturedEnv = env
        return SessionDiscoverySource(
            candidatePIDs: { [401] },
            processName: { pid in pid == 401 ? "claude" : nil },
            procArgs: { pid in
                pid == 401 ? ProcArgs(argv: ["claude"], env: capturedEnv) : nil
            },
            processCWD: { _ in nil },
            parentPID: { _ in 100 },
            openVnodePaths: { _ in [] },
            homeDirectory: home,
            readFile: { url in files[url.path] },
            listDirectory: { _ in [] },
            readAgyTitle: { _, _ in nil })
    }

    private func claudeSessionJSON(pid: Int32, sessionID: String, cwd: String) -> Data {
        Data(#"{"pid":\#(pid),"sessionId":"\#(sessionID)","cwd":"\#(cwd)"}"#.utf8)
    }
}
