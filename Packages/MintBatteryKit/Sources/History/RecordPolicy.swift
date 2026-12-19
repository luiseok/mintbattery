import Foundation
import Measurement

/// The time of a device's last recorded row and, for each value, the last one that was read.
struct LastKnownBattery {
    var measuredAt: Date
    var cycleCount: Int?
    var osHealthPercent: Int?
    var batterySerial: String?
}

/// Decides when a reading becomes a permanent record: the first one, a change, or once a day.
enum RecordPolicy {
    static let interval: TimeInterval = 86_400

    /// Capacity in mAh fluctuates on every read, so it is not a reason to record.
    static func shouldRecord(_ new: BatteryReading, last: LastKnownBattery?, at now: Date) -> Bool {
        guard let last else { return true }
        return isChange(new.cycleCount, from: last.cycleCount)
            || isChange(new.osHealthPercent, from: last.osHealthPercent)
            || isChange(new.batterySerial, from: last.batterySerial)
            || isDue(last: last.measuredAt, now: now)
    }

    static func shouldRecord(_ new: StorageReading, lastPercentageUsed: Int?, lastAt: Date?, at now: Date) -> Bool {
        guard let lastAt else { return true }
        return isChange(new.percentageUsed, from: lastPercentageUsed) || isDue(last: lastAt, now: now)
    }

    /// A value that could not be read is not a change; one read for the first time is.
    private static func isChange<T: Equatable>(_ new: T?, from last: T?) -> Bool {
        new != nil && new != last
    }

    /// False when the clock went backwards.
    private static func isDue(last: Date, now: Date) -> Bool {
        now.timeIntervalSince(last) >= interval
    }
}
