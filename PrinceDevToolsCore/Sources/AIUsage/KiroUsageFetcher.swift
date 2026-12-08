import CCloudLoginsSQLite
import Foundation

public enum KiroUsageFetchOutcome: Equatable, Sendable {
    case loaded(AIUsageSnapshot)
    case notConfigured
    case needsSignIn(String)
    case error(String)
}

/// Fetches Kiro credit and overage usage from `AmazonCodeWhispererService.GetUsageLimits` using
/// a read-only SQLite open of `kiro-cli`'s `data.sqlite3`.
public struct KiroUsageFetcher: Sendable {
    private static let profileEndpoints: [String: URL] = [
        "us-east-1": URL(string: "https://codewhisperer.us-east-1.amazonaws.com/")!,
        "eu-central-1": URL(string: "https://q.eu-central-1.amazonaws.com/")!,
    ]
    private static let targetHeader = "AmazonCodeWhispererService.GetUsageLimits"
    private static let contentType = "application/x-amz-json-1.0"
    private static let creditResource = "CREDIT"
    private static let resetRange: ClosedRange<Double> = 1_000_000_000...4_102_444_800

    private let transport: any AIUsageHTTPTransport
    private let homeDirectory: URL
    private let now: @Sendable () -> Date

    public init(
        transport: any AIUsageHTTPTransport,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.transport = transport
        self.homeDirectory = homeDirectory
        self.now = now
    }

    public func fetch(account: AIAccountConfig) async -> KiroUsageFetchOutcome {
        guard let dbURL = Self.databaseURL(sourcePath: account.sourcePath, homeDirectory: homeDirectory),
              AIUsageSafeIO.isSafeRegularFile(at: dbURL)
        else {
            return .notConfigured
        }

        let identity: KiroIdentity
        do {
            identity = try Self.readIdentity(databaseURL: dbURL)
        } catch KiroIdentityError.noToken {
            return .notConfigured
        } catch let error as KiroIdentityError {
            return .error(error.message)
        } catch {
            return .error("Couldn't read Kiro CLI state.")
        }

        let endpoint: URL
        do {
            endpoint = try Self.usageEndpoint(profileARN: identity.profileARN)
        } catch {
            return .error("Unsupported Kiro profile region.")
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(Self.targetHeader, forHTTPHeaderField: "X-Amz-Target")
        request.setValue("Bearer \(identity.accessToken)", forHTTPHeaderField: "Authorization")
        let bodyObject: [String: Any] = identity.profileARN.map { ["profileArn": $0] } ?? [:]
        request.httpBody = try? JSONSerialization.data(withJSONObject: bodyObject)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            return .error("Cancelled")
        } catch {
            return .error("Couldn't reach Kiro usage API.")
        }

        switch response.statusCode {
        case 200..<300:
            do {
                let windows = try Self.parseUsageWindows(from: data)
                return .loaded(AIUsageSnapshot(
                    accountID: account.id,
                    provider: .kiro,
                    accountLabel: account.label,
                    accountEmail: nil,
                    planName: nil,
                    windows: windows,
                    fetchedAt: now()))
            } catch {
                return .error("Couldn't parse Kiro usage response.")
            }
        case 401, 403:
            return .needsSignIn("Sign in to Kiro CLI again.")
        default:
            return .error("Kiro API returned HTTP \(response.statusCode).")
        }
    }

    // MARK: - Paths and ARN validation

