import Foundation

/// What one live check of a Databricks workspace profile, gcloud account or Azure CLI tenant found.
public enum LiveCheckOutcome: Equatable, Sendable {
    /// The CLI confirmed the login is usable.
    case valid
    /// The CLI's documented no-credentials / reauth-required error.
    case invalid
    /// The check failed for another reason (CLI missing, offline, VPN down, timeout).
    case couldntCheck
    /// Not run: account-level Databricks profile, login running for this CLI, default Azure user
    /// mismatch, or within the 5-minute per-login cooldown.
    case skipped

    /// The result to persist; `nil` for a skipped check, which stores nothing.
    public var result: LiveCheckResult? {
        switch self {
        case .valid: .valid
        case .invalid: .invalid
        case .couldntCheck: .couldntCheck
        case .skipped: nil
        }
    }
}

/// Reads the Azure CLI's profile for live checks and external login detection.
public protocol AzureProfileReading: Sendable {
    /// Every user subscription now; `nil` when the file exists but can't be read or parsed.
    func read() -> AzureProfile?
}

/// Reads `azureProfile.json` in one directory, normally `~/.azure`.
public struct AzureProfileFileReader: AzureProfileReading {
    public let configDirectory: URL

    public init(configDirectory: URL) {
        self.configDirectory = configDirectory
    }

    public func read() -> AzureProfile? {
        try? readAzureProfile(at: azureProfileFile(configDirectory: configDirectory))
    }
}

/// Asks the Databricks CLI whether a workspace profile still has a usable login. Runs
/// `databricks current-user me --profile=<name>` with stdin and stdout to `/dev/null`.
public actor DatabricksChecker {
    private static let authFailure = "error getting token: cache: no cached credentials"

    private let runner: any ProcessRunning
    private let pathResolver: any PathResolving
    private let clock: @Sendable () -> Date
    private let minInterval: TimeInterval
    private let timeout: TimeInterval
    private var lastCheck: [String: Date] = [:]

    public init(
        runner: any ProcessRunning,
        pathResolver: any PathResolving,
        clock: @escaping @Sendable () -> Date = Date.init,
        minInterval: TimeInterval = 300,
        timeout: TimeInterval = 30
    ) {
        self.runner = runner
        self.pathResolver = pathResolver
        self.clock = clock
        self.minInterval = minInterval
        self.timeout = timeout
    }

    public func check(
        profile: String,
        accountLevel: Bool,
        loginRunning: Bool,
        lastAnswerAt: Date? = nil,
        bypassCooldown: Bool = false,
        forcePathRetry: Bool = false
    ) async -> LiveCheckOutcome {
        guard !accountLevel, !loginRunning, CLIIdentifierValidation.isValidIdentifier(profile) else {
            return .skipped
        }
        let now = clock()
        if !bypassCooldown {
            if let last = [lastCheck[profile], lastAnswerAt]
                .compactMap({ $0 })
                .filter({ $0 <= now })
                .max(),
               now.timeIntervalSince(last) < minInterval
            {
                return .skipped
            }
        }
        let previousCheck = lastCheck[profile]
        lastCheck[profile] = now
        let path = await pathResolver.resolvePath(forceRetry: forcePathRetry)
        if Task.isCancelled {
            if lastCheck[profile] == now { lastCheck[profile] = previousCheck }
            return .skipped
        }
        guard let executable = path.locate("databricks") else {
            if lastCheck[profile] == now { lastCheck[profile] = previousCheck }
            return .couldntCheck
        }
        let environment = path.childEnvironment(base: ProcessInfo.processInfo.environment)
        let outcome = await runner.runDiscardingStandardOutput(
            executable: executable,
            arguments: ["current-user", "me", "--profile=\(profile)"],
            environment: environment,
            timeout: .seconds(timeout))
        switch outcome {
        case .exited(0, _):
            return .valid
        case .exited(_, let errors):
            return errors.contains(Self.authFailure) ? .invalid : .couldntCheck
        case .timedOut, .signalled:
            return .couldntCheck
        case .cancelled:
            if lastCheck[profile] == now { lastCheck[profile] = previousCheck }
            return .skipped
        case .launchFailed:
            if lastCheck[profile] == now { lastCheck[profile] = previousCheck }
            return .couldntCheck
        }
    }
}

