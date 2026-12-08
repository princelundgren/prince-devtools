import CryptoKit
import Foundation
import LocalAuthentication
import Security

public enum ClaudeUsageFetchOutcome: Equatable, Sendable {
    case loaded(AIUsageSnapshot)
    case notConfigured
    case needsKeychainAccess
    case needsSignIn(String)
    case rateLimited(retryAfter: Date?)
    case error(String)
}

public enum ClaudeKeychainLookup: Equatable, Sendable {
    case token(String)
    case interactionRequired
    case notFound
}

/// Fetches Claude Code OAuth usage from `https://api.anthropic.com/api/oauth/usage` using
/// read-only local credentials (`.credentials.json` or macOS Keychain).
public struct ClaudeUsageFetcher: Sendable {
    public typealias KeychainTokenReader = @Sendable (_ service: String, _ allowInteraction: Bool) -> ClaudeKeychainLookup

    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let betaHeader = "oauth-2025-04-20"
    private static let userAgent = "claude-code/2.1.0"
    private static let defaultKeychainService = "Claude Code-credentials"
    private static let defaultRateLimitBackoff: TimeInterval = 300

    private let transport: any AIUsageHTTPTransport
    private let keychainReader: KeychainTokenReader
    private let homeDirectory: URL
    private let now: @Sendable () -> Date

    public init(
        transport: any AIUsageHTTPTransport,
        keychainReader: @escaping KeychainTokenReader = ClaudeUsageFetcher.readKeychainToken(service:allowInteraction:),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.transport = transport
        self.keychainReader = keychainReader
        self.homeDirectory = homeDirectory
        self.now = now
    }

