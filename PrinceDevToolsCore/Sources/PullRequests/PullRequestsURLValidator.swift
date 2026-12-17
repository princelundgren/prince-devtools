import Foundation

/// Validates pull request URLs before opening them in the user's browser.
public enum PullRequestsURLValidator {
    /// Returns a `URL` only when `raw` is a valid `https://github.com/...` URL with no userinfo or
    /// explicit port component.
    public static func validatedGitHubURL(_ raw: String) -> URL? {
        guard let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let url = components.url,
              URL(string: raw) != nil
        else {
            return nil
        }
        return url
    }
}
