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
    private let appVersion: String      // of SSD records; a battery measurement has its own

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

    /// Stores the measurement unchanged if it is due, see `RecordPolicy`, and returns whether it was.
    @discardableResult
    public func recordBattery(_ measurement: BatteryMeasurement) throws -> Bool {
        let m = measurement
        let device = DeviceIdentity(
            kind: m.deviceKind, serial: m.deviceSerial, hardwareModel: m.hardwareModel ?? "", osVersion: m.osVersion)
        return try database.write { db in
            guard let deviceID = try Self.saveDevice(device, at: m.measuredAt, in: db) else { return false }
            guard try RecordPolicy.shouldRecord(
                m, last: Self.lastKnownBattery(deviceID: deviceID, in: db),
                recordsWithinADay: Self.recordsWithinADay(
                    of: m.measuredAt, in: "battery_measurements", deviceID: deviceID, db)
            ) else { return false }
            try db.execute(
                sql: """
                    INSERT INTO battery_measurements (
                        id, device_id, schema_version, measured_at, hardware_model, cycle_count,
                        os_health_percent, os_condition, os_reported_at,
                        full_charge_capacity_mah, nominal_capacity_mah, design_capacity_mah,
                        battery_serial, raw_values, source, os_version, app_version, app_build)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    m.id.uuidString, deviceID, m.schemaVersion, m.measuredAt.unixMilliseconds, m.hardwareModel,
                    m.cycleCount, m.osHealthPercent, m.osCondition?.rawValue, m.osReportedAt?.unixMilliseconds,
                    m.fullChargeCapacityMAh, m.nominalCapacityMAh, m.designCapacityMAh,
                    m.batterySerial, m.rawValues, m.source.rawValue, m.osVersion, m.appVersion, m.appBuild,
                ])
            try Self.markSeen(deviceID: deviceID, at: m.measuredAt, in: db)
            return true
        }
    }

    /// Returns whether the reading was recorded. A device without a serial number is never
    /// stored, because its history could be mixed up with another device's.
    @discardableResult
    public func recordStorage(_ r: StorageReading, of d: DeviceIdentity, at: Date) throws -> Bool {
        let now = at.inWholeMilliseconds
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
                    r.powerCycles, r.powerOnHours, DeviceText.other(r.model), DeviceText.other(r.manufacturer),
                    DeviceText.osVersion(d.osVersion), appVersion,
                ])
            try Self.markSeen(deviceID: deviceID, at: now, in: db)
            return true
        }
    }

    /// Stores what an iPhone or iPad says about itself and its storage, and returns whether any of it
    /// was new. The storage gets a record only then.
    @discardableResult
    public func recordDetails(_ details: DeviceDetails, of d: DeviceIdentity, at: Date) throws -> Bool {
        let now = at.inWholeMilliseconds
        var d = d
        d.add(details)
        let new = DeviceDetails(
            storageBytes: d.storageBytes, storageModel: DeviceText.other(d.storageModel),
            storageManufacturer: DeviceText.other(d.storageManufacturer))
        return try database.write { [d] db in
            let wasCellular = try Self.deviceID(of: d, in: db).flatMap { try Self.isCellular(deviceID: $0, in: db) }
            guard let deviceID = try Self.saveDevice(d, at: now, in: db) else { return false }
            guard try RecordPolicy.shouldRecord(
                storage: new, known: Self.knownStorage(deviceID: deviceID, in: db),
                recordsWithinADay: Self.recordsWithinADay(of: now, in: "storage_parts", deviceID: deviceID, db)
            ) else { return d.isCellular != nil && d.isCellular != wasCellular }
            try db.execute(
                sql: """
                    INSERT INTO storage_parts (
                        id, device_id, measured_at, model, manufacturer, capacity_bytes, os_version, app_version)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, deviceID, now.unixMilliseconds, new.storageModel, new.storageManufacturer,
                    new.storageBytes, DeviceText.osVersion(d.osVersion), appVersion,
                ])
            try Self.markSeen(deviceID: deviceID, at: now, in: db)
            return true
        }
    }

    /// What was recorded of an iPhone or iPad. Empty if nothing was.
    public func knownDetails(of d: DeviceIdentity) throws -> DeviceDetails {
        try database.read { db in
            guard let deviceID = try Self.deviceID(of: d, in: db) else { return DeviceDetails() }
            var details = try Self.knownStorage(deviceID: deviceID, in: db)
            details.isCellular = try Self.isCellular(deviceID: deviceID, in: db)
            return details
        }
    }

    private static func isCellular(deviceID: String, in db: Database) throws -> Bool? {
        try Bool.fetchOne(db, sql: "SELECT is_cellular FROM devices WHERE id = ?", arguments: [deviceID])
    }

    /// Empty if none was recorded.
    private static func knownStorage(deviceID: String, in db: Database) throws -> DeviceDetails {
        try Row.fetchAll(
            db,
            sql: "SELECT model, manufacturer, capacity_bytes FROM storage_parts WHERE device_id = ? ORDER BY seq",
            arguments: [deviceID]
        ).reduce(DeviceDetails()) { known, row in
            known.followed(by: DeviceDetails(
                storageBytes: row["capacity_bytes"], storageModel: row["model"], storageManufacturer: row["manufacturer"]))
        }
    }

    /// Creates or updates the row of a device and returns its ID, or nil without a usable
    /// serial number or if too many devices are new, see `RecordPolicy`. The kind is part of the identity: a phone claiming this Mac's serial
    /// number must neither write into the Mac's history nor keep the Mac from being recorded.
    ///
    /// A value that could not be read never replaces a known one. A time a day or more before
    /// `last_seen_at` means that the clock was wrong then and is right now. The row is left
    /// alone, and nothing is written, when only `last_seen_at` would move by less than a
    /// minute: readings can come every few seconds.
    static func saveDevice(_ d: DeviceIdentity, at now: Date, in db: Database) throws -> String? {
        guard let serial = DeviceText.serial(d.serial) else { return nil }
        if d.kind != .mac, try deviceID(of: d, in: db) == nil,
           try newDevicesWithinADay(of: now, in: db) >= RecordPolicy.maxNewDevicesWithinADay { return nil }
        try db.execute(
            sql: """
                INSERT INTO devices (
                    id, kind, serial, hardware_model, chip, memory_bytes, storage_bytes, is_cellular,
                    first_seen_at, last_seen_at)
                VALUES (:id, :kind, :serial, :model, :chip, :memory, :storage, :cellular, :now, :now)
                ON CONFLICT (serial, kind) DO UPDATE SET
                    hardware_model = coalesce(excluded.hardware_model, hardware_model),
                    chip = coalesce(excluded.chip, chip),
                    memory_bytes = coalesce(excluded.memory_bytes, memory_bytes),
                    storage_bytes = coalesce(excluded.storage_bytes, storage_bytes),
                    is_cellular = coalesce(excluded.is_cellular, is_cellular),
                    first_seen_at = iif(:now <= last_seen_at - :day, min(:now, first_seen_at), first_seen_at),
                    last_seen_at = iif(:now <= last_seen_at - :day, :now, max(:now, last_seen_at))
                WHERE :now >= last_seen_at + 60000
                    OR :now <= last_seen_at - :day
                    OR coalesce(excluded.hardware_model, hardware_model) IS NOT hardware_model
                    OR coalesce(excluded.chip, chip) IS NOT chip
                    OR coalesce(excluded.memory_bytes, memory_bytes) IS NOT memory_bytes
                    OR coalesce(excluded.storage_bytes, storage_bytes) IS NOT storage_bytes
                    OR coalesce(excluded.is_cellular, is_cellular) IS NOT is_cellular
                """,
            arguments: [
                "id": UUID().uuidString, "kind": d.kind.rawValue, "serial": serial,
                "model": DeviceText.other(d.hardwareModel), "chip": DeviceText.other(d.chip),
                "memory": d.memoryBytes, "storage": d.storageBytes, "cellular": d.isCellular,
                "now": now.unixMilliseconds, "day": Int64(RecordPolicy.interval * 1_000),
            ])
        return try deviceID(of: d, in: db)
    }

    private static func newDevicesWithinADay(of date: Date, in db: Database) throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
                SELECT count(*) FROM devices
                WHERE kind <> 'mac' AND first_seen_at > :date - :day AND first_seen_at < :date + :day
                """,
            arguments: ["date": date.unixMilliseconds, "day": Int64(RecordPolicy.interval * 1_000)]) ?? 0
    }

    /// The ID of the stored device with this serial number and kind, if any.
    static func deviceID(of d: DeviceIdentity, in db: Database) throws -> String? {
        guard let serial = DeviceText.serial(d.serial) else { return nil }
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

    private static func recordsWithinADay(
        of date: Date, in table: String, deviceID: String, _ db: Database
    ) throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
                SELECT count(*) FROM \(table)
                WHERE device_id = :device AND measured_at > :date - :day AND measured_at < :date + :day
                """,
            arguments: [
                "device": deviceID, "date": date.unixMilliseconds, "day": Int64(RecordPolicy.interval * 1_000),
            ]) ?? 0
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

    // MARK: - Reading

    /// Every device, first seen first.
    public func devices() throws -> [DeviceRecord] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM devices ORDER BY first_seen_at, id").map { row in
                try DeviceRecord(row: row, storage: Self.knownStorage(deviceID: row["id"], in: db))
            }
        }
    }

    /// The stored device with the kind and serial number of `d`, or nil if nothing was recorded for it.
    public func deviceID(of d: DeviceIdentity) throws -> UUID? {
        try database.read { try Self.deviceID(of: d, in: $0) }.flatMap(UUID.init(uuidString:))
    }

    /// In the order of recording, which is not that of the times if the clock was wrong.
    public func batteryHistory(deviceID: UUID) throws -> [BatteryRecord] {
        try database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT battery_measurements.*, devices.kind, devices.serial
                    FROM battery_measurements JOIN devices ON devices.id = device_id
                    WHERE device_id = ? ORDER BY seq
                    """,
                arguments: [deviceID.uuidString]
            ).map(BatteryRecord.init(row:))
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
    /// and when it did. `batterySerial` is the serial number of that battery if it is known: a new
    /// battery may not have been recorded yet.
    public func lastKnownOSHealth(
        of d: DeviceIdentity, batterySerial: String?
    ) throws -> (percent: Int, reportedAt: Date)? {
        try database.read { db in
            guard let deviceID = try Self.deviceID(of: d, in: db) else { return nil }
            if let serial = DeviceText.serial(batterySerial),
               let stored = try Self.lastKnownBattery(deviceID: deviceID, in: db)?.batterySerial,
               stored != serial { return nil }
            return try Row.fetchOne(
                db,
                sql: """
                    SELECT os_health_percent, os_reported_at FROM battery_measurements
                    WHERE device_id = ? AND seq >= ? AND os_health_percent IS NOT NULL
                    ORDER BY seq DESC LIMIT 1
                    """,
                arguments: [deviceID, try Self.firstRowOfLatestBattery(deviceID: deviceID, in: db)]
            ).map { ($0["os_health_percent"], Date(unixMilliseconds: $0["os_reported_at"])) }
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
