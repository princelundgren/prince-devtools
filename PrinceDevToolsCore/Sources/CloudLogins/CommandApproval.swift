import CryptoKit
import Foundation

/// The SHA-256 hex digest of `command`'s UTF-8 bytes.
public func commandDigest(for command: String) -> String {
    SHA256.hash(data: Data(command.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Whether `scalar` must be escaped before showing a custom command for approval:
/// every Unicode control (`Cc`) character except `\n` and `\r`, and every Unicode format (`Cf`)
/// character (including BiDi, zero-width, soft hyphen `U+00AD`, and tag characters).
public func scalarRequiresApprovalEscape(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control:
        scalar != "\n" && scalar != "\r"
    case .format:
        true
    default:
        false
    }
}

/// Whether `command` contains any character requiring escaping in the approval preview.
public func commandNeedsEscaping(_ command: String) -> Bool {
    command.unicodeScalars.contains(where: scalarRequiresApprovalEscape)
}

/// Returns `command` with every `Cc` character (except `\n` and `\r`) and every `Cf` character
/// replaced by an explicit `\u{XXXX}` escape so hidden or reordered payloads are visible.
public func escapeCommandForReview(_ command: String) -> String {
    var output = ""
    output.reserveCapacity(command.utf8.count)
    for scalar in command.unicodeScalars {
        if scalarRequiresApprovalEscape(scalar) {
            output += String(format: "\\u{%04X}", scalar.value)
        } else {
            output.unicodeScalars.append(scalar)
        }
    }
    return output
}

/// Whether editing a custom command in Settings should auto-approve `newCommand`:
/// only when the login is new or already approved and `newCommand` contains no characters requiring
/// escaping. Editing an unapproved command keeps it unapproved; editing name or session length
/// never calls this.
public func shouldAutoApproveEditedCommand(
    isNewLogin: Bool,
    wasApproved: Bool,
    newCommand: String
) -> Bool {
    guard isNewLogin || wasApproved else { return false }
    return !commandNeedsEscaping(newCommand)
}

/// Per-Mac storage binding each approved custom login ID to the SHA-256 digest of its approved
/// UTF-8 command string.
public protocol ApprovalStoring: Sendable {
    func approvedDigest(for loginID: UUID) -> String?
    func approve(loginID: UUID, command: String)
    func revoke(loginID: UUID)
}

/// Approvals kept in `UserDefaults` on this Mac as `[loginID.uuidString: sha256(command)]`, never
/// in the portable `cloud-logins.json`. Modifying a command on disk or importing a command from
/// `PrinceClockIn` leaves the digest mismatched or absent so re-approval is required.
public final class UserDefaultsApprovals: ApprovalStoring, @unchecked Sendable {
    public static let defaultsKey = "cloudLogins.approvedCommandDigests"

    // UserDefaults is documented as thread-safe, though not marked Sendable.
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func approvedDigest(for loginID: UUID) -> String? {
        lock.withLock {
            let map = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]
            return map?[loginID.uuidString]
        }
    }

    public func approve(loginID: UUID, command: String) {
        let digest = commandDigest(for: command)
        lock.withLock {
            var map = (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
            map[loginID.uuidString] = digest
            defaults.set(map, forKey: Self.defaultsKey)
        }
    }

    public func revoke(loginID: UUID) {
        lock.withLock {
            guard var map = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] else { return }
            map.removeValue(forKey: loginID.uuidString)
            defaults.set(map, forKey: Self.defaultsKey)
        }
    }
}

/// Whether `login` is a custom login whose command has not been approved for its current ID and
/// exact UTF-8 digest on this Mac.
public func needsApproval(_ login: Login, approvals: ApprovalStoring) -> Bool {
    guard case .custom(let command?) = login.kind, !command.isEmpty else { return false }
    return approvals.approvedDigest(for: login.id) != commandDigest(for: command)
}
