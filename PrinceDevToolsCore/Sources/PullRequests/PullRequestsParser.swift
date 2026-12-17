import Foundation

/// Outcome of parsing a `gh api --hostname github.com graphql` command result.
public enum PullRequestsParseOutcome: Equatable, Sendable {
    case success(PullRequestsScan)
    case failure(PullRequestsError)
}

/// Parses and classifies `gh api graphql` output into a deduplicated, urgency-sorted
/// `PullRequestsScan` or a classified `PullRequestsError`.
public enum PullRequestsParser {
    public static func parse(
        result: GHCommandResult,
        settings: PullRequestsSettings,
        now: Date = Date()
    ) -> PullRequestsParseOutcome {
        if result.timedOut {
            return .failure(.failed("Timed out waiting for GitHub CLI."))
        }

        let trimmedStderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        // Decode GraphQL JSON envelope first so PR titles in a valid partial `data` payload
        // cannot trigger false-positive auth error matching.
        let envelope: GraphQLEnvelope? = {
            guard !trimmedStdout.isEmpty, let data = trimmedStdout.data(using: .utf8) else {
                return nil
            }
            return try? JSONDecoder().decode(GraphQLEnvelope.self, from: data)
        }()

        // Check authentication failures first (only inspect stdout when no GraphQL data decoded).
        if !result.succeeded && isAuthError(
            stderr: trimmedStderr,
            stdout: envelope?.data == nil ? trimmedStdout : "")
        {
            return .failure(.authRequired)
        }

        // Check rate-limit errors (either GraphQL RATE_LIMITED error type or HTTP 403/429 stderr).
        if let errors = envelope?.errors,
           errors.contains(where: { $0.type?.uppercased() == "RATE_LIMITED" })
        {
            return .failure(.rateLimited("GitHub API rate limit reached."))
        }
        if !result.succeeded && isRateLimitError(
            stderr: trimmedStderr,
            stdout: envelope?.data == nil ? trimmedStdout : "")
        {
            return .failure(.rateLimited("GitHub API rate limit reached."))
        }

        guard let envelope, let data = envelope.data else {
            let message = firstMeaningfulMessage(
                graphQLErrors: envelope?.errors,
                stderr: trimmedStderr,
                fallback: result.succeeded
                    ? "Could not parse GitHub response."
                    : "GitHub CLI failed (exit \(result.exitCode)).")
            return .failure(.failed(message))
        }

        var enabledConnections: [(PullRequestRole, SearchConnection)] = []
        if settings.includeAuthored, let conn = data.authored {
            enabledConnections.append((.authored, conn))
        }
        if settings.includeReviewRequested, let conn = data.reviewRequested {
            enabledConnections.append((.reviewRequested, conn))
        }
        if settings.includeAssigned, let conn = data.assigned {
            enabledConnections.append((.assigned, conn))
        }

        // Responses with all enabled aliases null are treated as failed rather than empty.
        if settings.hasEnabledCategory && enabledConnections.isEmpty {
            let message = firstMeaningfulMessage(
                graphQLErrors: envelope.errors,
                stderr: trimmedStderr,
                fallback: "GitHub returned no pull request data.")
            return .failure(.failed(message))
        }

        var itemsByKey: [String: PullRequestItem] = [:]
        var isTruncated = false

        for (role, connection) in enabledConnections {
            if connection.pageInfo?.hasNextPage == true {
                isTruncated = true
            }
            for maybeNode in connection.nodes ?? [] {
                guard let node = maybeNode,
                      let number = node.number,
                      let title = node.title,
                      let url = node.url,
                      let repoName = node.repository?.nameWithOwner,
                      !url.isEmpty,
                      !repoName.isEmpty
                else {
                    continue
                }

                let key: String
                if let nodeID = node.id, !nodeID.isEmpty {
                    key = nodeID
                } else {
                    key = url
                }

                if let existing = itemsByKey[key] {
                    var mergedRoles = existing.roles
                    mergedRoles.insert(role)
                    itemsByKey[key] = PullRequestItem(
                        id: existing.id,
                        number: existing.number,
                        title: existing.title,
                        url: existing.url,
                        repository: existing.repository,
                        author: existing.author ?? node.author?.login,
                        isDraft: existing.isDraft,
                        updatedAt: existing.updatedAt,
                        ciState: existing.ciState,
                        reviewDecision: existing.reviewDecision,
                        mergeable: existing.mergeable,
                        roles: mergedRoles)
                } else {
                    let ciState = mapCIState(node.commits?.nodes?.last??.commit?.statusCheckRollup?.state)
                    let reviewDecision = mapReviewDecision(node.reviewDecision)
                    let mergeable = mapMergeable(node.mergeable)
                    let updatedAt = parseISO8601(node.updatedAt) ?? now

                    itemsByKey[key] = PullRequestItem(
                        id: key,
                        number: number,
                        title: title,
                        url: url,
                        repository: repoName,
                        author: node.author?.login,
                        isDraft: node.isDraft ?? false,
                        updatedAt: updatedAt,
                        ciState: ciState,
                        reviewDecision: reviewDecision,
                        mergeable: mergeable,
                        roles: [role])
                }
            }
        }

        let partialWarning: String?
        if let errors = envelope.errors, !errors.isEmpty {
            partialWarning = firstMeaningfulMessage(
                graphQLErrors: errors,
                stderr: trimmedStderr,
                fallback: "Some organizations or results could not be loaded.")
        } else if !result.succeeded {
            partialWarning = firstMeaningfulMessage(
                graphQLErrors: nil,
                stderr: trimmedStderr,
                fallback: "Some pull requests could not be loaded.")
        } else {
            partialWarning = nil
        }

        let sorted = PullRequestItem.sortedByUrgency(Array(itemsByKey.values))
        return .success(PullRequestsScan(
            pullRequests: sorted,
            fetchedAt: now,
            isTruncated: isTruncated,
            partialWarning: partialWarning))
    }

