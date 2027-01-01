import CCloudLoginsSQLite
import Foundation
import Synchronization
import Testing
@testable import AIUsage

private final class AntigravityCallLog: Sendable {
    struct State: Sendable {
        var authHeaders: [String] = []
        var keychainCalls: [Bool] = []
        var loopbackDiscoveryCount = 0
        var loopbackRequestCount = 0
    }

    let state = Mutex(State())
}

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
        #expect(snapshot.windows[0].resetsAt != nil)
        #expect(snapshot.windows[1].id == "seven_day")
        #expect(snapshot.windows[1].usedPercent == 81.0)
        #expect(snapshot.windows[1].resetsAt != nil)
        #expect(snapshot.windows[3].id == "seven_day_opus")
        #expect(snapshot.windows[3].usedPercent == 5.0)
        #expect(snapshot.highestUsedPercent == 81.0)
    }

    @Test("Claude handles 401 and 429 Retry-After")
    func claudeHandles401And429() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_796_700_000)
        let emptyHome = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let account = AIAccountConfig(provider: .claude, label: "Default")

        let unauthorizedFetcher = ClaudeUsageFetcher(
            transport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 401)) },
            keychainReader: { _, _ in .token("token") },
            homeDirectory: emptyHome,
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
            homeDirectory: emptyHome,
            now: { fixedNow })
        let limitedOutcome = await rateLimitedFetcher.fetch(account: account)
        #expect(limitedOutcome == .rateLimited(retryAfter: fixedNow.addingTimeInterval(120)))

        let lockedFetcher = ClaudeUsageFetcher(
            transport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 200)) },
            keychainReader: { _, _ in .interactionRequired },
            homeDirectory: emptyHome,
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
        #expect(snapshot.windows[0].resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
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

    @Test("Kiro reports database error on corrupt SQLite file instead of notConfigured")
    func kiroReportsCorruptDatabase() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try Data("not a sqlite database".utf8).write(to: tempDir.appendingPathComponent("data.sqlite3"))
        let fetcher = KiroUsageFetcher(transport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 200)) })
        let outcome = await fetcher.fetch(account: AIAccountConfig(provider: .kiro, label: "Default", sourcePath: tempDir.path))
        if case .error = outcome {} else {
            Issue.record("Expected .error for corrupt SQLite file, got \(outcome)")
        }
    }

    @Test("Kiro rejects invalid credit bounds")
    func kiroRejectsInvalidCreditBounds() {
        let invalid = Data(
            #"{"usageBreakdownList":[{"resourceType":"CREDIT","currentUsageWithPrecision":10,"usageLimitWithPrecision":100,"currentOveragesWithPrecision":20}]}"#
                .utf8)
        #expect(throws: Error.self) {
            _ = try KiroUsageFetcher.parseUsageWindows(from: invalid)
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
        #expect(snapshot.windows[0].resetsAt != nil)
        #expect(snapshot.windows[1].id == "claude_gpt")
        #expect(snapshot.windows[1].usedPercent == 40.0)
        #expect(snapshot.windows[1].resetsAt != nil)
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

    @Test("Antigravity falls back to Keychain when default oauth_creds.json token is rejected")
    func antigravityFallsBackFromRejectedFileToKeychain() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "stale-file-token", email: "stale@example.com")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let log = AntigravityCallLog()
        let fetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: log,
            keychain: .credentials(accessToken: "valid-keychain-token", email: "dev@example.com"),
            remote: { request in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-file-token" {
                    return (Data(), makeHTTPResponse(url: request.url!, statusCode: 401))
                }
                return Self.makeAntigravityRemoteSuccess(for: request)
            })

        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        let outcome = await fetcher.fetch(account: account)

        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded snapshot from Keychain fallback, got \(outcome)")
            return
        }
        #expect(snapshot.accountEmail == "dev@example.com")
        #expect(snapshot.planName == "Google AI Pro")
        #expect(snapshot.windows.count == 1)
        #expect(Int(snapshot.windows[0].usedPercent.rounded()) == 20)

        let recorded = log.state.withLock { $0 }
        #expect(recorded.keychainCalls == [false])
        #expect(recorded.loopbackDiscoveryCount == 0)
        #expect(recorded.loopbackRequestCount == 0)
        #expect(recorded.authHeaders.first == "Bearer stale-file-token")
        #expect(recorded.authHeaders.contains("Bearer valid-keychain-token"))
    }

    @Test("Antigravity reports needsSignIn when default oauth_creds.json and Keychain tokens are rejected")
    func antigravityReportsNeedsSignInWhenAllSourcesFail() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "stale-file-token")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)

        let logBoth = AntigravityCallLog()
        let bothRejected = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logBoth,
            keychain: .credentials(accessToken: "stale-keychain-token", email: nil),
            remote: { request in
                let status = request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-file-token" ? 403 : 401
                return (Data(), makeHTTPResponse(url: request.url!, statusCode: status))
            })

        #expect(await bothRejected.fetch(account: account) == .needsSignIn("Sign in to Antigravity again."))
        let bothRecorded = logBoth.state.withLock { $0 }
        #expect(bothRecorded.authHeaders == ["Bearer stale-file-token", "Bearer stale-keychain-token"])
        #expect(bothRecorded.keychainCalls == [false])
        #expect(bothRecorded.loopbackDiscoveryCount == 1)

        // Rejected on fetchAvailableModels + no Keychain + failing loopback must still report .needsSignIn, not .notConfigured.
        let logFailingLoopback = AntigravityCallLog()
        let failingLoopback = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logFailingLoopback,
            endpoints: [AntigravityLocalEndpoint(port: 43129, csrfToken: "tok")],
            remote: { request in
                let urlStr = request.url?.absoluteString ?? ""
                if urlStr.contains("loadCodeAssist") {
                    return (Data(#"{"cloudaicompanionProject":"proj-1"}"#.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
                }
                if urlStr.contains("retrieveUserQuotaSummary") {
                    return (Data(), makeHTTPResponse(url: request.url!, statusCode: 503))
                }
                return (Data(), makeHTTPResponse(url: request.url!, statusCode: 403))
            })

        #expect(await failingLoopback.fetch(account: account) == .needsSignIn("Sign in to Antigravity again."))
        let failingRecorded = logFailingLoopback.state.withLock { $0 }
        #expect(failingRecorded.keychainCalls == [false])
        #expect(failingRecorded.loopbackDiscoveryCount == 1)
        #expect(failingRecorded.loopbackRequestCount == 1)

        // Keychain-only (no oauth_creds.json) rejected + failing loopback must also report .needsSignIn.
        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let logKeychainOnly = AntigravityCallLog()
        let keychainOnly = makeAntigravityFetcher(
            homeDirectory: emptyHome,
            log: logKeychainOnly,
            keychain: .credentials(accessToken: "stale-keychain-token", email: nil),
            endpoints: [AntigravityLocalEndpoint(port: 43130, csrfToken: "tok")],
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 401)) })

        #expect(await keychainOnly.fetch(account: account) == .needsSignIn("Sign in to Antigravity again."))
        let keychainOnlyRecorded = logKeychainOnly.state.withLock { $0 }
        #expect(keychainOnlyRecorded.authHeaders == ["Bearer stale-keychain-token"])
        #expect(keychainOnlyRecorded.keychainCalls == [false])
        #expect(keychainOnlyRecorded.loopbackDiscoveryCount == 1)
        #expect(keychainOnlyRecorded.loopbackRequestCount == 1)
    }

    @Test("Antigravity surfaces needsKeychainAccess when default oauth_creds.json is rejected and Keychain needs approval")
    func antigravitySurfacesNeedsKeychainAccessAfterRejectedFile() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "stale-file-token")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let log = AntigravityCallLog()
        let fetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: log,
            keychain: .interactionRequired,
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 401)) })

        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        #expect(await fetcher.fetch(account: account) == .needsKeychainAccess)
        #expect(await fetcher.fetch(account: account, allowKeychainInteraction: true) == .needsKeychainAccess)

        let recorded = log.state.withLock { $0 }
        #expect(recorded.authHeaders == ["Bearer stale-file-token", "Bearer stale-file-token"])
        #expect(recorded.keychainCalls == [false, true])
        #expect(recorded.loopbackDiscoveryCount == 0)
    }

    @Test("Antigravity falls back to local loopback when remote tokens are rejected")
    func antigravityFallsBackToLoopbackAfterAuthFailure() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "stale-file-token")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)

        let logFile = AntigravityCallLog()
        let fileToLoopback = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logFile,
            endpoints: [AntigravityLocalEndpoint(port: 43125, csrfToken: "loop-csrf")],
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 401)) },
            loopback: { request in Self.makeAntigravityLoopbackSuccess(for: request) })

        guard case .loaded(let fileSnapshot) = await fileToLoopback.fetch(account: account) else {
            Issue.record("Expected loaded snapshot from loopback fallback after rejected file")
            return
        }
        #expect(fileSnapshot.accountEmail == "loopback@example.com")
        #expect(Int(fileSnapshot.windows[0].usedPercent.rounded()) == 60)
        #expect(logFile.state.withLock { $0.authHeaders } == ["Bearer stale-file-token"])
        #expect(logFile.state.withLock { $0.keychainCalls } == [false])
        #expect(logFile.state.withLock { $0.loopbackDiscoveryCount } == 1)

        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let logKeychain = AntigravityCallLog()
        let keychainToLoopback = makeAntigravityFetcher(
            homeDirectory: emptyHome,
            log: logKeychain,
            keychain: .credentials(accessToken: "stale-keychain-token", email: nil),
            endpoints: [AntigravityLocalEndpoint(port: 43126, csrfToken: "loop-csrf")],
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 401)) },
            loopback: { request in Self.makeAntigravityLoopbackSuccess(for: request) })

        guard case .loaded(let keychainSnapshot) = await keychainToLoopback.fetch(account: account) else {
            Issue.record("Expected loaded snapshot from loopback fallback after rejected Keychain")
            return
        }
        #expect(keychainSnapshot.accountEmail == "loopback@example.com")
        #expect(logKeychain.state.withLock { $0.authHeaders } == ["Bearer stale-keychain-token"])
        #expect(logKeychain.state.withLock { $0.loopbackDiscoveryCount } == 1)
    }

    @Test("Antigravity uses valid default oauth_creds.json without touching Keychain or loopback")
    func antigravityValidFileSkipsKeychainAndLoopback() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "valid-file-token", email: "file@example.com")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let log = AntigravityCallLog()
        let fetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: log,
            remote: { request in Self.makeAntigravityRemoteSuccess(for: request) })

        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        guard case .loaded(let snapshot) = await fetcher.fetch(account: account) else {
            Issue.record("Expected loaded snapshot from oauth_creds.json")
            return
        }
        #expect(snapshot.accountEmail == "file@example.com")
        let recorded = log.state.withLock { $0 }
        #expect(recorded.keychainCalls.isEmpty)
        #expect(recorded.loopbackDiscoveryCount == 0)
        #expect(recorded.loopbackRequestCount == 0)
    }

    @Test("Antigravity does not fall back on non-auth errors or explicit custom sourcePath")
    func antigravityNoFallbackOnTransientErrorOrCustomPath() async throws {
        let tempHome = try makeTempHomeWithAntigravityCreds(accessToken: "file-token")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let logTransient = AntigravityCallLog()
        let transientFetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logTransient,
            keychain: .credentials(accessToken: "valid-keychain-token", email: nil),
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 500)) })

        let defaultAccount = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)
        #expect(await transientFetcher.fetch(account: defaultAccount) == .error("Antigravity API returned HTTP 500."))
        #expect(logTransient.state.withLock { $0.keychainCalls.isEmpty })
        #expect(logTransient.state.withLock { $0.loopbackDiscoveryCount == 0 })

        let logKeychainTransient = AntigravityCallLog()
        let keychainTransientFetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logKeychainTransient,
            keychain: .credentials(accessToken: "valid-keychain-token", email: nil),
            endpoints: [AntigravityLocalEndpoint(port: 43127, csrfToken: "loop-csrf")],
            remote: { request in
                let status = request.value(forHTTPHeaderField: "Authorization") == "Bearer file-token" ? 401 : 500
                return (Data(), makeHTTPResponse(url: request.url!, statusCode: status))
            },
            loopback: { request in Self.makeAntigravityLoopbackSuccess(for: request) })

        #expect(await keychainTransientFetcher.fetch(account: defaultAccount) == .error("Antigravity API returned HTTP 500."))
        let keychainTransientRecorded = logKeychainTransient.state.withLock { $0 }
        #expect(keychainTransientRecorded.keychainCalls == [false])
        #expect(keychainTransientRecorded.loopbackDiscoveryCount == 0)

        let customFile = tempHome.appendingPathComponent("custom-oauth.json")
        try Data(#"{"access_token":"custom-stale-token"}"#.utf8).write(to: customFile)
        let logCustom = AntigravityCallLog()
        let customFetcher = makeAntigravityFetcher(
            homeDirectory: tempHome,
            log: logCustom,
            keychain: .credentials(accessToken: "valid-keychain-token", email: nil),
            remote: { request in (Data(), makeHTTPResponse(url: request.url!, statusCode: 401)) })

        let customAccount = AIAccountConfig(
            provider: .antigravity,
            label: "Custom",
            isAutoDiscovered: false,
            sourcePath: customFile.path)
        #expect(await customFetcher.fetch(account: customAccount) == .needsSignIn("Sign in to Antigravity again."))
        let customRecorded = logCustom.state.withLock { $0 }
        #expect(customRecorded.authHeaders == ["Bearer custom-stale-token"])
        #expect(customRecorded.keychainCalls.isEmpty)
        #expect(customRecorded.loopbackDiscoveryCount == 0)
    }

    @Test("Antigravity reports notConfigured when no credential source is available")
    func antigravityReportsNotConfiguredWhenNoSourceExists() async {
        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let account = AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true)

        let logEmpty = AntigravityCallLog()
        let noSources = makeAntigravityFetcher(
            homeDirectory: emptyHome,
            log: logEmpty,
            remote: { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 500)) })
        #expect(await noSources.fetch(account: account) == .notConfigured)
        #expect(logEmpty.state.withLock { $0.authHeaders.isEmpty })
        #expect(logEmpty.state.withLock { $0.loopbackDiscoveryCount } == 1)

        let logFailingLoopback = AntigravityCallLog()
        let failingLoopback = makeAntigravityFetcher(
            homeDirectory: emptyHome,
            log: logFailingLoopback,
            endpoints: [AntigravityLocalEndpoint(port: 43131, csrfToken: "tok")],
            remote: { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 500)) })
        #expect(await failingLoopback.fetch(account: account) == .notConfigured)
        #expect(logFailingLoopback.state.withLock { $0.loopbackRequestCount } == 1)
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

    @Test("AIUsageSafeIO rejects relative paths, control chars, and oversized files")
    func safeIOValidation() throws {
        #expect(AIUsageSafeIO.normalizedAbsolutePath("relative/path") == nil)
        #expect(AIUsageSafeIO.normalizedAbsolutePath("/tmp/bad\npath") == nil)
        #expect(AIUsageSafeIO.normalizedAbsolutePath("/tmp/ok/") == "/tmp/ok")
        #expect(AIUsageSettings.isValidSourcePath("/tmp/ok") == true)
        #expect(AIUsageSettings.isValidSourcePath("relative") == false)

        #expect(AIUsageSafeIO.sanitizeHeaderToken("valid-token") == "valid-token")
        #expect(AIUsageSafeIO.sanitizeHeaderToken("bad\r\ntoken") == nil)
        #expect(AIUsageSafeIO.sanitizeHeaderToken("   ") == nil)

        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(repeating: 0x41, count: 64).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }
        #expect(AIUsageSafeIO.readRegularFile(at: tempFile, maxBytes: 128)?.count == 64)
        #expect(AIUsageSafeIO.readRegularFile(at: tempFile, maxBytes: 32) == nil)
    }

    @Test("Claude stays off until the user turns it on, on a fresh install and in a backfill")
    func claudeIsOffByDefault() {
        let suiteName = "AIUsageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AIUsageSettingsStore()

        let fresh = store.load(from: defaults)
        store.save(AIUsageSettings(accounts: []), to: defaults)
        let backfilled = store.load(from: defaults)

        for settings in [fresh, backfilled] {
            #expect(settings.accounts.map(\.provider) == AIProvider.allCases)
            let enabled = settings.accounts.filter(\.isEnabled).map(\.provider)
            #expect(enabled == [.kiro, .antigravity])
        }

        var turnedOn = fresh
        turnedOn.accounts = turnedOn.accounts.map { account in
            var account = account
            account.isEnabled = true
            return account
        }
        store.save(turnedOn, to: defaults)
        let kept = store.load(from: defaults).accounts.filter(\.isEnabled).map(\.provider)
        #expect(kept == AIProvider.allCases)
    }

    @Test("AIUsageSettingsStore round-trips and backfills missing default providers")
    func settingsStoreRoundTripAndBackfill() {
        let suiteName = "AIUsageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AIUsageSettingsStore()
        let onlyClaude = AIAccountConfig(
            id: AIAccountConfig.deterministicDefaultID(for: .claude),
            provider: .claude,
            label: "Default",
            isEnabled: false,
            isAutoDiscovered: true)
        store.save(AIUsageSettings(refreshIntervalMinutes: 15, warningThresholdPercent: 75, criticalThresholdPercent: 90, accounts: [onlyClaude]), to: defaults)

        let loaded = store.load(from: defaults)
        #expect(loaded.refreshIntervalMinutes == 15)
        #expect(loaded.warningThresholdPercent == 75)
        #expect(loaded.criticalThresholdPercent == 90)
        #expect(loaded.accounts.count == AIProvider.allCases.count)
        #expect(loaded.accounts.first(where: { $0.provider == .claude })?.isEnabled == false)
    }

    @Test("Antigravity falls back to fetchAvailableModels when retrieveUserQuotaSummary fails")
    func antigravityRemoteFallbackToModels() async throws {
        let modelsPayload = #"""
        {
          "models": {
            "gemini-4-pro": { "displayName": "Gemini 4 Pro", "quotaInfo": { "remainingFraction": 0.40 } },
            "claude-sonnet": { "displayName": "Claude Sonnet", "quotaInfo": { "remainingFraction": 0.80 } }
          }
        }
        """#
        let remoteTransport = FakeTransport { request in
            let urlStr = request.url?.absoluteString ?? ""
            if urlStr.contains("loadCodeAssist") {
                return (Data(#"{"cloudaicompanionProject":"proj-1"}"#.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
            }
            if urlStr.contains("retrieveUserQuotaSummary") {
                return (Data(), makeHTTPResponse(url: request.url!, statusCode: 503))
            }
            return (Data(modelsPayload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
        }
        let emptyHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fetcher = AntigravityUsageFetcher(
            remoteTransport: remoteTransport,
            loopbackTransport: FakeTransport { req in (Data(), makeHTTPResponse(url: req.url!, statusCode: 500)) },
            localEndpointDiscovery: { [] },
            keychainReader: { _ in .credentials(accessToken: "tok", email: nil) },
            homeDirectory: emptyHome)

        let outcome = await fetcher.fetch(account: AIAccountConfig(provider: .antigravity, label: "Default", isAutoDiscovered: true))
        guard case .loaded(let snapshot) = outcome else {
            Issue.record("Expected loaded fallback snapshot, got \(outcome)")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(Int(snapshot.windows[0].usedPercent.rounded()) == 60)
        #expect(Int(snapshot.windows[1].usedPercent.rounded()) == 20)
    }

    @Test("AIUsageText.displayTitle deduplicates default and provider-name labels")
    func displayTitleDeduplication() {
        #expect(AIUsageText.displayTitle(for: AIAccountConfig(provider: .claude, label: "Default")) == "Claude")
        #expect(AIUsageText.displayTitle(for: AIAccountConfig(provider: .claude, label: "Claude")) == "Claude")
        #expect(AIUsageText.displayTitle(for: AIAccountConfig(provider: .antigravity, label: "Gemini")) == "Gemini (Antigravity)")
        #expect(AIUsageText.displayTitle(for: AIAccountConfig(provider: .antigravity, label: "Gemini (Antigravity)")) == "Gemini (Antigravity)")
        #expect(AIUsageText.displayTitle(for: AIAccountConfig(provider: .kiro, label: "Work")) == "Kiro · Work")
    }

    @Test("Kiro accepts null profile state and routes to default us-east-1")
    func kiroAllowsNullProfile() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("data.sqlite3")
        try createKiroTestDB(at: dbURL, tokenJSON: #"{"access_token":"tok"}"#, profileJSON: "null")
        let identity = try KiroUsageFetcher.readIdentity(databaseURL: dbURL)
        #expect(identity.profileARN == nil)
        #expect(try KiroUsageFetcher.usageEndpoint(profileARN: identity.profileARN).host == "codewhisperer.us-east-1.amazonaws.com")
    }

    @Test("AIUsageText.retryCountdown and rounded tone thresholds")
    func retryCountdownAndRoundedTone() {
        let now = Date(timeIntervalSince1970: 1_796_700_000)
        #expect(AIUsageText.retryCountdown(until: now.addingTimeInterval(90), now: now) == "Retry in 2m")
        #expect(AIUsageText.retryCountdown(until: now.addingTimeInterval(-1), now: now) == "Retrying soon")

        let settings = AIUsageSettings(warningThresholdPercent: 80, criticalThresholdPercent: 95)
        #expect(settings.tone(for: 79.4) == .green)
        #expect(settings.tone(for: 79.6) == .yellow)
        #expect(settings.tone(for: 94.6) == .red)
        #expect(settings.tone(for: .nan) == .notKnown)
    }

    @Test("parseProcArgs2CSRFToken isolates argv and envp even with invalid UTF-8")
    func parseProcArgs2CSRFTokenIsolation() {
        func makeBuffer(argc: Int32, argv: [[UInt8]], envp: [[UInt8]]) -> [UInt8] {
            var buf: [UInt8] = []
            var count = argc
            withUnsafeBytes(of: &count) { buf.append(contentsOf: $0) }
            buf.append(contentsOf: "/usr/local/bin/agy".utf8)
            buf.append(contentsOf: [0, 0])
            for arg in argv { buf.append(contentsOf: arg); buf.append(0) }
            for env in envp { buf.append(contentsOf: env); buf.append(0) }
            return buf
        }

        // Invalid UTF-8 in argv[1] must not shift envp[0] into argv.
        let envTokenBuf = makeBuffer(
            argc: 3,
            argv: [Array("agy".utf8), [0xFF, 0xFE], Array("--csrf_token".utf8)],
            envp: [Array("ANTIGRAVITY_SERVER_CSRF_TOKEN=env-secret".utf8)])
        #expect(AntigravityUsageFetcher.parseProcArgs2CSRFToken(envTokenBuf) == "env-secret")

        // Empty --csrf_token at end of argv must not leak unrelated envp[0].
        let emptyFlagBuf = makeBuffer(
            argc: 3,
            argv: [Array("agy".utf8), Array("--csrf_token".utf8), []],
            envp: [Array("UNRELATED=value".utf8)])
        #expect(AntigravityUsageFetcher.parseProcArgs2CSRFToken(emptyFlagBuf) == nil)

        let argSpaceBuf = makeBuffer(
            argc: 3,
            argv: [Array("agy".utf8), Array("--csrf_token".utf8), Array("arg-secret".utf8)],
            envp: [])
        #expect(AntigravityUsageFetcher.parseProcArgs2CSRFToken(argSpaceBuf) == "arg-secret")

        let argEqualsBuf = makeBuffer(
            argc: 2,
            argv: [Array("agy".utf8), Array("--csrf_token=eq-secret".utf8)],
            envp: [])
        #expect(AntigravityUsageFetcher.parseProcArgs2CSRFToken(argEqualsBuf) == "eq-secret")
    }

    @Test("Antigravity breaks equal-fraction quota ties deterministically by earliest resetTime")
    func antigravityTieBreaking() throws {
        let earlier = Date(timeIntervalSince1970: 1_796_710_000)
        let later = Date(timeIntervalSince1970: 1_796_720_000)
        let models = [
            AntigravityUsageFetcher.ModelQuota(label: "Gemini A", modelID: "gemini-a", remainingFraction: 0.5, resetTime: nil),
            AntigravityUsageFetcher.ModelQuota(label: "Gemini B", modelID: "gemini-b", remainingFraction: 0.5, resetTime: later),
            AntigravityUsageFetcher.ModelQuota(label: "Gemini C", modelID: "gemini-c", remainingFraction: 0.5, resetTime: earlier),
        ]
        let windows = AntigravityUsageFetcher.groupIntoWindows(models)
        #expect(windows.count == 1)
        #expect(windows[0].resetsAt == earlier)
    }

    @Test("Claude parseRetryAfter parses HTTP-date and caps both formats at 24 hours")
    func claudeRetryAfterParsingAndCap() {
        let now = Date(timeIntervalSince1970: 1_796_700_000) // 2026-12-08T03:20:00Z
        let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!

        let hugeSeconds = makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "9999999"])
        #expect(ClaudeUsageFetcher.parseRetryAfter(response: hugeSeconds, now: now) == now.addingTimeInterval(86_400))

        let httpDate = makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "Tue, 08 Dec 2026 04:20:00 GMT"])
        #expect(ClaudeUsageFetcher.parseRetryAfter(response: httpDate, now: now) == now.addingTimeInterval(3600))

        let farFutureDate = makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "Wed, 16 Dec 2026 03:20:00 GMT"])
        #expect(ClaudeUsageFetcher.parseRetryAfter(response: farFutureDate, now: now) == now.addingTimeInterval(86_400))
    }

    @Test("AIUsageText.card renders non-loaded status states in priority order")
    func cardNonLoadedStates() {
        let settings = AIUsageSettings()
        let disabled = AIAccountConfig(provider: .claude, label: "Default", isEnabled: false)
        let enabled = AIAccountConfig(provider: .claude, label: "Default", isEnabled: true)

        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: disabled)], settings: settings, isRefreshing: false).value == "Off")
        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: enabled, state: .loading)], settings: settings, isRefreshing: false).value == "Checking…")
        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: enabled, state: .needsKeychainAccess)], settings: settings, isRefreshing: false).value == "Unlock")
        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: enabled, state: .needsSignIn("Sign in"))], settings: settings, isRefreshing: false).value == "Sign in")
        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: enabled, state: .notConfigured)], settings: settings, isRefreshing: false).value == "Not set up")
        #expect(AIUsageText.card(statuses: [AIAccountStatus(config: enabled, state: .error("Failed"))], settings: settings, isRefreshing: false).value == "Unavailable")
    }

    // MARK: - Helpers

    private func makeAntigravityFetcher(
        homeDirectory: URL,
        log: AntigravityCallLog,
        keychain: AntigravityKeychainLookup = .notFound,
        endpoints: [AntigravityLocalEndpoint] = [],
        remote: @escaping @Sendable (URLRequest) -> (Data, HTTPURLResponse),
        loopback: @escaping @Sendable (URLRequest) -> (Data, HTTPURLResponse) = { req in
            (Data(), makeHTTPResponse(url: req.url!, statusCode: 500))
        }
    ) -> AntigravityUsageFetcher {
        AntigravityUsageFetcher(
            remoteTransport: FakeTransport { request in
                log.state.withLock { $0.authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "") }
                return remote(request)
            },
            loopbackTransport: FakeTransport { request in
                log.state.withLock { $0.loopbackRequestCount += 1 }
                return loopback(request)
            },
            localEndpointDiscovery: {
                log.state.withLock { $0.loopbackDiscoveryCount += 1 }
                return endpoints
            },
            keychainReader: { allowInteraction in
                log.state.withLock { $0.keychainCalls.append(allowInteraction) }
                return keychain
            },
            homeDirectory: homeDirectory)
    }

    private func makeTempHomeWithAntigravityCreds(accessToken: String, email: String? = nil) throws -> URL {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let credsDir = tempHome
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: credsDir, withIntermediateDirectories: true)
        var payload: [String: String] = ["access_token": accessToken]
        if let email { payload["email"] = email }
        try JSONSerialization.data(withJSONObject: payload).write(to: credsDir.appendingPathComponent("oauth_creds.json"))
        return tempHome
    }

    private static func makeAntigravityRemoteSuccess(for request: URLRequest) -> (Data, HTTPURLResponse) {
        if request.url?.absoluteString.contains("loadCodeAssist") == true {
            return (Data(#"{"cloudaicompanionProject":"proj-1","paidTier":{"name":"Google AI Pro"}}"#.utf8),
                    makeHTTPResponse(url: request.url!, statusCode: 200))
        }
        let summary = #"{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.80}]}]}"#
        return (Data(summary.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
    }

    private static func makeAntigravityLoopbackSuccess(for request: URLRequest) -> (Data, HTTPURLResponse) {
        let payload = #"{"userStatus":{"email":"loopback@example.com","cascadeModelConfigData":{"clientModelConfigs":[{"label":"Gemini 4","modelOrAlias":{"model":"gemini-4"},"quotaInfo":{"remainingFraction":0.40}}]}}}"#
        return (Data(payload.utf8), makeHTTPResponse(url: request.url!, statusCode: 200))
    }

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
