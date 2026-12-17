import Foundation

/// Builds the combined GitHub GraphQL search query containing only enabled PR categories.
public enum PullRequestsQueryBuilder {
    private static let pullRequestSelection = """
        pageInfo { hasNextPage }
        nodes {
          ... on PullRequest {
            id
            number
            title
            url
            isDraft
            updatedAt
            reviewDecision
            mergeable
            repository { nameWithOwner }
            author { login }
            commits(last: 1) {
              nodes {
                commit {
                  statusCheckRollup { state }
                }
              }
            }
          }
        }
        """

    /// Returns a combined GraphQL query for all enabled categories, or `nil` when all categories
    /// are disabled.
    public static func buildQuery(settings: PullRequestsSettings) -> String? {
        var clauses: [String] = []
        if settings.includeAuthored {
            clauses.append(searchAlias(
                name: "authored",
                query: "is:pr is:open archived:false author:@me sort:updated-desc"))
        }
        if settings.includeReviewRequested {
            clauses.append(searchAlias(
                name: "reviewRequested",
                query: "is:pr is:open archived:false review-requested:@me sort:updated-desc"))
        }
        if settings.includeAssigned {
            clauses.append(searchAlias(
                name: "assigned",
                query: "is:pr is:open archived:false assignee:@me sort:updated-desc"))
        }
        guard !clauses.isEmpty else { return nil }
        return "query {\n" + clauses.joined(separator: "\n") + "\n}"
    }

    private static func searchAlias(name: String, query: String) -> String {
        """
          \(name): search(query: "\(query)", type: ISSUE, first: 50) {
        \(pullRequestSelection)
          }
        """
    }
}
