/// Whether the startup disk is in a drop below the threshold, for the low-space notification.
///
/// It follows the disk card's clear margin but, unlike the card, holds through failed readings,
/// which it is never given, and re-bases instead of clearing when the threshold changes.
struct DiskDrop {
    private var isDropping = false
    private var lastFreeBytes: UInt64?

    /// Records a reading and returns whether it starts a new drop.
    mutating func starts(freeBytes: UInt64, thresholdGB: Int) -> Bool {
        lastFreeBytes = freeBytes
        let wasDropping = isDropping
        isDropping = HealthEvaluator.isDiskLow(freeBytes: freeBytes, thresholdGB: thresholdGB, wasLow: wasDropping)
        return isDropping && !wasDropping
    }

    /// Judges the last reading against a new threshold; low space then counts as a drop already under way.
    mutating func rebase(thresholdGB: Int) {
        guard let lastFreeBytes else { return }
        isDropping = HealthEvaluator.isDiskLow(freeBytes: lastFreeBytes, thresholdGB: thresholdGB, wasLow: false)
    }
}
