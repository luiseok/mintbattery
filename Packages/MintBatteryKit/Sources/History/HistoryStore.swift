import Foundation
import GRDB
import Measurement

public enum HistoryError: Error, Equatable {
    /// The file was written by a newer version of the app.
    case newerVersion
    case cannotOpen
}

/// The local history of every measured device. Calls block while the file is read or
/// written, so keep them off the main thread.
public final class HistoryStore: Sendable {
    let database: DatabaseQueue
    private let appVersion: String

    /// Opens or creates the file. A file that cannot be used is left as it is.
    /// The folder holding it must belong to the app alone: it is made private to the user.
    public init(url: URL, appVersion: String) throws {
        do {
            database = try HistoryFile.open(url)
        } catch let error as HistoryError {
            throw error
        } catch {
            throw HistoryError.cannotOpen
        }
        self.appVersion = appVersion
    }

    private init(database: DatabaseQueue, appVersion: String) {
        self.database = database
        self.appVersion = appVersion
    }

    public static func inMemory(appVersion: String) throws -> HistoryStore {
        let database = try DatabaseQueue()
        try Schema.migrator.migrate(database)
        return HistoryStore(database: database, appVersion: appVersion)
    }

    /// Later calls throw.
    public func close() throws {
        try database.close()
    }

    // MARK: - Recording

