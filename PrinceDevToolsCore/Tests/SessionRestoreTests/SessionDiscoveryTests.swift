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

    // MARK: - Helpers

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
            ownPIDs: { [401] },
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
