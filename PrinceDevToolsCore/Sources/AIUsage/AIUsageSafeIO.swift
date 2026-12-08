import Darwin
import Foundation
import Security

enum KeychainReadResult: Equatable, Sendable {
    case data(Data)
    case interactionRequired
    case notFound
}

/// Safe, bounded file-reading and non-prompting Keychain helpers for local credentials:
/// rejects FIFOs/devices, foreign-owned files, control characters in paths, and oversized payloads.
enum AIUsageSafeIO {
    static let maxCredentialBytes = 1_048_576 // 1 MiB
    /// Serializes Keychain reads off Swift Concurrency's cooperative thread pool because
    /// `SecKeychainSetUserInteractionAllowed` is process-global and interactive prompts block.
    private static let keychainQueue = DispatchQueue(label: "com.princedevtools.aiusage.keychain")

    /// Validates a user-supplied custom path: rejects control characters, expands `~`, requires an
    /// absolute path, and normalizes trailing slashes.
    static func normalizedAbsolutePath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    /// Rejects empty strings or tokens containing control characters / newlines before they enter
    /// HTTP headers.
    static func sanitizeHeaderToken(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return trimmed
    }

    /// Verifies that `url` resolves to a regular file owned by the current user.
    static func isSafeRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == getuid()
    }

    /// Opens `url` non-blocking, verifies `S_IFREG`, current-user ownership, and `st_size <= maxBytes`,
    /// then reads up to `maxBytes` bytes.
    static func readRegularFile(at url: URL, maxBytes: Int = maxCredentialBytes) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid(),
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes)
        else { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { return data }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if data.count + n > maxBytes { return nil }
            data.append(buffer, count: n)
        }
        return nil
    }

    /// Reads a generic-password item from the macOS Keychain off the cooperative thread pool.
    ///
    /// On file-based `login.keychain-db`, neither `kSecUseAuthenticationUISkip` nor
    /// `LAContext.interactionNotAllowed` suppresses the legacy ACL password dialog for items owned
    /// by another app. `SecKeychainSetUserInteractionAllowed(false)` (serialized on `keychainQueue`
    /// because it is process-global) suppresses the dialog immediately and returns `errSecAuthFailed`
    /// (`-25293`) or `errSecInteractionNotAllowed` (`-25308`) when approval is required, while
    /// returning `errSecSuccess` when the app is already trusted.
    static func readKeychainItem(
        service: String,
        account: String? = nil,
        allowInteraction: Bool
    ) async -> KeychainReadResult {
        await withCheckedContinuation { continuation in
            keychainQueue.async {
                continuation.resume(returning: readKeychainItemSync(
                    service: service,
                    account: account,
                    allowInteraction: allowInteraction))
            }
        }
    }

    private static func readKeychainItemSync(
        service: String,
        account: String?,
        allowInteraction: Bool
    ) -> KeychainReadResult {
        var base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account {
            base[kSecAttrAccount as String] = account
        }

        var previous: DarwinBoolean = true
        let gotPrevious = SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess
        let setStatus = SecKeychainSetUserInteractionAllowed(allowInteraction)
        guard allowInteraction || setStatus == errSecSuccess else {
            return .interactionRequired
        }
        defer {
            if gotPrevious && setStatus == errSecSuccess {
                _ = SecKeychainSetUserInteractionAllowed(previous.boolValue)
            }
        }

        if !allowInteraction {
            var existsQuery = base
            existsQuery[kSecReturnAttributes as String] = true
            var attrs: AnyObject?
            let existsStatus = SecItemCopyMatching(existsQuery as CFDictionary, &attrs)
            if existsStatus == errSecInteractionNotAllowed
                || existsStatus == errSecAuthFailed
                || existsStatus == errSecUserCanceled
            {
                return .interactionRequired
            }
            guard existsStatus == errSecSuccess else {
                return .notFound
            }
        }

        var dataQuery = base
        dataQuery[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(dataQuery as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return .data(data)
        }
        if status == errSecInteractionNotAllowed
            || status == errSecAuthFailed
            || status == errSecUserCanceled
        {
            return .interactionRequired
        }
        return .notFound
    }

    static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}
