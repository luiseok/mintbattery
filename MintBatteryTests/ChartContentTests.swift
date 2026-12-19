import Foundation
import Measurement
import Monitoring
import Testing
@testable import History
@testable import MintBattery

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private let mac = DeviceIdentity(kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", osVersion: "27.3.0")

extension ChartState {
    fileprivate var points: [Point] { if case .chart(let points) = self { points } else { [] } }
}

struct ChartStateTests {
    @Test func chartNeedsTwoRecords() {
        #expect(ChartState<Int>([]) == .empty)
        #expect(ChartState([5]) == .single(5))
        #expect(ChartState([5, 5]) == .chart([5, 5]))
    }

    @Test func domains() {
        #expect(ChartMetric.health.domain(lowest: 92, highest: 93) == 80...100)
        #expect(ChartMetric.health.domain(lowest: 80, highest: 104) == 70...110)
        #expect(ChartMetric.charge.domain(lowest: 40, highest: 60) == 0...100)
        // An unchanged value still gets an axis, with whole numbers at most one apart.
        #expect(ChartMetric.cycles.domain(lowest: 109, highest: 109) == 106.5...111.5)
        #expect(ChartMetric.cycles.domain(lowest: 0, highest: 0) == 0...2.5)
        #expect(ChartMetric.bytesWritten.domain(lowest: 45.7e12, highest: 45.7e12) == 45.45e12...45.95e12)
        #expect(ChartMetric.voltage.domain(lowest: 11_000, highest: 13_000) == 10_900...13_100)
        // Zero is where charging ends and discharging begins.
        #expect(ChartMetric.current.domain(lowest: 500, highest: 1_000) == 0...1_050)
        #expect(ChartMetric.current.domain(lowest: -1_000, highest: -500) == -1_050...50)
    }
}

struct ChartMetricTests {
    /// A drive can report anything, and the axis goes beyond it.
    @Test func hugeValuesHaveAText() {
        for metric in [ChartMetric.cycles, .bytesWritten] {
            let highest = Double(Int64.max)
            #expect(!metric.text(metric.domain(lowest: 0, highest: highest).upperBound).isEmpty)
        }
    }
}

struct HistoryContentTests {
    private func battery(
        _ day: Int, os: Int? = nil, estimate: Double? = nil, cycles: Int? = nil, serial: String? = nil
    ) -> BatteryMeasurement {
        BatteryMeasurement(
            id: UUID(), deviceID: UUID(), measuredAt: after(Double(day) * 86_400), cycleCount: cycles,
            osHealthPercent: os, osCondition: nil, estimatedHealthPercent: estimate, fullChargeCapacityMAh: nil,
            nominalCapacityMAh: nil, designCapacityMAh: nil, batterySerial: serial, source: .macLocal,
            osVersion: "27.3.0", appVersion: "1.0.0")
    }

    private func ssd(_ day: Int, written: Int64) -> StorageMeasurement {
        StorageMeasurement(
            id: UUID(), deviceID: UUID(), measuredAt: after(Double(day) * 86_400),
            reading: StorageReading(
                percentageUsed: 2, bytesWritten: written, bytesRead: 0, powerCycles: 1, powerOnHours: 1),
            osVersion: "27.3.0", appVersion: "1.0.0")
    }

    @Test func noRecords() {
        let content = HistoryContent(battery: [], storage: [])
        #expect(content.health == .empty && content.cycles == .empty && content.bytesWritten == .empty)
    }

    /// Two rows, of which each value is in one, two or none.
    @Test func eachValueIsJudgedOnTheRowsThatHaveIt() {
        let cyclesOnly = HistoryContent(
            battery: [battery(0, cycles: 109), battery(1, cycles: 110)], storage: [ssd(0, written: 5)])
        #expect(cyclesOnly.health == .empty)
        #expect(cyclesOnly.cycles.points.map(\.value) == [109, 110])
        #expect(cyclesOnly.bytesWritten == .single(.init(at: start, value: 5, line: 0, isAlone: true)))

        let oneHealth = HistoryContent(
            battery: [battery(0), battery(1, estimate: 94)], storage: [ssd(0, written: 5), ssd(1, written: 6)])
        #expect(oneHealth.health == .single(.init(at: after(86_400), value: 94, line: nil)))
        #expect(oneHealth.cycles == .empty)
        #expect(oneHealth.bytesWritten.points.map(\.value) == [5, 6])
    }

    @Test func tablesAreNewestFirst() {
        let rows = [battery(0), battery(1), battery(2)], drives = [ssd(0, written: 5), ssd(1, written: 6)]
        let content = HistoryContent(battery: rows, storage: drives)
        #expect(content.battery == rows.reversed())
        #expect(content.storage == drives.reversed())
    }

    @Test func linesEndAtEstimatesAndBatteryChanges() {
        let content = HistoryContent(battery: [
            battery(0, os: 81, cycles: 900, serial: "TESTBATTERY01"), battery(1, os: 80, cycles: 901),
            battery(2, estimate: 82, cycles: 902), battery(3, os: 80, cycles: 903),
            battery(4, os: 100, cycles: 1, serial: "TESTBATTERY02"), battery(5, os: 100, cycles: 2),
        ], storage: [])
        #expect(content.batteryChangedAt == [after(4 * 86_400)])
        #expect(content.health.points.map(\.line) == [0, 0, nil, 1, 2, 2])
        #expect(content.health.points.map(\.isEstimated) == [false, false, true, false, false, false])
        #expect(content.health.points.map(\.isAlone) == [false, false, false, true, false, false])
        #expect(content.cycles.points.map(\.line) == [0, 0, 0, 0, 1, 1])
        #expect(content.cycles.points.allSatisfy { !$0.isAlone })
    }

    @Test func readsTheRecordsOfTheDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try HistoryContent.read(store, mac).battery.isEmpty)
        var reading = try #require(BatteryReading(macProperties: ["CycleCount": 109]))
        try store.recordBattery(reading, of: mac, at: start)
        reading.cycleCount = 110
        try store.recordBattery(reading, of: mac, at: after(60))
        reading.cycleCount = 5
        var other = mac
        other.serial = "TESTDEVICE02"
        try store.recordBattery(reading, of: other, at: start)
        #expect(try HistoryContent.read(store, mac).battery.map(\.cycleCount) == [110, 109])
    }

    @Test func unreadableHistoryIsAnError() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.close()
        #expect(throws: (any Error).self) { try HistoryContent.read(store, mac) }
        #expect(throws: (any Error).self) { try AnalysisContent.read(store, mac, period: .day, now: start) }
    }
}

