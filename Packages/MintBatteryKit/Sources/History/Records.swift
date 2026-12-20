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
    /// Of an iPhone or iPad. For a Mac, its `StorageMeasurement`s have them.
    public let storageModel: String?
    public let storageManufacturer: String?
    public let isCellular: Bool?
    public let firstSeenAt: Date
    public let lastSeenAt: Date
}

/// A stored battery measurement with what only the file knows about it.
public struct BatteryRecord: Identifiable, Equatable, Sendable {
    /// Goes up with every record. Unlike the time of the measurement it does not depend on the clock.
    public let seq: Int64
    public let deviceID: UUID
    public let measurement: BatteryMeasurement

    public var id: UUID { measurement.id }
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
    init(row: Row, storage: DeviceDetails) throws {
        id = try row.parse("id", UUID.init(uuidString:))
        kind = try row.parse("kind", DeviceKind.init(rawValue:))
        serial = row["serial"]
        hardwareModel = row["hardware_model"] ?? ""
        chip = row["chip"]
        memoryBytes = row["memory_bytes"]
        // The row keeps a value that was not read again, so it can be of a storage replaced since.
        storageBytes = kind == .mac ? row["storage_bytes"] : storage.storageBytes
        storageModel = storage.storageModel
        storageManufacturer = storage.storageManufacturer
        isCellular = row["is_cellular"]
        firstSeenAt = Date(unixMilliseconds: row["first_seen_at"])
        lastSeenAt = Date(unixMilliseconds: row["last_seen_at"])
    }
}

extension BatteryRecord {
    /// Needs the columns `kind` and `serial` of the device too.
    init(row: Row) throws {
        seq = row["seq"]
        deviceID = try row.parse("device_id", UUID.init(uuidString:))
        measurement = BatteryMeasurement(
            id: try row.parse("id", UUID.init(uuidString:)), schemaVersion: row["schema_version"],
            measuredAt: Date(unixMilliseconds: row["measured_at"]),
            deviceKind: try row.parse("kind", DeviceKind.init(rawValue:)), deviceSerial: row["serial"],
            hardwareModel: row["hardware_model"], osVersion: row["os_version"],
            source: try row.parse("source", MeasurementSource.init(rawValue:)), batterySerial: row["battery_serial"],
            cycleCount: row["cycle_count"], osHealthPercent: row["os_health_percent"],
            osCondition: (row["os_condition"] as String?).flatMap(BatteryCondition.init(rawValue:)),
            osReportedAt: (row["os_reported_at"] as Int64?).map(Date.init(unixMilliseconds:)),
            fullChargeCapacityMAh: row["full_charge_capacity_mah"], nominalCapacityMAh: row["nominal_capacity_mah"],
            designCapacityMAh: row["design_capacity_mah"], rawValues: row["raw_values"],
            appVersion: row["app_version"], appBuild: row["app_build"])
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
