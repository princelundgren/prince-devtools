import Testing

@testable import GitWork

private actor RecordingGitRunner: GitCommandExecuting {
    let result: Result<GitCommandResult, CancellationError>
    private(set) var arguments: [String]?
    private(set) var timeout: Duration?

    init(result: Result<GitCommandResult, CancellationError>) {
        self.result = result
    }

    func run(arguments: [String], timeout: Duration) async throws -> GitCommandResult {
        self.arguments = arguments
        self.timeout = timeout
        return try result.get()
    }
}

@Suite("WorktreeRemover")
struct WorktreeRemoverTests {
    private static let plan = WorktreeRemovalPlan(
        executablePath: "/usr/bin/git", arguments: ["worktree", "remove", "--", "/repo-wt"], mainRepoPath: "/repo",
        worktreePath: "/repo-wt", branchDisplay: "topic", isDetached: false)

    @Test(
        "every way a removal can end rescans and reports its failure",
        arguments: [
            (Result<GitCommandResult, CancellationError>.success(.init(exitCode: 0, stdout: "", stderr: "")), nil as String?),
            (.success(.init(exitCode: 128, stdout: "", stderr: "  fatal: locked\n")), "fatal: locked"),
            (.success(.init(exitCode: 128, stdout: "", stderr: " \n ")), "git worktree remove failed (exit 128)."),
            (.success(.init(exitCode: 0, stdout: "", stderr: "", timedOut: true)), "Removing worktree timed out after 60 seconds."),
            (.failure(CancellationError()), CancellationError().localizedDescription),
        ])
    @MainActor
    func rescansHoweverRemovalEnds(result: Result<GitCommandResult, CancellationError>, expected: String?) async {
        let runner = RecordingGitRunner(result: result)
        var rescans = 0

        let message = await WorktreeRemover.remove(Self.plan, using: runner) { rescans += 1 }

        #expect(rescans == 1)
        #expect(message == expected)
        #expect(await runner.arguments == Self.plan.arguments)
        #expect(await runner.timeout == WorktreeRemovalPlan.timeout)
    }
}
