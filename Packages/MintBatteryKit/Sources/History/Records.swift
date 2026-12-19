import Foundation
import GRDB
import Measurement

/// A device whose history is kept. Identified by its kind and serial number.
public struct DeviceRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: DeviceKind
    public let serial: String
    public let hardwareModel: String        // empty when it was never read
    public let chip: String?
    public let memoryBytes: Int64?
    public let storageBytes: Int64?
    public let firstSeenAt: Date
    public let lastSeenAt: Date
}

public struct BatteryMeasurement: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Goes up with every record. Unlike `measuredAt` it does not depend on the clock.
    public let seq: Int64
    public let deviceID: UUID
    public let measuredAt: Date
    public let cycleCount: Int?
    public let osHealthPercent: Int?
    public let osCondition: BatteryCondition?
    public let estimatedHealthPercent: Double?
    public let fullChargeCapacityMAh: Int?
    public let nominalCapacityMAh: Int?
    public let designCapacityMAh: Int?
    public let batterySerial: String?
    public let source: MeasurementSource
    public let osVersion: String
    public let appVersion: String
}

public struct StorageMeasurement: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Goes up with every record. Unlike `measuredAt` it does not depend on the clock.
    public let seq: Int64
    public let deviceID: UUID
    public let measuredAt: Date
    public let reading: StorageReading
    public let osVersion: String
    public let appVersion: String
}

// Row decoding. Columns not handled by `parse` are guaranteed by the schema's types and constraints.

extension DeviceRecord {
    init(row: Row) throws {
        id = try row.parse("id", UUID.init(uuidString:))
        kind = try row.parse("kind", DeviceKind.init(rawValue:))
        serial = row["serial"]
        hardwareModel = row["hardware_model"] ?? ""
        chip = row["chip"]
        memoryBytes = row["memory_bytes"]
        storageBytes = row["storage_bytes"]
        firstSeenAt = Date(unixMilliseconds: row["first_seen_at"])
        lastSeenAt = Date(unixMilliseconds: row["last_seen_at"])
    }
}

extension BatteryMeasurement {
    init(row: Row) throws {
        id = try row.parse("id", UUID.init(uuidString:))
        seq = row["seq"]
        deviceID = try row.parse("device_id", UUID.init(uuidString:))
        measuredAt = Date(unixMilliseconds: row["measured_at"])
        cycleCount = row["cycle_count"]
        osHealthPercent = row["os_health_percent"]
        osCondition = (row["os_condition"] as String?).flatMap(BatteryCondition.init(rawValue:))
        estimatedHealthPercent = row["estimated_health_percent"]
        fullChargeCapacityMAh = row["full_charge_capacity_mah"]
        nominalCapacityMAh = row["nominal_capacity_mah"]
        designCapacityMAh = row["design_capacity_mah"]
        batterySerial = row["battery_serial"]
        source = try row.parse("source", MeasurementSource.init(rawValue:))
        osVersion = row["os_version"]
        appVersion = row["app_version"]
    }
}

extension StorageMeasurement {
    init(row: Row) throws {
        id = try row.parse("id", UUID.init(uuidString:))
        seq = row["seq"]
        deviceID = try row.parse("device_id", UUID.init(uuidString:))
        measuredAt = Date(unixMilliseconds: row["measured_at"])
        reading = StorageReading(
            percentageUsed: row["percentage_used"], bytesWritten: row["bytes_written"], bytesRead: row["bytes_read"],
            powerCycles: row["power_cycles"], powerOnHours: row["power_on_hours"],
            model: row["model"], manufacturer: row["manufacturer"])
        osVersion = row["os_version"]
        appVersion = row["app_version"]
    }
}

extension Row {
    /// The error names the column only: GRDB's own decoding errors print the whole row,
    /// serial numbers included.
    fileprivate func parse<T>(_ column: String, _ convert: (String) -> T?) throws -> T {
        guard let value = convert(self[column]) else {
            throw DatabaseError(resultCode: .SQLITE_MISMATCH, message: "invalid value in column \(column)")
        }
        return value
    }
}

extension Date {
    init(unixMilliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(unixMilliseconds) / 1_000)
    }

    var unixMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1_000).rounded()) }
}