/// Asks gcloud whether an account still has a usable login. Runs
/// `gcloud config config-helper --force-auth-refresh --account=<email> --format=none` with stdin
/// and stdout to `/dev/null`.
public actor GcloudChecker {
    private static let authFailures = [
        "Reauthentication failed",
        "There was a problem reauthenticating while refreshing",
        "to complete reauthentication",
        "invalid_grant",
        "does not have any valid credentials",
    ]

    private let runner: any ProcessRunning
    private let pathResolver: any PathResolving
    private let clock: @Sendable () -> Date
    private let minInterval: TimeInterval
    private let timeout: TimeInterval
    private var lastCheck: [String: Date] = [:]

    public init(
        runner: any ProcessRunning,
        pathResolver: any PathResolving,
        clock: @escaping @Sendable () -> Date = Date.init,
        minInterval: TimeInterval = 300,
        timeout: TimeInterval = 30
    ) {
        self.runner = runner
        self.pathResolver = pathResolver
        self.clock = clock
        self.minInterval = minInterval
        self.timeout = timeout
    }

    public func check(
        account: String,
        loginRunning: Bool,
        lastAnswerAt: Date? = nil,
        bypassCooldown: Bool = false,
        forcePathRetry: Bool = false
    ) async -> LiveCheckOutcome {
        guard !loginRunning, CLIIdentifierValidation.isValidGcloudAccount(account) else {
            return .skipped
        }
        let now = clock()
        if !bypassCooldown {
            if let last = [lastCheck[account], lastAnswerAt]
                .compactMap({ $0 })
                .filter({ $0 <= now })
                .max(),
               now.timeIntervalSince(last) < minInterval
            {
                return .skipped
            }
        }
        let previousCheck = lastCheck[account]
        lastCheck[account] = now
        let path = await pathResolver.resolvePath(forceRetry: forcePathRetry)
        if Task.isCancelled {
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .skipped
        }
        guard let executable = path.locate("gcloud") else {
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .couldntCheck
        }
        let environment = path.childEnvironment(base: ProcessInfo.processInfo.environment)
        let outcome = await runner.runDiscardingStandardOutput(
            executable: executable,
            arguments: [
                "config", "config-helper", "--force-auth-refresh",
                "--account=\(gcloudAccountEmail(account))", "--format=none",
            ],
            environment: environment,
            timeout: .seconds(timeout))
        switch outcome {
        case .exited(0, _):
            return .valid
        case .exited(_, let errors):
            return Self.authFailures.contains(where: errors.contains) ? .invalid : .couldntCheck
        case .timedOut, .signalled:
            return .couldntCheck
        case .cancelled:
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .skipped
        case .launchFailed:
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .couldntCheck
        }
    }
}

/// Asks the Azure CLI whether a tenant still has a usable login. Runs
/// `az account get-access-token --tenant=<tenantId> --output=none` with stdin and stdout to
/// `/dev/null`, only when the default subscription's `user.name` matches the tracked user.
public actor AzureChecker {
    private static let authFailures = [
        "Can't find token from MSAL cache",
        "does not exist in MSAL token cache",
    ]

    private static let reauthCodes = [
        "AADSTS50173", "AADSTS70008", "AADSTS700082", "AADSTS70043", "AADSTS50078", "AADSTS50076",
        "AADSTS50079", "AADSTS50132", "AADSTS50133",
    ]

    private let runner: any ProcessRunning
    private let pathResolver: any PathResolving
    private let profile: any AzureProfileReading
    private let clock: @Sendable () -> Date
    private let minInterval: TimeInterval
    private let timeout: TimeInterval
    private var lastCheck: [AzureAccount: Date] = [:]

    public init(
        runner: any ProcessRunning,
        pathResolver: any PathResolving,
        profile: any AzureProfileReading,
        clock: @escaping @Sendable () -> Date = Date.init,
        minInterval: TimeInterval = 300,
        timeout: TimeInterval = 30
    ) {
        self.runner = runner
        self.pathResolver = pathResolver
        self.profile = profile
        self.clock = clock
        self.minInterval = minInterval
        self.timeout = timeout
    }

    public func check(
        account: AzureAccount,
        loginRunning: Bool,
        lastAnswerAt: Date? = nil,
        bypassCooldown: Bool = false,
        forcePathRetry: Bool = false
    ) async -> LiveCheckOutcome {
        guard !loginRunning,
              CLIIdentifierValidation.isValidAzureUser(account.user),
              CLIIdentifierValidation.isValidAzureTenant(account.tenant)
        else { return .skipped }
        let now = clock()
        if !bypassCooldown {
            if let last = [lastCheck[account], lastAnswerAt]
                .compactMap({ $0 })
                .filter({ $0 <= now })
                .max(),
               now.timeIntervalSince(last) < minInterval
            {
                return .skipped
            }
        }
        guard let activeUser = profile.read()?.defaultUser, isSameAzureUser(activeUser, account.user) else {
            return .skipped
        }
        let previousCheck = lastCheck[account]
        lastCheck[account] = now
        let path = await pathResolver.resolvePath(forceRetry: forcePathRetry)
        if Task.isCancelled {
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .skipped
        }
        guard let executable = path.locate("az") else {
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .couldntCheck
        }
        let environment = path.childEnvironment(base: ProcessInfo.processInfo.environment)
        let outcome = await runner.runDiscardingStandardOutput(
            executable: executable,
            arguments: ["account", "get-access-token", "--tenant=\(account.tenant)", "--output=none"],
            environment: environment,
            timeout: .seconds(timeout))
        switch outcome {
        case .exited(0, _):
            return .valid
        case .exited(_, let errors):
            return Self.needsSignIn(errors) ? .invalid : .couldntCheck
        case .timedOut, .signalled:
            return .couldntCheck
        case .cancelled:
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .skipped
        case .launchFailed:
            if lastCheck[account] == now { lastCheck[account] = previousCheck }
            return .couldntCheck
        }
    }

    /// Whether `errors` holds a no-credentials message or a sign-in-again Entra code (not followed
    /// by another ASCII digit, so `AADSTS70008` doesn't match `AADSTS700084`).
    private static func needsSignIn(_ errors: String) -> Bool {
        if authFailures.contains(where: errors.contains) { return true }
        return reauthCodes.contains { code in
            var rest = errors[...]
            while let range = rest.range(of: code) {
                guard let next = rest[range.upperBound...].first, next.isASCII, next.isNumber else { return true }
                rest = rest[range.upperBound...]
            }
            return false
        }
    }
}