struct AnalysisContentTests {
    private func content(_ samples: [BatterySample]) -> AnalysisContent {
        AnalysisContent(samples, period: .day, now: after(86_400))
    }

    @Test func noSamples() {
        let content = content([])
        for series in [content.voltage, content.current, content.charge] {
            #expect(series.state == .empty)
            #expect(series.latest == nil)
        }
        // The axis covers the period all the same.
        #expect(content.start == start && content.end == after(86_400))
    }

    @Test func eachValueIsJudgedOnTheSamplesThatHaveIt() {
        let content = content([
            BatterySample(at: start, voltageMV: 12_000, amperageMA: nil, chargePercent: nil),
            BatterySample(at: after(60), voltageMV: 12_100, amperageMA: -500, chargePercent: nil),
            BatterySample(at: after(120), voltageMV: nil, amperageMA: nil, chargePercent: nil),
        ])
        #expect(content.voltage.state.points.map(\.mean) == [12_000, 12_100])
        #expect(content.voltage.latest == 12_100)
        guard case .single(let current) = content.current.state else {
            Issue.record("The current has one sample.")
            return
        }
        #expect(current.mean == -500 && current.at == after(60))
        #expect(content.current.latest == -500)
        #expect(content.charge.state == .empty)
    }

    @Test func latestIsASampleAndNotAMean() {
        let content = content((0..<1_440).map {
            BatterySample(at: after(Double($0) * 60), voltageMV: 11_000 + $0, amperageMA: $0, chargePercent: 50)
        })
        #expect(content.voltage.state.points.count <= 500)
        #expect(content.voltage.latest == 12_439)
        #expect(content.voltage.state.points.map(\.max).max() == 12_439)
        #expect(content.voltage.state.points.map(\.min).min() == 11_000)
    }

    @Test func loneSamplesAreKnown() {
        let content = content([0, 60, 600, 1_200, 1_260].map {
            BatterySample(at: after($0), voltageMV: 12_000, amperageMA: 0, chargePercent: 50)
        })
        #expect(content.voltage.state.points.map(\.segment) == [0, 0, 1, 2, 2])
        #expect(content.voltage.loneSegments == [1])
    }

    @Test func readsThePeriodUpToNow() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let now = after(40 * 86_400)
        #expect(try AnalysisContent.read(store, mac, period: .day, now: now).voltage.state == .empty)
        // The last one is from a clock that was ahead.
        for (day, voltage) in [
            (9, 12_100), (28, 12_200), (36, 12_300), (39.5, 12_400), (39.9, 12_500), (400, 11_000),
        ] {
            var reading = try #require(BatteryReading(macProperties: ["CurrentCapacity": 85]))
            reading.voltageMV = voltage
            try store.recordSample(reading, of: mac, at: after(day * 86_400))
        }
        func voltages(_ period: AnalysisPeriod) throws -> [Double] {
            try AnalysisContent.read(store, mac, period: period, now: now).voltage.state.points.map(\.mean)
        }
        #expect(try voltages(.day) == [12_400, 12_500])
        #expect(try voltages(.week) == [12_300, 12_400, 12_500])
        #expect(try voltages(.month) == [12_200, 12_300, 12_400, 12_500])
    }
}
