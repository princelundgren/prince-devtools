import Darwin
import Foundation

/// Keys retained when parsing `~/.databrickscfg`; all other keys (static PATs, client secrets) are
/// discarded immediately during parsing.
public let databricksAllowedConfigKeys: Set<String> = ["auth_type", "host", "account_id", "workspace_id"]

/// The names of the `[sso-session <name>]` sections of an AWS CLI config, in file order.
/// Skips invalid CLI identifiers and duplicates.
public func discoverAWSSessions(configText: String?) -> [String] {
    guard let configText else { return [] }
    var seen: Set<String> = []
    return parseINI(configText, allowedKeys: []).compactMap { section in
        guard let words = shellWords(section.name), words.count == 2, words[0] == "sso-session"
        else { return nil }
        let sessionName = words[1]
        guard CLIIdentifierValidation.isValidIdentifier(sessionName), seen.insert(sessionName).inserted else {
            return nil
        }
        return sessionName
    }
}

/// `text` split into words as Python's `shlex.split` does in its default POSIX mode.
private func shellWords(_ text: String) -> [String]? {
    enum State { case between, word, singleQuoted, doubleQuoted }
    let whitespace: Set<Unicode.Scalar> = [" ", "\t", "\r", "\n"]
    var words: [String] = []
    var word = String.UnicodeScalarView()
    var state = State.between
    var scalars = text.unicodeScalars.makeIterator()

    while let scalar = scalars.next() {
        switch state {
        case .between, .word:
            if whitespace.contains(scalar) {
                if state == .word { words.append(String(word)) }
                word = String.UnicodeScalarView()
                state = .between
            } else if scalar == "\\" {
                guard let escaped = scalars.next() else { return nil }
                word.append(escaped)
                state = .word
            } else if scalar == "'" {
                state = .singleQuoted
            } else if scalar == "\"" {
                state = .doubleQuoted
            } else {
                word.append(scalar)
                state = .word
            }
        case .singleQuoted:
            if scalar == "'" { state = .word } else { word.append(scalar) }
        case .doubleQuoted:
            if scalar == "\"" {
                state = .word
            } else if scalar == "\\" {
                guard let escaped = scalars.next() else { return nil }
                if escaped != "\"" && escaped != "\\" { word.append(scalar) }
                word.append(escaped)
            } else {
                word.append(scalar)
            }
        }
    }
    switch state {
    case .between: return words
    case .word: return words + [String(word)]
    case .singleQuoted, .doubleQuoted: return nil
    }
}

/// A Databricks CLI profile the user can log in to.
public struct DatabricksProfile: Equatable, Sendable {
    public let name: String
    /// True for a profile for the account rather than a workspace: one with a `host` and an
    /// `account_id` but no `workspace_id`, or `workspace_id = none`.
    public let accountLevel: Bool

    public init(name: String, accountLevel: Bool) {
        self.name = name
        self.accountLevel = accountLevel
    }
}

/// The profiles of a `.databrickscfg` whose `auth_type` is `databricks-cli`, in file order.
/// Retains only `databricksAllowedConfigKeys` during parsing so secrets are discarded immediately.
public func discoverDatabricksProfiles(configText: String?) -> [DatabricksProfile] {
    guard let configText else { return [] }
    var seen: Set<String> = []
    return parseINI(configText, stripInlineComments: true, allowedKeys: databricksAllowedConfigKeys).compactMap { section in
        guard section.values["auth_type"] == "databricks-cli",
              CLIIdentifierValidation.isValidIdentifier(section.name),
              seen.insert(section.name).inserted
        else { return nil }
        return DatabricksProfile(name: section.name, accountLevel: isAccountProfile(section.values))
    }
}

private func isAccountProfile(_ values: [String: String]) -> Bool {
    let workspaceID = values["workspace_id"] ?? ""
    return !(values["host"] ?? "").isEmpty && !(values["account_id"] ?? "").isEmpty
        && (workspaceID.isEmpty || workspaceID == "none")
}

