import CloudLogins
import Darwin
import Foundation
import SQLite3
import Testing

@Suite("Discovery, INI parsing, and CLI config safety")
struct DiscoveryAndParsersTests {
    @Test("AWS config discovers quoted sessions, skips comments and invalid identifiers")
    func awsDiscovery() {
        let config = """
        # comment
        [sso-session dev] # trailing comment
        sso_start_url = https://example.awsapps.com/start
          nested_ignored = 1

        [sso-session "my team"]
        sso_region = us-east-1

        [sso-session -bad-flag]
        sso_region = us-east-1

        [sso-session-foo ignored]
        sso_region = us-east-1

        [sso-session dev]
        sso_region = eu-west-1

        [profile dev-admin]
        sso_session = dev
        """
        #expect(discoverAWSSessions(configText: config) == ["dev", "my team"])
    }

    @Test("Databricks INI parser discards secrets outside allowlist and distinguishes account profiles")
    func databricksDiscoveryAndSecretDiscarding() {
        let cfg = """
        [workspace-dev]
        auth_type = databricks-cli # inline comment
        host = https://dev.cloud.databricks.com
        account_id = acct-1
        workspace_id = 12345
        token = dapi-secret-should-not-be-retained
        client_secret = top-secret

        [account-ops]
        auth_type = databricks-cli
        host = https://accounts.cloud.databricks.com
        account_id = acct-1
        workspace_id = none

        [pat-only]
        auth_type = pat
        token = dapi-pat

        [-dash-profile]
        auth_type = databricks-cli
        host = https://example.com
        """
        let sections = parseINI(cfg, stripInlineComments: true, allowedKeys: databricksAllowedConfigKeys)
        let ws = sections.first { $0.name == "workspace-dev" }
        #expect(ws?.values["token"] == nil)
        #expect(ws?.values["client_secret"] == nil)
        #expect(ws?.values["auth_type"] == "databricks-cli")

        let profiles = discoverDatabricksProfiles(configText: cfg)
        #expect(profiles == [
            DatabricksProfile(name: "workspace-dev", accountLevel: false),
            DatabricksProfile(name: "account-ops", accountLevel: true),
        ])
    }

    @Test("CLI identifier validation rejects flags, NUL, controls, and invalid formats")
    func identifierValidation() {
        #expect(CLIIdentifierValidation.isValidIdentifier("dev"))
        #expect(!CLIIdentifierValidation.isValidIdentifier(""))
        #expect(!CLIIdentifierValidation.isValidIdentifier("-flag"))
        #expect(!CLIIdentifierValidation.isValidIdentifier("bad\0name"))
        #expect(!CLIIdentifierValidation.isValidIdentifier("bad\nname"))
        #expect(!CLIIdentifierValidation.isValidIdentifier(String(repeating: "a", count: 257)))

        #expect(CLIIdentifierValidation.isValidGcloudAccount("dev@example.com"))
        #expect(CLIIdentifierValidation.isValidGcloudAccount("dev@example.com#custom.universe"))
        #expect(!CLIIdentifierValidation.isValidGcloudAccount("-bad@example.com"))
        #expect(!CLIIdentifierValidation.isValidGcloudAccount("not-an-email"))

        #expect(CLIIdentifierValidation.isValidAzureTenant("11111111-2222-3333-4444-555555555555"))
        #expect(CLIIdentifierValidation.isValidAzureTenant("contoso.onmicrosoft.com"))
        #expect(!CLIIdentifierValidation.isValidAzureTenant("-tenant"))
        #expect(!CLIIdentifierValidation.isValidAzureTenant("nodot"))
    }

    @Test("ConfigPaths expands ~ and honors launch environment overrides")
    func configPathsOverrides() {
        let env = [
            "HOME": "/tmp/fakehome",
            "AWS_CONFIG_FILE": "~/custom/aws.cfg",
            "DATABRICKS_CONFIG_FILE": "/opt/db.cfg",
            "CLOUDSDK_CONFIG": "~/gcloud",
            "AZURE_CONFIG_DIR": "",
        ]
        let paths = ConfigPaths.standard(environment: env)
        #expect(paths.awsConfig.path == "/tmp/fakehome/custom/aws.cfg")
        #expect(paths.databricksConfig.path == "/opt/db.cfg")
        #expect(paths.gcloudConfig.path == "/tmp/fakehome/gcloud")
        #expect(paths.azureConfig.path == "/tmp/fakehome/.azure")
    }

    @Test("CLI config reads accept symlink to user-owned regular file and reject foreign, non-regular, and oversized targets")
    func cliConfigSafeReads() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appending(path: "real-aws-config")
        try "[sso-session symlinked]\n".write(to: target, atomically: true, encoding: .utf8)
        let link = dir.appending(path: "aws-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        // Symlink to own regular file accepted for CLI configs
        let contents = try readSafeFile(at: link, followSymlinks: true)
        #expect(String(data: contents.data, encoding: .utf8)?.contains("symlinked") == true)

        // Symlink refused when followSymlinks is false
        #expect(throws: SafeFileReadError.symlinkRefused) {
            _ = try readSafeFile(at: link, followSymlinks: false)
        }

        // Foreign owner refused
        #expect(throws: SafeFileReadError.foreignOwner) {
            _ = try readSafeFile(at: target, followSymlinks: true, expectedUID: getuid() + 1)
        }

        // Directory (non-regular) refused
        #expect(throws: SafeFileReadError.notRegularFile) {
            _ = try readSafeFile(at: dir, followSymlinks: true)
        }

        // Oversized refused
        #expect(throws: SafeFileReadError.tooLarge) {
            _ = try readSafeFile(at: target, followSymlinks: true, maxBytes: 5)
        }
    }

    @Test("gcloud credentials.db checks stat (regular, owner), reads only account_id/rowid, and skips service accounts")
    func gcloudCredentialsReadAndDiscovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = gcloudCredentialsFile(configDirectory: dir)
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE credentials (account_id TEXT PRIMARY KEY, value TEXT);
        INSERT INTO credentials VALUES ('user@example.com', 'secret-refresh-token');
        INSERT INTO credentials VALUES ('bot@proj.iam.gserviceaccount.com', 'sa-secret');
        INSERT INTO credentials VALUES ('other@example.com#corp.dev', 'secret-2');
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)

        let creds = try readGcloudCredentials(at: dbURL)
        #expect(discoverGcloudAccounts(creds) == ["user@example.com", "other@example.com#corp.dev"])

        // Foreign owner rejected
        #expect(throws: GcloudCredentialsError.self) {
            _ = try readGcloudCredentials(at: dbURL, expectedUID: getuid() + 1)
        }

        // Non-regular file (directory) rejected
        #expect(throws: GcloudCredentialsError.self) {
            _ = try readGcloudCredentials(at: dir)
        }
    }

    @Test("Azure profile strips UTF-8 BOM, ignores service principals/Cloud Shell, and disambiguates shared tenants")
    func azureProfileReadAndDiscovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let json = """
        {
          "subscriptions": [
            {
              "tenantId": "11111111-2222-3333-4444-555555555555",
              "tenantDisplayName": "Contoso Dev",
              "isDefault": true,
              "user": { "name": "alice@example.com", "type": "user" }
            },
            {
              "tenantId": "11111111-2222-3333-4444-555555555555",
              "tenantDisplayName": "Contoso Dev",
              "isDefault": false,
              "user": { "name": "bob@example.com", "type": "user" }
            },
            {
              "tenantId": "22222222-2222-3333-4444-555555555555",
              "tenantDefaultDomain": "single.example.com",
              "user": { "name": "sp-id", "type": "servicePrincipal" }
            }
          ]
        }
        """
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(json.utf8))
        let file = azureProfileFile(configDirectory: dir)
        try data.write(to: file)

        let profile = try readAzureProfile(at: file)
        #expect(profile.defaultUser == "alice@example.com")
        let tenants = discoverAzureTenants(profile)
        #expect(tenants.map(\.displayName) == [
            "Contoso Dev (alice@example.com)",
            "Contoso Dev (bob@example.com)",
        ])
    }

    @Test("AzureAccount equality and hashing ignore user case while preserving display casing")
    func azureAccountEqualityAndHashingIgnoreUserCase() {
        let tenant = "11111111-2222-3333-4444-555555555555"
        let mixed = AzureAccount(user: "Dev@Example.com", tenant: tenant)
        let lower = AzureAccount(user: "dev@example.com", tenant: tenant)
        let otherTenant = AzureAccount(user: "dev@example.com", tenant: "22222222-2222-3333-4444-555555555555")

        #expect(mixed == lower)
        #expect(mixed.hashValue == lower.hashValue)
        #expect(mixed.user == "Dev@Example.com")
        #expect(Set([mixed]).contains(lower))
        #expect(mixed != otherTenant)

        let tracked = TrackedConfigNames(logins: [
            Login(displayName: "Contoso", kind: .azureTenant(user: "Dev@Example.com", tenant: tenant)),
        ])
        #expect(tracked.azure.contains(lower))

        // Mixed-case duplicates for the same user in one tenant collapse to one non-shared tenant
        // and preserve the first subscription's original display casing.
        let profile = AzureProfile(
            subscriptions: [
                AzureSubscription(account: mixed, tenantDisplayName: "Contoso Dev", isDefault: true),
                AzureSubscription(account: lower, tenantDisplayName: "Contoso Dev", isDefault: false),
            ],
            modified: nil)
        let discovered = discoverAzureTenants(profile)
        #expect(discovered.count == 1)
        #expect(discovered[0].displayName == "Contoso Dev")
        #expect(discovered[0].account.user == "Dev@Example.com")
    }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "cloud-logins-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
