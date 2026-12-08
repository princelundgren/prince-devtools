import Foundation
import IOKit.ps
import KeepAwake
import notify

@MainActor
final class KeepAwakePowerMonitor {
    private var sourceToken: Int32?
    private var lowPowerModeObserver: NSObjectProtocol?

    /// The internal battery; `nil` on a Mac without one, and, logged as an error, when the power
    /// sources can't be read.
    nonisolated static func power() -> PowerSnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            keepAwakeLog.error("Couldn't read the power sources")
            return nil
        }
        let descriptions = sources.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return PowerSnapshot.internalBattery(in: descriptions)
    }

    nonisolated static func readings() -> Readings {
        Readings(power: power(), lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Calls `onSourceChange` each time the Mac moves between charger and battery, and
    /// `onLowPowerModeChange` each time Low Power Mode changes, until `stop()`. Does nothing
    /// while already started.
    func start(
        onSourceChange: @escaping @MainActor () -> Void,
        onLowPowerModeChange: @escaping @MainActor (Bool) -> Void
    ) {
        if sourceToken == nil {
            var token: Int32 = 0
            let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, .main) { @Sendable _ in
                MainActor.assumeIsolated { onSourceChange() }
            }
            if status == NOTIFY_STATUS_OK {
                sourceToken = token
            } else {
                keepAwakeLog.error("Couldn't watch the power source: notify status \(status)")
            }
        }
        if lowPowerModeObserver == nil {
            lowPowerModeObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: ProcessInfo.processInfo,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    onLowPowerModeChange(ProcessInfo.processInfo.isLowPowerModeEnabled)
                }
            }
        }
    }

    func stop() {
        if let sourceToken {
            notify_cancel(sourceToken)
            self.sourceToken = nil
        }
        if let lowPowerModeObserver {
            NotificationCenter.default.removeObserver(lowPowerModeObserver)
            self.lowPowerModeObserver = nil
        }
    }
}
