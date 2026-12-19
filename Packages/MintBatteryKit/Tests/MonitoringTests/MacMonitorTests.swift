import Foundation
import GRDB
import Measurement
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
    /// `AppleRawMaxCapacity` ÷ `DesignCapacity` of the synthetic battery.
    private static let estimate = 5_000.0 / 6_250 * 100

    init() throws {
        battery = FakeReader(try Self.reading())
        store = try HistoryStore.inMemory(appVersion: "1.0.0")
        monitor = MacMonitor(
            identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: store)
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
        MacMonitor(identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: store)
    }

    private func osValue(_ percent: Double, at date: Date) -> HealthValue {
        HealthValue(percent: percent, origin: .os, checkedAt: date)
    }

    private func estimated(at date: Date) -> HealthValue {
        HealthValue(percent: Self.estimate, origin: .estimated, checkedAt: date)
    }

    private func deviceID() throws -> UUID { try #require(try store.devices().first).id }

    private func batteryRows() throws -> [BatteryMeasurement] { try store.batteryHistory(deviceID: deviceID()) }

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
        // Still known when the file can no longer be read.
        try store.close()
        await monitor.tick(now: after(hour + 5))
        #expect(monitor.health == osValue(92, at: start))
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
            identity: Self.identity, battery: battery, osHealth: osHealth, storage: storage, store: nil)
        for i in 0..<4 { await monitor.tick(now: after(Double(i) * 60)) }
        #expect(monitor.battery == battery.value)
        #expect(monitor.health == estimated(at: after(180)))
        #expect(monitor.storage == storage.value)
        #expect(storage.reads == 1)                 // nothing to save is not a failure
        #expect(monitor.historyRevision == 0)
        #expect(!monitor.isSavingFailing)
        osHealth.value = 92
        await monitor.tick(now: after(240))
        #expect(monitor.health == osValue(92, at: after(240)))
    }

    @Test func macWithoutBattery() async throws {
        battery.value = nil
        await monitor.tick(now: start)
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
        #expect(try sampleTimes() == [0])
        battery.value = try Self.reading()
        await monitor.tick(now: after(65))
        #expect(monitor.health == osValue(92, at: start))
        #expect(osHealth.reads == 1)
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

    /// Until the new battery is recorded, the store still answers with the old one's value.
    @Test func unsavedSwapDoesNotShowOldValue() async throws {
        await monitor.tick(now: start)
        battery.value = try Self.reading(serial: "TESTBATTERY02")
        osHealth.value = nil
        try breakWrites("INSERT", on: "battery_measurements")
        await monitor.tick(now: after(5))
        #expect(try store.lastKnownOSHealth(of: Self.identity)?.percent == 92)
        #expect(monitor.health == estimated(at: after(5)))
        let monitor = relaunched()
        await monitor.tick(now: after(10))
        #expect(monitor.health == estimated(at: after(10)))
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
        #expect(try sampleTimes().filter { $0 > 0 } == [5, 65, 365 * day])
    }

    // MARK: - Saving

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

    @Test func savingFailuresMustBeInARow() {
        var failures = SavingFailures()
        for failed in [true, true, false, true, true] {
            failures.add(failed: failed)
            #expect(!failures.areLasting)
        }
        failures.add(failed: true)
        #expect(failures.areLasting)
        failures.add(failed: true)
        #expect(failures.areLasting)
        failures.add(failed: false)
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
        #expect(monitor.isSavingFailing)            // although the samples were stored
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

    /// Between two attempts to save the SSD, a Mac without a battery has nothing to save.
    @Test func ticksWithoutSavingDoNotCount() async throws {
        battery.value = nil
        try breakWrites("INSERT", on: "storage_measurements")
        for (seconds, failing) in [(0, false), (5, false), (10, false), (60, false), (65, false), (120, true), (125, true)] {
            await monitor.tick(now: after(TimeInterval(seconds)))
            #expect(monitor.isSavingFailing == failing, "after \(seconds) s")
        }
        #expect(storage.reads == 3)                 // an unsaved reading is tried again after a minute
        try repair("storage_measurements")
        await monitor.tick(now: after(180))
        #expect(!monitor.isSavingFailing)
        #expect(try storageRows().count == 1)
    }

    @Test func oldSamplesArePrunedDaily() async throws {
        let reading = try Self.reading()
        for age in [30 * day + 1, 30 * day - day + 1, 30 * day - day - 1] {
            try store.recordSample(reading, of: Self.identity, at: after(-age))
        }
        battery.value = nil
        await monitor.tick(now: start)
        #expect(try sampleTimes() == [-29 * day - 1, -29 * day + 1])
        await monitor.tick(now: after(day - 1))
        #expect(try sampleTimes().count == 2)
        await monitor.tick(now: after(day))
        #expect(try sampleTimes() == [-29 * day + 1])
    }

    @Test func failedPruningIsTriedOnNextTick() async throws {
        try store.recordSample(Self.reading(), of: Self.identity, at: after(-31 * day))
        battery.value = nil
        try breakWrites("DELETE", on: "battery_samples")
        await monitor.tick(now: start)
        #expect(try sampleTimes().count == 1)
        try repair("battery_samples")
        await monitor.tick(now: after(5))
        #expect(try sampleTimes().isEmpty)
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
        monitor.wait = waits.wait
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
        monitor.wait = { [wait = monitor.wait] in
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

    @Test func cancelledOSReadIsNotAFailure() async throws {
        let gate = Gate()
        osHealth.gate = gate
        let run = Task { await monitor.run() }
        await gate.arrival()
        run.cancel()
        await run.value                             // the gate stays closed
        #expect(monitor.health == nil)
        #expect(monitor.historyRevision == 0)
        osHealth.gate = nil
        await monitor.tick(now: .now)               // within the minute a failed read would wait
        #expect(osHealth.reads == 2)
        #expect(monitor.health?.origin == .os)
    }

    // MARK: - Threads

    @Test func nothingRunsOnTheMainThread() async {
        let writes = WriteObserver()
        store.database.add(transactionObserver: writes, extent: .databaseLifetime)
        await monitor.tick(now: start)
        await monitor.measureNow(now: after(60))
        #expect(!battery.usedMainThread && !osHealth.usedMainThread && !storage.usedMainThread)
        #expect(writes.threads.withLock { $0.count } >= 4)
        #expect(writes.threads.withLock { !$0.contains(true) })
    }
}

/// Notes for every commit whether it was made on the main thread.
private final class WriteObserver: TransactionObserver, Sendable {
    let threads = OSAllocatedUnfairLock<[Bool]>(initialState: [])

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseDidCommit(_ db: Database) { threads.withLock { $0.append(pthread_main_np() != 0) } }
    func databaseDidRollback(_ db: Database) {}
}
