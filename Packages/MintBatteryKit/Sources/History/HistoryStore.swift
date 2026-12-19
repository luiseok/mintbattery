import Foundation
import GRDB
import Measurement

public enum HistoryError: Error, Equatable {
    /// The file was written by a newer version of the app.
    case newerVersion
    case cannotOpen
    /// The records were deleted, but their traces may still be in the file.
    case notCleaned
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
        let now = Self.storedPrecision(at)
        var reading = r
        reading.batterySerial = Self.serial(r.batterySerial)
        return try database.write { db in
            guard let deviceID = try Self.saveDevice(d, at: now, in: db) else { return false }
            let last = try Self.lastKnownBattery(deviceID: deviceID, in: db)
            guard RecordPolicy.shouldRecord(reading, last: last, at: now) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO battery_measurements (
                        id, device_id, measured_at, cycle_count, os_health_percent, os_condition,
                        estimated_health_percent, full_charge_capacity_mah, nominal_capacity_mah,
                        design_capacity_mah, battery_serial,
                        source, os_version, app_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, deviceID, now.unixMilliseconds, reading.cycleCount, reading.osHealthPercent,
                    reading.osCondition?.rawValue, reading.estimatedHealthPercent, reading.fullChargeCapacityMAh,
                    reading.nominalCapacityMAh, reading.designCapacityMAh, reading.batterySerial, reading.source.rawValue,
                    Self.osVersion(d), appVersion,
                ])
            try Self.markSeen(deviceID: deviceID, at: now, in: db)
            return true
        }
    }

    /// Returns whether the reading was recorded; see `recordBattery`.
    @discardableResult
    public func recordStorage(_ r: StorageReading, of d: DeviceIdentity, at: Date) throws -> Bool {
        let now = Self.storedPrecision(at)
        return try database.write { db in
            guard let deviceID = try Self.saveDevice(d, at: now, in: db) else { return false }
            let last = try Self.lastKnownStorage(deviceID: deviceID, in: db)
            guard RecordPolicy.shouldRecord(r, last: last, at: now) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO storage_measurements (
                        id, device_id, measured_at, percentage_used, bytes_written, bytes_read,
                        power_cycles, power_on_hours, model, manufacturer, os_version, app_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, deviceID, now.unixMilliseconds, r.percentageUsed, r.bytesWritten, r.bytesRead,
                    r.powerCycles, r.powerOnHours, Self.text(r.model), Self.text(r.manufacturer),
                    Self.osVersion(d), appVersion,
                ])
            try Self.markSeen(deviceID: deviceID, at: now, in: db)
            return true
        }
    }

    /// Creates or updates the row of a device and returns its ID, or nil without a usable
    /// serial number. The kind is part of the identity: a phone claiming this Mac's serial
    /// number must neither write into the Mac's history nor keep the Mac from being recorded.
    ///
    /// A value that could not be read never replaces a known one. A time a day or more before
    /// `last_seen_at` means that the clock was wrong then and is right now. The row is left
    /// alone, and nothing is written, when only `last_seen_at` would move by less than a
    /// minute: readings can come every few seconds.
    static func saveDevice(_ d: DeviceIdentity, at now: Date, in db: Database) throws -> String? {
        guard let serial = serial(d.serial) else { return nil }
        try db.execute(
            sql: """
                INSERT INTO devices (
                    id, kind, serial, hardware_model, chip, memory_bytes, storage_bytes, first_seen_at, last_seen_at)
                VALUES (:id, :kind, :serial, :model, :chip, :memory, :storage, :now, :now)
                ON CONFLICT (serial, kind) DO UPDATE SET
                    hardware_model = coalesce(excluded.hardware_model, hardware_model),
                    chip = coalesce(excluded.chip, chip),
                    memory_bytes = coalesce(excluded.memory_bytes, memory_bytes),
                    storage_bytes = coalesce(excluded.storage_bytes, storage_bytes),
                    first_seen_at = iif(:now <= last_seen_at - :day, min(:now, first_seen_at), first_seen_at),
                    last_seen_at = iif(:now <= last_seen_at - :day, :now, max(:now, last_seen_at))
                WHERE :now >= last_seen_at + 60000
                    OR :now <= last_seen_at - :day
                    OR coalesce(excluded.hardware_model, hardware_model) IS NOT hardware_model
                    OR coalesce(excluded.chip, chip) IS NOT chip
                    OR coalesce(excluded.memory_bytes, memory_bytes) IS NOT memory_bytes
                    OR coalesce(excluded.storage_bytes, storage_bytes) IS NOT storage_bytes
                """,
            arguments: [
                "id": UUID().uuidString, "kind": d.kind.rawValue, "serial": serial,
                "model": text(d.hardwareModel), "chip": text(d.chip),
                "memory": d.memoryBytes, "storage": d.storageBytes,
                "now": now.unixMilliseconds, "day": Int64(RecordPolicy.interval * 1_000),
            ])
        return try deviceID(of: d, in: db)
    }

    /// The ID of the stored device with this serial number and kind, if any.
    static func deviceID(of d: DeviceIdentity, in db: Database) throws -> String? {
        guard let serial = serial(d.serial) else { return nil }
        return try String.fetchOne(
            db, sql: "SELECT id FROM devices WHERE serial = ? AND kind = ?", arguments: [serial, d.kind.rawValue])
    }

    /// A device is seen at least as late as its measurements.
    static func markSeen(deviceID: String, at now: Date, in db: Database) throws {
        try db.execute(
            sql: "UPDATE devices SET last_seen_at = :now WHERE id = :device AND last_seen_at < :now",
            arguments: ["now": now.unixMilliseconds, "device": deviceID])
    }

    private static func lastKnownBattery(deviceID: String, in db: Database) throws -> LastKnownBattery? {
        func lastRead(_ column: String) -> String {
            """
            (SELECT \(column) FROM battery_measurements
             WHERE device_id = :device AND seq >= :start AND \(column) IS NOT NULL
             ORDER BY seq DESC LIMIT 1) AS \(column)
            """
        }
        return try Row.fetchOne(
            db,
            sql: """
                SELECT measured_at, \(lastRead("cycle_count")), \(lastRead("os_health_percent")),
                    \(lastRead("os_condition")), \(lastRead("battery_serial"))
                FROM battery_measurements WHERE device_id = :device ORDER BY seq DESC LIMIT 1
                """,
            arguments: ["device": deviceID, "start": try firstRowOfLatestBattery(deviceID: deviceID, in: db)]
        ).map { row in
            LastKnownBattery(
                measuredAt: Date(unixMilliseconds: row["measured_at"]), cycleCount: row["cycle_count"],
                osHealthPercent: row["os_health_percent"],
                osCondition: (row["os_condition"] as String?).flatMap(BatteryCondition.init(rawValue:)),
                batterySerial: row["battery_serial"])
        }
    }

    /// The `seq` of the first row that surely describes the battery now in the device: the
    /// first to name it after the last row naming another one. An unnamed row in between may
    /// belong to either battery. Without a replacement this is 0, so that every row counts.
    private static func firstRowOfLatestBattery(deviceID: String, in db: Database) throws -> Int64 {
        let latest = """
            (SELECT battery_serial FROM battery_measurements
             WHERE device_id = :device AND battery_serial IS NOT NULL ORDER BY seq DESC LIMIT 1)
            """
        return try Int64.fetchOne(
            db,
            sql: """
                SELECT min(seq) FROM battery_measurements
                WHERE device_id = :device AND battery_serial = \(latest) AND seq > (
                    SELECT max(seq) FROM battery_measurements
                    WHERE device_id = :device AND battery_serial <> \(latest))
                """,
            arguments: ["device": deviceID]) ?? 0
    }

    private static func lastKnownStorage(deviceID: String, in db: Database) throws -> LastKnownStorage? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT measured_at, percentage_used FROM storage_measurements
                WHERE device_id = ? ORDER BY seq DESC LIMIT 1
                """,
            arguments: [deviceID]
        ).map { row in
            LastKnownStorage(
                measuredAt: Date(unixMilliseconds: row["measured_at"]), percentageUsed: row["percentage_used"])
        }
    }

    // Text comes from the measured device, which may send anything. It is trimmed, and blank
    // or overlong text counts as unread, so that no reading can fill the disk.

    private static func serial(_ text: String?) -> String? { usable(text, maxBytes: 64) }

    private static func text(_ text: String?) -> String? { usable(text, maxBytes: 128) }

    private static func usable(_ text: String?, maxBytes: Int) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return text.isEmpty || text.utf8.count > maxBytes ? nil : text
    }

    /// Every record needs an OS version, so an overlong one is cut instead.
    private static func osVersion(_ d: DeviceIdentity) -> String {
        var version = d.osVersion.prefix(128)
        while version.utf8.count > 128 { version.removeLast() }
        return String(version)
    }

    /// Rounds the way the file does, so that times compare the same before and after storing.
    static func storedPrecision(_ date: Date) -> Date {
        Date(unixMilliseconds: date.unixMilliseconds)
    }

    // MARK: - Reading

    /// Every device, first seen first.
    public func devices() throws -> [DeviceRecord] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM devices ORDER BY first_seen_at, id").map(DeviceRecord.init(row:))
        }
    }

    /// The stored device with the kind and serial number of `d`, or nil if nothing was recorded for it.
    public func deviceID(of d: DeviceIdentity) throws -> UUID? {
        try database.read { try Self.deviceID(of: d, in: $0) }.flatMap(UUID.init(uuidString:))
    }

    /// In the order of recording, which is not that of the times if the clock was wrong.
    public func batteryHistory(deviceID: UUID) throws -> [BatteryMeasurement] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM battery_measurements WHERE device_id = ? ORDER BY seq",
                arguments: [deviceID.uuidString]
            ).map(BatteryMeasurement.init(row:))
        }
    }

    /// In the order of recording, which is not that of the times if the clock was wrong.
    public func storageHistory(deviceID: UUID) throws -> [StorageMeasurement] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM storage_measurements WHERE device_id = ? ORDER BY seq",
                arguments: [deviceID.uuidString]
            ).map(StorageMeasurement.init(row:))
        }
    }

    /// The health the OS last reported for the battery now in the device, never an estimate,
    /// and when that was recorded. `batterySerial` is the serial number of that battery if it
    /// is known: a new battery may not have been recorded yet.
    public func lastKnownOSHealth(
        of d: DeviceIdentity, batterySerial: String?
    ) throws -> (percent: Int, measuredAt: Date)? {
        try database.read { db in
            guard let deviceID = try Self.deviceID(of: d, in: db) else { return nil }
            if let serial = Self.serial(batterySerial),
               let stored = try Self.lastKnownBattery(deviceID: deviceID, in: db)?.batterySerial,
               stored != serial { return nil }
            return try Row.fetchOne(
                db,
                sql: """
                    SELECT os_health_percent, measured_at FROM battery_measurements
                    WHERE device_id = ? AND seq >= ? AND os_health_percent IS NOT NULL
                    ORDER BY seq DESC LIMIT 1
                    """,
                arguments: [deviceID, try Self.firstRowOfLatestBattery(deviceID: deviceID, in: db)]
            ).map { ($0["os_health_percent"], Date(unixMilliseconds: $0["measured_at"])) }
        }
    }

    // MARK: - Deleting

    /// Deletes a device with everything recorded for it, and its traces in the file. After
    /// `notCleaned` only the traces are left: calling again, or opening the file the next time,
    /// removes them. After any other error nothing was deleted.
    public func deleteDevice(id: UUID) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM devices WHERE id = ?", arguments: [id.uuidString])
            try PendingCleanUp.mark(db)
        }
        do { try PendingCleanUp.finish(database) } catch { throw HistoryError.notCleaned }
    }
}
