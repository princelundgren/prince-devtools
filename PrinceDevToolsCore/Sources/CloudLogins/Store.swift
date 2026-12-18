import Darwin
import Foundation
import Synchronization

public enum LoadResult: Equatable, Sendable {
    case loaded(CloudLoginsState)
    case empty
    /// The file was unreadable, refused by safety checks, or of an unsupported version, and now
    /// lives at `backup`.
    case setAside(backup: URL)
    /// The file was unreadable, refused by safety checks, or of an unsupported version, and could
    /// not be set aside; it remains untouched at `file`.
    case unreadableNotSetAside(file: URL)
}

/// Errors thrown by `CloudLoginsStore` beyond underlying file-system I/O errors.
public enum CloudLoginsStoreError: Error, Equatable, LocalizedError, Sendable {
    /// `load()` found an unreadable or unsupported state file that could not be set aside, so
    /// saves are refused for this session to avoid overwriting `file`.
    case unreadableFileNotSetAside(file: URL)

    public var errorDescription: String? {
        switch self {
        case .unreadableFileNotSetAside(let file):
            "Couldn't set aside unreadable \(file.lastPathComponent); refusing to overwrite it."
        }
    }
}

/// Reads and writes `cloud-logins.json` in one private (`0700`) directory using `0600` atomic
/// writes and `O_NOFOLLOW` + `fstat` validation on load.
public final class CloudLoginsStore: Sendable {
    public static let fileName = "cloud-logins.json"

    private let directory: URL
    private let expectedUID: uid_t
    private let maxBytes: Int
    private let preservesUnreadableFile = Mutex(false)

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
    /// file, undecodable JSON, or unsupported version is set aside to a unique `0600` backup; if
    /// setting it aside fails, returns `.unreadableNotSetAside` and blocks subsequent saves on this
    /// store so the original file is not overwritten.
    public func load() -> LoadResult {
        removeStaleTempFiles(in: directory, prefix: Self.fileName)
        let contents: SafeFileContents
        do {
            contents = try readSafeFile(at: fileURL, followSymlinks: false, maxBytes: maxBytes, expectedUID: expectedUID)
        } catch .notFound {
            preservesUnreadableFile.withLock { $0 = false }
            return .empty
        } catch {
            return setAside()
        }
        guard let state = Self.decodeState(from: contents.data) else {
            return setAside()
        }
        preservesUnreadableFile.withLock { $0 = false }
        return .loaded(state.sanitized())
    }

    /// Writes `state` atomically to `cloud-logins.json` via a uniquely named `0600` temp file in
    /// the `0700` directory. Throws `CloudLoginsStoreError.unreadableFileNotSetAside` if the last
    /// `load()` left an unreadable file in place because setting it aside failed.
    public func save(_ state: CloudLoginsState) throws {
        if preservesUnreadableFile.withLock({ $0 }) {
            throw CloudLoginsStoreError.unreadableFileNotSetAside(file: fileURL)
        }
        let data = try Self.makeEncoder().encode(state.sanitized())
        try writeAtomicPrivateFile(data: data, to: fileURL, tempPrefix: Self.fileName)
    }

    private static func decodeState(from data: Data) -> CloudLoginsState? {
        struct Header: Decodable { let version: Int }
        let decoder = makeDecoder()
        guard let header = try? decoder.decode(Header.self, from: data),
              header.version == CloudLoginsState.currentVersion
        else {
            return nil
        }
        return try? decoder.decode(CloudLoginsState.self, from: data)
    }

    private func setAside() -> LoadResult {
        let stamp = Date.now.formatted(
            Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        guard let backup = setAsidePrivateFile(from: fileURL, in: directory, stamp: stamp) else {
            preservesUnreadableFile.withLock { $0 = true }
            return .unreadableNotSetAside(file: fileURL)
        }
        preservesUnreadableFile.withLock { $0 = false }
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
