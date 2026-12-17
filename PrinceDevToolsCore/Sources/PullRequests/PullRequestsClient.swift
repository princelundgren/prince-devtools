import Foundation

/// Fetches open pull requests for the current settings (injectable for scheduler unit tests).
public protocol PullRequestsFetching: Sendable {
    func fetch(settings: PullRequestsSettings, now: Date) async throws -> PullRequestsParseOutcome
}

/// Live client that resolves `gh`, builds the combined GraphQL query, invokes
/// `gh api --hostname github.com graphql`, and parses the response.
public struct LivePullRequestsClient: PullRequestsFetching {
    public static let defaultTimeout: Duration = .seconds(15)

    private let resolver: GHExecutableResolver
    private let runner: any GHCommandExecuting
    private let timeout: Duration
    private let environmentProvider: @Sendable () -> [String: String]

    public init(
        resolver: GHExecutableResolver = GHExecutableResolver(),
        runner: any GHCommandExecuting = LiveGHCommandRunner(),
        timeout: Duration = LivePullRequestsClient.defaultTimeout,
        environmentProvider: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }
    ) {
        self.resolver = resolver
        self.runner = runner
        self.timeout = timeout
        self.environmentProvider = environmentProvider
    }

    public func fetch(settings: PullRequestsSettings, now: Date) async throws -> PullRequestsParseOutcome {
        try Task.checkCancellation()

        guard let query = PullRequestsQueryBuilder.buildQuery(settings: settings) else {
            return .success(PullRequestsScan(pullRequests: [], fetchedAt: now))
        }

        guard let executablePath = resolver.resolve(
            override: settings.trimmedGHPathOverride,
            environment: environmentProvider())
        else {
            return .failure(.notInstalled)
        }

        let arguments = [
            "api",
            "--hostname", "github.com",
            "graphql",
            "-f", "query=\(query)"
        ]

        let result: GHCommandResult
        do {
            result = try await runner.run(
                executablePath: executablePath,
                arguments: arguments,
                timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failure(.failed(error.localizedDescription))
        }

        return PullRequestsParser.parse(result: result, settings: settings, now: now)
    }
}
