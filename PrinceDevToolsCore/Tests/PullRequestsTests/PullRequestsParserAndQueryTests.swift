import Foundation
import os
import PullRequests
import Testing

@Suite("PullRequests query builder & parser")
struct PullRequestsParserAndQueryTests {
    @Test("Query builder includes only enabled aliases and archived:false")
    func queryBuilderEnabledAliases() {
        let allEnabled = PullRequestsSettings(
            includeAuthored: true,
            includeReviewRequested: true,
            includeAssigned: true)
        let fullQuery = PullRequestsQueryBuilder.buildQuery(settings: allEnabled)
        #expect(fullQuery != nil)
        #expect(fullQuery?.contains("authored: search(query: \"is:pr is:open archived:false author:@me sort:updated-desc\"") == true)
        #expect(fullQuery?.contains("reviewRequested: search(query: \"is:pr is:open archived:false review-requested:@me sort:updated-desc\"") == true)
        #expect(fullQuery?.contains("assigned: search(query: \"is:pr is:open archived:false assignee:@me sort:updated-desc\"") == true)
        #expect(fullQuery?.contains("pageInfo { hasNextPage }") == true)

        let onlyReview = PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: true,
            includeAssigned: false)
        let partialQuery = PullRequestsQueryBuilder.buildQuery(settings: onlyReview)
        #expect(partialQuery != nil)
        #expect(partialQuery?.contains("authored:") == false)
        #expect(partialQuery?.contains("reviewRequested:") == true)
        #expect(partialQuery?.contains("assigned:") == false)

