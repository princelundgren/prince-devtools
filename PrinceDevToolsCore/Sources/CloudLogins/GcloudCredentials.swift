import CCloudLoginsSQLite
import Darwin
import Foundation
import SQLite3

/// What the app saw of gcloud's credential store, `credentials.db` in the gcloud config directory:
/// each account's `rowid`, and when the file last changed. It holds no credential.
public struct GcloudCredentials: Equatable, Sendable {
    /// `account_id` to `rowid`, for every row.
    public let rowIDs: [String: Int64]
    /// The file's modification date, whole seconds; `nil` when there is no file.
    public let modified: Date?

    /// No file, so no accounts.
    public static let none = GcloudCredentials(rowIDs: [:], modified: nil)

    public init(rowIDs: [String: Int64], modified: Date?) {
        self.rowIDs = rowIDs
        self.modified = modified?.wholeSeconds
    }

    /// The account's row as seen now: present with its `rowid`, or missing.
    public func state(account: String) -> GcloudRowState {
        rowIDs[account].map(GcloudRowState.present) ?? .missing
    }
}

/// `credentials.db` in `configDirectory`.
public func gcloudCredentialsFile(configDirectory: URL) -> URL {
    configDirectory.appending(path: "credentials.db", directoryHint: .notDirectory)
}

/// The files a write to `credentials.db` changes: the store and SQLite's journal beside it.
public let gcloudCredentialsFileNames: Set<String> = ["credentials.db", "credentials.db-journal", "credentials.db-wal"]

/// A credential store that exists but could not be opened or queried. It names only the file.
public struct GcloudCredentialsError: Error, Equatable, LocalizedError {
    public let fileName: String

    public init(fileName: String) {
        self.fileName = fileName
    }

    public var errorDescription: String? { "Could not read gcloud's credential store \(fileName)." }
}

/// Reads the `account_id` and `rowid` of every row of the store at `url`, after verifying with
/// `stat` that the resolved target is a regular file owned by `expectedUID`, opened with
/// `SQLITE_OPEN_READONLY`, `SQLITE_DBCONFIG_DEFENSIVE` and a 200 ms `sqlite3_busy_timeout`.
/// The `value` column, which holds the refresh token, is never read. A missing file gives `.none`.
public func readGcloudCredentials(
    at url: URL,
    expectedUID: uid_t = getuid()
) throws(GcloudCredentialsError) -> GcloudCredentials {
    let failure = GcloudCredentialsError(fileName: url.lastPathComponent)
    let modified: Date
    do {
        modified = try statSafeRegularFile(at: url, expectedUID: expectedUID)
    } catch .notFound {
        return .none
    } catch {
        throw failure
    }

    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let db = database
    else { throw failure }
    // Enable SQLite defensive mode (fail closed) and wait up to 200 ms on a concurrent gcloud write.
    guard cloud_logins_sqlite_enable_defensive(db) == SQLITE_OK else { throw failure }
    sqlite3_busy_timeout(db, 200)

    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, "SELECT account_id, rowid FROM credentials", -1, &statement, nil) == SQLITE_OK
    else { throw failure }
    var rowIDs: [String: Int64] = [:]
    while true {
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            guard let ptr = sqlite3_column_text(statement, 0) else { continue }
            let length = Int(sqlite3_column_bytes(statement, 0))
            let bytes = UnsafeBufferPointer(start: ptr, count: length)
            let account = String(decoding: bytes, as: UTF8.self)
            rowIDs[account] = sqlite3_column_int64(statement, 1)
        case SQLITE_DONE:
            return GcloudCredentials(rowIDs: rowIDs, modified: modified)
        default:
            throw failure
        }
    }
}

/// The valid user accounts in `credentials`, in the order they last logged in (oldest first).
/// Service accounts (`.gserviceaccount.com`) and invalid identifiers are left out.
public func discoverGcloudAccounts(_ credentials: GcloudCredentials) -> [String] {
    credentials.rowIDs
        .filter {
            CLIIdentifierValidation.isValidGcloudAccount($0.key)
                && !gcloudAccountEmail($0.key).lowercased().hasSuffix(".gserviceaccount.com")
        }
        .sorted { $0.value < $1.value }
        .map(\.key)
}

/// The email of a store `account_id`: the part before `#`, which names a universe domain.
public func gcloudAccountEmail(_ account: String) -> String {
    String(account.prefix { $0 != "#" })
}

/// One gcloud account's row in the store, as read and as stored per login.
public enum GcloudRowState: Codable, Hashable, Sendable {
    case missing
    case present(rowID: Int64)
}

/// What a read of gcloud's credential store, or of the Azure CLI's profile, means for one login.
public enum GcloudObservation: Equatable, Sendable {
    case noChange
    case newLogin(at: Date)
    case loggedOut
}

/// What a change from `previous`, `nil` when never seen, to `current` means, for a store last
/// modified at `modified`.
public func observe(
    previous: GcloudRowState?, current: GcloudRowState, modified: Date
) -> GcloudObservation {
    switch (previous, current) {
    case (nil, _), (.missing, .missing):
        .noChange
    case (.present, .missing):
        .loggedOut
    case (.missing, .present):
        .newLogin(at: modified)
    case (.present(let old), .present(let new)):
        new > old ? .newLogin(at: modified) : .noChange
    }
}