    public func fetch(account: AIAccountConfig, allowKeychainInteraction: Bool = false) async -> ClaudeUsageFetchOutcome {
        let token: String
        switch resolveAccessToken(sourcePath: account.sourcePath, allowInteraction: allowKeychainInteraction) {
        case .token(let resolved):
            token = resolved
        case .interactionRequired:
            return .needsKeychainAccess
        case .notFound:
            return .notConfigured
        }

        var request = URLRequest(url: Self.usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            return .error("Cancelled")
        } catch {
            return .error("Couldn't reach Anthropic API.")
        }

        let currentDate = now()
        switch response.statusCode {
        case 200:
            do {
                let windows = try Self.parseUsageWindows(from: data)
                return .loaded(AIUsageSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: account.label,
                    accountEmail: nil,
                    planName: nil,
                    windows: windows,
                    fetchedAt: currentDate))
            } catch {
                return .error("Couldn't parse Claude usage response.")
            }
        case 401, 403:
            return .needsSignIn("Sign in to Claude Code again.")
        case 429:
            let retryAfter = Self.parseRetryAfter(response: response, now: currentDate)
                ?? currentDate.addingTimeInterval(Self.defaultRateLimitBackoff)
            return .rateLimited(retryAfter: retryAfter)
        default:
            return .error("Claude API returned HTTP \(response.statusCode).")
        }
    }

    // MARK: - Credentials

    func resolveAccessToken(sourcePath: String?, allowInteraction: Bool = false) -> ClaudeKeychainLookup {
        guard let configDir = resolvedConfigDirectory(sourcePath: sourcePath) else {
            return .notFound
        }
        let credentialsURL = configDir.appendingPathComponent(".credentials.json", isDirectory: false)
        if let data = AIUsageSafeIO.readRegularFile(at: credentialsURL),
           let token = Self.extractAccessToken(from: data)
        {
            return .token(token)
        }
        let service = Self.keychainServiceName(forCustomPath: sourcePath)
        return keychainReader(service, allowInteraction)
    }

    private func resolvedConfigDirectory(sourcePath: String?) -> URL? {
        if let raw = sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let normalized = AIUsageSafeIO.normalizedAbsolutePath(raw) else { return nil }
            return URL(fileURLWithPath: normalized, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".claude", isDirectory: true).standardizedFileURL
    }

    /// Claude Code stores default credentials under `"Claude Code-credentials"` and custom
    /// `CLAUDE_CONFIG_DIR` profiles under `"Claude Code-credentials-<8-char sha256 prefix>"`.
    public static func keychainServiceName(forCustomPath sourcePath: String?) -> String {
        guard let normalized = AIUsageSafeIO.normalizedAbsolutePath(sourcePath) else {
            return defaultKeychainService
        }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(defaultKeychainService)-\(hex.prefix(8))"
    }

    public static func extractAccessToken(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let oauth = json["claudeAiOauth"] as? [String: Any],
           let token = AIUsageSafeIO.sanitizeHeaderToken(
               (oauth["accessToken"] as? String) ?? (oauth["access_token"] as? String))
        {
            return token
        }
        if let token = AIUsageSafeIO.sanitizeHeaderToken(
            (json["accessToken"] as? String) ?? (json["access_token"] as? String))
        {
            return token
        }
        return nil
    }

    /// Reads a Claude Code Keychain entry. When `allowInteraction` is `false` (background refresh),
    /// skips macOS Keychain prompts and reports `.interactionRequired` if the item exists but needs
    /// one-time user approval.
    public static func readKeychainToken(service: String, allowInteraction: Bool) -> ClaudeKeychainLookup {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled {
            return .interactionRequired
        }
        guard status == errSecSuccess, let data = result as? Data else {
            return .notFound
        }
        if let token = extractAccessToken(from: data) {
            return .token(token)
        }
        if let raw = AIUsageSafeIO.sanitizeHeaderToken(String(data: data, encoding: .utf8)),
           !raw.hasPrefix("{")
        {
            return .token(raw)
        }
        return .notFound
    }

    // MARK: - Parsing

    public static func parseUsageWindows(from data: Data) throws -> [AIUsageWindow] {
        let decoded = try JSONDecoder().decode(OAuthUsageResponse.self, from: data)
        var windows: [AIUsageWindow] = []
        if let fiveHour = decoded.fiveHour, let pct = fiveHour.utilization {
            windows.append(AIUsageWindow(
                id: "five_hour",
                label: "5h session",
                usedPercent: pct,
                resetsAt: parseISO8601(fiveHour.resetsAt)))
        }
        if let sevenDay = decoded.sevenDay, let pct = sevenDay.utilization {
            windows.append(AIUsageWindow(
                id: "seven_day",
                label: "7d weekly",
                usedPercent: pct,
                resetsAt: parseISO8601(sevenDay.resetsAt)))
        }
        if let sonnet = decoded.sevenDaySonnet, let pct = sonnet.utilization {
            windows.append(AIUsageWindow(
                id: "seven_day_sonnet",
                label: "7d Sonnet",
                usedPercent: pct,
                resetsAt: parseISO8601(sonnet.resetsAt)))
        }
        if let opus = decoded.sevenDayOpus, let pct = opus.utilization {
            windows.append(AIUsageWindow(
                id: "seven_day_opus",
                label: "7d Opus",
                usedPercent: pct,
                resetsAt: parseISO8601(opus.resetsAt)))
        }
        return windows
    }

    static func parseRetryAfter(response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        if let seconds = TimeInterval(raw), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(min(seconds, 86_400))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return min(date, now.addingTimeInterval(86_400))
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    private struct OAuthUsageResponse: Decodable {
        let fiveHour: UsageWindowPayload?
        let sevenDay: UsageWindowPayload?
        let sevenDaySonnet: UsageWindowPayload?
        let sevenDayOpus: UsageWindowPayload?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
            case sevenDaySonnet = "seven_day_sonnet"
            case sevenDayOpus = "seven_day_opus"
        }
    }

    private struct UsageWindowPayload: Decodable {
        let utilization: Double?
        let resetsAt: String?

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
    }
}
