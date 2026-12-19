import Foundation
import GRDB
@testable import Measurement
import Testing
@testable import History

private let day: TimeInterval = 86_400

struct SampleTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000.123)

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func reading(
        voltage: Int? = 12_000, amperage: Int? = -500, charge: Int? = 85
    ) throws -> BatteryReading {
        try Sample.battery {
            $0.voltageMV = voltage
            $0.amperageMA = amperage
            $0.chargePercent = charge
        }
    }

    private func macID(_ store: HistoryStore) throws -> UUID {
        try #require(try store.devices().first { $0.kind == .mac }).id
    }

    private func rowCount(_ store: HistoryStore, _ table: String) throws -> Int {
        try store.database.read { try Table(table).fetchCount($0) }
    }

    // MARK: - Recording

    @Test func sampleNeedsAtLeastOneValue() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try !store.recordSample(reading(voltage: nil, amperage: nil, charge: nil), of: Sample.mac(), at: start))
        #expect(try rowCount(store, "battery_samples") == 0)
        #expect(try rowCount(store, "devices") == 0)
        for one in [(1, nil, nil), (nil, 0, nil), (nil, nil, 0)] as [(Int?, Int?, Int?)] {
            #expect(try store.recordSample(
                reading(voltage: one.0, amperage: one.1, charge: one.2), of: Sample.mac(), at: start))
        }
    }

    @Test func sampleNeedsKnownDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try !store.recordSample(reading(), of: Sample.mac(serial: nil), at: start))
        #expect(try !store.recordSample(reading(), of: Sample.mac(serial: "  "), at: start))
        #expect(try rowCount(store, "battery_samples") == 0)
        #expect(try rowCount(store, "devices") == 0)

        // A phone claiming the Mac's serial number must not write into the Mac's samples.
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        let mac = try #require(try store.devices().first)
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", osVersion: "27.0")
        #expect(try store.recordSample(reading(), of: phone, at: after(1)))
        #expect(try rowCount(store, "battery_samples") == 1)
        #expect(try store.samples(deviceID: mac.id, from: start, through: .distantFuture).isEmpty)
    }

    @Test func roundTripsSamplesAndKeepsUnreadValuesNil() throws {
        let folder = try TemporaryFolder()
        do {
            let store = try folder.store()
            #expect(try store.recordSample(reading(), of: Sample.mac(), at: start))
            #expect(try store.recordSample(reading(voltage: nil, charge: nil), of: Sample.mac(), at: after(60)))
            try store.close()
        }
        let store = try folder.store()
        #expect(try store.samples(deviceID: macID(store), from: start, through: .distantFuture) == [
            BatterySample(at: start, voltageMV: 12_000, amperageMA: -500, chargePercent: 85),
            BatterySample(at: after(60), voltageMV: nil, amperageMA: -500, chargePercent: nil),
        ])
    }

    @Test func impossibleValuesCountAsUnread() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try store.recordSample(reading(voltage: 0, amperage: -1, charge: 101), of: Sample.mac(), at: start))
        #expect(try !store.recordSample(reading(voltage: -5, amperage: nil, charge: -1), of: Sample.mac(), at: after(60)))
        let stored = try store.samples(deviceID: macID(store), from: start, through: .distantFuture)
        #expect(stored == [BatterySample(at: start, voltageMV: nil, amperageMA: -1, chargePercent: nil)])
    }

    // MARK: - Reading

    @Test func samplesAreWithinTheRangeOldestFirst() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        // Recorded out of order, and two at the same time.
        for (offset, voltage) in [(120.0, 3), (0, 1), (60, 2), (60, 4)] {
            try store.recordSample(reading(voltage: voltage), of: Sample.mac(), at: after(offset))
        }
        let id = try macID(store)
        #expect(try store.samples(deviceID: id, from: start, through: .distantFuture).map(\.voltageMV) == [1, 2, 4, 3])
        #expect(try store.samples(deviceID: id, from: after(60), through: .distantFuture).map(\.voltageMV) == [2, 4, 3])
        #expect(try store.samples(deviceID: id, from: after(60.001), through: .distantFuture).map(\.voltageMV) == [3])
        #expect(try store.samples(deviceID: id, from: after(121), through: .distantFuture).isEmpty)
        #expect(try store.samples(deviceID: UUID(), from: start, through: .distantFuture).isEmpty)
        // The end is included too. It keeps samples from a clock that was wrongly ahead out.
        #expect(try store.samples(deviceID: id, from: start, through: after(60)).map(\.voltageMV) == [1, 2, 4])
        #expect(try store.samples(deviceID: id, from: start, through: after(59.999)).map(\.voltageMV) == [1])
        #expect(try store.samples(deviceID: id, from: after(60), through: start).isEmpty)
    }

    @Test func samplesBelongToOneDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let other = Sample.mac(serial: "TESTDEVICE02")
        try store.recordSample(reading(voltage: 1), of: Sample.mac(), at: start)
        try store.recordSample(reading(voltage: 2), of: other, at: start)
        let ids = try Dictionary(uniqueKeysWithValues: store.devices().map { ($0.serial, $0.id) })
        #expect(try store.samples(deviceID: #require(ids["TESTDEVICE01"]), from: start, through: .distantFuture).map(\.voltageMV) == [1])
        #expect(try store.samples(deviceID: #require(ids["TESTDEVICE02"]), from: start, through: .distantFuture).map(\.voltageMV) == [2])
    }

    // MARK: - Pruning

    @Test func prunesOnlyOldSamples() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let now = after(40 * day)
        let other = Sample.mac(serial: "TESTDEVICE02")
        try store.recordBattery(Sample.battery(), of: Sample.mac(), at: start)
        try store.recordStorage(Sample.storage(), of: Sample.mac(), at: start)
        for device in [Sample.mac(), other] {
            for age in [31.0, 30, 29, 0] {
                try store.recordSample(reading(voltage: Int(age)), of: device, at: now.addingTimeInterval(-age * day))
            }
        }
        try store.recordSample(reading(voltage: 1), of: Sample.mac(), at: now.addingTimeInterval(-30 * day - 0.001))
        let before = try ["devices", "battery_measurements", "storage_measurements"].map { try rowCount(store, $0) }

        try store.pruneSamples(keeping: 30 * day, now: now)

        // The sample exactly 30 days old stays.
        for device in try store.devices() {
            #expect(try store.samples(deviceID: device.id, from: start, through: after(39 * day)).map(\.voltageMV) == [30, 29])
        }
        let after = try ["devices", "battery_measurements", "storage_measurements"].map { try rowCount(store, $0) }
        #expect(after == before)
    }

    @Test func pruningNothingLeavesTheFileAlone() throws {
        let folder = try TemporaryFolder()
        let store = try folder.store()
        try store.recordSample(reading(), of: Sample.mac(), at: start)
        let files = try folder.contents()
        let dates = try folder.modificationDates()

        try store.pruneSamples(keeping: 0, now: start)
        try store.pruneSamples(keeping: day, now: after(365 * day))

        #expect(try folder.contents() == files)
        #expect(try folder.modificationDates() == dates)
        try store.recordSample(reading(), of: Sample.mac(), at: after(1))
        try store.pruneSamples(keeping: 0, now: after(1))
        #expect(try rowCount(store, "battery_samples") == 1)
    }

    @Test func pruningCountsFromTheNewestSample() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", osVersion: "27.0")
        try store.recordSample(reading(), of: phone, at: start)
        try store.recordSample(reading(), of: Sample.mac(), at: after(day))
        // The clock jumps ahead: everything stored is from before.
        try store.pruneSamples(keeping: 30 * day, now: after(365 * day))
        #expect(try rowCount(store, "battery_samples") == 2)
        // A sample from the wrong time does not count once the clock is right again.
        try store.recordSample(reading(), of: Sample.mac(), at: after(365 * day))
        try store.pruneSamples(keeping: 30 * day, now: after(2 * day))
        #expect(try rowCount(store, "battery_samples") == 3)
        // After a real absence the old samples go, whichever device they belong to.
        try store.pruneSamples(keeping: 30 * day, now: after(365 * day))
        #expect(try rowCount(store, "battery_samples") == 1)
    }

    @Test func samplesGoWithTheirDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordSample(reading(), of: Sample.mac(), at: start)
        try store.deleteDevice(id: macID(store))
        #expect(try rowCount(store, "battery_samples") == 0)
    }

    @Test func callsAfterCloseThrow() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.recordSample(reading(), of: Sample.mac(), at: start)
        let id = try macID(store)
        try store.close()
        #expect(throws: (any Error).self) { try store.recordSample(reading(), of: Sample.mac(), at: start) }
        #expect(throws: (any Error).self) { try store.samples(deviceID: id, from: start, through: .distantFuture) }
        #expect(throws: (any Error).self) { try store.pruneSamples(keeping: day, now: start) }
    }
}
