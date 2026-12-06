import Foundation

extension Date {
    /// This date with any fraction of a second dropped. Every stored time passes through it, so a
    /// value read back from `cloud-logins.json` equals the value that was written.
    public var wholeSeconds: Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}

/// Validates CLI identifiers (`<name>`, `<email>`, `<tenantId>`) on discovery, load and import.
public enum CLIIdentifierValidation {
    public static let maxLength = 256

    /// Non-empty, at most `maxLength` UTF-8 bytes, no leading `-`, no NUL or Unicode control (`Cc`)
    /// characters.
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxLength, !value.hasPrefix("-") else { return false }
        return !value.unicodeScalars.contains { scalar in
            scalar.value == 0 || scalar.properties.generalCategory == .control
        }
    }

    /// Valid gcloud `account_id`: `<email>` or `<email>#<universe_domain>`, where `<email>` has a
    /// non-empty local part and domain containing a dot.
    public static func isValidGcloudAccount(_ value: String) -> Bool {
        guard isValidIdentifier(value), !value.contains(where: \.isWhitespace) else { return false }
        let parts = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let email = String(parts[0])
        if parts.count == 2 {
            let universe = String(parts[1])
            guard !universe.isEmpty, !universe.contains("#") else { return false }
        }
        return isValidEmail(email)
    }

    /// Valid Azure `tenantId`: a UUID or domain name (no whitespace, valid identifier).
    public static func isValidAzureTenant(_ value: String) -> Bool {
        guard isValidIdentifier(value), !value.contains(where: \.isWhitespace) else { return false }
        if UUID(uuidString: value) != nil { return true }
        return value.contains(".") && !value.hasPrefix(".") && !value.hasSuffix(".")
    }

    /// Valid Azure `user.name`: non-empty valid identifier (email/UPN) with no whitespace.
    public static func isValidAzureUser(_ value: String) -> Bool {
        isValidIdentifier(value) && !value.contains(where: \.isWhitespace)
    }

    public static func isValidLoginKind(_ kind: LoginKind) -> Bool {
        switch kind {
        case .awsSSOSession(let name):
            isValidIdentifier(name)
        case .databricksProfile(let name, _):
            isValidIdentifier(name)
        case .gcloudAccount(let account):
            isValidGcloudAccount(account)
        case .azureTenant(let user, let tenant):
            isValidAzureUser(user) && isValidAzureTenant(tenant)
        case .custom:
            true
        }
    }

    private static func isValidEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }
}

/// What kind of sign-in a `Login` is, and the name the CLI needs to run it.
public enum LoginKind: Hashable, Sendable {
    case awsSSOSession(name: String)
    case databricksProfile(name: String, accountLevel: Bool)
    /// `account` is the `account_id` of gcloud's credential store: the account's email, followed by
    /// `#<universe domain>` outside the default universe.
    case gcloudAccount(account: String)
    /// One user's sign-in to one tenant in the Azure CLI: `user` is the `user.name` of
    /// `azureProfile.json`'s subscriptions, `tenant` their `tenantId`.
    case azureTenant(user: String, tenant: String)
    /// `command` is plain text in the state file, so it must not hold a secret.
    case custom(command: String?)
}

extension LoginKind: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, name, accountLevel, account, user, tenant, command
    }

    private enum TypeTag: String, Codable {
        case awsSSOSession, databricksProfile, gcloudAccount, azureTenant, custom
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(TypeTag.self, forKey: .type) {
        case .awsSSOSession:
            self = .awsSSOSession(name: try container.decode(String.self, forKey: .name))
        case .databricksProfile:
            self = .databricksProfile(
                name: try container.decode(String.self, forKey: .name),
                accountLevel: try container.decode(Bool.self, forKey: .accountLevel))
        case .gcloudAccount:
            self = .gcloudAccount(account: try container.decode(String.self, forKey: .account))
        case .azureTenant:
            self = .azureTenant(
                user: try container.decode(String.self, forKey: .user),
                tenant: try container.decode(String.self, forKey: .tenant))
        case .custom:
            self = .custom(command: try container.decodeIfPresent(String.self, forKey: .command))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .awsSSOSession(let name):
            try container.encode(TypeTag.awsSSOSession, forKey: .type)
            try container.encode(name, forKey: .name)
        case .databricksProfile(let name, let accountLevel):
            try container.encode(TypeTag.databricksProfile, forKey: .type)
            try container.encode(name, forKey: .name)
            try container.encode(accountLevel, forKey: .accountLevel)
        case .gcloudAccount(let account):
            try container.encode(TypeTag.gcloudAccount, forKey: .type)
            try container.encode(account, forKey: .account)
        case .azureTenant(let user, let tenant):
            try container.encode(TypeTag.azureTenant, forKey: .type)
            try container.encode(user, forKey: .user)
            try container.encode(tenant, forKey: .tenant)
        case .custom(let command):
            try container.encode(TypeTag.custom, forKey: .type)
            try container.encodeIfPresent(command, forKey: .command)
        }
    }
}

