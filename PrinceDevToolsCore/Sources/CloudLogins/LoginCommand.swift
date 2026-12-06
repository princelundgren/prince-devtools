/// An executable name and its argument list, run directly without a shell.
public struct LoginCommand: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

/// The CLI command that signs in to `kind`, or `nil` for a custom login (which runs in Terminal or
/// without a command) or a kind whose CLI identifier fails validation.
/// Each identifier is joined to its flag in one argument (`--flag=<value>`) so it can never be
/// parsed as an option flag.
public func loginCommand(for kind: LoginKind) -> LoginCommand? {
    guard CLIIdentifierValidation.isValidLoginKind(kind) else { return nil }
    switch kind {
    case .awsSSOSession(let name):
        return LoginCommand(executable: "aws", arguments: ["sso", "login", "--sso-session=\(name)"])
    case .databricksProfile(let name, _):
        return LoginCommand(executable: "databricks", arguments: ["auth", "login", "--profile=\(name)"])
    case .gcloudAccount(let account):
        return LoginCommand(
            executable: "gcloud",
            arguments: ["auth", "login", "--force", "--no-activate", "--account=\(gcloudAccountEmail(account))"])
    case .azureTenant(_, let tenant):
        return LoginCommand(
            executable: "az",
            arguments: ["login", "--tenant=\(tenant)", "--allow-no-subscriptions"])
    case .custom:
        return nil
    }
}
