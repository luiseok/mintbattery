import Foundation
import GRDB
@testable import Measurement
import os
import Testing
@testable import History
@testable import Monitoring

private let hour: TimeInterval = 3_600
private let day: TimeInterval = 86_400

@MainActor @Suite(.timeLimit(.minutes(1)))
struct MacMonitorTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let battery: FakeReader<BatteryReading>
    private let osHealth = FakeReader<Int>(92)
    private let storage = FakeReader(Self.ssd(used: 2))
    private let store: HistoryStore
    private let monitor: MacMonitor

    private static let identity = DeviceIdentity(
        kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", osVersion: "27.3.0")
    private static let app = AppVersion(version: "1.0.0", build: "7")
    /// `AppleRawMaxCapacity` ÷ `DesignCapacity` of the synthetic battery.
    private static let estimate = 5_000.0 / 6_250 * 100

    init() throws {
        battery = FakeReader(try Self.reading())
        store = try HistoryStore.inMemory(appVersion: "1.0.0")
        monitor = MacMonitor(
            identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: store, app: Self.app)
    }

    private static func reading(serial: String? = "TESTBATTERY01", cycles: Int? = 109) throws -> BatteryReading {
        var reading = try #require(BatteryReading(macProperties: [
            "CurrentCapacity": 85, "MaxCapacity": 100, "Voltage": 12_000, "Amperage": -500,
            "BatteryData": ["AppleRawMaxCapacity": 5_000, "DesignCapacity": 6_250],
        ]))
        reading.batterySerial = serial
        reading.cycleCount = cycles
        return reading
    }

    private static func ssd(used: Int) -> StorageReading {
        StorageReading(
            percentageUsed: used, bytesWritten: 45_700_000_000_000, bytesRead: 61_000_000_000_000,
            powerCycles: 349, powerOnHours: 1_854)
    }

    /// How often the battery, the OS health and the SSD were read.
    private var reads: [Int] { [battery.reads, osHealth.reads, storage.reads] }

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// A monitor as after starting the app again: same readers and file, nothing remembered.
    private func relaunched() -> MacMonitor {
        MacMonitor(
            identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: store, app: Self.app)
    }

    private func osValue(_ percent: Double, at date: Date) -> HealthValue {
        HealthValue(percent: percent, origin: .os, checkedAt: date)
    }

    private func estimated(at date: Date) -> HealthValue {
        HealthValue(percent: Self.estimate, origin: .estimated, checkedAt: date)
    }

    private func deviceID() throws -> UUID { try #require(try store.devices().first).id }

    private func batteryRows() throws -> [BatteryMeasurement] {
        try store.batteryHistory(deviceID: deviceID()).map(\.measurement)
    }

    private func storageRows() throws -> [StorageMeasurement] { try store.storageHistory(deviceID: deviceID()) }

    /// Seconds after `start` of every stored sample.
    private func sampleTimes() throws -> [TimeInterval] {
        guard let device = try store.devices().first else { return [] }
        return try store.samples(deviceID: device.id, from: .distantPast, through: .distantFuture)
            .map { $0.at.timeIntervalSince(start) }
    }

    /// Makes one kind of write fail while everything else works, until `repair`.
    private func breakWrites(_ operation: String, on table: String) throws {
        try store.database.write {
            try $0.execute(sql: """
                CREATE TRIGGER broken_\(table) BEFORE \(operation) ON \(table)
                BEGIN SELECT RAISE(ABORT, 'broken'); END
                """)
        }
    }

    private func repair(_ table: String) throws {
        try store.database.write { try $0.execute(sql: "DROP TRIGGER broken_\(table)") }
    }

    /// Starts `body` and returns once it has run up to its first suspension.
    private func started(_ body: @escaping @MainActor () async -> Void) async -> Task<Void, Never> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            continuation.finish()
            await body()
        }
        for await _ in stream {}
        return task
    }

    /// Whether a tick does nothing, not even wait.
    private func tickReturnsAtOnce(now: Date) async -> Bool {
        var returned = false
        _ = await started {
            await monitor.tick(now: now)
            returned = true
        }
        return returned
    }

    // MARK: - Measuring and recording

    @Test func firstTickReadsAndRecordsOnce() async throws {
        await monitor.tick(now: start)
        #expect(monitor.battery == battery.value)
        #expect(monitor.health == osValue(92, at: start))
        #expect(monitor.storage == storage.value)
        #expect(monitor.historyRevision == 1)
        #expect(reads == [1, 1, 1])
        let row = try #require(try batteryRows().first)
        #expect(row.osHealthPercent == 92 && row.cycleCount == 109 && row.measuredAt == start)

        await monitor.tick(now: after(5))
        #expect(reads == [2, 1, 1])
        #expect(try batteryRows().count == 1)
        #expect(try storageRows().count == 1)
        #expect(try sampleTimes() == [0])
        #expect(monitor.historyRevision == 1)
    }

    /// The OS values keep their own time and text: they can be up to an hour older than the rest.
    @Test func recordsAreCompleteMeasurements() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(cycles: 110)
        osHealth.value = 91
        await monitor.tick(now: after(5))
        battery.value = try Self.reading(serial: "TESTBATTERY02", cycles: nil)
        await monitor.tick(now: after(10))
        osHealth.value = 90                         // not read for this: the count is no change
        battery.value?.cycleCount = 110
        await monitor.tick(now: after(15))

        let rows = try batteryRows()
        #expect(rows.map(\.measuredAt) == [0, 5, 10, 15].map(after))
        #expect(rows.map(\.osReportedAt) == [0, 5, 10, 10].map(after))
        #expect(rows.map(\.osHealthPercent) == [92, 91, 91, 91])
        for (row, read) in zip(rows, [1, 2, 3, 3]) {
            #expect(row.rawValues == #"{"battery":{"Amperage":-500,"BatteryData":{"AppleRawMaxCapacity":5000,"#
                + #""DesignCapacity":6250},"CurrentCapacity":85,"MaxCapacity":100,"Voltage":12000},"#
                + #""system_profiler":"read \#(read)"}"#)
            #expect(row.deviceKind == .mac && row.deviceSerial == "TESTDEVICE01" && row.source == .macLocal)
            #expect(row.hardwareModel == "Mac15,6" && row.osVersion == "27.3.0")
            #expect(row.appVersion == "1.0.0" && row.appBuild == "7")
        }
    }

    @Test func failedOSReadLeavesNoOldValueOrTime() async throws {
        await monitor.tick(now: start)
        osHealth.value = nil
        osHealth.condition = nil
        await monitor.tick(now: after(hour))
        battery.value = try Self.reading(cycles: nil)
        await monitor.tick(now: after(day))         // the daily record
        let row = try #require(try batteryRows().last)
        #expect(row.measuredAt == after(day))
        #expect(row.osHealthPercent == nil && row.osCondition == nil && row.osReportedAt == nil)
        #expect(!row.rawValues.contains("system_profiler"))
        #expect(monitor.health == osValue(92, at: start))
    }

    @Test func revisionCountsTicksThatStored() async throws {
        await monitor.tick(now: start)
        await monitor.tick(now: after(60))          // a sample only
        #expect(monitor.historyRevision == 2)
        battery.value = try Self.reading(cycles: 110)
        await monitor.tick(now: after(65))          // a battery record only
        #expect(monitor.historyRevision == 3)
        battery.value = nil
        storage.value = Self.ssd(used: 3)
        await monitor.tick(now: after(hour))        // an SSD record only
        #expect(monitor.historyRevision == 4)
    }

    @Test func osHealthIsReadHourly() async {
        await monitor.tick(now: start)
        await monitor.tick(now: after(3_599))
        #expect(osHealth.reads == 1)
        await monitor.tick(now: after(3_600))
        #expect(osHealth.reads == 2)
        #expect(monitor.health == osValue(92, at: after(3_600)))
    }

    // MARK: - Deleted records

    @Test func newHistoryStartsAtOnce() async throws {
        await monitor.tick(now: start)
        try store.deleteDevice(id: deviceID())
        let revision = monitor.historyRevision
        await monitor.startNewHistory(now: after(5))
        #expect(monitor.historyRevision > revision)
        #expect(try batteryRows().map(\.measuredAt) == [after(5)])
        #expect(try storageRows().map(\.measuredAt) == [after(5)])
        #expect(try sampleTimes() == [5])
    }

    /// Whoever shows the history must drop the deleted one even if nothing can be recorded.
    @Test func deletedHistoryIsNoticedWithoutANewOne() async throws {
        await monitor.tick(now: start)
        try store.close()
        await monitor.startNewHistory(now: after(5))
        #expect(monitor.historyRevision == 2)
    }

    /// A measurement that was running may have saved its values before the deletion.
    @Test func newHistoryDoesNotShareARunningMeasurement() async throws {
        let gate = Gate()
        osHealth.gate = gate
        let running = Task { await monitor.measureNow(now: start) }
        await gate.arrival()
        osHealth.gate = nil
        let restarting = await started { await monitor.startNewHistory(now: after(5)) }
        gate.open()
        await running.value
        await restarting.value
        #expect(reads == [2, 2, 2])
    }

    // MARK: - Battery condition

    @Test func conditionIsShownAndRecorded() async throws {
        #expect(monitor.condition == nil)
        await monitor.tick(now: start)
        #expect(monitor.condition == .normal)
        #expect(osHealth.reads == 1)                   // one call gives both values
        #expect(try batteryRows().map(\.osCondition) == [.normal])
    }

    @Test func conditionChangeIsRecorded() async throws {
        await monitor.tick(now: start)
        osHealth.condition = .serviceRecommended
        await monitor.tick(now: after(hour))
        #expect(monitor.condition == .serviceRecommended)
        #expect(try batteryRows().map(\.osCondition) == [.normal, .serviceRecommended])
    }

    @Test func failedReadKeepsTheConditionButDoesNotRecordIt() async throws {
        await monitor.tick(now: start)
        osHealth.value = nil
        osHealth.condition = nil
        await monitor.tick(now: after(hour))
        #expect(osHealth.reads == 2)
        #expect(monitor.condition == .normal)

        battery.value = try Self.reading(cycles: 110)
        await monitor.tick(now: after(hour + 5))
        #expect(monitor.condition == .normal)
        #expect(try batteryRows().map(\.osCondition) == [.normal, nil])
    }

    @Test func conditionWithoutPercentIsKeptButStillFailsTheRead() async throws {
        osHealth.value = nil
        await monitor.tick(now: start)
        #expect(monitor.condition == .normal)
        #expect(monitor.health == estimated(at: start))
        let row = try #require(try batteryRows().first)
        #expect(row.osHealthPercent == nil && row.osCondition == .normal)
        await monitor.tick(now: after(59))
        #expect(osHealth.reads == 1)
        await monitor.tick(now: after(60))              // retried after a minute, as for a failed read
        #expect(osHealth.reads == 2)
    }

    @Test func conditionIsForgottenWhenTheSerialChanges() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: nil)
        await monitor.tick(now: after(5))
        #expect(monitor.condition == .normal)           // an unread serial is not a swap
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        osHealth.condition = nil
        await monitor.tick(now: after(10))
        #expect(monitor.condition == nil)
        #expect(try batteryRows().map(\.osCondition) == [.normal, nil])
    }

    @Test func conditionIsNilWhileTheBatteryCannotBeRead() async throws {
        await monitor.tick(now: start)
        battery.value = nil
        await monitor.tick(now: after(5))
        #expect(monitor.condition == nil)
        battery.value = try Self.reading()
        await monitor.tick(now: after(10))
        #expect(monitor.condition == .normal)
        #expect(osHealth.reads == 1)
    }

    @Test func cycleChangeRereadsOSHealth() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(cycles: nil)
        await monitor.tick(now: after(5))
        battery.value = try Self.reading(cycles: 109)
        await monitor.tick(now: after(10))
        #expect(osHealth.reads == 1)                // an unread count is not a change
        battery.value = try Self.reading(cycles: 110)
        osHealth.value = 91
        await monitor.tick(now: after(15))
        #expect(osHealth.reads == 2)
        #expect(monitor.health == osValue(91, at: after(15)))
        #expect(try batteryRows().map(\.osHealthPercent) == [92, 91])
    }

    @Test func valuesReadForTheFirstTimeAreNotAChange() async throws {
        battery.value = try Self.reading(serial: nil, cycles: nil)
        await monitor.tick(now: start)
        battery.value = try Self.reading()
        await monitor.tick(now: after(5))
        #expect(osHealth.reads == 1)
        #expect(monitor.health == osValue(92, at: start))
    }

    @Test func failedReadKeepsLastOSValue() async throws {
        await monitor.tick(now: start)
        osHealth.value = nil
        await monitor.tick(now: after(hour))
        #expect(osHealth.reads == 2)
        #expect(monitor.health == osValue(92, at: start))
        #expect(try batteryRows().count == 1)

        // A record made for another reason must not carry the old value.
        battery.value = try Self.reading(cycles: 110)
        await monitor.tick(now: after(hour + 5))
        #expect(monitor.health == osValue(92, at: start))
        #expect(try batteryRows().map(\.osHealthPercent) == [92, nil])
    }

    @Test func failedReadRetriesAfterOneMinute() async {
        osHealth.value = nil
        await monitor.tick(now: start)
        await monitor.tick(now: after(59))
        #expect(osHealth.reads == 1)
        osHealth.value = 92
        await monitor.tick(now: after(60))
        #expect(osHealth.reads == 2)
        #expect(monitor.health == osValue(92, at: after(60)))
    }

    @Test func relaunchWithFailedReadUsesStoredValue() async throws {
        await monitor.tick(now: start)
        osHealth.value = nil
        let monitor = relaunched()
        await monitor.tick(now: after(hour))
        #expect(monitor.health == osValue(92, at: start))
        #expect(try batteryRows().count == 1)
        // Stays when the file can no longer be read.
        try store.close()
        await monitor.tick(now: after(hour + 5))
        #expect(monitor.health == osValue(92, at: start))
    }

    /// Not the time of the record, which can be up to an hour later.
    @Test func relaunchShowsWhenTheOSReportedTheHealth() async throws {
        battery.value = try Self.reading(cycles: nil)
        osHealth.value = nil
        osHealth.condition = nil
        await monitor.tick(now: start)
        osHealth.value = 92
        await monitor.tick(now: after(60))
        battery.value = try Self.reading()          // recorded, but no reason to ask the OS
        await monitor.tick(now: after(120))
        #expect(try batteryRows().map(\.measuredAt) == [0, 60, 120].map(after))
        osHealth.value = nil
        let monitor = relaunched()
        await monitor.tick(now: after(hour))
        #expect(monitor.health == osValue(92, at: after(60)))
    }

    @Test func estimateOnlyWhenOSValueWasNeverSeen() async throws {
        osHealth.value = nil
        await monitor.tick(now: start)
        #expect(monitor.health == estimated(at: start))
        let row = try #require(try batteryRows().first)
        #expect(row.osHealthPercent == nil && row.estimatedHealthPercent == Self.estimate)
        await monitor.tick(now: after(5))
        #expect(monitor.health == estimated(at: after(5)))
    }

    @Test func overnightSleepRecordsOnce() async throws {
        await monitor.tick(now: start)
        await monitor.tick(now: after(30 * hour))
        #expect(try batteryRows().map(\.measuredAt) == [start, after(30 * hour)])
        #expect(try sampleTimes() == [0, 30 * hour])
    }

    @Test func samplesEveryMinuteEvenWhenVisible() async throws {
        monitor.isVisible = true
        for i in 0..<13 { await monitor.tick(now: after(Double(i) * 5)) }
        #expect(battery.reads == 13)
        #expect(try sampleTimes() == [0, 60])
    }

    @Test func storageIsReadHourly() async {
        await monitor.tick(now: start)
        storage.value = Self.ssd(used: 3)
        await monitor.tick(now: after(3_599))
        #expect(storage.reads == 1)
        await monitor.tick(now: after(3_600))
        #expect(storage.reads == 2)
        #expect(monitor.storage == storage.value)
    }

    @Test func failedStorageReadKeepsLastValueAndRetries() async {
        await monitor.tick(now: start)
        storage.value = nil
        await monitor.tick(now: after(hour))
        #expect(monitor.storage == Self.ssd(used: 2))
        await monitor.tick(now: after(hour + 59))
        #expect(storage.reads == 2)
        storage.value = Self.ssd(used: 3)
        await monitor.tick(now: after(hour + 60))
        #expect(storage.reads == 3)
        #expect(monitor.storage == Self.ssd(used: 3))
    }

    @Test func missingStoreStillMeasures() async {
        osHealth.value = nil
        let monitor = MacMonitor(
            identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: nil, app: Self.app)
        for minute in [0, 1, 3] { await monitor.tick(now: after(Double(minute) * 60)) }
        #expect(monitor.battery == battery.value)
        #expect(monitor.health == estimated(at: after(180)))
        #expect(monitor.storage == storage.value)
        #expect(storage.reads == 1)                 // nothing to save is not a failure
        #expect(monitor.historyRevision == 0)
        #expect(!monitor.isSavingFailing)
        osHealth.value = 92
        await monitor.tick(now: after(420))
        #expect(monitor.health == osValue(92, at: after(420)))
    }

    @Test func macWithoutBattery() async throws {
        battery.value = nil
        battery.isMissing = true
        #expect(monitor.hasBattery == nil)          // not known before the first read
        await monitor.tick(now: start)
        #expect(monitor.hasBattery == false)
        #expect(monitor.battery == nil && monitor.health == nil)
        #expect(osHealth.reads == 0)
        #expect(try sampleTimes().isEmpty)
        #expect(try batteryRows().isEmpty)
        #expect(monitor.storage == storage.value)
        #expect(try storageRows().count == 1)
    }

    @Test func unreadableBatteryKeepsOSValueForLater() async throws {
        await monitor.tick(now: start)
        battery.value = nil
        await monitor.tick(now: after(60))
        #expect(monitor.battery == nil && monitor.health == nil)
        #expect(monitor.hasBattery == true)
        battery.isMissing = true
        await monitor.tick(now: after(62))
        #expect(monitor.hasBattery == true)         // it was there before
        #expect(try sampleTimes() == [0])
        battery.value = try Self.reading()
        await monitor.tick(now: after(65))
        #expect(monitor.health == osValue(92, at: start))
        #expect(osHealth.reads == 1)
    }

    @Test func failedReadDoesNotMeanThatThereIsNoBattery() async throws {
        battery.value = nil
        await monitor.tick(now: start)
        #expect(monitor.hasBattery == nil && monitor.hasMeasured)
        battery.value = try Self.reading()
        await monitor.tick(now: after(5))
        #expect(monitor.hasBattery == true)
    }

    /// The stored value is shown while the OS is asked, which can take 10 seconds.
    @Test func storedValueIsShownBeforeOSRead() async {
        await monitor.tick(now: start)
        osHealth.value = 91
        let gate = Gate()
        osHealth.gate = gate
        let monitor = relaunched()
        let tick = Task { await monitor.tick(now: after(hour)) }
        await gate.arrival()
        #expect(monitor.health == osValue(92, at: start))
        #expect(!monitor.hasMeasured)               // the SSD is still to be read
        gate.open()
        await tick.value
        #expect(monitor.hasMeasured)
        #expect(monitor.health == osValue(91, at: after(hour)))
    }

    /// Minutes after `start` at which `reader` was read, ticking every minute.
    private func minutesRead<T>(_ reader: FakeReader<T>, in minutes: ClosedRange<Int>) async -> [Int] {
        var result: [Int] = []
        for minute in minutes {
            let before = reader.reads
            await monitor.tick(now: after(Double(minute) * 60))
            if reader.reads > before { result.append(minute) }
        }
        return result
    }

    @Test func osHealthRetriesBackOff() async throws {
        osHealth.value = nil
        #expect(await minutesRead(osHealth, in: 0...200) == [0, 1, 3, 7, 15, 31, 63, 123, 183])
        // A change is still looked at once, and a success starts over.
        battery.value = try Self.reading(cycles: 110)
        osHealth.value = 92
        #expect(await minutesRead(osHealth, in: 201...260) == [201])
        osHealth.value = nil
        #expect(await minutesRead(osHealth, in: 261...265) == [261, 262, 264])
    }

    @Test func storageRetriesBackOff() async throws {
        storage.value = nil
        #expect(await minutesRead(storage, in: 0...20) == [0, 1, 3, 7, 15])
        // A reading that could not be saved counts the same.
        storage.value = Self.ssd(used: 2)
        try breakWrites("INSERT", on: "storage_measurements")
        #expect(await minutesRead(storage, in: 21...130) == [31, 63, 123])
        try repair("storage_measurements")
        #expect(await minutesRead(storage, in: 131...243) == [183, 243])
        storage.value = nil
        #expect(await minutesRead(storage, in: 244...306) == [303, 304, 306])
    }

    // MARK: - Another battery

    @Test func swapWithFailedReadForgetsOldValue() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: nil)
        await monitor.tick(now: after(5))
        #expect(monitor.health == osValue(92, at: start))
        #expect(osHealth.reads == 1)                // an unread serial is not a swap
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        osHealth.value = nil
        await monitor.tick(now: after(10))
        #expect(osHealth.reads == 2)
        #expect(monitor.health == estimated(at: after(10)))
        #expect(try batteryRows().map(\.osHealthPercent) == [92, nil])
        osHealth.value = 100
        await monitor.tick(now: after(70))
        #expect(monitor.health == osValue(100, at: after(70)))
    }

    @Test func swapWhileClosedWithFailedReadForgetsOldValue() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        osHealth.value = nil
        let monitor = relaunched()
        await monitor.tick(now: after(hour))
        #expect(monitor.health == estimated(at: after(hour)))
    }

    @Test func unsavedSwapDoesNotShowOldValue() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        osHealth.value = nil
        try breakWrites("INSERT", on: "battery_measurements")
        await monitor.tick(now: after(5))
        #expect(try store.lastKnownOSHealth(of: Self.identity, batterySerial: nil)?.percent == 92)
        #expect(monitor.health == estimated(at: after(5)))
        let monitor = relaunched()
        await monitor.tick(now: after(10))
        #expect(monitor.health == estimated(at: after(10)))
    }

    @Test func storedValueGoesWhenTheSerialTurnsOutToBeAnother() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: nil)
        osHealth.value = nil
        let monitor = relaunched()
        await monitor.tick(now: after(hour))
        #expect(monitor.health == osValue(92, at: start))
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        let gate = Gate()
        osHealth.gate = gate
        let tick = Task { await monitor.tick(now: after(hour + 60)) }
        await gate.arrival()
        #expect(monitor.health == nil)              // at once, not after the OS read
        gate.open()
        await tick.value
        #expect(monitor.health == estimated(at: after(hour + 60)))
    }

    @Test func oldHealthIsNotShownWhileNewBatteryIsRead() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        let gate = Gate()
        osHealth.gate = gate
        let tick = Task { await monitor.tick(now: after(5)) }
        await gate.arrival()
        #expect(monitor.battery?.batterySerial == "TESTBATTERY02")
        #expect(monitor.health == nil)
        gate.open()
        await tick.value
        #expect(monitor.health == osValue(92, at: after(5)))
    }

    // MARK: - Clock

    @Test func clockJumpDoesNotStopAnything() async throws {
        await monitor.tick(now: start)
        await monitor.tick(now: after(365 * day))
        #expect(osHealth.reads == 2 && storage.reads == 2)
        await monitor.tick(now: after(5))           // corrected
        #expect(osHealth.reads == 3 && storage.reads == 3)
        #expect(monitor.health == osValue(92, at: after(5)))
        await monitor.tick(now: after(64))
        await monitor.tick(now: after(65))
        #expect(osHealth.reads == 3 && storage.reads == 3)
        #expect(try sampleTimes() == [0, 5, 65, 365 * day])
    }

    @Test func slightlyCorrectedClockDoesNotSkipASample() async throws {
        await monitor.tick(now: start)
        await monitor.tick(now: after(59.25))
        #expect(try sampleTimes() == [0])
        await monitor.tick(now: after(59.5))
        #expect(try sampleTimes() == [0, 59.5])
    }

    // MARK: - Saving

    /// The sample updates the row of the device, so that the battery call has nothing to write.
    @Test func hiddenTickCommitsOnce() async throws {
        await monitor.tick(now: start)
        let commits = CommitCounter()
        store.database.add(transactionObserver: commits, extent: .databaseLifetime)
        for minute in 1...5 { await monitor.tick(now: after(Double(minute) * 60)) }
        #expect(commits.count == 5)
    }

    @Test func threeFailuresRaiseFlag() async throws {
        try store.close()
        for (i, failing) in [false, false, true].enumerated() {
            await monitor.tick(now: after(Double(i) * 5))
            #expect(monitor.isSavingFailing == failing)
        }
        #expect(monitor.battery != nil && monitor.storage != nil)
        #expect(monitor.health == osValue(92, at: start))
        #expect(monitor.historyRevision == 0)
    }

    @Test func savingFailuresMustBeInARowAndOfOneKind() {
        var failures = SavingFailures()
        for failed in [true, true, false, true, true] {
            failures.add(.storage, failed: failed)
            failures.add(.battery, failed: false)
            failures.add(.sample, failed: !failed)
            #expect(!failures.areLasting)
        }
        failures.add(.storage, failed: true)
        #expect(failures.areLasting)
        failures.add(.battery, failed: false)
        #expect(failures.areLasting)
        failures.add(.storage, failed: false)
        #expect(!failures.areLasting)
    }

    @Test func oneFailingCallDoesNotStopTheOthers() async throws {
        try breakWrites("INSERT", on: "battery_measurements")
        await monitor.tick(now: start)
        #expect(try sampleTimes() == [0])
        #expect(try storageRows().count == 1)
        #expect(monitor.historyRevision == 1)
        await monitor.tick(now: after(60))
        #expect(!monitor.isSavingFailing)
        await monitor.tick(now: after(120))
        #expect(monitor.isSavingFailing)            // although samples and the SSD were stored
        try repair("battery_measurements")
        await monitor.tick(now: after(125))
        #expect(!monitor.isSavingFailing)
        #expect(try batteryRows().count == 1)
    }

    @Test func unsavedSampleIsTakenOnNextTick() async throws {
        try breakWrites("INSERT", on: "battery_samples")
        await monitor.tick(now: start)
        try repair("battery_samples")
        await monitor.tick(now: after(5))
        await monitor.tick(now: after(60))
        #expect(try sampleTimes() == [5])
    }

    /// Everything else is saved many times between two attempts to save the SSD.
    @Test func failingStorageIsNotHiddenByOtherSaves() async throws {
        monitor.isVisible = true
        try breakWrites("INSERT", on: "storage_measurements")
        for seconds in stride(from: 0.0, through: 240, by: 5) {
            await monitor.tick(now: after(seconds))
            #expect(monitor.isSavingFailing == (seconds >= 180), "after \(seconds) s")
        }
        #expect(storage.reads == 3)
        try repair("storage_measurements")
        await monitor.tick(now: after(420))
        #expect(!monitor.isSavingFailing)
        #expect(try storageRows().count == 1)
    }

    @Test func oldSamplesArePrunedDaily() async throws {
        for seconds in [-30 * day - 61, -30 * day - 59, -60] {
            try store.recordSample(Self.reading(), of: Self.identity, at: after(seconds))
        }
        await monitor.tick(now: start)
        #expect(try sampleTimes() == [-30 * day - 59, -60, 0])
        await monitor.tick(now: after(day - 1))
        #expect(try sampleTimes() == [-30 * day - 59, -60, 0, day - 1])
        await monitor.tick(now: after(day))
        #expect(try sampleTimes() == [-60, 0, day - 1])
    }

    @Test func failedPruningIsTriedOnNextTick() async throws {
        for seconds in [-31 * day, -60] {
            try store.recordSample(Self.reading(), of: Self.identity, at: after(seconds))
        }
        battery.value = nil
        try breakWrites("DELETE", on: "battery_samples")
        await monitor.tick(now: start)
        #expect(try sampleTimes().count == 2)
        try repair("battery_samples")
        await monitor.tick(now: after(5))
        #expect(try sampleTimes() == [-60])
    }

    // MARK: - Measuring now

    @Test func measureNowRereadsEverything() async throws {
        await monitor.tick(now: start)
        await monitor.measureNow(now: after(10))
        #expect(reads == [2, 2, 2])
        #expect(monitor.health == osValue(92, at: after(10)))
        #expect(try sampleTimes() == [0])
        await monitor.tick(now: after(60))
        #expect(try sampleTimes() == [0, 60])
        // The hour starts again.
        await monitor.tick(now: after(hour + 9))
        #expect(osHealth.reads == 2 && storage.reads == 2)
        await monitor.tick(now: after(hour + 10))
        #expect(osHealth.reads == 3 && storage.reads == 3)
    }

    @Test func tickDuringTickReturnsAtOnce() async throws {
        let gate = Gate()
        osHealth.gate = gate
        let first = Task { await monitor.tick(now: start) }
        await gate.arrival()
        // Published before the slow read, and no estimate meanwhile.
        #expect(monitor.battery == battery.value)
        #expect(monitor.health == nil)
        #expect(await tickReturnsAtOnce(now: after(hour)))
        #expect(battery.reads == 1)
        gate.open()
        await first.value
        #expect(monitor.health == osValue(92, at: start))
        #expect(osHealth.reads == 1)
    }

    @Test func measureNowWaitsForTickAndIsShared() async throws {
        let gate = Gate()
        osHealth.gate = gate
        let tick = Task { await monitor.tick(now: start) }
        await gate.arrival()
        let pressed = await started { await monitor.measureNow(now: after(5)) }
        let pressedWhileWaiting = await started { await monitor.measureNow(now: after(6)) }
        #expect(battery.reads == 1)
        gate.open()
        await tick.value
        #expect(monitor.health == osValue(92, at: start))

        await gate.arrival()
        let pressedWhileRunning = await started { await monitor.measureNow(now: after(7)) }
        #expect(await tickReturnsAtOnce(now: after(hour)))
        #expect(battery.reads == 2 && osHealth.reads == 2)
        gate.open()
        for task in [pressed, pressedWhileWaiting, pressedWhileRunning] { await task.value }
        #expect(reads == [2, 2, 2])
        #expect(monitor.health == osValue(92, at: after(5)))

        // Neither blocks the next ones.
        osHealth.gate = nil
        await monitor.measureNow(now: after(10))
        await monitor.tick(now: after(15))
        #expect(battery.reads == 4 && osHealth.reads == 3)
    }

    @Test func cancelledTickDoesNotCancelMeasureNow() async {
        let gate = Gate()
        osHealth.gate = gate
        let tick = Task { await monitor.tick(now: start) }
        await gate.arrival()
        let pressed = await started { await monitor.measureNow(now: after(5)) }
        tick.cancel()
        await gate.arrival()
        gate.open()
        await pressed.value
        #expect(monitor.health == osValue(92, at: after(5)))
    }

    // MARK: - Running

    @Test func runFollowsVisibility() async {
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let run = Task { await monitor.run() }
        #expect(await waits.next() == .seconds(60))
        #expect(battery.reads == 1)
        monitor.isVisible = true                    // ends the wait without `waits.end()`
        #expect(await waits.next() == .seconds(5))
        #expect(battery.reads == 2)
        waits.end()
        #expect(await waits.next() == .seconds(5))
        #expect(battery.reads == 3)
        monitor.isVisible = false
        waits.end()
        #expect(await waits.next() == .seconds(60))
        #expect(battery.reads == 4)
        #expect(waits.cancelled == 1)               // only becoming visible ends a wait
        run.cancel()
        await run.value
        #expect(battery.reads == 4)
    }

    @Test func realWaitsEndEarly() async {
        let (begun, beginning) = AsyncStream<Void>.makeStream()
        monitor.pause.wait = { [wait = monitor.pause.wait] in
            beginning.yield()
            try await wait($0)
        }
        var beginnings = begun.makeAsyncIterator()
        let clock = ContinuousClock()
        let start = clock.now
        let run = Task { await monitor.run() }
        await beginnings.next()
        monitor.isVisible = true
        await beginnings.next()
        run.cancel()
        await run.value
        #expect(clock.now - start < .seconds(4))
        #expect(battery.reads == 2)
    }

    @Test func becomingVisibleDuringATickShortensTheNextWait() async {
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let gate = Gate()
        osHealth.gate = gate
        let run = Task { await monitor.run() }
        await gate.arrival()
        monitor.isVisible = true
        gate.open()
        #expect(await waits.next() == .seconds(5))
        #expect(battery.reads == 1)
        run.cancel()
        await run.value
    }

    @Test func runCanRestartWhileACancelledOneIsEnding() async {
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let gate = Gate(opensOnCancellation: false)
        osHealth.gate = gate
        let old = Task { await monitor.run() }
        await gate.arrival()
        old.cancel()
        let new = await started { await monitor.run() }
        osHealth.gate = nil
        gate.open()
        await old.value
        #expect(await waits.next() == .seconds(60))
        #expect(battery.reads == 2)                 // the new run did not skip its first tick
        #expect(monitor.health?.origin == .os)
        #expect(waits.count == 1)                   // the old one did not wait again
        monitor.isVisible = true
        #expect(await waits.next() == .seconds(5))
        new.cancel()
        await new.value
    }

    @Test func overlappingRunsKeepTheWakeUp() async {
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let first = Task { await monitor.run() }
        _ = await waits.next()
        let second = Task { await monitor.run() }
        _ = await waits.next()
        second.cancel()
        await second.value
        monitor.isVisible = true
        #expect(await waits.next() == .seconds(5))
        first.cancel()
        await first.value
    }

    @Test func cancelledOSReadIsNotAFailure() async throws {
        let gate = Gate()
        osHealth.gate = gate
        let run = Task { await monitor.run() }
        await gate.arrival()
        run.cancel()
        await run.value                             // the gate stays closed
        #expect(monitor.health == nil)
        #expect(try batteryRows().isEmpty && storageRows().isEmpty)
        osHealth.gate = nil
        await monitor.tick(now: .now)               // within the minute a failed read would wait
        #expect(osHealth.reads == 2)
        #expect(monitor.health?.origin == .os)
    }

    // MARK: - Threads

    @Test func nothingRunsOnTheMainThread() async throws {
        let statements = OSAllocatedUnfairLock<[(sql: String, onMainThread: Bool)]>(initialState: [])
        try await store.database.write { db in
            db.trace { event in
                let statement = (event.description, pthread_main_np() != 0)
                statements.withLock { $0.append(statement) }
            }
        }
        osHealth.value = nil                        // makes the monitor ask the store
        await monitor.tick(now: start)
        await monitor.measureNow(now: after(60))
        #expect(!battery.usedMainThread && !osHealth.usedMainThread && !storage.usedMainThread)
        let traced = statements.withLock { $0 }
        for part in [
            "INSERT INTO battery_measurements", "INSERT INTO storage_measurements", "INSERT INTO battery_samples",
            "DELETE FROM battery_samples", "SELECT os_health_percent",
        ] {
            #expect(traced.contains { $0.sql.contains(part) }, "\(part)")
        }
        #expect(!traced.contains { $0.onMainThread })
    }
}

/// Counts the commits that changed something.
private final class CommitCounter: TransactionObserver, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (changed: false, commits: 0))

    var count: Int { state.withLock { $0.commits } }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) { state.withLock { $0.changed = true } }
    func databaseDidCommit(_ db: Database) {
        state.withLock { if $0.changed { $0 = (false, $0.commits + 1) } }
    }
    func databaseDidRollback(_ db: Database) { state.withLock { $0.changed = false } }
}