/// What the app last saw of an AWS session's cache file. It holds no token and no hash, so a login
/// done while the app wasn't running can be found at launch.
public struct AWSCacheRecord: Codable, Hashable, Sendable {
    public let modified: Date
    public let expiresAt: Date

    public init(modified: Date, expiresAt: Date) {
        self.modified = modified.wholeSeconds
        self.expiresAt = expiresAt.wholeSeconds
    }
}

/// What one live check, of a Databricks profile, a gcloud account or an Azure CLI tenant, found. A
/// skipped check has no result.
public enum LiveCheckResult: String, Codable, Hashable, Sendable {
    case valid
    /// The CLI's no-credentials error.
    case invalid
    /// The check failed for another reason, such as being offline or timing out.
    case couldntCheck
}

/// A Databricks, gcloud or Azure login's last check that wasn't skipped: when, and what it found.
public struct LiveCheckRecord: Codable, Hashable, Sendable {
    public let at: Date
    public let result: LiveCheckResult

    /// `at` is rounded down to whole seconds.
    public init(at: Date, result: LiveCheckResult) {
        self.at = at.wholeSeconds
        self.result = result
    }
}

/// Why a login was invalidated.
public enum InvalidationReason: String, Codable, Hashable, Sendable {
    /// Its AWS cache file disappeared, its gcloud credential did, or its Azure subscriptions did.
    case loggedOut
    /// A Databricks, gcloud or Azure check found it invalid.
    case foundInvalid
}

/// Progress of a sequential batch of logins (`position` is 1-based).
public struct BatchProgress: Equatable, Sendable {
    public let position: Int
    public let total: Int

    public init(position: Int, total: Int) {
        self.position = position
        self.total = total
    }
}

