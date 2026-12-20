import Darwin
import Foundation

public enum AntigravityUsageFetchOutcome: Equatable, Sendable {
    case loaded(AIUsageSnapshot)
    case notConfigured
    case needsKeychainAccess
    case needsSignIn(String)
    case error(String)
}

public enum AntigravityKeychainLookup: Equatable, Sendable {
    case credentials(accessToken: String, email: String?)
    case interactionRequired
    case notFound
}

public struct AntigravityLocalEndpoint: Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public let csrfToken: String?

    public init(host: String = "127.0.0.1", port: UInt16, csrfToken: String? = nil) {
        self.host = host
        self.port = port
        self.csrfToken = csrfToken
    }
}

/// Fetches Gemini (Antigravity) quota either from a configured OAuth credentials JSON file
/// (Google Cloud Code Assist API) or from a locally running `agy` / Antigravity language server
/// over `127.0.0.1` discovered via `libproc`.
public struct AntigravityUsageFetcher: Sendable {
    public typealias LocalEndpointDiscovery = @Sendable () -> [AntigravityLocalEndpoint]
    public typealias KeychainCredentialsReader = @Sendable (_ allowInteraction: Bool) async -> AntigravityKeychainLookup

    private static let getUserStatusPath = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
    private static let loadCodeAssistURL = URL(
        string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    private static let remoteSummaryURL = URL(
        string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!
    private static let remoteModelsURL = URL(
        string: "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels")!
    private static let keychainService = "gemini"
    private static let keychainAccount = "antigravity"
    private static let goKeyringPrefix = "go-keyring-base64:"
    private static let userAgent: String = {
        #if arch(arm64)
        "antigravity/hub/2.38.0 darwin/arm64"
        #else
        "antigravity/hub/2.38.0 darwin/amd64"
        #endif
    }()

    private let remoteTransport: any AIUsageHTTPTransport
    private let loopbackTransport: any AIUsageHTTPTransport
    private let localEndpointDiscovery: LocalEndpointDiscovery
    private let keychainReader: KeychainCredentialsReader
    private let homeDirectory: URL
    private let now: @Sendable () -> Date

    public init(
        remoteTransport: any AIUsageHTTPTransport,
        loopbackTransport: any AIUsageHTTPTransport,
        localEndpointDiscovery: @escaping LocalEndpointDiscovery = AntigravityUsageFetcher.discoverLocalAntigravityEndpoints,
        keychainReader: @escaping KeychainCredentialsReader = AntigravityUsageFetcher.readKeychainCredentials(allowInteraction:),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.remoteTransport = remoteTransport
        self.loopbackTransport = loopbackTransport
        self.localEndpointDiscovery = localEndpointDiscovery
        self.keychainReader = keychainReader
        self.homeDirectory = homeDirectory
        self.now = now
    }

    public func fetch(account: AIAccountConfig, allowKeychainInteraction: Bool = false) async -> AntigravityUsageFetchOutcome {
        // 1. Custom path: short-circuit cleanly if configured (never fall back to default Keychain/loopback).
        if let customPath = account.sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines), !customPath.isEmpty {
            guard let credsURL = resolveOAuthCredentialsURL(sourcePath: customPath) else {
                return .notConfigured
            }
            return await fetchRemoteFile(credentialsURL: credsURL, account: account)
        }

        var authFailure: AntigravityUsageFetchOutcome?

        // 2. Default auto-discovered account: try default oauth_creds.json only when it yields a valid token.
        if let credsURL = resolveOAuthCredentialsURL(sourcePath: nil),
           let data = AIUsageSafeIO.readRegularFile(at: credsURL),
           let creds = try? JSONDecoder().decode(OAuthCredentialsFile.self, from: data),
           let accessToken = AIUsageSafeIO.sanitizeHeaderToken(creds.resolvedAccessToken)
        {
            let outcome = await fetchRemote(
                accessToken: accessToken,
                storedProjectID: creds.resolvedProjectID,
                email: creds.resolvedEmail,
                account: account)
            switch outcome {
            case .needsSignIn:
                authFailure = outcome
            case .loaded, .notConfigured, .needsKeychainAccess, .error:
                return outcome
            }
        }

        // 3. Default auto-discovered account: read `agy` OAuth credentials from macOS Keychain.
        switch await keychainReader(allowKeychainInteraction) {
        case .credentials(let accessToken, let email):
            let outcome = await fetchRemote(
                accessToken: accessToken,
                storedProjectID: nil,
                email: email,
                account: account)
            switch outcome {
            case .needsSignIn:
                authFailure = outcome
            case .loaded, .notConfigured, .needsKeychainAccess, .error:
                return outcome
            }
        case .interactionRequired:
            return .needsKeychainAccess
        case .notFound:
            break
        }

        // 4. Fallback: probe locally running Antigravity Desktop loopback ports.
        let endpoints = localEndpointDiscovery()
        if !endpoints.isEmpty {
            let outcome = await fetchFromLocalEndpoints(endpoints, account: account)
            switch outcome {
            case .notConfigured:
                break
            case .loaded, .needsKeychainAccess, .needsSignIn, .error:
                return outcome
            }
        }
        return authFailure ?? .notConfigured
    }

    // MARK: - Remote OAuth path

    private func resolveOAuthCredentialsURL(sourcePath: String?) -> URL? {
        if let raw = sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let normalized = AIUsageSafeIO.normalizedAbsolutePath(raw) else { return nil }
            return URL(fileURLWithPath: normalized)
        }
        return homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("oauth_creds.json", isDirectory: false)
            .standardizedFileURL
    }