        let noneEnabled = PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: false,
            includeAssigned: false)
        #expect(PullRequestsQueryBuilder.buildQuery(settings: noneEnabled) == nil)
    }

    @Test("Parser deduplicates PRs across aliases, handles null/union nodes and all CI states")
    func parserDeduplicatesAndMapsFields() {
        let json = """
        {
          "data": {
            "authored": {
              "pageInfo": { "hasNextPage": false },
              "nodes": [
                null,
                { "title": "Not a PR union node" },
                {
                  "id": "PR_1",
                  "number": 42,
                  "title": "Fix build",
                  "url": "https://github.com/acme/app/pull/42",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T08:00:00Z",
                  "reviewDecision": "CHANGES_REQUESTED",
                  "mergeable": "CONFLICTING",
                  "repository": { "nameWithOwner": "acme/app" },
                  "author": { "login": "alice" },
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "FAILURE" } } }] }
                },
                {
                  "id": "PR_2",
                  "number": 43,
                  "title": "Error state check",
                  "url": "https://github.com/acme/app/pull/43",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T07:00:00Z",
                  "reviewDecision": "APPROVED",
                  "mergeable": "MERGEABLE",
                  "repository": { "nameWithOwner": "acme/app" },
                  "author": null,
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "ERROR" } } }] }
                }
              ]
            },
            "reviewRequested": {
              "pageInfo": { "hasNextPage": true },
              "nodes": [
                {
                  "id": "PR_3",
                  "number": 9,
                  "title": "Pending check",
                  "url": "https://github.com/acme/lib/pull/9",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T06:00:00Z",
                  "reviewDecision": "REVIEW_REQUIRED",
                  "mergeable": "UNKNOWN",
                  "repository": { "nameWithOwner": "acme/lib" },
                  "author": { "login": "bob" },
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "EXPECTED" } } }] }
                },
                {
                  "id": "",
                  "number": 10,
                  "title": "Fallback URL id",
                  "url": "https://github.com/acme/lib/pull/10",
                  "isDraft": true,
                  "updatedAt": "2026-12-17T05:00:00Z",
                  "reviewDecision": null,
                  "mergeable": "MERGEABLE",
                  "repository": { "nameWithOwner": "acme/lib" },
                  "author": { "login": "carol" },
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "SUCCESS" } } }] }
                }
              ]
            },
            "assigned": {
              "pageInfo": { "hasNextPage": false },
              "nodes": [
                {
                  "id": "PR_1",
                  "number": 42,
                  "title": "Fix build",
                  "url": "https://github.com/acme/app/pull/42",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T08:00:00Z",
                  "reviewDecision": "CHANGES_REQUESTED",
                  "mergeable": "CONFLICTING",
                  "repository": { "nameWithOwner": "acme/app" },
                  "author": { "login": "alice" },
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": { "state": "FAILURE" } } }] }
                },
                {
                  "id": "PR_4",
                  "number": 11,
                  "title": "No checks",
                  "url": "https://github.com/acme/lib/pull/11",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T04:00:00Z",
                  "reviewDecision": null,
                  "mergeable": "MERGEABLE",
                  "repository": { "nameWithOwner": "acme/lib" },
                  "author": { "login": "dave" },
                  "commits": { "nodes": [{ "commit": { "statusCheckRollup": null } }] }
                }
              ]
            }
          }
        }
        """

        let result = GHCommandResult(exitCode: 0, stdout: json, stderr: "")
        let outcome = PullRequestsParser.parse(result: result, settings: PullRequestsSettings(), now: Date(timeIntervalSince1970: 1_700_000_000))

        guard case .success(let scan) = outcome else {
            Issue.record("Expected success, got \(outcome)")
            return
        }

        #expect(scan.isTruncated == true)
        #expect(scan.partialWarning == nil)
        #expect(scan.pullRequests.count == 5)

        let pr1 = scan.pullRequests.first { $0.id == "PR_1" }
        #expect(pr1?.roles == [.authored, .assigned])
        #expect(pr1?.ciState == .failure)
        #expect(pr1?.reviewDecision == .changesRequested)
        #expect(pr1?.mergeable == .conflicting)

        let pr2 = scan.pullRequests.first { $0.id == "PR_2" }
        #expect(pr2?.author == nil)
        #expect(pr2?.ciState == .failure)
        #expect(pr2?.reviewDecision == .approved)

        let pr3 = scan.pullRequests.first { $0.id == "PR_3" }
        #expect(pr3?.ciState == .pending)
        #expect(pr3?.reviewDecision == .reviewRequired)
        #expect(pr3?.mergeable == .unknown)

        let pr10 = scan.pullRequests.first { $0.number == 10 }
        #expect(pr10?.id == "https://github.com/acme/lib/pull/10")
        #expect(pr10?.isDraft == true)
        #expect(pr10?.ciState == .success)

        let pr4 = scan.pullRequests.first { $0.id == "PR_4" }
        #expect(pr4?.ciState == PullRequestCIState.none)
    }

    @Test("Partial GraphQL response keeps usable data with warning, while all-null aliases fail")
    func partialGraphQLResponses() {
        let partialJSON = """
        {
          "data": {
            "authored": {
              "pageInfo": { "hasNextPage": false },
              "nodes": [
                {
                  "id": "PR_1",
                  "number": 1,
                  "title": "Visible PR",
                  "url": "https://github.com/acme/app/pull/1",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T08:00:00Z",
                  "reviewDecision": null,
                  "mergeable": "MERGEABLE",
                  "repository": { "nameWithOwner": "acme/app" },
                  "author": { "login": "alice" },
                  "commits": { "nodes": [] }
                }
              ]
            },
            "reviewRequested": null,
            "assigned": null
          },
          "errors": [
            { "type": "FORBIDDEN", "message": "Resource protected by organization SAML enforcement." }
          ]
        }
        """

        let partialOutcome = PullRequestsParser.parse(
            result: GHCommandResult(exitCode: 1, stdout: partialJSON, stderr: "gh: Resource protected"),
            settings: PullRequestsSettings())
        guard case .success(let scan) = partialOutcome else {
            Issue.record("Expected partial success, got \(partialOutcome)")
            return
        }
        #expect(scan.pullRequests.count == 1)
        #expect(scan.partialWarning?.contains("SAML") == true)

        // A PR title containing auth-like words inside a partial response must not trigger .authRequired.
        let authTitlePartialJSON = """
        {
          "data": {
            "authored": {
              "pageInfo": { "hasNextPage": false },
              "nodes": [
                {
                  "id": "PR_401",
                  "number": 401,
                  "title": "Fix HTTP 401 bad credentials handling after gh auth login",
                  "url": "https://github.com/acme/app/pull/401",
                  "isDraft": false,
                  "updatedAt": "2026-12-17T08:00:00Z",
                  "reviewDecision": null,
                  "mergeable": "MERGEABLE",
                  "repository": { "nameWithOwner": "acme/app" },
                  "author": { "login": "alice" },
                  "commits": { "nodes": [] }
                }
              ]
            },
            "reviewRequested": null,
            "assigned": null
          },
          "errors": [
            { "type": "FORBIDDEN", "message": "Resource protected by organization SAML enforcement." }
          ]
        }
        """
        let authTitleOutcome = PullRequestsParser.parse(
            result: GHCommandResult(exitCode: 1, stdout: authTitlePartialJSON, stderr: "gh: Resource protected"),
            settings: PullRequestsSettings())
        guard case .success(let authTitleScan) = authTitleOutcome else {
            Issue.record("Expected partial success for PR with auth words in title, got \(authTitleOutcome)")
            return
        }
        #expect(authTitleScan.pullRequests.count == 1)
        #expect(authTitleScan.pullRequests[0].number == 401)

        let allNullJSON = """
        {
          "data": { "authored": null, "reviewRequested": null, "assigned": null },
          "errors": [{ "type": "FORBIDDEN", "message": "Forbidden" }]
        }
        """
        let allNullOutcome = PullRequestsParser.parse(
            result: GHCommandResult(exitCode: 1, stdout: allNullJSON, stderr: ""),
            settings: PullRequestsSettings())
        guard case .failure(.failed(let message)) = allNullOutcome else {
            Issue.record("Expected .failed for all-null aliases, got \(allNullOutcome)")
            return
        }
        #expect(message.contains("Forbidden"))

        let nullDataOutcome = PullRequestsParser.parse(
            result: GHCommandResult(exitCode: 1, stdout: "{\"data\": null, \"errors\": [{\"message\": \"Boom\"}]}", stderr: ""),
            settings: PullRequestsSettings())
        guard case .failure(.failed(let nullMsg)) = nullDataOutcome else {
            Issue.record("Expected .failed for data: null, got \(nullDataOutcome)")
            return
        }
        #expect(nullMsg == "Boom")
    }

    @Test("Classifies authRequired, rateLimited, timeout, and failed errors")
    func errorClassification() async throws {
        let authRes = GHCommandResult(
            exitCode: 4,
            stdout: "",
            stderr: "To get started with GitHub CLI, please run:  gh auth login")
        #expect(PullRequestsParser.parse(result: authRes, settings: PullRequestsSettings()) == .failure(.authRequired))

        let http401 = GHCommandResult(exitCode: 1, stdout: "", stderr: "gh: Bad credentials (HTTP 401)")
        #expect(PullRequestsParser.parse(result: http401, settings: PullRequestsSettings()) == .failure(.authRequired))

        let rateStderr = GHCommandResult(exitCode: 1, stdout: "", stderr: "gh: API rate limit exceeded (HTTP 403)")
        if case .failure(.rateLimited) = PullRequestsParser.parse(result: rateStderr, settings: PullRequestsSettings()) {
            // expected
        } else {
            Issue.record("Expected .rateLimited for stderr rate limit")
        }

        let rateGraphQL = GHCommandResult(
            exitCode: 1,
            stdout: "{\"data\": null, \"errors\": [{\"type\": \"RATE_LIMITED\", \"message\": \"API rate limit exceeded\"}]}",
            stderr: "")
        if case .failure(.rateLimited) = PullRequestsParser.parse(result: rateGraphQL, settings: PullRequestsSettings()) {
            // expected
        } else {
            Issue.record("Expected .rateLimited for GraphQL RATE_LIMITED")
        }

        let rateStdoutOnly = GHCommandResult(
            exitCode: 1,
            stdout: "{\"message\": \"API rate limit exceeded for user\"}",
            stderr: "gh: HTTP 403")
        if case .failure(.rateLimited) = PullRequestsParser.parse(result: rateStdoutOnly, settings: PullRequestsSettings()) {
            // expected
        } else {
            Issue.record("Expected .rateLimited for stdout-only rate limit body")
        }

        let timeoutRes = GHCommandResult(exitCode: 0, stdout: "", stderr: "", timedOut: true)
        if case .failure(.failed(let msg)) = PullRequestsParser.parse(result: timeoutRes, settings: PullRequestsSettings()) {
            #expect(msg.contains("Timed out"))
        } else {
            Issue.record("Expected .failed for timeout")
        }

        // Verify .notInstalled from LivePullRequestsClient when resolver finds nothing.
        let client = LivePullRequestsClient(
            resolver: GHExecutableResolver(standardPaths: []),
            environmentProvider: { ["PATH": ""] })
        let notInstalled = try await client.fetch(settings: PullRequestsSettings(), now: Date())
        #expect(notInstalled == .failure(.notInstalled))
    }

    @Test("LivePullRequestsClient passes exact GraphQL arguments to runner")
    func liveClientPassesExactArguments() async throws {
        final class CapturingRunner: GHCommandExecuting, @unchecked Sendable {
            struct Captured {
                var executablePath: String?
                var arguments: [String] = []
            }
            let lock = OSAllocatedUnfairLock(initialState: Captured())

            func run(executablePath: String, arguments: [String], timeout: Duration) async throws -> GHCommandResult {
                lock.withLock {
                    $0.executablePath = executablePath
                    $0.arguments = arguments
                }
                let json = """
                {
                  "data": {
                    "authored": { "pageInfo": { "hasNextPage": false }, "nodes": [] }
                  }
                }
                """
                return GHCommandResult(exitCode: 0, stdout: json, stderr: "")
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PullRequestsClientTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeGH = tempDir.appendingPathComponent("gh")
        try "#!/bin/sh\nexit 0\n".write(to: fakeGH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGH.path)

        let runner = CapturingRunner()
        let client = LivePullRequestsClient(
            resolver: GHExecutableResolver(standardPaths: [fakeGH.path]),
            runner: runner)
        let settings = PullRequestsSettings(
            includeAuthored: true,
            includeReviewRequested: false,
            includeAssigned: false)

        let outcome = try await client.fetch(settings: settings, now: Date())
        guard case .success(let scan) = outcome else {
            Issue.record("Expected success, got \(outcome)")
            return
        }
        #expect(scan.pullRequests.isEmpty)

        let captured = runner.lock.withLock { $0 }
        #expect(captured.executablePath == fakeGH.resolvingSymlinksInPath().path)
        #expect(captured.arguments.count == 6)
        #expect(Array(captured.arguments.prefix(5)) == ["api", "--hostname", "github.com", "graphql", "-f"])
        #expect(captured.arguments[5].hasPrefix("query=query {"))
        #expect(captured.arguments[5].contains("authored: search("))
    }

    @Test("LiveGHCommandRunner captures stdout/stderr, enforces timeout, and propagates Task cancellation")
    func liveCommandRunnerLifecycle() async throws {
        let runner = LiveGHCommandRunner()

        let capture = try await runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "printf 'out-text'; printf 'err-text' >&2"],
            timeout: .seconds(5))
        #expect(capture.succeeded == true)
        #expect(capture.stdout == "out-text")
        #expect(capture.stderr == "err-text")

        let timedOut = try await runner.run(
            executablePath: "/bin/sleep",
            arguments: ["5"],
            timeout: .milliseconds(100))
        #expect(timedOut.timedOut == true)
        #expect(timedOut.succeeded == false)

        let cancelTask = Task {
            try await runner.run(
                executablePath: "/bin/sleep",
                arguments: ["5"],
                timeout: .seconds(10))
        }
        try await Task.sleep(for: .milliseconds(80))
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
    }
}
