import Foundation
import PullRequests
import Testing

@Suite("PullRequests attention, sorting, URL validation, resolver, text & settings")
struct PullRequestsLogicTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_765_000_000)

    private func makePR(
        id: String,
        number: Int = 1,
        repo: String = "acme/app",
        isDraft: Bool = false,
        updatedOffset: TimeInterval = 0,
        ci: PullRequestCIState = .success,
        review: PullRequestReviewDecision = .none,
        mergeable: PullRequestMergeable = .mergeable,
        roles: Set<PullRequestRole>
    ) -> PullRequestItem {
        PullRequestItem(
            id: id,
            number: number,
            title: "PR \(id)",
            url: "https://github.com/\(repo)/pull/\(number)",
            repository: repo,
            author: "alice",
            isDraft: isDraft,
            updatedAt: Self.baseDate.addingTimeInterval(updatedOffset),
            ciState: ci,
            reviewDecision: review,
            mergeable: mergeable,
            roles: roles)
    }

    @Test("Attention messages respect drafts, settings toggles, and distinct counts")
    func attentionMessages() {
        let failingAuthored = makePR(id: "1", ci: .failure, roles: [.authored])
        let draftFailing = makePR(id: "2", isDraft: true, ci: .failure, review: .changesRequested, roles: [.authored, .reviewRequested])
        let reviewNeeded = makePR(id: "3", roles: [.reviewRequested])
        let changesAuthored = makePR(id: "4", review: .changesRequested, roles: [.authored])

        let scan = PullRequestsScan(
            pullRequests: [failingAuthored, draftFailing, reviewNeeded, changesAuthored],
            fetchedAt: Self.baseDate)

        // Both red and yellow active.
        let both = PullRequestsText.messages(scan: scan, settings: PullRequestsSettings())
        #expect(both.count == 2)
        #expect(both[0].tone == .red)
        #expect(both[0].text == "1 PR has failing CI")
        #expect(both[1].tone == .yellow)
        #expect(both[1].text == "2 PRs need attention")

        // Only review requested.
        let reviewOnly = PullRequestsText.messages(
            scan: PullRequestsScan(pullRequests: [reviewNeeded, draftFailing], fetchedAt: Self.baseDate),
            settings: PullRequestsSettings())
        #expect(reviewOnly.count == 1)
        #expect(reviewOnly[0].tone == .yellow)
        #expect(reviewOnly[0].text == "1 PR needs your review")

        // Only changes requested.
        let changesOnly = PullRequestsText.messages(
            scan: PullRequestsScan(pullRequests: [changesAuthored], fetchedAt: Self.baseDate),
            settings: PullRequestsSettings())
        #expect(changesOnly.count == 1)
        #expect(changesOnly[0].tone == .yellow)
        #expect(changesOnly[0].text == "1 PR has changes requested")

        // Settings toggles mute respective tones.
        let muted = PullRequestsText.messages(
            scan: scan,
            settings: PullRequestsSettings(alertOnFailingCI: false, alertOnReviewNeeded: false))
        #expect(muted.isEmpty)

        // Drafts alone never raise attention.
        let draftsOnly = PullRequestsText.messages(
            scan: PullRequestsScan(pullRequests: [draftFailing], fetchedAt: Self.baseDate),
            settings: PullRequestsSettings())
        #expect(draftsOnly.isEmpty)
    }

    @Test("Urgency sorting orders all 6 tiers and breaks ties deterministically")
    func urgencySorting() {
        let t5Draft = makePR(id: "t5", number: 1, isDraft: true, updatedOffset: 500, ci: .failure, roles: [.authored])
        let t4Normal = makePR(id: "t4", number: 2, updatedOffset: 400, ci: .success, roles: [.authored])
        let t3Pending = makePR(id: "t3", number: 3, updatedOffset: 300, ci: .pending, roles: [.assigned])
        let t2Review = makePR(id: "t2", number: 4, updatedOffset: 200, roles: [.reviewRequested])
        let t1Changes = makePR(id: "t1", number: 5, updatedOffset: 100, review: .changesRequested, roles: [.authored])
        let t0Fail = makePR(id: "t0", number: 6, updatedOffset: 0, ci: .failure, roles: [.authored])

        let sorted = PullRequestItem.sortedByUrgency([t5Draft, t4Normal, t3Pending, t2Review, t1Changes, t0Fail])
        #expect(sorted.map(\.id) == ["t0", "t1", "t2", "t3", "t4", "t5"])

        // Tie-breaking within same tier: updatedAt desc, repo asc (case-insensitive), number asc.
        let newer = makePR(id: "newer", number: 20, repo: "zeta/repo", updatedOffset: 10, roles: [.authored])
        let repoA2 = makePR(id: "a2", number: 2, repo: "Alpha/repo", updatedOffset: 0, roles: [.authored])
        let repoA1 = makePR(id: "a1", number: 1, repo: "alpha/repo", updatedOffset: 0, roles: [.authored])
        let repoB = makePR(id: "b1", number: 1, repo: "beta/repo", updatedOffset: 0, roles: [.authored])

        let ties = PullRequestItem.sortedByUrgency([repoB, repoA2, repoA1, newer])
        #expect(ties.map(\.id) == ["newer", "a1", "a2", "b1"])
    }

    @Test("URL validation allows only https://github.com without userinfo or port")
    func urlValidation() {
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://github.com/acme/app/pull/1") != nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("HTTPS://GitHub.COM/acme/app/pull/2") != nil)

        #expect(PullRequestsURLValidator.validatedGitHubURL("http://github.com/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://evil.com/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://github.com.evil.com/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://user@github.com/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://user:pass@github.com/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("https://github.com:8443/acme/app/pull/1") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("javascript:alert(1)") == nil)
        #expect(PullRequestsURLValidator.validatedGitHubURL("not a url") == nil)
    }

    @Test("Executable resolver follows symlinks, rejects bad overrides without fallback, and checks PATH")
    func executableResolver() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PullRequestsResolverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let binDir = tempDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let realGH = binDir.appendingPathComponent("gh-real")
        try "#!/bin/sh\nexit 0\n".write(to: realGH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: realGH.path)

        let symlinkGH = binDir.appendingPathComponent("gh")
        try FileManager.default.createSymbolicLink(at: symlinkGH, withDestinationURL: realGH)

        let nonExec = tempDir.appendingPathComponent("not-exec")
        try "hello".write(to: nonExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        let resolver = GHExecutableResolver(standardPaths: [symlinkGH.path])
        let resolvedRealPath = realGH.resolvingSymlinksInPath().path

        // Symlink override resolves to real executable.
        #expect(resolver.resolve(override: symlinkGH.path, environment: [:]) == resolvedRealPath)

        // Invalid overrides NEVER fall back to standardPaths or PATH.
        #expect(resolver.resolve(override: "gh", environment: ["PATH": binDir.path]) == nil)
        #expect(resolver.resolve(override: tempDir.path, environment: ["PATH": binDir.path]) == nil)
        #expect(resolver.resolve(override: nonExec.path, environment: ["PATH": binDir.path]) == nil)
        #expect(resolver.resolve(override: "/nonexistent/gh", environment: ["PATH": binDir.path]) == nil)

        // Blank override checks standardPaths first.
        #expect(resolver.resolve(override: "   ", environment: [:]) == resolvedRealPath)

        // Blank override falls back to PATH (ignoring relative PATH entries).
        let pathOnlyResolver = GHExecutableResolver(standardPaths: [])
        #expect(pathOnlyResolver.resolve(override: "", environment: ["PATH": "relative/bin:\(binDir.path)"]) == resolvedRealPath)
        #expect(pathOnlyResolver.resolve(override: "", environment: ["PATH": "relative/bin"]) == nil)
    }

    @Test("PullRequestsText card covers all states and tones")
    func cardSummaries() {
        let disabled = PullRequestsText.card(
            settings: PullRequestsSettings(includeAuthored: false, includeReviewRequested: false, includeAssigned: false),
            scan: nil,
            error: nil)
        #expect(disabled.value == "Off")
        #expect(disabled.tone == .info)

        let notInstalled = PullRequestsText.card(settings: PullRequestsSettings(), scan: nil, error: .notInstalled)
        #expect(notInstalled.value == "gh not found")
        #expect(notInstalled.tone == .notKnown)

        let auth = PullRequestsText.card(settings: PullRequestsSettings(), scan: nil, error: .authRequired)
        #expect(auth.value == "Sign in needed")
        #expect(auth.tone == .notKnown)

        let loading = PullRequestsText.card(settings: PullRequestsSettings(), scan: nil, error: nil)
        #expect(loading.value == "Loading…")
        #expect(loading.tone == .notKnown)

        let err = PullRequestsText.card(settings: PullRequestsSettings(), scan: nil, error: .failed("Offline"))
        #expect(err.value == "Unavailable")
        #expect(err.detail == "Offline")
        #expect(err.tone == .notKnown)

        let empty = PullRequestsText.card(
            settings: PullRequestsSettings(),
            scan: PullRequestsScan(pullRequests: [], fetchedAt: Self.baseDate),
            error: nil)
        #expect(empty.value == "None open")
        #expect(empty.tone == .info)

        let healthyDraft = PullRequestsText.card(
            settings: PullRequestsSettings(),
            scan: PullRequestsScan(pullRequests: [makePR(id: "d", isDraft: true, roles: [.authored])], fetchedAt: Self.baseDate),
            error: nil)
        #expect(healthyDraft.value == "1 open")
        #expect(healthyDraft.detail == "1 draft")
        #expect(healthyDraft.tone == .info)

        let yellow = PullRequestsText.card(
            settings: PullRequestsSettings(),
            scan: PullRequestsScan(pullRequests: [makePR(id: "r", roles: [.reviewRequested])], fetchedAt: Self.baseDate),
            error: nil)
        #expect(yellow.value == "1 open")
        #expect(yellow.detail == "1 to review")
        #expect(yellow.tone == .yellow)

        let red = PullRequestsText.card(
            settings: PullRequestsSettings(),
            scan: PullRequestsScan(
                pullRequests: [
                    makePR(id: "f", ci: .failure, roles: [.authored]),
                    makePR(id: "r", roles: [.reviewRequested])
                ],
                fetchedAt: Self.baseDate),
            error: nil)
        #expect(red.value == "2 open")
        #expect(red.detail == "1 failing · 1 to review")
        #expect(red.tone == .red)
    }

    @Test("Settings clamps pollIntervalMinutes to 2...30")
    func settingsClamping() {
        #expect(PullRequestsSettings(pollIntervalMinutes: 0).pollIntervalMinutes == 2)
        #expect(PullRequestsSettings(pollIntervalMinutes: 1).pollIntervalMinutes == 2)
        #expect(PullRequestsSettings(pollIntervalMinutes: 5).pollIntervalMinutes == 5)
        #expect(PullRequestsSettings(pollIntervalMinutes: 60).pollIntervalMinutes == 30)
        #expect(PullRequestsSettings.clampPollInterval(-10) == 2)
        #expect(PullRequestsSettings.clampPollInterval(99) == 30)
    }

    @Test("Settings decodes partial JSON preserving present fields, defaults missing keys, round-trips, and rejects wrong types")
    func settingsPartialDecodeAndRoundTrip() throws {
        let partial = Data("""
        {
          "includeAssigned": false,
          "alertOnFailingCI": false,
          "pollIntervalMinutes": 99,
          "ghPathOverride": "  /opt/homebrew/bin/gh  "
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(PullRequestsSettings.self, from: partial)
        #expect(decoded.includeAuthored == true)
        #expect(decoded.includeReviewRequested == true)
        #expect(decoded.includeAssigned == false)
        #expect(decoded.alertOnFailingCI == false)
        #expect(decoded.alertOnReviewNeeded == true)
        #expect(decoded.pollIntervalMinutes == PullRequestsSettings.maxPollIntervalMinutes)
        #expect(decoded.ghPathOverride == "/opt/homebrew/bin/gh")

        let empty = try JSONDecoder().decode(PullRequestsSettings.self, from: Data("{}".utf8))
        #expect(empty == PullRequestsSettings())

        let full = PullRequestsSettings(
            includeAuthored: false,
            includeReviewRequested: false,
            includeAssigned: false,
            alertOnFailingCI: false,
            alertOnReviewNeeded: false,
            pollIntervalMinutes: 15,
            ghPathOverride: "/usr/local/bin/gh")
        let encoded = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(PullRequestsSettings.self, from: encoded)
        #expect(roundTripped == full)

        let badType = Data(#"{"pollIntervalMinutes": "ten"}"#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(PullRequestsSettings.self, from: badType)
        }
    }

    @Test("relativeUpdatedString formats future, recent, and multi-week intervals")
    func relativeUpdatedFormatting() {
        let now = Self.baseDate
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(30), relativeTo: now) == "just now")
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(-59), relativeTo: now) == "just now")
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(-300), relativeTo: now) == "5m ago")
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(-7_200), relativeTo: now) == "2h ago")
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(-13 * 86_400), relativeTo: now) == "13d ago")
        #expect(PullRequestsText.relativeUpdatedString(from: now.addingTimeInterval(-14 * 86_400), relativeTo: now) == "2w ago")
    }
}