    private func fetchRemoteFile(credentialsURL: URL, account: AIAccountConfig) async -> AntigravityUsageFetchOutcome {
        guard let data = AIUsageSafeIO.readRegularFile(at: credentialsURL),
              let creds = try? JSONDecoder().decode(OAuthCredentialsFile.self, from: data),
              let accessToken = AIUsageSafeIO.sanitizeHeaderToken(creds.resolvedAccessToken)
        else {
            return .notConfigured
        }
        return await fetchRemote(
            accessToken: accessToken,
            storedProjectID: creds.resolvedProjectID,
            email: creds.resolvedEmail,
            account: account)
    }

    private func fetchRemote(
        accessToken: String,
        storedProjectID: String?,
        email: String?,
        account: AIAccountConfig
    ) async -> AntigravityUsageFetchOutcome {
        var projectID = storedProjectID
        var planName: String?

        // Resolve project ID and subscription tier via loadCodeAssist when needed.
        var loadRequest = URLRequest(url: Self.loadCodeAssistURL)
        loadRequest.httpMethod = "POST"
        loadRequest.timeoutInterval = 15
        loadRequest.cachePolicy = .reloadIgnoringLocalCacheData
        loadRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        loadRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loadRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        loadRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        loadRequest.httpBody = Data(
            #"{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8)

        if let (loadData, loadResponse) = try? await remoteTransport.send(loadRequest) {
            if loadResponse.statusCode == 401 || loadResponse.statusCode == 403 {
                return .needsSignIn("Sign in to Antigravity again.")
            }
            if (200..<300).contains(loadResponse.statusCode),
               let info = Self.parseLoadCodeAssist(loadData)
            {
                projectID = projectID ?? info.projectID
                planName = info.planName
            }
        } else if Task.isCancelled {
            return .error("Cancelled")
        }

        let body: [String: Any] = projectID.map { ["project": $0] } ?? [:]
        let bodyData = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)

        // 1. Prefer retrieveUserQuotaSummary, which reports real 5h and weekly quota buckets.
        var summaryRequest = URLRequest(url: Self.remoteSummaryURL)
        summaryRequest.httpMethod = "POST"
        summaryRequest.timeoutInterval = 10
        summaryRequest.cachePolicy = .reloadIgnoringLocalCacheData
        summaryRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        summaryRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        summaryRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        summaryRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        summaryRequest.httpBody = bodyData

        if let (summaryData, summaryResponse) = try? await remoteTransport.send(summaryRequest),
           (200..<300).contains(summaryResponse.statusCode),
           let summaryWindows = try? Self.parseQuotaSummaryResponse(summaryData),
           !summaryWindows.isEmpty
        {
            return .loaded(AIUsageSnapshot(
                accountID: account.id,
                provider: .antigravity,
                accountLabel: account.label,
                accountEmail: email,
                planName: planName,
                windows: summaryWindows,
                fetchedAt: now()))
        } else if Task.isCancelled {
            return .error("Cancelled")
        }

        // 2. Fallback to fetchAvailableModels when retrieveUserQuotaSummary is unavailable.
        var request = URLRequest(url: Self.remoteModelsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = bodyData

        let responseData: Data
        let response: HTTPURLResponse
        do {
            (responseData, response) = try await remoteTransport.send(request)
        } catch is CancellationError {
            return .error("Cancelled")
        } catch {
            return .error("Couldn't reach Antigravity API.")
        }

        switch response.statusCode {
        case 200..<300:
            do {
                let windows = try Self.parseRemoteModelsResponse(responseData)
                return .loaded(AIUsageSnapshot(
                    accountID: account.id,
                    provider: .antigravity,
                    accountLabel: account.label,
                    accountEmail: email,
                    planName: planName,
                    windows: windows,
                    fetchedAt: now()))
            } catch {
                return .error("Couldn't parse Antigravity quota response.")
            }
        case 401, 403:
            return .needsSignIn("Sign in to Antigravity again.")
        default:
            return .error("Antigravity API returned HTTP \(response.statusCode).")
        }
    }

    // MARK: - Keychain (`agy` go-keyring-base64)

    public static func readKeychainCredentials(allowInteraction: Bool) async -> AntigravityKeychainLookup {
        switch await AIUsageSafeIO.readKeychainItem(
            service: keychainService,
            account: keychainAccount,
            allowInteraction: allowInteraction)
        {
        case .interactionRequired:
            return .interactionRequired
        case .notFound:
            return .notFound
        case .data(let data):
            guard let parsed = parseGoKeyringPayload(data) else {
                return .notFound
            }
            return .credentials(accessToken: parsed.accessToken, email: parsed.email)
        }
    }

    public static func parseGoKeyringPayload(_ data: Data) -> (accessToken: String, email: String?)? {
        let jsonData: Data
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           raw.hasPrefix(goKeyringPrefix)
        {
            let base64 = String(raw.dropFirst(goKeyringPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let decoded = Data(base64Encoded: base64) else { return nil }
            jsonData = decoded
        } else {
            jsonData = data
        }
        guard let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }
        let tokenObject = object["token"] as? [String: Any]
        let accessToken = (tokenObject?["access_token"] as? String)
            ?? (object["access_token"] as? String)
            ?? (object["accessToken"] as? String)
        guard let trimmedToken = AIUsageSafeIO.sanitizeHeaderToken(accessToken) else { return nil }
        let email = ((object["id_token_email"] as? String) ?? (object["email"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmedToken, (email?.isEmpty == false) ? email : nil)
    }

    static func parseLoadCodeAssist(_ data: Data) -> (projectID: String?, planName: String?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let projectID: String?
        if let direct = object["cloudaicompanionProject"] as? String, !direct.isEmpty {
            projectID = direct
        } else if let nested = object["cloudaicompanionProject"] as? [String: Any],
                  let id = nested["id"] as? String, !id.isEmpty
        {
            projectID = id
        } else {
            projectID = nil
        }
        let paidName = (object["paidTier"] as? [String: Any])?["name"] as? String
        let currentName = (object["currentTier"] as? [String: Any])?["name"] as? String
        let planName = [paidName, currentName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return (projectID, planName)
    }

    // MARK: - Local loopback path

    private func fetchFromLocalEndpoints(
        _ endpoints: [AntigravityLocalEndpoint],
        account: AIAccountConfig
    ) async -> AntigravityUsageFetchOutcome {
        let body = Data(
            #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","ideVersion":"unknown","locale":"en"}}"#
                .utf8)
        for endpoint in endpoints {
            if Task.isCancelled { return .error("Cancelled") }
            let urlHost = (endpoint.host.contains(":") && !endpoint.host.hasPrefix("["))
                ? "[\(endpoint.host)]"
                : endpoint.host
            guard let url = URL(string: "https://\(urlHost):\(endpoint.port)\(Self.getUserStatusPath)") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 4
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            if let csrfToken = AIUsageSafeIO.sanitizeHeaderToken(endpoint.csrfToken) {
                request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            }
            request.httpBody = body

            guard let (data, response) = try? await loopbackTransport.send(request) else {
                if Task.isCancelled { return .error("Cancelled") }
                continue
            }
            guard (200..<300).contains(response.statusCode),
                  let parsed = try? Self.parseLocalUserStatusResponse(data)
            else {
                continue
            }

            return .loaded(AIUsageSnapshot(
                accountID: account.id,
                provider: .antigravity,
                accountLabel: account.label,
                accountEmail: parsed.email,
                planName: parsed.planName,
                windows: parsed.windows,
                fetchedAt: now()))
        }
        return .notConfigured
    }

    // MARK: - Parsing

    public struct LocalUserStatusParsed: Equatable, Sendable {
        public let email: String?
        public let planName: String?
        public let windows: [AIUsageWindow]
    }

    public static func parseLocalUserStatusResponse(_ data: Data) throws -> LocalUserStatusParsed {
        let response = try JSONDecoder().decode(LocalUserStatusResponse.self, from: data)
        guard let userStatus = response.userStatus else {
            throw AntigravityParseError.missingUserStatus
        }
        let configs = userStatus.cascadeModelConfigData?.clientModelConfigs ?? []
        let models = configs.compactMap { config -> ModelQuota? in
            guard let fraction = config.quotaInfo?.remainingFraction, fraction.isFinite else { return nil }
            let modelID = config.modelOrAlias?.model ?? config.modelOrAlias?.alias ?? ""
            let label = config.label ?? modelID
            guard !modelID.isEmpty || !label.isEmpty else { return nil }
            return ModelQuota(
                label: label,
                modelID: modelID,
                remainingFraction: min(max(fraction, 0), 1),
                resetTime: AIUsageSafeIO.parseISO8601(config.quotaInfo?.resetTime))
        }
        let windows = groupIntoWindows(models)
        let planName = userStatus.userTier?.preferredName ?? userStatus.planStatus?.planInfo?.preferredName
        return LocalUserStatusParsed(email: userStatus.email, planName: planName, windows: windows)
    }

    public static func parseQuotaSummaryResponse(_ data: Data) throws -> [AIUsageWindow] {
        let response = try JSONDecoder().decode(QuotaSummaryResponse.self, from: data)
        var windows: [AIUsageWindow] = []
        for (groupIndex, group) in (response.groups ?? []).enumerated() {
            let groupTitle = shortGroupLabel(group.displayName)
            let buckets = (group.buckets ?? []).filter { $0.disabled != true }
            // Put 5h before weekly within each group for glanceability.
            let ordered = buckets.sorted { lhs, rhs in
                windowSortOrder(lhs.window) < windowSortOrder(rhs.window)
            }
            for (bucketIndex, bucket) in ordered.enumerated() {
                guard let fraction = bucket.remainingFraction, fraction.isFinite else { continue }
                let clamped = min(max(fraction, 0), 1)
                let windowSuffix = shortWindowLabel(bucket.window, fallback: bucket.displayName)
                let label = groupTitle.isEmpty ? windowSuffix : "\(groupTitle) · \(windowSuffix)"
                windows.append(AIUsageWindow(
                    id: bucket.bucketId ?? "\(groupIndex)-\(bucketIndex)-\(groupTitle)-\(windowSuffix)",
                    label: label,
                    usedPercent: (1.0 - clamped) * 100.0,
                    resetsAt: AIUsageSafeIO.parseISO8601(bucket.resetTime)))
            }
        }
        return windows
    }

    private static func shortGroupLabel(_ displayName: String?) -> String {
        guard let raw = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        let lower = raw.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("claude") || lower.contains("gpt") { return "Claude & GPT" }
        return raw
    }

    private static func shortWindowLabel(_ window: String?, fallback: String?) -> String {
        switch window?.lowercased() {
        case "5h": return "5h"
        case "weekly": return "Weekly"
        default:
            let trimmed = fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Quota" : trimmed
        }
    }

    private static func windowSortOrder(_ window: String?) -> Int {
        switch window?.lowercased() {
        case "5h": 0
        case "weekly": 1
        default: 2
        }
    }

    public static func parseRemoteModelsResponse(_ data: Data) throws -> [AIUsageWindow] {
        let response = try JSONDecoder().decode(RemoteModelsResponse.self, from: data)
        let models = (response.models ?? [:]).compactMap { (modelID, entry) -> ModelQuota? in
            guard let fraction = entry.quotaInfo?.remainingFraction, fraction.isFinite else { return nil }
            return ModelQuota(
                label: entry.displayName ?? modelID,
                modelID: modelID,
                remainingFraction: min(max(fraction, 0), 1),
                resetTime: AIUsageSafeIO.parseISO8601(entry.quotaInfo?.resetTime))
        }
        return groupIntoWindows(models)
    }

    /// Groups model-level quotas into two clear pools: Gemini models and Claude & GPT models,
    /// using the lowest remaining fraction (highest usage) in each pool.
    static func groupIntoWindows(_ models: [ModelQuota]) -> [AIUsageWindow] {
        var geminiLowest: ModelQuota?
        var claudeGPTLowest: ModelQuota?

        for model in models {
            let haystack = "\(model.modelID) \(model.label)".lowercased()
            if haystack.contains("gemini") {
                if isMoreUrgent(model, than: geminiLowest) {
                    geminiLowest = model
                }
            } else if haystack.contains("claude") || haystack.contains("gpt") || haystack.contains("opus") || haystack.contains("sonnet") {
                if isMoreUrgent(model, than: claudeGPTLowest) {
                    claudeGPTLowest = model
                }
            }
        }

        var windows: [AIUsageWindow] = []
        if let gemini = geminiLowest {
            windows.append(AIUsageWindow(
                id: "gemini",
                label: "Gemini models",
                usedPercent: (1.0 - gemini.remainingFraction) * 100.0,
                resetsAt: gemini.resetTime))
        }
        if let thirdParty = claudeGPTLowest {
            windows.append(AIUsageWindow(
                id: "claude_gpt",
                label: "Claude & GPT",
                usedPercent: (1.0 - thirdParty.remainingFraction) * 100.0,
                resetsAt: thirdParty.resetTime))
        }
        return windows
    }

    private static func isMoreUrgent(_ candidate: ModelQuota, than current: ModelQuota?) -> Bool {
        guard let current else { return true }
        if candidate.remainingFraction != current.remainingFraction {
            return candidate.remainingFraction < current.remainingFraction
        }
        switch (candidate.resetTime, current.resetTime) {
        case (let lhs?, let rhs?) where lhs != rhs:
            return lhs < rhs
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return candidate.modelID < current.modelID
        }
    }

    // MARK: - Loopback process port discovery (libproc, no subprocesses)

    public static func discoverLocalAntigravityEndpoints() -> [AntigravityLocalEndpoint] {
        let uid = getuid()
        let count = proc_listpids(UInt32(PROC_RUID_ONLY), uid, nil, 0)
        guard count > 0 else { return [] }
        let capacity = Int(count) / MemoryLayout<pid_t>.stride + 16
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = proc_listpids(UInt32(PROC_RUID_ONLY), uid, &pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return [] }
        let pidCount = Int(bytes) / MemoryLayout<pid_t>.stride

        var endpoints: [AntigravityLocalEndpoint] = []
        var seen: Set<String> = []
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for index in 0..<pidCount {
            let pid = pids[index]
            guard pid > 0 else { continue }
            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard pathLen > 0 else { continue }
            let pathBytes = pathBuffer.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }
            let path = String(decoding: pathBytes, as: UTF8.self).lowercased()
            let basename = URL(fileURLWithPath: path).lastPathComponent
            let isAntigravityServer = basename == "agy"
                || (basename.hasPrefix("language_server") && path.contains("antigravity"))
            guard isAntigravityServer else { continue }

            let listeners = listeningLoopbackTCPPorts(for: pid)
            guard !listeners.isEmpty else { continue }
            let csrfToken = extractCSRFToken(for: pid)
            for listener in listeners where seen.insert("\(listener.host):\(listener.port)").inserted {
                endpoints.append(AntigravityLocalEndpoint(host: listener.host, port: listener.port, csrfToken: csrfToken))
            }
        }
        return endpoints.sorted { ($0.port, $0.host) < ($1.port, $1.host) }
    }

    /// Reads `KERN_PROCARGS2` for a user-owned process to extract `--csrf_token` from argv or
    /// `ANTIGRAVITY_SERVER_CSRF_TOKEN` from envp without spawning a subprocess.
    private static func extractCSRFToken(for pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else {
            return nil
        }
        return parseProcArgs2CSRFToken(Array(buffer.prefix(size)))
    }

    static func parseProcArgs2CSRFToken(_ buffer: [UInt8]) -> String? {
        guard buffer.count > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0 else { return nil }
        var cursor = MemoryLayout<Int32>.size
        let end = buffer.count
        // Skip exec_path and trailing NUL padding before argv[0].
        while cursor < end && buffer[cursor] != 0 { cursor += 1 }
        while cursor < end && buffer[cursor] == 0 { cursor += 1 }

        var entries: [String] = []
        while cursor < end {
            let start = cursor
            while cursor < end && buffer[cursor] != 0 { cursor += 1 }
            entries.append(String(decoding: buffer[start..<cursor], as: UTF8.self))
            cursor += 1
        }

        let argvCount = min(argc, entries.count)
        for index in 0..<argvCount {
            let entry = entries[index]
            if entry == "--csrf_token", index + 1 < argvCount {
                let candidate = entries[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty, !candidate.hasPrefix("-") { return candidate }
            } else if entry.hasPrefix("--csrf_token=") {
                let candidate = String(entry.dropFirst("--csrf_token=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
        }
        for entry in entries.dropFirst(argvCount) where entry.hasPrefix("ANTIGRAVITY_SERVER_CSRF_TOKEN=") {
            let candidate = String(entry.dropFirst("ANTIGRAVITY_SERVER_CSRF_TOKEN=".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { return candidate }
        }
        return nil
    }

    private static func listeningLoopbackTCPPorts(for pid: pid_t) -> [(host: String, port: UInt16)] {
        let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard fdBytes > 0 else { return [] }
        let fdSize = MemoryLayout<proc_fdinfo>.stride
        let fdCount = Int(fdBytes) / fdSize + 16
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
        let actualBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fdCount * fdSize))
        guard actualBytes > 0 else { return [] }
        let actualCount = Int(actualBytes) / fdSize

        var listeners: [(host: String, port: UInt16)] = []
        for index in 0..<actualCount {
            let fd = fds[index]
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }
            var socketInfo = socket_fdinfo()
            let infoSize = Int32(MemoryLayout<socket_fdinfo>.stride)
            let readBytes = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socketInfo, infoSize)
            guard readBytes == infoSize else { continue }
            guard socketInfo.psi.soi_kind == SOCKINFO_TCP else { continue }
            guard socketInfo.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let family = socketInfo.psi.soi_family
            let ini = socketInfo.psi.soi_proto.pri_tcp.tcpsi_ini
            let host: String?
            if family == AF_INET {
                let addr = UInt32(bigEndian: ini.insi_laddr.ina_46.i46a_addr4.s_addr)
                host = (addr == INADDR_LOOPBACK || addr == INADDR_ANY) ? "127.0.0.1" : nil
            } else if family == AF_INET6 {
                var v6 = ini.insi_laddr.ina_6
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                let str = inet_ntop(AF_INET6, &v6, &buf, socklen_t(INET6_ADDRSTRLEN)).map { String(cString: $0) }
                host = (str == "::1" || str == "::") ? "::1" : nil
            } else {
                host = nil
            }
            guard let host else { continue }
            let rawPort = ini.insi_lport
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: rawPort))
            if port > 0 {
                listeners.append((host: host, port: port))
            }
        }
        return listeners
    }

    // MARK: - Internal types

    struct ModelQuota {
        let label: String
        let modelID: String
        let remainingFraction: Double
        let resetTime: Date?
    }

    private enum AntigravityParseError: Error {
        case missingUserStatus
    }

    private struct OAuthCredentialsFile: Decodable {
        let accessTokenSnake: String?
        let accessTokenCamel: String?
        let email: String?
        let projectIDSnake: String?
        let projectIDCamel: String?

        var resolvedAccessToken: String? {
            let candidate = accessTokenSnake ?? accessTokenCamel
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        var resolvedProjectID: String? {
            let candidate = projectIDSnake ?? projectIDCamel
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        var resolvedEmail: String? {
            let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        enum CodingKeys: String, CodingKey {
            case accessTokenSnake = "access_token"
            case accessTokenCamel = "accessToken"
            case email
            case projectIDSnake = "project_id"
            case projectIDCamel = "projectId"
        }
    }

    private struct LocalUserStatusResponse: Decodable {
        let userStatus: LocalUserStatus?
    }

    private struct LocalUserStatus: Decodable {
        let email: String?
        let userTier: LocalUserTier?
        let planStatus: LocalPlanStatus?
        let cascadeModelConfigData: LocalModelConfigData?
    }

    private struct LocalUserTier: Decodable {
        let name: String?
        var preferredName: String? {
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }
    }

    private struct LocalPlanStatus: Decodable {
        let planInfo: LocalPlanInfo?
    }

    private struct LocalPlanInfo: Decodable {
        let planDisplayName: String?
        let displayName: String?
        let planName: String?
        var preferredName: String? {
            for candidate in [planDisplayName, displayName, planName] {
                if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    return trimmed
                }
            }
            return nil
        }
    }

    private struct LocalModelConfigData: Decodable {
        let clientModelConfigs: [LocalModelConfig]?
    }

    private struct LocalModelConfig: Decodable {
        let label: String?
        let modelOrAlias: LocalModelAlias?
        let quotaInfo: LocalQuotaInfo?
    }

    private struct LocalModelAlias: Decodable {
        let model: String?
        let alias: String?
    }

    private struct LocalQuotaInfo: Decodable {
        let remainingFraction: Double?
        let resetTime: String?
    }

    private struct QuotaSummaryResponse: Decodable {
        let groups: [QuotaSummaryGroup]?
    }

    private struct QuotaSummaryGroup: Decodable {
        let displayName: String?
        let buckets: [QuotaSummaryBucket]?
    }

    private struct QuotaSummaryBucket: Decodable {
        let bucketId: String?
        let displayName: String?
        let window: String?
        let resetTime: String?
        let disabled: Bool?
        let remainingFraction: Double?
    }

    private struct RemoteModelsResponse: Decodable {
        let models: [String: RemoteModelEntry]?
    }

    private struct RemoteModelEntry: Decodable {
        let displayName: String?
        let quotaInfo: LocalQuotaInfo?
    }
}
