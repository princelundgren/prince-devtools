import Foundation
import IOKit
import os

/// Reads the system's sleep-disabled flag, `SleepDisabled` on the IORegistry's `IOPMrootDomain`,
/// which `pmset disablesleep` sets. Needs no privileges and starts no process.
public enum SleepFlagReader {
    private static let log = Logger(subsystem: "com.princelundgren.princedevtools", category: "keep-awake-flag")

    /// The flag as it reads now: `false` while the kernel hasn't published the key, `nil` when
    /// `IOPMrootDomain` can't be found (logged as an error) or its value isn't a boolean.
    public static func read() -> Bool? {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else {
            log.error("IOPMrootDomain not found; the sleep flag can't be read")
            return nil
        }
        defer { IOObjectRelease(rootDomain) }
        // The kernel publishes the key only once a client has set it, so absent means 0.
        guard let value = IORegistryEntryCreateCFProperty(rootDomain, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        else { return false }
        return value as? Bool
    }

    /// Reads the flag repeatedly until it matches `expected` or `maxAttempts` runs out.
    /// After `pmset` exits, `IOPMrootDomain`'s property can lag briefly before reflecting the write.
    public static func confirm(
        expected: Bool,
        maxAttempts: Int = 50,
        pollInterval: TimeInterval = 0.001,
        read: () -> Bool? = SleepFlagReader.read,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> Bool {
        let attempts = max(1, maxAttempts)
        for attempt in 0..<attempts {
            if read() == expected { return true }
            if attempt + 1 < attempts {
                sleep(pollInterval)
            }
        }
        return false
    }
}