    /// Returns whether the reading was recorded. A device without a serial number is never
    /// stored, because its history could be mixed up with another device's.
    @discardableResult
    public func recordBattery(_ r: BatteryReading, of d: DeviceIdentity, at: Date) throws -> Bool {
        guard let serial = Self.trimmed(d.serial) else { return false }
        let now = Self.storedPrecision(at)
        var reading = r
        reading.batterySerial = Self.trimmed(r.batterySerial)
        return try database.write { db in
            let deviceID = try Self.saveDevice(d, serial: serial, at: now, in: db)
            let last = try Self.lastKnownBattery(deviceID: deviceID, in: db)
            guard RecordPolicy.shouldRecord(reading, last: last, at: now) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO battery_measurements (
                        id, device_id, measured_at, cycle_count, os_health_percent, estimated_health_percent,
                        full_charge_capacity_mah, nominal_capacity_mah, design_capacity_mah, battery_serial,
                        source, os_version, app_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, deviceID, now.unixMilliseconds, reading.cycleCount, reading.osHealthPercent,
                    reading.estimatedHealthPercent, reading.fullChargeCapacityMAh, reading.nominalCapacityMAh,
                    reading.designCapacityMAh, reading.batterySerial, reading.source.rawValue, d.osVersion, appVersion,
                ])
            return true
        }
    }

    /// Returns whether the reading was recorded; see `recordBattery`.
    @discardableResult
    public func recordStorage(_ r: StorageReading, of d: DeviceIdentity, at: Date) throws -> Bool {
        guard let serial = Self.trimmed(d.serial) else { return false }
        let now = Self.storedPrecision(at)
        return try database.write { db in
            let deviceID = try Self.saveDevice(d, serial: serial, at: now, in: db)
            let last = try Row.fetchOne(
                db,
                sql: """
                    SELECT percentage_used, measured_at FROM storage_measurements
                    WHERE device_id = ? ORDER BY seq DESC LIMIT 1
                    """,
                arguments: [deviceID])
            guard RecordPolicy.shouldRecord(
                r, lastPercentageUsed: last?["percentage_used"],
                lastAt: last.map { Date(unixMilliseconds: $0["measured_at"]) }, at: now) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO storage_measurements (
                        id, device_id, measured_at, percentage_used, bytes_written, bytes_read,
                        power_cycles, power_on_hours, model, manufacturer, os_version, app_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, deviceID, now.unixMilliseconds, r.percentageUsed, r.bytesWritten, r.bytesRead,
                    r.powerCycles, r.powerOnHours, r.model, r.manufacturer, d.osVersion, appVersion,
                ])
            return true
        }
    }

    /// Creates or updates the row of a device and returns its ID. A value that could not be
    /// read this time never replaces a known one.
    static func saveDevice(_ d: DeviceIdentity, serial: String, at now: Date, in db: Database) throws -> String {
        try db.execute(
            sql: """
                INSERT INTO devices (
                    id, kind, serial, hardware_model, chip, memory_bytes, storage_bytes, first_seen_at, last_seen_at)
                VALUES (:id, :kind, :serial, :model, :chip, :memory, :storage, :now, :now)
                ON CONFLICT (serial) DO UPDATE SET
                    hardware_model = coalesce(excluded.hardware_model, hardware_model),
                    chip = coalesce(excluded.chip, chip),
                    memory_bytes = coalesce(excluded.memory_bytes, memory_bytes),
                    storage_bytes = coalesce(excluded.storage_bytes, storage_bytes),
                    last_seen_at = max(excluded.last_seen_at, last_seen_at)
                """,
            arguments: [
                "id": UUID().uuidString, "kind": d.kind.rawValue, "serial": serial,
                "model": trimmed(d.hardwareModel), "chip": trimmed(d.chip),
                "memory": d.memoryBytes, "storage": d.storageBytes, "now": now.unixMilliseconds,
            ])
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM devices WHERE serial = ?", arguments: [serial])
        else { throw DatabaseError(resultCode: .SQLITE_INTERNAL) }
        return id
    }

    private static func lastKnownBattery(deviceID: String, in db: Database) throws -> LastKnownBattery? {
        func lastRead(_ column: String) -> String {
            """
            (SELECT \(column) FROM battery_measurements
             WHERE device_id = :device AND \(column) IS NOT NULL ORDER BY seq DESC LIMIT 1) AS \(column)
            """
        }
        return try Row.fetchOne(
            db,
            sql: """
                SELECT measured_at, \(lastRead("cycle_count")), \(lastRead("os_health_percent")),
                    \(lastRead("battery_serial"))
                FROM battery_measurements WHERE device_id = :device ORDER BY seq DESC LIMIT 1
                """,
            arguments: ["device": deviceID]
        ).map { row in
            LastKnownBattery(
                measuredAt: Date(unixMilliseconds: row["measured_at"]), cycleCount: row["cycle_count"],
                osHealthPercent: row["os_health_percent"], batterySerial: row["battery_serial"])
        }
    }

    /// Without surrounding whitespace; nil when nothing is left.
    private static func trimmed(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "" ? nil : text
    }

    /// Rounds the way the file does, so that times compare the same before and after storing.
    private static func storedPrecision(_ date: Date) -> Date {
        Date(unixMilliseconds: date.unixMilliseconds)
    }

    // MARK: - Reading

    /// Every device, first seen first.
    public func devices() throws -> [DeviceRecord] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM devices ORDER BY first_seen_at, id").map(DeviceRecord.init(row:))
        }
    }

    /// Oldest first.
    public func batteryHistory(deviceID: UUID) throws -> [BatteryMeasurement] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM battery_measurements WHERE device_id = ? ORDER BY measured_at, seq",
                arguments: [deviceID.uuidString]
            ).map(BatteryMeasurement.init(row:))
        }
    }

    /// Oldest first.
    public func storageHistory(deviceID: UUID) throws -> [StorageMeasurement] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM storage_measurements WHERE device_id = ? ORDER BY measured_at, seq",
                arguments: [deviceID.uuidString]
            ).map(StorageMeasurement.init(row:))
        }
    }

    /// The health the OS reported last, never an estimate, and when that was recorded.
    public func lastKnownOSHealth(serial: String) throws -> (percent: Int, measuredAt: Date)? {
        try database.read { db in
            try Row.fetchOne(
                db,
                sql: """
                    SELECT os_health_percent, measured_at FROM battery_measurements
                    WHERE device_id = (SELECT id FROM devices WHERE serial = ?) AND os_health_percent IS NOT NULL
                    ORDER BY seq DESC LIMIT 1
                    """,
                arguments: [Self.trimmed(serial)]
            ).map { ($0["os_health_percent"], Date(unixMilliseconds: $0["measured_at"])) }
        }
    }

    // MARK: - Deleting

    /// Deletes a device with everything recorded for it, and its traces in the file.
    /// After an error, calling again finishes the job.
    public func deleteDevice(id: UUID) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM devices WHERE id = ?", arguments: [id.uuidString])
        }
        // SQLite can leave copies of deleted entries in unused parts of a page, even with
        // secure_delete. Rebuilding the file drops them.
        try database.vacuum()
    }
}
