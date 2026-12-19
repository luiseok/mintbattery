import Foundation
import GRDB
import Measurement

/// A voltage, current and charge reading for the charts. A value that could not be read is nil.
public struct BatterySample: Equatable, Sendable {
    public let at: Date
    public let voltageMV, amperageMA, chargePercent: Int?
}

extension HistoryStore {
    /// Returns whether the sample was stored. Nothing is stored, and no device is created,
    /// when all three values are unread or the device has no usable serial number. How often
    /// to sample is the caller's decision.
    @discardableResult
    public func recordSample(_ r: BatteryReading, of d: DeviceIdentity, at: Date) throws -> Bool {
        // The file refuses values that cannot be real; they count as unread.
        let voltage = r.voltageMV.flatMap { $0 > 0 ? $0 : nil }
        let charge = r.chargePercent.flatMap { (0...100).contains($0) ? $0 : nil }
        guard voltage != nil || r.amperageMA != nil || charge != nil else { return false }
        let now = Self.storedPrecision(at)
        return try database.write { db in
            guard let deviceID = try Self.saveDevice(d, at: now, in: db) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO battery_samples (device_id, measured_at, voltage_mv, amperage_ma, charge_percent)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [deviceID, now.unixMilliseconds, voltage, r.amperageMA, charge])
            try Self.markSeen(deviceID: deviceID, at: now, in: db)
            return true
        }
    }

    /// Both ends are included; pass the current time as `end` to leave out samples from a clock
    /// that was wrongly ahead. Oldest first, in the order of recording among equal times.
    public func samples(deviceID: UUID, from start: Date, through end: Date) throws -> [BatterySample] {
        try database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT measured_at, voltage_mv, amperage_ma, charge_percent FROM battery_samples
                    WHERE device_id = ? AND measured_at BETWEEN ? AND ? ORDER BY measured_at, seq
                    """,
                arguments: [deviceID.uuidString, start.unixMilliseconds, end.unixMilliseconds]
            ).map {
                BatterySample(
                    at: Date(unixMilliseconds: $0["measured_at"]), voltageMV: $0["voltage_mv"],
                    amperageMA: $0["amperage_ma"], chargePercent: $0["charge_percent"])
            }
        }
    }

    /// Deletes the samples of every device that are older than `keeping` seconds. Nothing else
    /// is touched, and the file is not written when there is nothing to delete.
    ///
    /// The age counts from the newest sample if that is before `now`, so that a clock jumping
    /// ahead deletes nothing: call this before storing a sample with the new time. A clock that
    /// stays wrong until the next pruning still deletes samples that are not old.
    public func pruneSamples(keeping: TimeInterval, now: Date) throws {
        try database.write { db in
            try db.execute(
                sql: """
                    DELETE FROM battery_samples
                    WHERE measured_at < min(?, (SELECT max(measured_at) FROM battery_samples)) - ?
                    """,
                arguments: [now.unixMilliseconds, Int64(keeping * 1_000)])
        }
    }
}
