import Foundation
import Measurement

/// The time of a device's last recorded row and, for each value, the last one read from the
/// latest known battery. A reading from yet another battery is a change by its serial alone.
struct LastKnownBattery {
    var measuredAt: Date
    var cycleCount: Int?
    var osHealthPercent: Int?
    var osCondition: BatteryCondition?
    var batterySerial: String?
}

struct LastKnownStorage {
    var measuredAt: Date
    var percentageUsed: Int
}

/// Decides when a reading becomes a permanent record: the first one, a change, or once a day, but
/// see `maxRecordsWithinADay`.
/// `last` is what was recorded last, whatever its time.
enum RecordPolicy {
    static let interval: TimeInterval = 86_400
    /// Values come from the device. One that keeps changing them must not fill the disk. The limit
    /// is for each serial number.
    static let maxRecordsWithinADay = 50
    /// For a device that connects under ever new serial numbers. This is more iPhones and iPads than
    /// anybody connects for the first time in a day. Further ones are shown, but not recorded.
    static let maxNewDevicesWithinADay = 200

    /// Capacity in mAh fluctuates on every read, so it is not a reason to record. A reading
    /// without any value is never recorded: it would only put off the next daily record.
    ///
    /// `recordsWithinADay` is how many rows the device has within a day of the new reading, before
    /// and after it. They are only counted if the reading would otherwise be recorded.
    static func shouldRecord(
        _ new: BatteryMeasurement, last: LastKnownBattery?, recordsWithinADay: @autoclosure () throws -> Int
    ) rethrows -> Bool {
        guard new.cycleCount != nil || new.osHealthPercent != nil || new.osCondition != nil
                || new.fullChargeCapacityMAh != nil
                || new.nominalCapacityMAh != nil || new.designCapacityMAh != nil else { return false }
        guard let last else { return true }
        let isWanted = isChange(new.cycleCount, from: last.cycleCount)
            || isChange(new.osHealthPercent, from: last.osHealthPercent)
            || isChange(new.osCondition, from: last.osCondition)
            || isChange(new.batterySerial, from: last.batterySerial)
            || isDue(last: last.measuredAt, now: new.measuredAt)
        return try isWanted && recordsWithinADay() < maxRecordsWithinADay
    }

    static func shouldRecord(_ new: StorageReading, last: LastKnownStorage?, at now: Date) -> Bool {
        guard let last else { return true }
        return new.percentageUsed != last.percentageUsed || isDue(last: last.measuredAt, now: now)
    }

    /// Once, and again only after a change: nothing else about it can be read. `known` is empty
    /// before the first record.
    static func shouldRecord(
        storage new: DeviceDetails, known: DeviceDetails, recordsWithinADay: @autoclosure () throws -> Int
    ) rethrows -> Bool {
        try known.followed(by: new) != known && recordsWithinADay() < maxRecordsWithinADay
    }

    /// A value that could not be read is not a change; one read for the first time is.
    private static func isChange<T: Equatable>(_ new: T?, from last: T?) -> Bool {
        new != nil && new != last
    }

    /// A small step back of the clock is not due. A large one is: after a wrong time far in the
    /// future, daily records would otherwise stop until that time comes.
    private static func isDue(last: Date, now: Date) -> Bool {
        abs(now.timeIntervalSince(last)) >= interval
    }
}