public struct Login: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var kind: LoginKind
    /// Whole seconds; `nil` until known (Databricks, gcloud, Azure and custom have no default).
    public var sessionLength: TimeInterval?
    public var loginTime: Date?
    /// Set when the AWS cache file, gcloud credential or Azure subscriptions disappear, or a check
    /// says invalid. The login counts as expired while `loginTime` is `nil` or not newer.
    public var invalidatedAt: Date?
    /// Why `invalidatedAt` was set. `nil` in a file written before the reason was stored, which
    /// `isLoggedOut` reads by the kind's only earlier cause.
    public var invalidationReason: InvalidationReason?
    /// The expiry the last notification was for, so a relaunch doesn't notify twice.
    public var notifiedForExpiry: Date?
    public var lastAWSCache: AWSCacheRecord?
    /// The gcloud account's row in `credentials.db` when last seen, missing or with its `rowid`.
    public var lastGcloudRow: GcloudRowState?
    /// Whether `azureProfile.json` listed the Azure user and tenant when last read.
    public var lastAzurePresence: AzurePresence?
    /// The last live check (Databricks, gcloud or Azure) that wasn't skipped.
    /// Keeps `PrinceClockIn`'s JSON key (`lastDatabricksCheck`) for direct state import.
    public var lastLiveCheck: LiveCheckRecord?
    /// The last check that answered valid or invalid; a couldn't-check result leaves it as it was.
    /// Keeps `PrinceClockIn`'s JSON key (`lastDatabricksAnswer`) for direct state import.
    public var lastLiveAnswer: LiveCheckRecord?

    private enum CodingKeys: String, CodingKey {
        case id, displayName, kind, sessionLength, loginTime, invalidatedAt, invalidationReason
        case notifiedForExpiry, lastAWSCache, lastGcloudRow, lastAzurePresence
        case lastLiveCheck = "lastDatabricksCheck"
        case lastLiveAnswer = "lastDatabricksAnswer"
    }

    /// Dates and `sessionLength` are rounded down to whole seconds.
    public init(
        id: UUID = UUID(),
        displayName: String,
        kind: LoginKind,
        sessionLength: TimeInterval? = nil,
        loginTime: Date? = nil,
        invalidatedAt: Date? = nil,
        invalidationReason: InvalidationReason? = nil,
        notifiedForExpiry: Date? = nil,
        lastAWSCache: AWSCacheRecord? = nil,
        lastGcloudRow: GcloudRowState? = nil,
        lastAzurePresence: AzurePresence? = nil,
        lastLiveCheck: LiveCheckRecord? = nil,
        lastLiveAnswer: LiveCheckRecord? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.sessionLength = sessionLength.map { $0.rounded(.down) }
        self.loginTime = loginTime?.wholeSeconds
        self.invalidatedAt = invalidatedAt?.wholeSeconds
        self.invalidationReason = invalidationReason
        self.notifiedForExpiry = notifiedForExpiry?.wholeSeconds
        self.lastAWSCache = lastAWSCache
        self.lastGcloudRow = lastGcloudRow
        self.lastAzurePresence = lastAzurePresence
        self.lastLiveCheck = lastLiveCheck
        self.lastLiveAnswer = lastLiveAnswer
    }

    /// 8 hours for AWS; `nil` for every other kind, where the user sets it.
    public static func defaultSessionLength(for kind: LoginKind) -> TimeInterval? {
        switch kind {
        case .awsSSOSession: 8 * 3600
        case .databricksProfile, .gcloudAccount, .azureTenant, .custom: nil
        }
    }

    /// The same login with every stored time and length rounded down to whole seconds.
    func roundedToWholeSeconds() -> Login {
        Login(
            id: id, displayName: displayName, kind: kind, sessionLength: sessionLength,
            loginTime: loginTime, invalidatedAt: invalidatedAt, invalidationReason: invalidationReason,
            notifiedForExpiry: notifiedForExpiry,
            lastAWSCache: lastAWSCache.map { AWSCacheRecord(modified: $0.modified, expiresAt: $0.expiresAt) },
            lastGcloudRow: lastGcloudRow,
            lastAzurePresence: lastAzurePresence,
            lastLiveCheck: lastLiveCheck.map { LiveCheckRecord(at: $0.at, result: $0.result) },
            lastLiveAnswer: lastLiveAnswer.map { LiveCheckRecord(at: $0.at, result: $0.result) })
    }
}

public struct Preset: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var loginIDs: [UUID]

    public init(id: UUID = UUID(), name: String, loginIDs: [UUID]) {
        self.id = id
        self.name = name
        self.loginIDs = loginIDs
    }
}

public struct CloudLoginsSettings: Codable, Equatable, Sendable {
    public static let defaultNotificationLeadTime: TimeInterval = 30 * 60
    public static let defaultLoginTimeout: TimeInterval = 5 * 60

    /// Valid bounds for `notificationLeadTime` (`warningLeadTime`): 1 minute to 24 hours.
    public static let notificationLeadTimeRange: ClosedRange<TimeInterval> = 60...(24 * 60 * 60)
    /// Valid bounds for `loginTimeout`: 2 minutes to 24 hours.
    public static let loginTimeoutRange: ClosedRange<TimeInterval> = (2 * 60)...(24 * 60 * 60)

    /// Seconds before expiry at which a login counts as expiring.
    public var notificationLeadTime: TimeInterval
    /// Seconds a login may wait on the user before it is ended.
    public var loginTimeout: TimeInterval
    /// When expiry notifications may be sent.
    public var workingHours: WorkingHours