    public static func databaseURL(
        sourcePath: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        if let raw = sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let normalized = AIUsageSafeIO.normalizedAbsolutePath(raw) else { return nil }
            let url = URL(fileURLWithPath: normalized)
            if url.pathExtension.lowercased() == "sqlite3" || url.pathExtension.lowercased() == "db" {
                return url.standardizedFileURL
            }
            return url.appendingPathComponent("data.sqlite3", isDirectory: false).standardizedFileURL
        }
        return homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("kiro-cli", isDirectory: true)
            .appendingPathComponent("data.sqlite3", isDirectory: false)
            .standardizedFileURL
    }

    public static func usageEndpoint(profileARN: String?) throws -> URL {
        guard let profileARN else {
            return profileEndpoints["us-east-1"]!
        }
        let parts = profileARN.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false)
        guard parts.count == 6,
              parts[0] == "arn",
              parts[1] == "aws",
              parts[2] == "codewhisperer",
              parts[5].hasPrefix("profile/"),
              parts[5].count > "profile/".count,
              profileARN.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let endpoint = profileEndpoints[String(parts[3])]
        else {
            throw KiroIdentityError.invalidProfileARN
        }
        return endpoint
    }

    // MARK: - SQLite credentials

    public struct KiroIdentity: Equatable, Sendable {
        public let accessToken: String
        public let profileARN: String?
    }

    public enum KiroIdentityError: Error, Equatable, Sendable {
        case noToken
        case invalidProfileARN
        case databaseError(String)

        var message: String {
            switch self {
            case .noToken: "No Kiro CLI token found."
            case .invalidProfileARN: "Unsupported Kiro profile ARN."
            case .databaseError(let detail): "Kiro database error: \(detail)"
            }
        }
    }

    public static func readIdentity(databaseURL: URL) throws -> KiroIdentity {
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open"
            if let db { sqlite3_close(db) }
            throw KiroIdentityError.databaseError(message)
        }
        defer { sqlite3_close(db) }
        guard cloud_logins_sqlite_enable_defensive(db) == SQLITE_OK else {
            throw KiroIdentityError.databaseError("defensive mode failed")
        }
        sqlite3_busy_timeout(db, 250)

        let tokenQueries = [
            "SELECT value FROM auth_kv WHERE key = 'kirocli:odic:token'",
            "SELECT value FROM auth_kv WHERE key = 'kirocli:social:token'",
            "SELECT value FROM auth_kv WHERE key = 'kirocli:external-idp:token'",
            "SELECT value FROM auth_kv WHERE key LIKE 'kirocli:%:token' ORDER BY key",
        ]
        var resolvedToken: String?
        for sql in tokenQueries {
            if let token = try queryFirstValidToken(db: db, sql: sql) {
                resolvedToken = token
                break
            }
        }
        guard let accessToken = resolvedToken else {
            throw KiroIdentityError.noToken
        }

        let profileJSON = try queryOptionalValue(
            db: db,
            sql: "SELECT value FROM state WHERE key = 'api.codewhisperer.profile'")
        let trimmedProfile = profileJSON?.trimmingCharacters(in: .whitespacesAndNewlines)
        let profileARN: String?
        if let trimmedProfile, !trimmedProfile.isEmpty, trimmedProfile != "null" {
            guard let arn = jsonString(in: trimmedProfile, key: "arn") else {
                throw KiroIdentityError.invalidProfileARN
            }
            profileARN = arn
        } else {
            profileARN = nil
        }

        return KiroIdentity(accessToken: accessToken, profileARN: profileARN)
    }

    private static func queryFirstValidToken(db: OpaquePointer, sql: String) throws -> String? {
        var statement: OpaquePointer?
        let prepareCode = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        if prepareCode == SQLITE_ERROR { return nil }
        guard prepareCode == SQLITE_OK, let statement else {
            throw KiroIdentityError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        while true {
            let stepCode = sqlite3_step(statement)
            if stepCode == SQLITE_DONE { return nil }
            guard stepCode == SQLITE_ROW else {
                throw KiroIdentityError.databaseError(String(cString: sqlite3_errmsg(db)))
            }
            if let text = sqlite3_column_text(statement, 0),
               let token = AIUsageSafeIO.sanitizeHeaderToken(jsonString(in: String(cString: text), key: "access_token"))
            {
                return token
            }
        }
    }

    private static func queryOptionalValue(db: OpaquePointer, sql: String) throws -> String? {
        var statement: OpaquePointer?
        let prepareCode = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        if prepareCode == SQLITE_ERROR { return nil }
        guard prepareCode == SQLITE_OK, let statement else {
            throw KiroIdentityError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let stepCode = sqlite3_step(statement)
        if stepCode == SQLITE_DONE { return nil }
        guard stepCode == SQLITE_ROW else {
            throw KiroIdentityError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
        guard let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    private static func jsonString(in json: String, key: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object[key] as? String
        else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Response parsing

    public static func parseUsageWindows(from data: Data) throws -> [AIUsageWindow] {
        let response = try JSONDecoder().decode(UsageLimitsResponse.self, from: data)
        let credits = response.usageBreakdownList.filter { $0.resourceType == Self.creditResource }
        guard credits.count == 1, let credit = credits.first else {
            throw KiroParseError.missingCredits
        }

        guard let planLimit = credit.usageLimitWithPrecision,
              let totalUsed = credit.currentUsageWithPrecision
        else {
            throw KiroParseError.invalidNumbers
        }
        let overageUsed = credit.currentOveragesWithPrecision ?? 0
        guard planLimit.isFinite, planLimit > 0,
              totalUsed.isFinite, totalUsed >= 0,
              overageUsed.isFinite, overageUsed >= 0,
              totalUsed >= overageUsed
        else {
            throw KiroParseError.invalidNumbers
        }

        let planUsed = totalUsed - overageUsed
        let planPercent = min(max((planUsed / planLimit) * 100.0, 0), 100)
        let resetsAt = resetDate(credit.nextDateReset) ?? resetDate(response.nextDateReset)

        var windows: [AIUsageWindow] = [
            AIUsageWindow(
                id: "plan_credits",
                label: "Plan credits",
                usedPercent: planPercent,
                detail: "\(formatCredits(planUsed)) / \(formatCredits(planLimit)) credits",
                resetsAt: resetsAt)
        ]

        if response.overageConfiguration?.overageStatus?.uppercased() == "ENABLED",
           let overageCap = credit.overageCapWithPrecision,
           overageCap.isFinite, overageCap > 0
        {
            let overagePercent = min(max((overageUsed / overageCap) * 100.0, 0), 100)
            windows.append(AIUsageWindow(
                id: "overage_credits",
                label: "Overage",
                usedPercent: overagePercent,
                detail: "\(formatCredits(overageUsed)) / \(formatCredits(overageCap)) credits",
                resetsAt: resetsAt))
        }

        return windows
    }

    private static func resetDate(_ timestamp: Double?) -> Date? {
        guard let timestamp, timestamp.isFinite, resetRange.contains(timestamp) else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    private static func formatCredits(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    private enum KiroParseError: Error {
        case missingCredits
        case invalidNumbers
    }

    private struct UsageLimitsResponse: Decodable {
        let usageBreakdownList: [UsageBreakdown]
        let overageConfiguration: OverageConfiguration?
        let nextDateReset: Double?
    }

    private struct UsageBreakdown: Decodable {
        let resourceType: String
        let currentUsageWithPrecision: Double?
        let usageLimitWithPrecision: Double?
        let currentOveragesWithPrecision: Double?
        let overageCapWithPrecision: Double?
        let nextDateReset: Double?
    }

    private struct OverageConfiguration: Decodable {
        let overageStatus: String?
    }
}
