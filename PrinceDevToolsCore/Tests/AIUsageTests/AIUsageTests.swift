import CCloudLoginsSQLite
import Foundation
import Testing
@testable import AIUsage

private struct FakeTransport: AIUsageHTTPTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

private func makeHTTPResponse(url: URL, statusCode: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
}

@Suite("AIUsage")
struct AIUsageTests {
    // MARK: - Claude

    @Test("Claude parses 5h, 7d, Sonnet, and Opus usage windows")
    func claudeParsesUsageWindows() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let creds = #"{"claudeAiOauth":{"accessToken":"test-claude-token"}}"#
        try Data(creds.utf8).write(to: tempDir.appendingPathComponent(".credentials.json"))

        let payload = #"""
        {
          "five_hour": { "utilization": 42.5, "resets_at": "2026-12-08T12:00:00Z" },
          "seven_day": { "utilization": 81.0, "resets_at": "2026-12-14T00:00:00Z" },
          "seven_day_sonnet": { "utilization": 15.0, "resets_at": "2026-12-14T00:00:00Z" },
          "seven_day_opus": { "utilization": 5.0, "resets_at": "2026-12-14T00:00:00Z" }
        }
        """#

        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let transport = FakeTransport { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-claude-token")
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
            return (Data(payload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }

        let fetcher = ClaudeUsageFetcher(
            transport: transport,
            keychainReader: { _, _ in .notFound },
            now: { fixedNow })
        let account = AIAccountConfig(provider: .claude, label: "Work", sourcePath: tempDir.path)
        let outcome = await fetcher.fetch(account: account)

        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.provider == .claude)
        #expect(snapshot.windows.count == 4)
        #expect(snapshot.windows[0].id == "five_hour")
        #expect(snapshot.windows[0].usedPercent == 42.5)
        #expect(snapshot.windows[1].id == "seven_day")
        #expect(snapshot.windows[1].usedPercent == 81.0)
        #expect(snapshot.windows[3].id == "seven_day_opus")
        #expect(snapshot.windows[3].usedPercent == 5.0)
        #expect(snapshot.highestUsedPercent == 81.0)
    }

    @Test("Claude handles 401 and 429 Retry-After")
    func claudeHandles401And429() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let account = AIAccountConfig(provider: .claude, label: "Default")

        let unauthorizedFetcher = ClaudeUsageFetcher(
            transport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 401)) },
            keychainReader: { _, _ in .token("token") },
            now: { fixedNow })
        let unauthOutcome = await unauthorizedFetcher.fetch(account: account)
        if case .needsSignIn = unauthOutcome {} else {
            Issue.record("Expected needsSignIn, got \(unauthOutcome)")
        }

        let rateLimitedFetcher = ClaudeUsageFetcher(
            transport: FakeTransport { req in
                (Data(), makeHTTPResponse(url: req.url!, statusCode: 429, headers: ["Retry-After": "120"]))
            },
            keychainReader: { _, _ in .token("token") },
            now: { fixedNow })
        let limitedOutcome = await rateLimitedFetcher.fetch(account: account)
        #expect(limitedOutcome == .rateLimited(retryAfter: fixedNow.addingTimeInterval(120)))

        let lockedFetcher = ClaudeUsageFetcher(
            transport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 200)) },
            keychainReader: { _, _ in .interactionRequired },
            now: { fixedNow })
        #expect(await lockedFetcher.fetch(account: account) == .needsKeychainAccess)
    }

    @Test("Claude custom config dir hashes into Keychain service name consistently with trailing slash")
    func claudeKeychainServiceName() {
        #expect(ClaudeUsageFetcher.keychainServiceName(forCustomPath: nil) == "Claude Code-credentials")
        let custom = ClaudeUsageFetcher.keychainServiceName(forCustomPath: "/tmp/custom-claude")
        let withSlash = ClaudeUsageFetcher.keychainServiceName(forCustomPath: "/tmp/custom-claude/")
        #expect(custom == withSlash)
        #expect(custom.hasPrefix("Claude Code-credentials-"))
        #expect(custom.count == "Claude Code-credentials-".count + 8)
    }

    // MARK: - Kiro

    @Test("Kiro reads SQLite credentials read-only and parses credits + overage")
    func kiroReadsSQLiteAndParsesUsage() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("data.sqlite3")
        try createKiroTestDB(
            at: dbURL,
            tokenJSON: #"{"access_token":"kiro-test-token"}"#,
            profileJSON: #"{"arn":"arn:aws:codewhisperer:eu-central-1:123456789012:profile/abc123"}"#)

        let payload = #"""
        {
          "usageBreakdownList": [
            {
              "resourceType": "CREDIT",
              "currentUsageWithPrecision": 550.0,
              "usageLimitWithPrecision": 500.0,
              "currentOveragesWithPrecision": 50.0,
              "overageCapWithPrecision": 200.0,
              "nextDateReset": 1798761600
            }
          ],
          "overageConfiguration": { "overageStatus": "ENABLED" }
        }
        """#

        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let transport = FakeTransport { request in
            #expect(request.url?.absoluteString == "https://q.eu-central-1.amazonaws.com/")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer kiro-test-token")
            #expect(request.value(forHTTPHeaderField: "X-Amz-Target") == "AmazonCodeWhispererService.GetUsageLimits")
            return (Data(payload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }

        let fetcher = KiroUsageFetcher(transport: transport, now: { fixedNow })
        let account = AIAccountConfig(provider: .kiro, label: "Default", sourcePath: tempDir.path)
        let outcome = await fetcher.fetch(account: account)

        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded Kiro snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows[0].id == "plan_credits")
        #expect(snapshot.windows[0].usedPercent == 100.0)
        #expect(snapshot.windows[0].detail == "500 / 500 credits")
        #expect(snapshot.windows[1].id == "overage_credits")
        #expect(snapshot.windows[1].usedPercent == 25.0)
        #expect(snapshot.windows[1].detail == "50 / 200 credits")
    }

    @Test("Kiro ARN validation fails closed on unknown region")
    func kiroRejectsUnsupportedRegion() {
        #expect(throws: KiroUsageFetcher.KiroIdentityError.invalidProfileARN) {
            _ = try KiroUsageFetcher.usageEndpoint(
                profileARN: "arn:aws:codewhisperer:ap-south-1:123456789012:profile/abc")
        }
    }

    // MARK: - Antigravity

    @Test("Antigravity parses local GetUserStatus into Gemini and Claude/GPT pools")
    func antigravityLocalLoopback() async throws {
        let payload = #"""
        {
          "userStatus": {
            "email": "dev@example.com",
            "userTier": { "name": "Google AI Pro" },
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                {
                  "label": "Gemini 3 Pro",
                  "modelOrAlias": { "model": "gemini-3-pro" },
                  "quotaInfo": { "remainingFraction": 0.25, "resetTime": "2026-12-09T00:00:00Z" }
                },
                {
                  "label": "Gemini 3 Flash",
                  "modelOrAlias": { "model": "gemini-3-flash" },
                  "quotaInfo": { "remainingFraction": 0.80, "resetTime": "2026-12-09T00:00:00Z" }
                },
                {
                  "label": "Claude Sonnet",
                  "modelOrAlias": { "model": "claude-sonnet" },
                  "quotaInfo": { "remainingFraction": 0.60, "resetTime": "2026-12-09T00:00:00Z" }
                }
              ]
            }
          }
        }
        """#

        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let loopbackTransport = FakeTransport { request in
            #expect(request.url?.absoluteString == "https://127.0.0.1:43123/exa.language_server_pb.LanguageServerService/GetUserStatus")
            #expect(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token") == "test-csrf")
            return (Data(payload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }
        let remoteTransport = FakeTransport { req in
            Issue.record("Remote transport should not be called when local loopback is used")
            return (Data(), makeHTTPResponse(url: req.url!, statusCode: 500))
        }

        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fetcher = AntigravityUsageFetcher(
            remoteTransport: remoteTransport,
            loopbackTransport: loopbackTransport,
            localEndpointDiscovery: { [AntigravityLocalEndpoint(port: 43123, csrfToken: "test-csrf")] },
            keychainReader: { _ in .notFound },
            homeDirectory: emptyHome,
            now: { fixedNow })

        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        let outcome = await fetcher.fetch(account: account)

        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded Antigravity snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.accountEmail == "dev@example.com")
        #expect(snapshot.planName == "Google AI Pro")
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows[0].id == "gemini")
        #expect(snapshot.windows[0].usedPercent == 75.0)
        #expect(snapshot.windows[1].id == "claude_gpt")
        #expect(snapshot.windows[1].usedPercent == 40.0)
    }

    @Test("Antigravity brackets raw IPv6 loopback host in GetUserStatus URL")
    func antigravityIPv6Loopback() async throws {
        let payload = #"""
        {
          "userStatus": {
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                {
                  "label": "Gemini 4",
                  "modelOrAlias": { "model": "gemini-4" },
                  "quotaInfo": { "remainingFraction": 0.50 }
                }
              ]
            }
          }
        }
        """#
        let loopbackTransport = FakeTransport { request in
            #expect(request.url?.absoluteString == "https://[::1]:43124/exa.language_server_pb.LanguageServerService/GetUserStatus")
            return (Data(payload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }
        let remoteTransport = FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 500)) }
        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fetcher = AntigravityUsageFetcher(
            remoteTransport: remoteTransport,
            loopbackTransport: loopbackTransport,
            localEndpointDiscovery: { [AntigravityLocalEndpoint(host: "::1", port: 43124, csrfToken: "tok")] },
            keychainReader: { _ in .notFound },
            homeDirectory: emptyHome)
        let outcome = await fetcher.fetch(account: AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true))
        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded IPv6 snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.windows[0].usedPercent == 50.0)
    }

    @Test("Antigravity decodes go-keyring-base64 Keychain payload and resolves project via loadCodeAssist")
    func antigravityKeychainAndLoadCodeAssist() async throws {
        let rawJSON = #"{"id_token_email":"dev@example.com","token":{"access_token":"agy-tok"}}"#
        let keyringPayload = Data(("go-keyring-base64:" + Data(rawJSON.utf8).base64EncodedString()).utf8)
        let parsed = AntigravityUsageFetcher.parseGoKeyringPayload(keyringPayload)
        #expect(parsed?.accessToken == "agy-tok")
        #expect(parsed?.email == "dev@example.com")

        let loadCodeAssistPayload = #"{"cloudaicompanionProject":"proj-123","paidTier":{"name":"Google AI Ultra"}}"#
        let summaryPayload = #"""
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                { "bucketId": "gemini-weekly", "window": "weekly", "resetTime": "2026-12-12T21:51:26Z", "remainingFraction": 0.70 },
                { "bucketId": "gemini-5h", "window": "5h", "resetTime": "2026-12-08T11:47:56Z", "remainingFraction": 0.93 }
              ]
            },
            {
              "displayName": "Claude and GPT models",
              "buckets": [
                { "bucketId": "3p-weekly", "window": "weekly", "resetTime": "2026-12-12T21:00:39Z", "remainingFraction": 0.0 },
                { "bucketId": "3p-5h", "window": "5h", "disabled": true, "remainingFraction": 1.0 }
              ]
            }
          ]
        }
        """#

        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let remoteTransport = FakeTransport { request in
            if request.url?.absoluteString.contains("loadCodeAssist") == true {
                return (Data(loadCodeAssistPayload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
            }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            #expect(body?["project"] as? String == "proj-123")
            #expect(request.url?.absoluteString.contains("retrieveUserQuotaSummary") == true)
            return (Data(summaryPayload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }
        let loopbackTransport = FakeTransport { req in
            Issue.record("Loopback should not be called when Keychain credentials succeed")
            return (Data(), makeHTTPResponse(url: req.url!, statusCode: 500))
        }

        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fetcher = AntigravityUsageFetcher(
            remoteTransport: remoteTransport,
            loopbackTransport: loopbackTransport,
            localEndpointDiscovery: { [] },
            keychainReader: { _ in .credentials(accessToken: "agy-tok", email: "dev@example.com") },
            homeDirectory: emptyHome,
            now: { fixedNow })

        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        let outcome = await fetcher.fetch(account: account)
        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded Antigravity snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.planName == "Google AI Ultra")
        #expect(snapshot.windows.count == 3)
        #expect(snapshot.windows[0].label == "Gemini · 5h")
        #expect(Int(snapshot.windows[0].usedPercent.rounded()) == 7)
        #expect(snapshot.windows[1].label == "Gemini · Weekly")
        #expect(Int(snapshot.windows[1].usedPercent.rounded()) == 30)
        #expect(snapshot.windows[2].label == "Claude & GPT · Weekly")
        #expect(Int(snapshot.windows[2].usedPercent.rounded()) == 100)
    }

    // MARK: - Settings & Text

    @Test("Settings clamp thresholds and keep critical >= warning")
    func settingsClamping() {
        let clamped = AIUsageSettings(
            refreshIntervalMinutes: 1,
            warningThresholdPercent: 90,
            criticalThresholdPercent: 70)
        #expect(clamped.refreshIntervalMinutes == 5)
        #expect(clamped.warningThresholdPercent == 90)
        #expect(clamped.criticalThresholdPercent == 90)
    }

    @Test("AIUsageText raises warning and critical messages and summarizes peak card")
    func textEvaluation() {
        let now = Date(timeIntervalSince1970: 1_796_700_000)
        let settings = AIUsageSettings(warningThresholdPercent: 80, criticalThresholdPercent: 95)
        let claude = AIAccountConfig(provider: .claude, label: "Work")
        let kiro = AIAccountConfig(provider: .kiro, label: "Default")

        let statuses = [
            AIAccountStatus(
                config: claude,
                state: .loaded,
                lastSnapshot: AIUsageSnapshot(
                    accountID: claude.id,
                    provider: .claude,
                    accountLabel: claude.label,
                    windows: [AIUsageWindow(id: "five_hour", label: "5h session", usedPercent: 96, resetsAt: now.addingTimeInterval(3720))],
                    fetchedAt: now)),
            AIAccountStatus(
                config: kiro,
                state: .loaded,
                lastSnapshot: AIUsageSnapshot(
                    accountID: kiro.id,
                    provider: .kiro,
                    accountLabel: kiro.label,
                    windows: [AIUsageWindow(id: "plan_credits", label: "Plan credits", usedPercent: 84)],
                    fetchedAt: now)),
        ]

        let card = AIUsageText.card(statuses: statuses, settings: settings, isRefreshing: false)
        #expect(card.tone == .red)
        #expect(card.value == "96 % max")
        #expect(card.detail == "Claude · 5h session")

        let messages = AIUsageText.messages(statuses: statuses, settings: settings, now: now)
        #expect(messages.count == 2)
        #expect(messages[0].tone == .red)
        #expect(messages[0].text == "Claude · Work (5h session) is at 96 %")
        #expect(messages[0].detail == "Resets in 1h 2m")
        #expect(messages[1].tone == .yellow)
        #expect(messages[1].text == "Kiro (Plan credits) is at 84 %")
    }

    // MARK: - Helpers

    private func createKiroTestDB(at url: URL, tokenJSON: String, profileJSON: String) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE auth_kv (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE state (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO auth_kv (key, value) VALUES ('kirocli:odic:token', '\(tokenJSON)');
        INSERT INTO state (key, value) VALUES ('api.codewhisperer.profile', '\(profileJSON)');
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
}