    /// The timeout a login runs with, clamped to `loginTimeoutRange`.
    public var appliedLoginTimeout: TimeInterval {
        guard loginTimeout.isFinite else { return Self.defaultLoginTimeout }
        return min(max(loginTimeout, Self.loginTimeoutRange.lowerBound), Self.loginTimeoutRange.upperBound)
    }

    public init(
        notificationLeadTime: TimeInterval = CloudLoginsSettings.defaultNotificationLeadTime,
        loginTimeout: TimeInterval = CloudLoginsSettings.defaultLoginTimeout,
        workingHours: WorkingHours = WorkingHours()
    ) {
        self.notificationLeadTime = notificationLeadTime
        self.loginTimeout = loginTimeout
        self.workingHours = workingHours
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notificationLeadTime = try container.decode(TimeInterval.self, forKey: .notificationLeadTime)
        loginTimeout = try container.decode(TimeInterval.self, forKey: .loginTimeout)
        workingHours = try container.decodeIfPresent(WorkingHours.self, forKey: .workingHours) ?? WorkingHours()
    }

    /// Clamps `notificationLeadTime` (`1 min–24 h`) and `loginTimeout` (`2 min–24 h`), replacing
    /// non-finite values with their defaults.
    func clamped() -> CloudLoginsSettings {
        let lead: TimeInterval = notificationLeadTime.isFinite
            ? min(max(notificationLeadTime.rounded(.down), Self.notificationLeadTimeRange.lowerBound), Self.notificationLeadTimeRange.upperBound)
            : Self.defaultNotificationLeadTime
        let timeout: TimeInterval = loginTimeout.isFinite
            ? min(max(loginTimeout.rounded(.down), Self.loginTimeoutRange.lowerBound), Self.loginTimeoutRange.upperBound)
            : Self.defaultLoginTimeout
        return CloudLoginsSettings(notificationLeadTime: lead, loginTimeout: timeout, workingHours: workingHours)
    }
}

public struct CloudLoginsState: Codable, Equatable, Sendable {
    /// The file-format version this build writes. `CloudLoginsStore` also reads version 1.
    public static let currentVersion = 2
    /// Upper bounds enforced on load and import to guard against unbounded state files.
    public static let maxLogins = 200
    public static let maxPresets = 100

    public var version = CloudLoginsState.currentVersion
    public var logins: [Login]
    public var presets: [Preset]
    public var settings: CloudLoginsSettings

    public init(
        logins: [Login] = [],
        presets: [Preset] = [],
        settings: CloudLoginsSettings = CloudLoginsSettings()
    ) {
        self.logins = logins
        self.presets = presets
        self.settings = settings
    }

    /// Rounds all times/lengths to whole seconds, clamps settings and session lengths
    /// (`1 min–1 year`), drops logins with invalid CLI identifiers, caps login/preset counts,
    /// deduplicates IDs, and removes dangling preset references.
    func sanitized() -> CloudLoginsState {
        var seenLoginIDs: Set<UUID> = []
        var cleanLogins: [Login] = []
        for rawLogin in logins {
            guard cleanLogins.count < Self.maxLogins else { break }
            guard CLIIdentifierValidation.isValidLoginKind(rawLogin.kind) else { continue }
            guard seenLoginIDs.insert(rawLogin.id).inserted else { continue }
            var login = rawLogin.roundedToWholeSeconds()
            if let length = login.sessionLength {
                if length.isFinite {
                    login.sessionLength = min(max(length, minimumSessionLength), maximumSessionLength)
                } else {
                    login.sessionLength = nil
                }
            }
            cleanLogins.append(login)
        }

        var seenPresetIDs: Set<UUID> = []
        var cleanPresets: [Preset] = []
        for rawPreset in presets {
            guard cleanPresets.count < Self.maxPresets else { break }
            guard seenPresetIDs.insert(rawPreset.id).inserted else { continue }
            var seenRefs: Set<UUID> = []
            let validRefs = rawPreset.loginIDs.filter { seenLoginIDs.contains($0) && seenRefs.insert($0).inserted }
            cleanPresets.append(Preset(id: rawPreset.id, name: rawPreset.name, loginIDs: validRefs))
        }

        return CloudLoginsState(
            logins: cleanLogins,
            presets: cleanPresets,
            settings: settings.clamped()
        )
    }
}