/// What discovery found: AWS SSO session names, Databricks profiles, gcloud store `account_id`s and
/// Azure CLI tenants.
public struct DiscoveredLogins: Equatable, Sendable {
    public let aws: [String]
    public let databricks: [DatabricksProfile]
    public let gcloud: [String]
    public let azure: [AzureTenant]

    public init(aws: [String], databricks: [DatabricksProfile], gcloud: [String], azure: [AzureTenant]) {
        self.aws = aws
        self.databricks = databricks
        self.gcloud = gcloud
        self.azure = azure
    }
}

/// Where the AWS CLI and the Databricks CLI keep their config files, and gcloud and the Azure CLI
/// their config directories.
public struct ConfigPaths: Equatable, Sendable {
    public var awsConfig: URL
    public var databricksConfig: URL
    /// The directory that holds gcloud's `credentials.db`.
    public var gcloudConfig: URL
    /// The directory that holds the Azure CLI's `azureProfile.json`.
    public var azureConfig: URL

    public init(awsConfig: URL, databricksConfig: URL, gcloudConfig: URL, azureConfig: URL) {
        self.awsConfig = awsConfig
        self.databricksConfig = databricksConfig
        self.gcloudConfig = gcloudConfig
        self.azureConfig = azureConfig
    }

    /// Reads `AWS_CONFIG_FILE`, `DATABRICKS_CONFIG_FILE`, `CLOUDSDK_CONFIG` and `AZURE_CONFIG_DIR`
    /// from the app's launch environment (`ProcessInfo.processInfo.environment`), else defaults.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> ConfigPaths {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()

        func path(override key: String, default defaultPath: String) -> URL {
            let value = environment[key].flatMap { $0.isEmpty ? nil : $0 } ?? defaultPath
            if value == "~" { return URL(filePath: home) }
            if value.hasPrefix("~/") { return URL(filePath: home + value.dropFirst()) }
            return URL(filePath: value)
        }

        return ConfigPaths(
            awsConfig: path(override: "AWS_CONFIG_FILE", default: "~/.aws/config"),
            databricksConfig: path(override: "DATABRICKS_CONFIG_FILE", default: "~/.databrickscfg"),
            gcloudConfig: path(override: "CLOUDSDK_CONFIG", default: "~/.config/gcloud"),
            azureConfig: path(override: "AZURE_CONFIG_DIR", default: "~/.azure"))
    }
}

/// Reads all four CLI configs safely (allowing symlinks to user-owned regular files) and returns
/// discovered logins. Missing, unreadable or invalid files yield empty lists for that provider.
public func discoverAllLogins(
    paths: ConfigPaths = .standard(),
    expectedUID: uid_t = getuid()
) -> DiscoveredLogins {
    let awsText = readSafeUTF8Config(at: paths.awsConfig, expectedUID: expectedUID)
    let databricksText = readSafeUTF8Config(at: paths.databricksConfig, expectedUID: expectedUID)
    let gcloudCreds = (try? readGcloudCredentials(
        at: gcloudCredentialsFile(configDirectory: paths.gcloudConfig),
        expectedUID: expectedUID
    )) ?? .none
    let azureProf = (try? readAzureProfile(
        at: azureProfileFile(configDirectory: paths.azureConfig),
        expectedUID: expectedUID
    )) ?? .none

    return DiscoveredLogins(
        aws: discoverAWSSessions(configText: awsText),
        databricks: discoverDatabricksProfiles(configText: databricksText),
        gcloud: discoverGcloudAccounts(gcloudCreds),
        azure: discoverAzureTenants(azureProf)
    )
}

private func readSafeUTF8Config(at url: URL, expectedUID: uid_t) -> String? {
    guard let contents = try? readSafeFile(at: url, followSymlinks: true, expectedUID: expectedUID) else {
        return nil
    }
    return String(data: contents.data, encoding: .utf8)
}
