import Foundation
import GRDB
@testable import Measurement
import Testing
import os
@testable import History

private let day: TimeInterval = 86_400

struct HistoryStoreTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000.123)

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func rowCounts(_ store: HistoryStore) throws -> [String: Int] {
        try store.database.read { db in
            let tables = ["devices", "battery_measurements", "storage_measurements", "storage_parts", "battery_samples"]
            return try Dictionary(uniqueKeysWithValues: tables.map { table in
                (table, try Table(table).fetchCount(db))
            })
        }
    }

    private func addSample(_ store: HistoryStore, deviceID: UUID) throws {
        try store.database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO battery_samples (device_id, measured_at, voltage_mv, amperage_ma, charge_percent)
                    VALUES (?, 0, 12000, -500, 85)
                    """,
                arguments: [deviceID.uuidString])
        }
    }

    // MARK: - Stored values

    @Test func roundTripsEveryField() throws {
        let folder = try TemporaryFolder()
        let measurement = try Sample.measurement(at: start)
        do {
            let store = try folder.store()
            #expect(try store.recordBattery(measurement))
            #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: after(1)))
            try store.close()
        }
        let store = try folder.store()

        let device = try #require(try store.devices().first)
        #expect(device == DeviceRecord(
            id: device.id, kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", chip: "Test Chip",
            memoryBytes: 38_654_705_664, storageBytes: 994_662_584_320, storageModel: nil, storageManufacturer: nil,
            isCellular: nil, firstSeenAt: start, lastSeenAt: after(1)))
        #expect(try store.batteryHistory(deviceID: device.id)
            == [BatteryRecord(seq: 1, deviceID: device.id, measurement: measurement)])

        let storage = try store.storageHistory(deviceID: device.id)
        #expect(storage == [StorageMeasurement(
            id: try #require(storage.first).id, seq: 1, deviceID: device.id, measuredAt: after(1),
            reading: Sample.storage(), osVersion: "27.3.0", appVersion: "1.0.0")])
    }

    @Test func unreadValuesStayNil() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", osVersion: "27.0")
        let reading = try #require(BatteryReading(iosProperties: ["CycleCount": 7], pack: nil))
        try store.recordBattery(reading, of: phone, at: start)
        try store.recordStorage(Sample.storage { $0.model = nil; $0.manufacturer = nil }, of: phone, at: start)

        let device = try #require(try store.devices().first)
        #expect(device == DeviceRecord(
            id: device.id, kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", chip: nil,
            memoryBytes: nil, storageBytes: nil, storageModel: nil, storageManufacturer: nil, isCellular: nil,
            firstSeenAt: start, lastSeenAt: start))
        let measurement = try #require(try store.batteryHistory(deviceID: device.id).first).measurement
        #expect(measurement.cycleCount == 7 && measurement.source == .usbIOS && measurement.osVersion == "27.0")
        #expect(measurement.osHealthPercent == nil && measurement.osCondition == nil && measurement.osReportedAt == nil)
        #expect(measurement.fullChargeCapacityMAh == nil && measurement.nominalCapacityMAh == nil)
        #expect(measurement.designCapacityMAh == nil && measurement.batterySerial == nil)
        let storage = try #require(try store.storageHistory(deviceID: device.id).first)
        #expect(storage.reading.model == nil && storage.reading.manufacturer == nil)
    }

    /// Later stages need what was measured, not what the file made of it.
    @Test func storingChangesNothing() throws {
        // Not a whole number of milliseconds, and text that needs care in JSON and in SQL.
        let readAt = Date(timeIntervalSince1970: 1_799_999_000.98765)
        let hostile = " '\"\\/\u{0}é가\n\u{1}; "
        var fullMac = try #require(BatteryReading(macProperties: [
            "Serial": hostile, "CycleCount": 109, "Voltage": 0xFFFF, "Amperage": UInt64.max - 849,
            "CurrentCapacity": 85, "MaxCapacity": 100, "IsCharging": false, "ExternalConnected": 1, "FullyCharged": true,
            "BatteryData": ["AppleRawMaxCapacity": 5_545, "NominalChargeCapacity": 5_800, "DesignCapacity": 6_249],
        ]))
        fullMac.add(SystemProfilerHealthReader.parse(Data("""
            {"SPPowerDataType": [{"sppower_battery_health_info": {
                "sppower_battery_health_maximum_capacity": "92 %", "sppower_battery_health": "Good"}}]}
            """.utf8)), readAt: readAt)
        let batteryData: [String: Any] = [
            "FullChargeCapacity": 7_300, "DesignCapacity": Int.max, "LifetimeData": ["NccpFiltered": 91],
        ]
        let fullPhone = try #require(BatteryReading(
            iosProperties: ["CycleCount": 200, "BatteryData": batteryData],
            pack: ["Serial": "TESTBATTERY02", "BatteryData": batteryData]))
        var emptyMac = try #require(BatteryReading(macProperties: ["CycleCount": 0]))
        emptyMac.add(OSHealthValues(percent: nil, condition: nil, raw: .text("unknown")), readAt: readAt)
        let emptyPhone = try #require(BatteryReading(iosProperties: ["CycleCount": 0xFFFF, "DesignCapacity": 1], pack: [:]))

        func identity(_ kind: DeviceKind, _ serial: String, model: String = "", os: String = "") -> DeviceIdentity {
            DeviceIdentity(kind: kind, serial: serial, hardwareModel: model, osVersion: os)
        }
        let devices = [
            (fullMac, identity(.mac, hostile, model: " Mac15,6 ", os: "27.3.0")),
            (fullPhone, identity(.iphone, "TESTDEVICE02", model: "iPhone16,1", os: "27.0")),
            (emptyMac, identity(.mac, "TESTDEVICE03")), (emptyPhone, identity(.ipad, "TESTDEVICE04")),
        ]
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        for (reading, device) in devices {
            let date = Date(timeIntervalSince1970: 1_800_000_000.12345)
            let measurement = try #require(BatteryMeasurement(reading, of: device, at: date, app: Sample.app))
            #expect(try store.recordBattery(measurement))
            let id = try #require(try store.deviceID(of: device))
            #expect(try store.batteryHistory(deviceID: id).map(\.measurement) == [measurement], "\(device.kind)")
        }
    }

    /// What is later signed must not depend on how a fraction is written.
    @Test func batteryMeasurementsHaveNoFractions() throws {
        let types = try HistoryStore.inMemory(appVersion: "1.0.0").database.read {
            try String.fetchAll($0, sql: "SELECT DISTINCT type FROM pragma_table_info('battery_measurements')")
        }
        #expect(Set(types) == ["INTEGER", "TEXT"])
    }

    @Test(arguments: [
        "raw_values = '{'", "schema_version = 0", "os_reported_at = NULL", "os_reported_at = NULL, os_condition = NULL",
    ])
    func brokenMeasurementsAreRefused(change: String) throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        #expect(throws: (any Error).self) {
            try store.database.write { try $0.execute(sql: "UPDATE battery_measurements SET \(change)") }
        }
    }

    @Test func estimatedHealthNeverBecomesOSHealth() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery { $0.osHealthPercent = nil }, of: Sample.mac(), at: start)
        let device = try #require(try store.devices().first)
        let measurement = try #require(try store.batteryHistory(deviceID: device.id).first).measurement
        #expect(measurement.osHealthPercent == nil)
        #expect(measurement.estimatedHealthPercent != nil)
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil) == nil)
    }

    @Test func lastKnownHealthIsOnlyForTheSameKind() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", osVersion: "27.0")
        #expect(try store.lastKnownOSHealth(of: phone, batterySerial: nil) == nil)
        #expect(try store.lastKnownOSHealth(of: Sample.mac(serial: nil), batterySerial: nil) == nil)
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil)?.percent == 92)
    }

    @Test func namesAreNeverStored() throws {
        let folder = try TemporaryFolder()
        let store = try folder.store()
        let identity = Sample.mac {
            $0.deviceName = "홍길동의 Mac"
            $0.marketingName = "TESTMARKETINGNAME"
        }
        try store.recordBattery(Sample.battery(), of: identity, at: start)
        try store.recordStorage(Sample.storage(), of: identity, at: start)
        // Its marketing name is filled in from its model.
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", osVersion: "26.1")
        try store.recordBattery(Sample.battery(), of: phone, at: start)
        try store.close()

        let bytes = try Data(contentsOf: folder.database)
        #expect(bytes.range(of: Data("iPhone16,1".utf8)) != nil)
        #expect(bytes.range(of: Data("iPhone 15 Pro".utf8)) == nil)
        #expect(bytes.range(of: Data("TESTDEVICE01".utf8)) != nil)
        #expect(bytes.range(of: Data("홍길동".utf8)) == nil)
        #expect(bytes.range(of: Data("TESTMARKETINGNAME".utf8)) == nil)
    }

    @Test func deviceIsFoundByKindAndSerial() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.deviceID(of: Sample.mac()) == nil)
        try store.recordStorage(Sample.storage(), of: Sample.mac(), at: start)
        let id = try #require(try store.devices().first).id
        #expect(try store.deviceID(of: Sample.mac()) == id)
        #expect(try store.deviceID(of: Sample.mac(serial: " TESTDEVICE01\n")) == id)   // as it is stored
        #expect(try store.deviceID(of: Sample.mac(serial: "TESTDEVICE02")) == nil)
        #expect(try store.deviceID(of: Sample.mac(serial: nil)) == nil)
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", osVersion: "27.0")
        #expect(try store.deviceID(of: phone) == nil)
    }

    // MARK: - When to record

    @Test func comparesAgainstLastKnownNotLastRow() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start))
        #expect(try store.recordBattery(Sample.battery { $0.osHealthPercent = nil }, of: Sample.mac(), at: after(day)))
        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(day + 60)))

        let known = try #require(try store.lastKnownOSHealth(of: Sample.mac(serial: " TESTDEVICE01\n"), batterySerial: nil))
        #expect(known.percent == 92)
        #expect(known.reportedAt == start)
    }

    @Test func storageIsRecordedOnWearChangeOrDaily() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: start))
        #expect(try !store.recordStorage(Sample.storage { $0.bytesWritten += 1 }, of: Sample.mac(), at: after(day - 1)))
        #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: after(day)))
        #expect(try store.recordStorage(Sample.storage { $0.percentageUsed = 3 }, of: Sample.mac(), at: after(day + 1)))
        let device = try #require(try store.devices().first)
        #expect(try store.storageHistory(deviceID: device.id).map(\.reading.percentageUsed) == [2, 2, 3])
    }

    @Test func changeInAClockThatWentBackKeepsItsTime() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(-3_600)))
        #expect(try store.recordBattery(Sample.battery { $0.cycleCount = 110 }, of: Sample.mac(), at: after(-3_600)))

        let device = try #require(try store.devices().first)
        #expect(device.firstSeenAt == start && device.lastSeenAt == start)
        let history = try store.batteryHistory(deviceID: device.id)
        #expect(history.map(\.measurement.measuredAt) == [start, after(-3_600)])
        #expect(history.map(\.measurement.cycleCount) == [109, 110])
    }

    /// What is in which order must not depend on the clock.
    @Test func historyIsInTheOrderOfRecording() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let times = [after(0), after(400 * day), after(2 * day), after(-9_000 * day), after(10 * day)]
        let stored = times.map(\.unixMilliseconds)
        for (number, time) in times.enumerated() {
            #expect(try store.recordBattery(Sample.battery { $0.cycleCount = number }, of: Sample.mac(), at: time))
            #expect(try store.recordStorage(Sample.storage { $0.percentageUsed = number }, of: Sample.mac(), at: time))
        }
        let device = try #require(try store.devices().first)
        let battery = try store.batteryHistory(deviceID: device.id)
        #expect(battery.map(\.measurement.measuredAt.unixMilliseconds) == stored)
        #expect(battery.map(\.seq) == [1, 2, 3, 4, 5])
        let storage = try store.storageHistory(deviceID: device.id)
        #expect(storage.map(\.measuredAt.unixMilliseconds) == stored)
        #expect(storage.map(\.seq) == [1, 2, 3, 4, 5])
    }

    @Test func dailyRecordsContinueAfterAWrongFutureClock() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        func record(at date: Date) throws -> [Bool] {
            [try store.recordBattery(Sample.battery(), of: Sample.mac(), at: date),
             try store.recordStorage(Sample.storage(), of: Sample.mac(), at: date)]
        }
        #expect(try record(at: after(200 * day)) == [true, true])
        #expect(try record(at: start) == [true, true])
        #expect(try record(at: after(60)) == [false, false])
        #expect(try record(at: after(day - 1)) == [false, false])
        #expect(try record(at: after(day)) == [true, true])
    }

    // MARK: - Battery replacement

    @Test func oldBatteryHealthIsNotShownForTheNewOne() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery { $0.osHealthPercent = 78 }, of: Sample.mac(), at: start)
        let new = try Sample.battery {
            $0.batterySerial = "TESTBATTERY02"
            $0.osHealthPercent = nil
        }
        #expect(try store.recordBattery(new, of: Sample.mac(), at: after(60)))
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil) == nil)

        // A row without a battery serial belongs to the battery before it.
        let unidentified = try Sample.battery {
            $0.batterySerial = nil
            $0.osHealthPercent = 99
        }
        #expect(try store.recordBattery(unidentified, of: Sample.mac(), at: after(120)))
        let known = try #require(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil))
        #expect(known.percent == 99 && known.reportedAt == after(120))
        #expect(try !store.recordBattery(unidentified, of: Sample.mac(), at: after(180)))
    }

    @Test func newBatteryWithTheOldValuesIsRecorded() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let old = try Sample.battery { $0.osHealthPercent = 100 }
        var new = old
        new.batterySerial = "TESTBATTERY02"
        var newUnread = new
        newUnread.osHealthPercent = nil
        #expect(try store.recordBattery(old, of: Sample.mac(), at: start))
        #expect(try store.recordBattery(newUnread, of: Sample.mac(), at: after(60)))
        #expect(try store.recordBattery(new, of: Sample.mac(), at: after(120)))
        #expect(try !store.recordBattery(new, of: Sample.mac(), at: after(180)))
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil)?.reportedAt == after(120))

        // Putting the first battery back starts over too.
        var oldUnread = old
        oldUnread.osHealthPercent = nil
        #expect(try store.recordBattery(oldUnread, of: Sample.mac(), at: after(240)))
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil) == nil)
        #expect(try store.recordBattery(old, of: Sample.mac(), at: after(300)))
    }

    @Test func conditionChangesAreRecordedPerBattery() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        func record(_ serial: String, _ condition: BatteryCondition?, at seconds: TimeInterval) throws -> Bool {
            try store.recordBattery(
                Sample.battery { $0.batterySerial = serial; $0.osCondition = condition }, of: Sample.mac(), at: after(seconds))
        }
        #expect(try record("TESTBATTERY01", .serviceRecommended, at: 0))
        #expect(try !record("TESTBATTERY01", .serviceRecommended, at: 60))
        #expect(try !record("TESTBATTERY01", nil, at: 120))             // unread is not a change
        // The old battery's condition must not hide the new battery's first one, even if equal.
        #expect(try record("TESTBATTERY02", nil, at: 180))
        #expect(try record("TESTBATTERY02", .serviceRecommended, at: 240))
        #expect(try !record("TESTBATTERY02", .serviceRecommended, at: 300))
        #expect(try record("TESTBATTERY02", .normal, at: 360))
        let id = try #require(try store.devices().first).id
        #expect(try store.batteryHistory(deviceID: id).map(\.measurement.osCondition)
            == [.serviceRecommended, nil, .serviceRecommended, .normal])
    }

    @Test func conditionMustBeAKnownValue() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        #expect(throws: (any Error).self) {
            try store.database.write { try $0.execute(sql: "UPDATE battery_measurements SET os_condition = 'good'") }
        }
    }

    @Test func storedHealthIsNotForAnotherBattery() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        func known(_ serial: String?) throws -> Int? {
            try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: serial)?.percent
        }
        // Without a stored serial there is nothing to tell the batteries apart by.
        try store.recordBattery(Sample.battery { $0.batterySerial = nil }, of: Sample.mac(), at: start)
        #expect(try known("TESTBATTERY02") == 92)
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(60))
        #expect(try known("TESTBATTERY02") == nil)
        #expect(try known(" TESTBATTERY01\n") == 92)
        for unread in [nil, " ", String(repeating: "1", count: 65)] { #expect(try known(unread) == 92) }
    }

    /// One recorded row: the battery serial and OS health it was read with.
    private typealias BatteryRow = (serial: String?, health: Int?)

    /// The OS health known after recording `rows`, each with a new cycle count.
    private func healthKnown(after rows: [BatteryRow]) throws -> Int? {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        for (index, row) in rows.enumerated() {
            let reading = try Sample.battery {
                $0.batterySerial = row.serial
                $0.osHealthPercent = row.health
                $0.cycleCount = index
            }
            #expect(try store.recordBattery(reading, of: Sample.mac(), at: after(Double(index))))
        }
        return try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil)?.percent
    }

    @Test func rowsBetweenTwoBatteriesBelongToNeither() throws {
        let (a, b) = ("TESTBATTERY01", "TESTBATTERY02")
        #expect(try healthKnown(after: [(a, 79), (nil, 78), (b, nil)]) == nil)
        #expect(try healthKnown(after: [(a, 79), (nil, 78), (b, nil), (nil, 77)]) == 77)
        #expect(try healthKnown(after: [(a, 79), (nil, 78), (b, 100), (nil, 99), (a, nil)]) == nil)
        #expect(try healthKnown(after: [(a, 79), (nil, 78), (b, 100), (nil, 99), (a, 76), (a, nil)]) == 76)
        // Without a replacement every row counts.
        #expect(try healthKnown(after: [(nil, 78), (a, nil)]) == 78)
        #expect(try healthKnown(after: [(nil, 78), (nil, nil)]) == 78)
    }

    @Test func emptyReadingOnlyUpdatesTheDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let empty = try #require(
            BatteryReading(macProperties: ["CurrentCapacity": 50, "Serial": "TESTBATTERY01"]))
        #expect(try !store.recordBattery(empty, of: Sample.mac(), at: start))
        let device = try #require(try store.devices().first)
        #expect(device.lastSeenAt == start)
        #expect(try store.batteryHistory(deviceID: device.id).isEmpty)
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(60)))
    }

    /// The days before do not count, nor do other devices.
    @Test func atMostFiftyRecordsADayPerDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", osVersion: "26.1")
        func record(_ numbers: Range<Int>, of device: DeviceIdentity, at date: Date) throws -> Int {
            try numbers.count { number in
                try store.recordBattery(
                    Sample.battery { $0.cycleCount = number }, of: device, at: date.addingTimeInterval(Double(number)))
            }
        }
        #expect(try record(0..<60, of: phone, at: start) == 50)
        #expect(try record(0..<60, of: Sample.mac(), at: start) == 50)
        #expect(try record(100..<160, of: phone, at: after(day)) == 50)
        // Nor does setting the clock back make room.
        #expect(try record(200..<210, of: phone, at: after(day / 2)) == 0)
    }

    /// A device that connects under ever new serial numbers must not fill the disk.
    @Test func atMostTwoHundredNewDevicesADay() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        func phone(_ number: Int) -> DeviceIdentity {
            DeviceIdentity(
                kind: number % 2 == 0 ? .iphone : .ipad, serial: "TESTDEVICE\(number)", hardwareModel: "iPhone16,1",
                osVersion: "26.1")
        }
        func record(_ numbers: Range<Int>, at date: Date) throws -> Int {
            try numbers.count { try store.recordBattery(Sample.battery(), of: phone($0), at: date) }
        }
        #expect(try record(100..<310, at: start) == 200)
        #expect(try store.devices().count == 200)
        #expect(try !store.recordDetails(DeviceDetails(storageBytes: 1, isCellular: true), of: phone(305), at: after(1)))
        #expect(try store.devices().count == 200)
        // Known devices and this Mac go on.
        #expect(try store.recordBattery(Sample.battery { $0.cycleCount = 110 }, of: phone(100), at: after(1)))
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(1)))
        // Setting the clock back makes no room, the next day does.
        #expect(try record(400..<401, at: after(-day / 2)) == 0)
        #expect(try record(400..<610, at: after(day)) == 200)
    }

    @Test func roundingStoredTimesDoesNotDelayTheDailyRecord() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        // Stored as .001, less than a day before the second call's unrounded time.
        let roundedUp = Date(timeIntervalSince1970: 1_800_000_000.0006)
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: roundedUp))
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: roundedUp.addingTimeInterval(day)))
        #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: roundedUp))
        #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: roundedUp.addingTimeInterval(day)))
    }

    @Test func sameTimeKeepsInsertionOrder() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let cycles = Array(109..<129)
        for cycle in cycles {
            #expect(try store.recordBattery(Sample.battery { $0.cycleCount = cycle }, of: Sample.mac(), at: start))
        }
        let device = try #require(try store.devices().first)
        #expect(try store.batteryHistory(deviceID: device.id).map(\.measurement.cycleCount) == cycles)
    }

    @Test func parallelCallsRecordOnce() throws {
        let folder = try TemporaryFolder()
        let stores = [try folder.store(), try folder.store()]
        let reading = try Sample.battery()
        for round in 0..<20 {
            let identity = Sample.mac(serial: "TESTDEVICE\(round)")
            let results = OSAllocatedUnfairLock<[Result<Bool, any Error>]>(initialState: [])
            DispatchQueue.concurrentPerform(iterations: 4) { index in
                let result = Result { try stores[index % 2].recordBattery(reading, of: identity, at: start) }
                results.withLock { $0.append(result) }
            }
            let recorded = try results.withLock { try $0.map { try $0.get() } }
            #expect(recorded.filter { $0 }.count == 1)
        }
        #expect(try rowCounts(stores[0])["battery_measurements"] == 20)
        #expect(try rowCounts(stores[0])["devices"] == 20)
    }

    // MARK: - Devices

    @Test(arguments: [nil, "", " \n\t"]) func noSerialIsNotRecorded(serial: String?) throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(serial: serial), at: start))
        #expect(try !store.recordStorage(Sample.storage(), of: Sample.mac(serial: serial), at: start))
        #expect(try store.devices().isEmpty)
    }

    @Test func devicesAreSeparatedBySerial() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(serial: "TESTDEVICE01"), at: start))
        #expect(try store.recordBattery(Sample.battery { $0.cycleCount = 5 }, of: Sample.mac(serial: "TESTDEVICE02"), at: start))
        let devices = try store.devices()
        #expect(Set(devices.map(\.serial)) == ["TESTDEVICE01", "TESTDEVICE02"])
        for device in devices {
            let history = try store.batteryHistory(deviceID: device.id)
            #expect(history.map(\.measurement.cycleCount) == [device.serial == "TESTDEVICE01" ? 109 : 5])
            #expect(history.allSatisfy { $0.deviceID == device.id })
        }
    }

    @Test func surroundingWhitespaceIsNotPartOfASerial() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(serial: " TESTDEVICE01\n"), at: start))
        let padded = try Sample.battery { $0.batterySerial = " TESTBATTERY01 " }
        #expect(try !store.recordBattery(padded, of: Sample.mac(), at: after(60)))
        #expect(try store.devices().map(\.serial) == ["TESTDEVICE01"])
    }

    @Test func deviceRowIsUpdatedWithoutARecord() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let unread = Sample.mac {
            $0.hardwareModel = ""
            $0.chip = nil
            $0.memoryBytes = nil
            $0.storageBytes = nil
        }
        try store.recordBattery(Sample.battery(), of: unread, at: start)
        let first = try #require(try store.devices().first)
        #expect(first.hardwareModel == "" && first.chip == nil)

        // Filled in once known, and kept when a later read fails. A battery measurement has only the model.
        try store.recordStorage(Sample.storage(), of: unread, at: start)
        #expect(try !store.recordStorage(Sample.storage(), of: Sample.mac(), at: after(60)))
        #expect(try !store.recordStorage(Sample.storage(), of: unread, at: after(90)))
        #expect(try !store.recordBattery(Sample.battery(), of: unread, at: after(120)))
        #expect(try store.devices() == [DeviceRecord(
            id: first.id, kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", chip: "Test Chip",
            memoryBytes: 38_654_705_664, storageBytes: 994_662_584_320, storageModel: nil, storageManufacturer: nil,
            isCellular: nil, firstSeenAt: start, lastSeenAt: after(120))])

        // An earlier clock changes neither time.
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(-60))
        let last = try #require(try store.devices().first)
        #expect(last.firstSeenAt == start && last.lastSeenAt == after(120))
    }

    @Test func callsThatStoreNothingLeaveTheFileAlone() throws {
        let folder = try TemporaryFolder()
        let store = try folder.store()
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        try store.recordStorage(Sample.storage(), of: Sample.mac(), at: start)
        let before = (try folder.contents(), try folder.modificationDates())

        let unread = Sample.mac { $0.chip = nil }
        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(59.999)))
        #expect(try !store.recordStorage(Sample.storage(), of: unread, at: after(59.999)))
        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(-3_600)))
        #expect(try folder.contents() == before.0)
        #expect(try folder.modificationDates() == before.1)

        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(60)))
        #expect(try store.devices().map(\.lastSeenAt) == [after(60)])
    }

    @Test func deviceRowIsWrittenWithinAMinuteWhenItMatters() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        // A new measurement.
        #expect(try store.recordBattery(Sample.battery { $0.cycleCount = 110 }, of: Sample.mac(), at: after(5)))
        #expect(try store.devices().map(\.lastSeenAt) == [after(5)])
        #expect(try store.recordStorage(Sample.storage(), of: Sample.mac(), at: after(10)))
        #expect(try store.devices().map(\.lastSeenAt) == [after(10)])
        // A changed hardware value.
        let changes: [(inout DeviceIdentity) -> Void] = [
            { $0.hardwareModel = "Mac15,7" }, { $0.chip = "Other Chip" }, { $0.memoryBytes = 1 }, { $0.storageBytes = 1 },
        ]
        var identity = Sample.mac()
        for (index, change) in changes.enumerated() {
            change(&identity)
            let time = after(11 + Double(index))
            #expect(try !store.recordStorage(Sample.storage(), of: identity, at: time))
            #expect(try store.devices().map(\.lastSeenAt) == [time])
        }
        let device = try #require(try store.devices().first)
        #expect(device.hardwareModel == "Mac15,7" && device.chip == "Other Chip")
        #expect(device.memoryBytes == 1 && device.storageBytes == 1)
    }

    @Test func wrongFutureClockDoesNotStayInTheDeviceRow() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        func seen(at date: Date) throws -> [Date] {
            try store.recordBattery(Sample.battery(), of: Sample.mac(), at: date)
            let device = try #require(try store.devices().first)
            return [device.firstSeenAt, device.lastSeenAt]
        }
        // The first run already had the wrong clock.
        #expect(try seen(at: after(200 * day)) == [after(200 * day), after(200 * day)])
        #expect(try seen(at: after(199 * day + 1)) == [after(200 * day), after(200 * day)])
        #expect(try seen(at: start) == [start, start])
        // A wrong clock later on leaves the first time alone.
        #expect(try seen(at: after(300 * day)) == [start, after(300 * day)])
        #expect(try seen(at: after(299 * day)) == [start, after(299 * day)])
        #expect(try seen(at: after(day)) == [start, after(day)])
    }

    /// A connected phone can claim any serial number. It must neither reach this Mac's history
    /// nor, by being first, keep this Mac from being recorded.
    @Test func sameSerialOfAnotherKindIsAnotherDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let phone = DeviceIdentity(
            kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", osVersion: "27.0")
        #expect(try store.recordBattery(Sample.battery { $0.osHealthPercent = 1 }, of: phone, at: start))
        #expect(try store.recordBattery(Sample.battery { $0.osHealthPercent = 92 }, of: Sample.mac(), at: after(60)))
        #expect(try store.recordBattery(Sample.battery { $0.osHealthPercent = 2 }, of: phone, at: after(120)))

        let devices = try store.devices()
        #expect(devices.map(\.kind) == [.iphone, .mac])
        #expect(devices.map(\.hardwareModel) == ["iPhone16,1", "Mac15,6"])
        #expect(try devices.map { try store.batteryHistory(deviceID: $0.id).map(\.measurement.osHealthPercent) } == [[1, 2], [92]])
        #expect(try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil)?.percent == 92)

        try store.deleteDevice(id: devices[0].id)
        #expect(try store.devices() == [devices[1]])
        #expect(try store.batteryHistory(deviceID: devices[1].id).count == 1)
    }

    @Test func overlongTextCountsAsUnread() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        // The limits are in bytes: each of these characters takes three.
        let (serial, longSerial) = (String(repeating: "가", count: 21) + "1", String(repeating: "가", count: 21) + "12")
        let (text, longText) = (String(repeating: "가", count: 42) + "12", String(repeating: "가", count: 43))

        #expect(try !store.recordBattery(Sample.battery(), of: Sample.mac(serial: longSerial), at: start))
        #expect(try store.devices().isEmpty)

        let fitting = Sample.mac(serial: " \(serial) ") {
            $0.hardwareModel = text
            $0.chip = text
            $0.osVersion = text
        }
        #expect(try store.recordBattery(Sample.battery { $0.batterySerial = serial }, of: fitting, at: start))
        #expect(try store.recordStorage(Sample.storage { $0.model = text; $0.manufacturer = text }, of: fitting, at: start))
        let overlong = Sample.mac(serial: serial) {
            $0.hardwareModel = longText
            $0.chip = longText
            $0.osVersion = longText
        }
        // An overlong battery serial is not a change.
        #expect(try !store.recordBattery(Sample.battery { $0.batterySerial = longSerial }, of: overlong, at: after(60)))
        #expect(try store.recordBattery(Sample.battery { $0.batterySerial = longSerial }, of: overlong, at: after(day)))
        #expect(try store.recordStorage(
            Sample.storage { $0.model = longText; $0.manufacturer = longText }, of: overlong, at: after(day)))

        let device = try #require(try store.devices().first)
        #expect(device.serial == serial && device.hardwareModel == text && device.chip == text)
        let battery = try store.batteryHistory(deviceID: device.id)
        #expect(battery.map(\.measurement.batterySerial) == [serial, nil])
        #expect(battery.map(\.measurement.osVersion) == [text, String(repeating: "가", count: 42)])
        let storage = try store.storageHistory(deviceID: device.id)
        #expect(storage.map(\.reading.model) == [text, nil])
        #expect(storage.map(\.reading.manufacturer) == [text, nil])
        #expect(storage.map(\.osVersion) == battery.map(\.measurement.osVersion))
    }

    // MARK: - Storage of iPhones and iPads

    private func pad(_ change: (inout DeviceIdentity) -> Void = { _ in }) -> DeviceIdentity {
        var identity = DeviceIdentity(
            kind: .ipad, serial: "TESTDEVICE02", hardwareModel: "iPad13,6", storageBytes: 256_000_000_000,
            storageModel: "TESTSSD01", storageManufacturer: "TESTVENDOR", isCellular: true, osVersion: "27.4")
        change(&identity)
        return identity
    }

    /// With what `identity` has.
    @discardableResult
    private func recordDetails(of identity: DeviceIdentity, in store: HistoryStore, at date: Date) throws -> Bool {
        let details = DeviceDetails(
            storageBytes: identity.storageBytes, storageModel: identity.storageModel,
            storageManufacturer: identity.storageManufacturer, isCellular: identity.isCellular)
        return try store.recordDetails(details, of: identity, at: date)
    }

    private func parts(_ store: HistoryStore) throws -> [String] {
        try store.database.read {
            try String.fetchAll($0, sql: """
                SELECT model || ' ' || manufacturer || ' ' || capacity_bytes || ' ' || os_version || ' ' || app_version
                FROM storage_parts ORDER BY seq
                """)
        }
    }

    @Test func aStoragePartIsRecordedOnceAndAfterChanges() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try recordDetails(of: pad(), in: store, at: start))
        #expect(try !recordDetails(of: pad(), in: store, at: after(3 * day)))
        // Unread values are not a change, and do not replace known ones.
        let unread = pad { ($0.storageModel, $0.storageManufacturer, $0.storageBytes, $0.isCellular) = (nil, " ", nil, nil) }
        #expect(try !recordDetails(of: unread, in: store, at: after(4 * day)))
        var device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD01" && device.storageManufacturer == "TESTVENDOR")
        #expect(device.storageBytes == 256_000_000_000 && device.isCellular == true)

        #expect(try recordDetails(of: pad { $0.storageModel = "TESTSSD02" }, in: store, at: after(5 * day)))
        #expect(try recordDetails(of: pad { $0.storageModel = "TESTSSD02"; $0.storageBytes = 512_000_000_000 }, in: store, at: after(6 * day)))
        #expect(try parts(store) == [
            "TESTSSD01 TESTVENDOR 256000000000 27.4 1.0.0", "TESTSSD02 TESTVENDOR 256000000000 27.4 1.0.0",
            "TESTSSD02 TESTVENDOR 512000000000 27.4 1.0.0",
        ])
        device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD02" && device.storageBytes == 512_000_000_000)
    }

    /// Readings that miss different values in turn are no changes.
    @Test func partlyReadStorageIsCompletedOnce() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let names = pad { $0.storageBytes = nil }
        let capacity = pad { ($0.storageModel, $0.storageManufacturer) = (nil, nil) }
        #expect(try recordDetails(of: names, in: store, at: start))
        #expect(try recordDetails(of: capacity, in: store, at: after(day)))
        #expect(try !recordDetails(of: names, in: store, at: after(2 * day)))
        #expect(try !recordDetails(of: capacity, in: store, at: after(3 * day)))
        #expect(try !recordDetails(of: pad(), in: store, at: after(4 * day)))
        let device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD01" && device.storageManufacturer == "TESTVENDOR")
    }

    @Test func nothingIsCarriedOverFromAReplacedStorage() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try recordDetails(of: pad(), in: store, at: start)
        let other = pad { $0.storageModel = "TESTSSD02"; $0.storageManufacturer = nil }
        #expect(try recordDetails(of: other, in: store, at: after(day)))
        #expect(try !recordDetails(of: other, in: store, at: after(2 * day)))
        var device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD02" && device.storageManufacturer == nil)

        let third = pad { $0.storageModel = "TESTSSD03"; $0.storageBytes = nil }
        #expect(try recordDetails(of: third, in: store, at: after(3 * day)))
        device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD03" && device.storageBytes == nil)
        #expect(try store.knownDetails(of: third) == DeviceDetails(
            storageModel: "TESTSSD03", storageManufacturer: "TESTVENDOR", isCellular: true))
        #expect(try store.knownDetails(of: pad { $0.serial = "TESTDEVICE03" }) == DeviceDetails())
    }

    @Test func aDeviceThatSaysNothingAboutItsStorageHasNoPart() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let silent = pad { ($0.storageModel, $0.storageManufacturer, $0.storageBytes) = (nil, nil, nil) }
        #expect(try recordDetails(of: silent, in: store, at: start))      // but that it has cellular
        #expect(try !recordDetails(of: silent, in: store, at: after(day)))
        #expect(try !recordDetails(of: pad { $0.serial = nil }, in: store, at: start))
        #expect(try parts(store).isEmpty)
        let device = try #require(try store.devices().first)
        #expect(device.storageModel == nil && device.storageManufacturer == nil && device.isCellular == true)
    }

    @Test func eachDeviceHasItsOwnLatestPart() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try recordDetails(of: pad(), in: store, at: start)
        try recordDetails(of: pad { $0.serial = "TESTDEVICE03"; $0.storageModel = "TESTSSD03" }, in: store, at: after(1))
        try recordDetails(of: pad { $0.storageModel = "TESTSSD02" }, in: store, at: after(2))
        #expect(try store.devices().map(\.storageModel) == ["TESTSSD02", "TESTSSD03"])
    }

    @Test func aDeviceCannotFillTheDiskWithStorageParts() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let recorded = try (0..<60).count { number in
            try recordDetails(of: pad { $0.storageModel = "TESTSSD\(number)" }, in: store, at: after(Double(number)))
        }
        #expect(recorded == 50)
    }

    /// As the first version of the app left it.
    @Test func aFileOfTheFirstVersionIsKept() throws {
        let folder = try TemporaryFolder()
        let id = UUID(), battery = UUID(), storage = UUID()
        try folder.withDatabase { _ in }
        let queue = try DatabaseQueue(path: folder.database.path)
        try Schema.migrator.migrate(queue, upTo: "v1")
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO devices VALUES (?, 'mac', 'TESTDEVICE01', 'Mac15,6', 'Test Chip', 1, 2, 3, 4)",
                arguments: [id.uuidString])
            try db.execute(
                sql: """
                    INSERT INTO battery_measurements VALUES (
                        7, ?, ?, 1, 3, 'Mac15,6', 109, 92, 'normal', 3, 5545, 5800, 6249, 'TESTBATTERY01', '{}',
                        'mac_local', '27.3.0', '1.0.0', '7')
                    """,
                arguments: [battery.uuidString, id.uuidString])
            try db.execute(
                sql: "INSERT INTO storage_measurements VALUES (8, ?, ?, 4, 2, 5, 6, 7, 8, 'TESTSSD01', NULL, '27.3.0', '1.0.0')",
                arguments: [storage.uuidString, id.uuidString])
        }
        try queue.close()

        let store = try folder.store()
        let device = try #require(try store.devices().first)
        #expect(device.id == id && device.memoryBytes == 1 && device.storageBytes == 2)
        #expect(device.storageModel == nil && device.isCellular == nil)
        #expect(try store.batteryHistory(deviceID: id).map(\.id) == [battery])
        #expect(try store.batteryHistory(deviceID: id).first?.measurement.cycleCount == 109)
        #expect(try store.storageHistory(deviceID: id).map(\.id) == [storage])
        #expect(try recordDetails(of: pad(), in: store, at: start))
    }

    // MARK: - Deletion

    @Test func deletingADeviceRemovesEverything() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        for serial in ["TESTDEVICE01", "TESTDEVICE02"] {
            try store.recordBattery(Sample.battery(), of: Sample.mac(serial: serial), at: start)
            try store.recordStorage(Sample.storage(), of: Sample.mac(serial: serial), at: start)
            try recordDetails(of: Sample.mac(serial: serial), in: store, at: start)
        }
        let devices = try store.devices()
        try #require(devices.count == 2)
        for device in devices { try addSample(store, deviceID: device.id) }
        let (deleted, kept) = (devices[0], devices[1])
        let keptBattery = try store.batteryHistory(deviceID: kept.id)
        let keptStorage = try store.storageHistory(deviceID: kept.id)

        try store.deleteDevice(id: deleted.id)
        #expect(try store.devices() == [kept])
        #expect(try store.batteryHistory(deviceID: deleted.id).isEmpty)
        #expect(try store.batteryHistory(deviceID: kept.id) == keptBattery)
        #expect(try store.storageHistory(deviceID: kept.id) == keptStorage)
        #expect(try rowCounts(store) == [
            "devices": 1, "battery_measurements": 1, "storage_measurements": 1, "storage_parts": 1, "battery_samples": 1,
        ])

        try store.deleteDevice(id: kept.id)
        #expect(try rowCounts(store).values.allSatisfy { $0 == 0 })
    }

    @Test func recordsAgainAfterDeletion() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        let old = try #require(try store.devices().first)
        try store.deleteDevice(id: old.id)
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(60)))
        let new = try #require(try store.devices().first)
        #expect(new.id != old.id && new.firstSeenAt == after(60))
        #expect(try store.batteryHistory(deviceID: new.id).count == 1)
    }

    @Test func deletedSerialsLeaveTheFile() throws {
        let folder = try TemporaryFolder()
        let store = try folder.store()
        // Rows of varying length from interleaved devices. With this mix, deleting alone leaves
        // copies of deleted rows behind, even when SQLite zeroes what it deletes.
        for index in 0..<480 {
            let device = index * 79_190 % 997 % 4
            let name = device % 2 == 0 ? "TESTKEPT" : "TESTGONE"
            let padding = String(repeating: "X", count: (index * index * 3 + index * 31) % 60)
            // The serial number of the battery is stored twice: the raw values have it too.
            let reading = try #require(
                BatteryReading(macProperties: ["Serial": "\(name)\(index)\(padding)", "CycleCount": index]))
            try store.recordBattery(reading, of: Sample.mac(serial: "\(name)\(device)"), at: after(Double(index * 7_919 % 5_000) * 200))
        }
        // SQLite puts what does not fit in a page on pages of its own.
        for index in 0..<3 {
            let large = try Sample.battery {
                $0.cycleCount = index
                $0.raw["pack"] = .text(String(repeating: "TESTGONE", count: 1_500))
            }
            try store.recordBattery(large, of: Sample.mac(serial: "TESTGONELARGE"), at: after(Double(index)))
        }
        let deleted = try store.devices().filter { $0.serial.hasPrefix("TESTGONE") }
        #expect(deleted.count == 3)
        for device in deleted {
            #expect(try Data(contentsOf: folder.database).range(of: Data(device.serial.utf8)) != nil)
        }
        for device in deleted { try store.deleteDevice(id: device.id) }
        let bytes = try Data(contentsOf: folder.database)
        #expect(bytes.range(of: Data("TESTGONE".utf8)) == nil)
        #expect(bytes.range(of: Data("TESTKEPT".utf8)) != nil)
    }

    @Test func unfinishedCleanUpIsCompletedWhenOpening() throws {
        let folder = try TemporaryFolder()
        let store = try folder.store()
        for serial in ["TESTDEVICE01", "TESTDEVICE02"] {
            try store.recordStorage(Sample.storage(), of: Sample.mac(serial: serial), at: start)
        }
        func isMarked(_ store: HistoryStore) throws -> Bool {
            try store.database.read { try Int.fetchOne($0, sql: "PRAGMA application_id") } != 0
        }
        #expect(try !isMarked(store))

        // Another program starts reading between the deletion and the clean-up.
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let reader = try DatabaseQueue(path: folder.database.path, configuration: configuration)
        let blocker = CommitObserver {
            try? reader.writeWithoutTransaction { try $0.execute(sql: "BEGIN; SELECT * FROM devices") }
        }
        store.database.add(transactionObserver: blocker, extent: .nextTransaction)
        let id = try #require(try store.devices().first { $0.serial == "TESTDEVICE01" }).id
        #expect(throws: HistoryError.notCleaned) { try store.deleteDevice(id: id) }
        #expect(try store.devices().map(\.serial) == ["TESTDEVICE02"])
        #expect(try isMarked(store))
        try store.close()

        // Still blocked: the store opens all the same, and tries again next time.
        let blocked = try folder.store()
        #expect(try blocked.devices().count == 1)
        #expect(try isMarked(blocked))
        try blocked.close()
        try reader.close()

        // A trace that only rebuilding the file removes.
        try folder.withDatabase {
            try $0.execute(sql: """
                PRAGMA secure_delete = OFF;
                INSERT INTO battery_samples (device_id, measured_at) SELECT id, 0 FROM devices;
                UPDATE devices SET chip = 'TESTTRACE';
                UPDATE devices SET chip = NULL;
                """)
        }
        #expect(try Data(contentsOf: folder.database).range(of: Data("TESTTRACE".utf8)) != nil)
        let cleaned = try folder.store()
        #expect(try Data(contentsOf: folder.database).range(of: Data("TESTTRACE".utf8)) == nil)
        #expect(try !isMarked(cleaned))
        #expect(try cleaned.devices().count == 1)
        try cleaned.deleteDevice(id: try #require(try cleaned.devices().first).id)
        #expect(try !isMarked(cleaned))
    }

    // MARK: - Opening an existing file

    @Test func newerDatabaseIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.withDatabase { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v999')") }
        let before = try folder.contents()
        #expect(throws: HistoryError.newerVersion) { try folder.store() }
        #expect(try folder.contents() == before)
    }

    /// The newer migration exists only in the `-wal` file.
    @Test func newerWALDatabaseIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.crash { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL; INSERT INTO grdb_migrations VALUES ('v999')")
        }
        let before = try folder.contents()
        #expect(before.count == 3)
        #expect(before["history.sqlite-wal"]?.range(of: Data("v999".utf8)) != nil)
        #expect(before["history.sqlite"]?.range(of: Data("v999".utf8)) == nil)
        #expect(throws: HistoryError.newerVersion) { try folder.store() }
        #expect(try folder.contents() == before)
    }

    /// This version never uses WAL, so the mode alone means a newer one.
    @Test func cleanlyClosedWALDatabaseIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.withDatabase { try $0.execute(sql: "PRAGMA journal_mode = WAL") }
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: folder.database.path + suffix)
        }
        let before = try folder.contents()
        #expect(throws: HistoryError.newerVersion) { try folder.store() }
        #expect(try folder.contents() == before)
    }

    @Test func newerDatabaseWithAHotJournalIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.withDatabase { try $0.execute(sql: "PRAGMA user_version = 999") }
        try folder.crash(during: interruptedWrite)
        let before = try folder.contents()
        #expect(before.count == 2)
        #expect(throws: HistoryError.newerVersion) { try folder.store() }
        #expect(try folder.contents() == before)
    }

    @Test func userVersionCountsMigrations() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let version = try store.database.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
        #expect(version == Schema.migrator.migrations.count)
    }

    @Test func corruptFileIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: folder.database)
        // With a file next to it that looks like a journal to roll back, but is not one.
        for journal in [nil, Data(repeating: 0xAB, count: 2_000)] {
            try journal?.write(to: folder.journal)
            let before = try folder.contents()
            #expect(throws: HistoryError.cannotOpen) { try folder.store() }
            #expect(try folder.contents() == before)
        }
    }

    @Test func partlyCorruptFileIsRefusedAndUntouched() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        let page = try folder.withDatabase {
            try #require(try Int.fetchOne($0, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'battery_measurements'"))
        }
        var bytes = try Data(contentsOf: folder.database)
        bytes.replaceSubrange((page - 1) * 4_096..<page * 4_096, with: Data(repeating: 0xFF, count: 4_096))
        try bytes.write(to: folder.database)
        let before = try folder.contents()
        #expect(throws: HistoryError.cannotOpen) { try folder.store() }
        #expect(try folder.contents() == before)
    }

    @Test func emptyFileIsNew() throws {
        let folder = try TemporaryFolder()
        try Data().write(to: folder.database)
        let store = try folder.store()
        #expect(try store.devices().isEmpty)
        #expect(try store.database.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "delete")
    }

    /// An interruption of the very first commit can leave the first page unwritten.
    @Test func unwrittenFirstPageIsRecoveredOnlyWithItsJournal() throws {
        let folder = try TemporaryFolder()
        try folder.crash(during: """
            CREATE TABLE t (x);
            INSERT INTO t WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 20000)
                SELECT randomblob(100) FROM n;
            """)
        let bytes = try Data(contentsOf: folder.database)
        try #require(bytes.prefix(4_096) == Data(count: 4_096))
        let journal = try Data(contentsOf: folder.journal)

        try FileManager.default.removeItem(at: folder.journal)
        #expect(throws: HistoryError.cannotOpen) { try folder.store() }
        #expect(try folder.contents() == ["history.sqlite": bytes])

        try journal.write(to: folder.journal)
        let store = try folder.store()
        #expect(try store.devices().isEmpty)
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start))
    }

    @Test func interruptedWriteIsRolledBack() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.crash(during: interruptedWrite)
        #expect(try permissions(folder.journal) == 0o600)
        let store = try folder.store()
        let device = try #require(try store.devices().first)
        #expect(try store.batteryHistory(deviceID: device.id).map(\.measurement.cycleCount) == [109])
        #expect(try rowCounts(store)["battery_samples"] == 1_000)
        #expect(try store.recordBattery(Sample.battery(), of: Sample.mac(), at: after(day)))
    }

    /// Newer by its migrations alone, which are readable only after the rollback.
    @Test func interruptedWriteInANewerDatabaseIsOnlyRolledBack() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try folder.withDatabase {
            // Without "v1" a migration would be attempted, and would show up here.
            try $0.execute(sql: "UPDATE grdb_migrations SET identifier = 'v999' WHERE identifier = 'v1'")
        }
        try folder.crash(during: interruptedWrite)
        #expect(throws: HistoryError.newerVersion) { try folder.store() }
        let (migrations, cycles) = try folder.withDatabase {
            (try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations"),
             try Int.fetchAll($0, sql: "SELECT cycle_count FROM battery_measurements"))
        }
        #expect(Set(migrations) == ["v2", "v999"])
        #expect(cycles == [109])
    }

    @Test func lockedFileIsRefusedAndOpensLater() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        let before = try folder.contents()
        try folder.withDatabase { db in
            try db.execute(sql: "BEGIN EXCLUSIVE")
            #expect(throws: HistoryError.cannotOpen) { try folder.store() }
            try db.execute(sql: "ROLLBACK")
        }
        #expect(try folder.contents() == before)
        #expect(try folder.store().devices().count == 1)
    }

    /// One device with one measurement and 1,000 samples, then closed.
    private func recordOnce(in folder: TemporaryFolder) throws {
        let store = try folder.store()
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        try store.database.write { try $0.execute(sql: fillSamples) }
        try store.close()
    }

    private let fillSamples = """
        INSERT INTO battery_samples (device_id, measured_at, voltage_mv)
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000)
        SELECT id, i, 12000 FROM devices, n;

        """

    private let interruptedWrite = """
        UPDATE battery_measurements SET cycle_count = 999;
        UPDATE battery_samples SET voltage_mv = 1, measured_at = measured_at + 5000;
        """

    // MARK: - Privacy, errors, closing

    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func fileIsPrivateToUser() throws {
        let folder = try TemporaryFolder()
        let parent = folder.root.appendingPathComponent("a/b")
        let appFolder = parent.appendingPathComponent("com.example.test")
        let database = appFolder.appendingPathComponent("history.sqlite")
        _ = try HistoryStore(url: database, appVersion: "1.0.0")
        #expect(try permissions(appFolder) == 0o700)
        #expect(try permissions(database) == 0o600)
        // Folders above the app's own get the same permissions as any other new folder.
        #expect(try permissions(parent) == permissions(folder.appFolder))
        #expect(try permissions(parent.deletingLastPathComponent()) == permissions(folder.appFolder))
    }

    @Test func loosePermissionsAreTightened() throws {
        let folder = try TemporaryFolder()
        try recordOnce(in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appFolder.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: folder.database.path)
        _ = try folder.store()
        #expect(try permissions(folder.appFolder) == 0o700)
        #expect(try permissions(folder.database) == 0o600)
    }

    @Test func errorsDoNotContainSerials() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let invalidDevice = #expect(throws: (any Error).self) {
            try store.recordStorage(Sample.storage(), of: Sample.mac { $0.memoryBytes = -1 }, at: start)
        }
        let invalidMeasurement = #expect(throws: (any Error).self) {
            try store.recordBattery(Sample.battery { $0.cycleCount = -1 }, of: Sample.mac(), at: start)
        }
        #expect(try store.devices().isEmpty)

        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        try store.database.write { try $0.execute(sql: "UPDATE battery_measurements SET id = 'not a UUID'") }
        let id = try #require(try store.devices().first).id
        let unreadable = #expect(throws: (any Error).self) { try store.batteryHistory(deviceID: id) }

        for error in [try #require(invalidDevice), try #require(invalidMeasurement), try #require(unreadable)] {
            for text in ["\(error)", String(reflecting: error), error.localizedDescription] {
                #expect(!text.contains("TESTDEVICE01") && !text.contains("TESTBATTERY01"))
            }
        }
    }

    @Test func callsAfterCloseThrow() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        let id = try #require(try store.devices().first).id
        try store.close()
        #expect(throws: (any Error).self) { try store.devices() }
        #expect(throws: (any Error).self) { try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start) }
        #expect(throws: (any Error).self) { try store.recordStorage(Sample.storage(), of: Sample.mac(), at: start) }
        #expect(throws: (any Error).self) { try store.batteryHistory(deviceID: id) }
        #expect(throws: (any Error).self) { try store.storageHistory(deviceID: id) }
        #expect(throws: (any Error).self) { try store.lastKnownOSHealth(of: Sample.mac(), batterySerial: nil) }
        #expect(throws: (any Error).self) { try store.deleteDevice(id: id) }
    }
}