    // MARK: - Classification helpers

    private static func isAuthError(stderr: String, stdout: String) -> Bool {
        let combined = (stderr + "\n" + stdout).lowercased()
        let markers = [
            "gh auth login",
            "http 401",
            "not logged into any github hosts",
            "authentication required",
            "bad credentials",
            "to get started with github cli, please run"
        ]
        return markers.contains { combined.contains($0) }
    }

    private static func isRateLimitError(stderr: String, stdout: String) -> Bool {
        let lower = (stderr + "\n" + stdout).lowercased()
        if lower.contains("rate limit") || lower.contains("http 429") {
            return true
        }
        if lower.contains("http 403") && (lower.contains("limit") || lower.contains("quota")) {
            return true
        }
        return false
    }

    private static func firstMeaningfulMessage(
        graphQLErrors: [GraphQLErrorEntry]?,
        stderr: String,
        fallback: String
    ) -> String {
        if let message = graphQLErrors?.compactMap(\.message).first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return truncate(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let firstLine = stderr
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        {
            return truncate(firstLine)
        }
        return fallback
    }

    private static func truncate(_ text: String, maxLength: Int = 140) -> String {
        guard text.count > maxLength else { return text }
        let end = text.index(text.startIndex, offsetBy: maxLength - 1)
        return String(text[..<end]) + "…"
    }

    // MARK: - Field mapping

    private static func mapCIState(_ raw: String?) -> PullRequestCIState {
        switch raw?.uppercased() {
        case "FAILURE", "ERROR":
            return .failure
        case "PENDING", "EXPECTED":
            return .pending
        case "SUCCESS":
            return .success
        default:
            return .none
        }
    }

    private static func mapReviewDecision(_ raw: String?) -> PullRequestReviewDecision {
        switch raw?.uppercased() {
        case "APPROVED":
            return .approved
        case "CHANGES_REQUESTED":
            return .changesRequested
        case "REVIEW_REQUIRED":
            return .reviewRequired
        default:
            return .none
        }
    }

    private static func mapMergeable(_ raw: String?) -> PullRequestMergeable {
        switch raw?.uppercased() {
        case "MERGEABLE":
            return .mergeable
        case "CONFLICTING":
            return .conflicting
        default:
            return .unknown
        }
    }

    private static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
            return date
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(raw)
    }

    // MARK: - Decodable GraphQL models

    private struct GraphQLEnvelope: Decodable {
        let data: GraphQLData?
        let errors: [GraphQLErrorEntry]?
    }

    private struct GraphQLErrorEntry: Decodable {
        let type: String?
        let message: String?
    }

    private struct GraphQLData: Decodable {
        let authored: SearchConnection?
        let reviewRequested: SearchConnection?
        let assigned: SearchConnection?
    }

    private struct SearchConnection: Decodable {
        let pageInfo: PageInfo?
        let nodes: [PullRequestNode?]?
    }

    private struct PageInfo: Decodable {
        let hasNextPage: Bool?
    }

    private struct PullRequestNode: Decodable {
        let id: String?
        let number: Int?
        let title: String?
        let url: String?
        let isDraft: Bool?
        let updatedAt: String?
        let reviewDecision: String?
        let mergeable: String?
        let repository: RepositoryNode?
        let author: AuthorNode?
        let commits: CommitConnection?
    }

    private struct RepositoryNode: Decodable {
        let nameWithOwner: String?
    }

    private struct AuthorNode: Decodable {
        let login: String?
    }

    private struct CommitConnection: Decodable {
        let nodes: [CommitNodeWrapper?]?
    }

    private struct CommitNodeWrapper: Decodable {
        let commit: CommitNode?
    }

    private struct CommitNode: Decodable {
        let statusCheckRollup: StatusCheckRollup?
    }

    private struct StatusCheckRollup: Decodable {
        let state: String?
    }
}
