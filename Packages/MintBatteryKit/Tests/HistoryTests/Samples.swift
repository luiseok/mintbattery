import Foundation
import GRDB
@testable import Measurement
import Testing
@testable import History

/// Synthetic readings and devices.
enum Sample {
    static let app = AppVersion(version: "1.0.0", build: "7")

    private static var macProperties: [String: Any] { [
        "Serial": "TESTBATTERY01", "CycleCount": 109, "CurrentCapacity": 85, "MaxCapacity": 100,
        "BatteryData": ["AppleRawMaxCapacity": 5_545, "NominalChargeCapacity": 5_800, "DesignCapacity": 6_249],
    ] }

    static func battery(_ change: (inout BatteryReading) -> Void = { _ in }) throws -> BatteryReading {
        var reading = try #require(BatteryReading(macProperties: macProperties))
        reading.osHealthPercent = 92
        reading.osCondition = .normal
        change(&reading)
        return reading
    }

    static func measurement(
        of device: DeviceIdentity = mac(), at date: Date, _ change: (inout BatteryReading) -> Void = { _ in }
    ) throws -> BatteryMeasurement {
        try #require(try BatteryMeasurement(battery(change), of: device, at: date, app: app))
    }

    static func storage(_ change: (inout StorageReading) -> Void = { _ in }) -> StorageReading {
        var reading = StorageReading(
            percentageUsed: 2, bytesWritten: 45_700_000_000_000, bytesRead: 61_000_000_000_000,
            powerCycles: 349, powerOnHours: 1_854, model: "TESTSSD01", manufacturer: "TESTVENDOR")
        change(&reading)
        return reading
    }

    static func mac(serial: String? = "TESTDEVICE01", _ change: (inout DeviceIdentity) -> Void = { _ in }) -> DeviceIdentity {
        var identity = DeviceIdentity(
            kind: .mac, serial: serial, hardwareModel: "Mac15,6", chip: "Test Chip",
            memoryBytes: 38_654_705_664, storageBytes: 994_662_584_320, osVersion: "27.3.0")
        change(&identity)
        return identity
    }
}

extension HistoryStore {
    /// Records what a reader makes of the reading: nothing for a device without a serial number.
    @discardableResult
    func recordBattery(_ reading: BatteryReading, of device: DeviceIdentity, at date: Date) throws -> Bool {
        try BatteryMeasurement(reading, of: device, at: date, app: Sample.app).map { try recordBattery($0) } ?? false
    }
}

/// A private temporary directory holding the app folder, removed with the instance.
final class TemporaryFolder {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("HistoryTests-\(UUID().uuidString)")
    var appFolder: URL { root.appendingPathComponent("com.example.test") }
    var database: URL { appFolder.appendingPathComponent("history.sqlite") }
    var journal: URL { appFolder.appendingPathComponent("history.sqlite-journal") }

    init() throws {
        try FileManager.default.createDirectory(at: appFolder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func store() throws -> HistoryStore { try HistoryStore(url: database, appVersion: "1.0.0") }

    /// Every file in the app folder with its bytes.
    func contents() throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: appFolder, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    /// When the file, and the folder a journal would appear in, were last changed.
    func modificationDates() throws -> [Date?] {
        try [database, appFolder].map {
            try FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
        }
    }

    /// Runs SQL on the file the way another program would.
    @discardableResult
    func withDatabase<T>(_ body: (Database) throws -> T) throws -> T {
        let queue = try DatabaseQueue(path: database.path)
        let result = try queue.writeWithoutTransaction(body)
        try queue.close()
        return result
    }

    /// Runs `body` and leaves the files as they are at its end, as if the program had crashed there.
    func crash(after body: (Database) throws -> Void) throws {
        let copy = root.appendingPathComponent("crashed")
        try withDatabase { db in
            try body(db)
            try FileManager.default.copyItem(at: appFolder, to: copy)
            if db.isInsideTransaction { try db.execute(sql: "ROLLBACK") }
        }
        try FileManager.default.removeItem(at: appFolder)
        try FileManager.default.moveItem(at: copy, to: appFolder)
    }

    /// Crashes in the middle of `sql`, leaving the file partly written and a journal that has
    /// to be rolled back.
    func crash(during sql: String) throws {
        try crash { db in
            // With almost no cache SQLite must write changed pages before the commit.
            try db.execute(sql: "PRAGMA cache_size = 1; PRAGMA cache_spill = 1")
            try db.execute(sql: "BEGIN IMMEDIATE")
            try db.execute(sql: sql)
        }
        var readOnly = Configuration()
        readOnly.readonly = true
        let error = #expect(throws: DatabaseError.self) {
            try DatabaseQueue(path: self.database.path, configuration: readOnly)
        }
        try #require(error?.extendedResultCode == .SQLITE_READONLY_ROLLBACK)
    }
}

/// Runs an action right after a commit.
final class CommitObserver: TransactionObserver {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) { self.action = action }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseDidCommit(_ db: Database) { action() }
    func databaseDidRollback(_ db: Database) {}
}
