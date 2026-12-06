import Darwin
import Foundation

public enum LoadResult: Equatable, Sendable {
    case loaded(CloudLoginsState)
    case empty
    /// The file was unreadable, refused by safety checks, or of an unsupported version, and now
    /// lives at `backup`.
    case setAside(backup: URL)
}

public enum PrinceClockInImportError: Error, Equatable, LocalizedError, Sendable {
    case notFound
    case unreadable
    case unsupportedVersion(Int)
    case empty

    public var errorDescription: String? {
        switch self {
        case .notFound: "PrinceClockIn's saved logins file wasn't found."
        case .unreadable: "PrinceClockIn's saved logins file couldn't be read."
        case .unsupportedVersion(let version): "PrinceClockIn's saved logins file uses unsupported version \(version)."
        case .empty: "PrinceClockIn's saved logins file has no logins to import."
        }
    }
}

/// Reads and writes `cloud-logins.json` in one private (`0700`) directory using `0600` atomic
/// writes and `O_NOFOLLOW` + `fstat` validation on load. Also performs read-only import of
/// `PrinceClockIn`'s `state.json` (v1 or v2) without ever modifying or setting aside that file.
public final class CloudLoginsStore: Sendable {
    public static let fileName = "cloud-logins.json"

    private let directory: URL
    private let expectedUID: uid_t
    private let maxBytes: Int

    public var fileURL: URL { directory.appending(path: Self.fileName, directoryHint: .notDirectory) }

    public init(
        directory: URL,
        expectedUID: uid_t = getuid(),
        maxBytes: Int = defaultSafeFileMaxBytes
    ) {
        self.directory = directory
        self.expectedUID = expectedUID
        self.maxBytes = maxBytes
    }

    /// Removes stale `cloud-logins.json.*.tmp` files, then loads and validates `cloud-logins.json`.
    /// A missing file gives `.empty`. A symlink, non-regular file, foreign-owner file, oversized
    /// file, undecodable JSON, or unsupported version is set aside to a unique `0600` backup.
    public func load() -> LoadResult {
        removeStaleTempFiles(in: directory, prefix: Self.fileName)
        let contents: SafeFileContents
        do {
            contents = try readSafeFile(at: fileURL, followSymlinks: false, maxBytes: maxBytes, expectedUID: expectedUID)
        } catch .notFound {
            return .empty
        } catch {
            return setAside()
        }
        guard let state = try? Self.decodeState(from: contents.data) else {
            return setAside()
        }
        return .loaded(state.sanitized())
    }

    /// Writes `state` atomically to `cloud-logins.json` via a uniquely named `0600` temp file in
    /// the `0700` directory.
    public func save(_ state: CloudLoginsState) throws {
        let data = try Self.makeEncoder().encode(state.sanitized())
        try writeAtomicPrivateFile(data: data, to: fileURL, tempPrefix: Self.fileName)
    }

    /// Whether the UI should offer **Import from PrinceClockIn** for `sourceURL`:
    /// `true` when the file exists and is readable (including corrupt/newer-version files so
    /// clicking surfaces an inline error), `false` if missing or if it cleanly decodes with zero
    /// logins. Never modifies or sets aside `sourceURL`.
    public static func canOfferPrinceClockInImport(
        from sourceURL: URL,
        expectedUID: uid_t = getuid(),
        maxBytes: Int = defaultSafeFileMaxBytes
    ) -> Bool {
        let contents: SafeFileContents
        do {
            contents = try readSafeFile(at: sourceURL, followSymlinks: false, maxBytes: maxBytes, expectedUID: expectedUID)
        } catch {
            return false
        }
        if let state = try? decodeState(from: contents.data) {
            return !state.sanitized().logins.isEmpty
        }
        // Exists on disk but failed to decode or unsupported version: offer import so clicking
        // surfaces the inline error without touching PrinceClockIn's file.
        return true
    }

    /// Reads and validates a `PrinceClockIn` `state.json` (v1 or v2) read-only without ever
    /// modifying or setting it aside.
    public static func importPrinceClockInState(
        from sourceURL: URL,
        expectedUID: uid_t = getuid(),
        maxBytes: Int = defaultSafeFileMaxBytes
    ) throws(PrinceClockInImportError) -> CloudLoginsState {
        let contents: SafeFileContents
        do {
            contents = try readSafeFile(at: sourceURL, followSymlinks: false, maxBytes: maxBytes, expectedUID: expectedUID)
        } catch .notFound {
            throw .notFound
        } catch {
            throw .unreadable
        }
        let state = try decodeState(from: contents.data).sanitized()
        guard !state.logins.isEmpty else { throw .empty }
        return state
    }

    private static func decodeState(from data: Data) throws(PrinceClockInImportError) -> CloudLoginsState {
        struct Header: Decodable { let version: Int }
        let decoder = makeDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw .unreadable
        }
        let currentData: Data
        switch header.version {
        case CloudLoginsState.currentVersion:
            currentData = data
        case 1:
            guard let upgraded = upgradedFromVersion1(data) else { throw .unreadable }
            currentData = upgraded
        default:
            throw .unsupportedVersion(header.version)
        }
        guard let state = try? decoder.decode(CloudLoginsState.self, from: currentData) else {
            throw .unreadable
        }
        return state
    }

    /// Version 1 differs from version 2 only in two key names: a login's `warnedForExpiry` and the
    /// settings' `warningLeadTime`.
    private static func upgradedFromVersion1(_ data: Data) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if var settings = root["settings"] as? [String: Any] {
            settings["notificationLeadTime"] = settings.removeValue(forKey: "warningLeadTime")
            root["settings"] = settings
        }
        if let logins = root["logins"] as? [[String: Any]] {
            root["logins"] = logins.map { login in
                var login = login
                login["notifiedForExpiry"] = login.removeValue(forKey: "warnedForExpiry")
                return login
            }
        }
        root["version"] = CloudLoginsState.currentVersion
        return try? JSONSerialization.data(withJSONObject: root)
    }

    private func setAside() -> LoadResult {
        let stamp = Date.now.formatted(
            Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        guard let backup = setAsidePrivateFile(from: fileURL, in: directory, stamp: stamp) else {
            return .empty
        }
        return .setAside(backup: backup)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
