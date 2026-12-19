import Foundation
@testable import Measurement
import Monitoring
import Testing
@testable import History
@testable import MintBattery

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private let mac = DeviceIdentity(kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", osVersion: "27.3.0")

extension HistoryStore {
    /// Records what a reader makes of the reading.
    @discardableResult
    func recordBattery(_ reading: BatteryReading, of device: DeviceIdentity, at date: Date) throws -> Bool {
        try recordBattery(#require(BatteryMeasurement(reading, of: device, at: date, app: .running)))
    }
}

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
        // As wide where it is cut off at zero, or the labels would repeat or be fractions.
        #expect(ChartMetric.cycles.domain(lowest: 0, highest: 0) == 0...5)
        #expect(ChartMetric.cycles.domain(lowest: 0, highest: 1) == 0...5)
        #expect(ChartMetric.cycles.domain(lowest: 2, highest: 2) == 0...5)
        #expect(ChartMetric.bytesWritten.domain(lowest: 45.7e12, highest: 45.7e12) == 45.45e12...45.95e12)
        #expect(ChartMetric.voltage.domain(lowest: 11_000, highest: 13_000) == 10_900...13_100)
        // Zero is where charging ends and discharging begins.
        #expect(ChartMetric.current.domain(lowest: 500, highest: 1_000) == 0...1_100)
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
    private let a = "TESTBATTERY01", b = "TESTBATTERY02"

    /// A record of a battery. They are numbered in the order in which a test makes them.
    private struct Battery {
        var day: Double
        var os: Int?
        var estimate: Int?
        var cycles: Int?
        var serial: String?
    }

    private func date(_ day: Double) -> Date { after(day * 86_400) }

    private func content(
        _ battery: [Battery] = [], ssd: [(day: Double, written: Int64)] = [], now: Double = 1_000
    ) -> HistoryContent {
        HistoryContent(
            battery: battery.enumerated().map { number, row in
                var reading = BatteryReading(macProperties: ["CycleCount": 1])!
                reading.cycleCount = row.cycles
                reading.osHealthPercent = row.os
                reading.batterySerial = row.serial
                (reading.fullChargeCapacityMAh, reading.designCapacityMAh) = (row.estimate, 100)
                let measurement = BatteryMeasurement(reading, of: mac, at: date(row.day), app: .running)!
                return BatteryRecord(seq: Int64(number), deviceID: UUID(), measurement: measurement)
            },
            storage: ssd.enumerated().map { number, row in
                StorageMeasurement(
                    id: UUID(), seq: Int64(number), deviceID: UUID(), measuredAt: date(row.day),
                    reading: StorageReading(
                        percentageUsed: 2, bytesWritten: row.written, bytesRead: 0, powerCycles: 1, powerOnHours: 1),
                    osVersion: "27.3.0", appVersion: "1.0.0")
            },
            now: date(now))
    }

    private func text(_ series: HistoryContent.Series, of content: HistoryContent) -> String {
        series.summaryText(.health, isAfterChange: content.hasBatteryChanged, locale: Locale(identifier: "ko_KR"))
    }

    @Test func noRecords() {
        let content = content()
        for series in [content.health, content.cycles, content.bytesWritten] {
            #expect(series.state == .empty && series.summary == nil)
        }
    }

    /// Two rows, of which each value is in one, two or none.
    @Test func eachValueIsJudgedOnTheRowsThatHaveIt() {
        let cyclesOnly = content([Battery(day: 0, cycles: 109), Battery(day: 1, cycles: 110)], ssd: [(0, 5)])
        #expect(cyclesOnly.health.state == .empty)
        #expect(cyclesOnly.cycles.state.points.map(\.value) == [109, 110])
        #expect(cyclesOnly.bytesWritten.state == .single(.init(id: 0, at: start, value: 5)))

        let oneHealth = content([Battery(day: 0), Battery(day: 1, estimate: 94)], ssd: [(0, 5), (1, 6)])
        #expect(oneHealth.health.state == .single(.init(id: 1, at: date(1), value: 94, isEstimated: true)))
        #expect(oneHealth.cycles.state == .empty)
        #expect(oneHealth.bytesWritten.state.points.map(\.value) == [5, 6])
    }

    /// Any number can be stored, also one that a `Double` rounds to more than an `Int` can hold.
    @Test func theLatestCycleCountIsThatOfTheCurrentBattery() {
        #expect(content([Battery(day: 0, cycles: 5), Battery(day: 1)]).latestCycleCount == 5)
        #expect(content([
            Battery(day: 0, cycles: 900, serial: "TESTBATTERY01"), Battery(day: 1, serial: "TESTBATTERY02"),
        ]).latestCycleCount == nil)
        #expect(content([Battery(day: 0, cycles: .max)]).latestCycleCount == .max)
    }

    @Test func tablesKeepEveryRowNewestFirst() {
        let content = content(
            [0, 400, 2, -9_000, 10].map { Battery(day: $0) }, ssd: [(0, 5), (400, 6), (2, 7)], now: 31)
        #expect(content.battery.map(\.record.measurement.measuredAt) == [10, -9_000, 2, 400, 0].map(date))
        #expect(content.storage.map(\.measuredAt) == [2, 400, 0].map(date))
    }

    @Test func linesEndAtBatteryChanges() {
        let content = content([
            Battery(day: 0, os: 81, cycles: 900, serial: a), Battery(day: 1, os: 80, cycles: 901),
            Battery(day: 2, os: 100, cycles: 1, serial: b), Battery(day: 3, os: 100, cycles: 2),
        ])
        #expect(content.batteryChangedAt == [date(2)])
        // The second record may be of either battery, so it is a dot on its own.
        #expect(content.health.state.points.map(\.line) == [0, nil, 1, 1])
        #expect(content.cycles.state.points.map(\.line) == [0, nil, 1, 1])
        #expect(content.cycles.state.points.allSatisfy { $0.isMarked })
    }

    @Test func estimatesOfABatteryWithAnOSValueAreLeftOut() {
        let content = content([
            Battery(day: 0, os: 93, estimate: 95), Battery(day: 1, estimate: 50), Battery(day: 2, os: 92),
        ])
        #expect(content.health.state.points.map(\.value) == [93, 92])
        #expect(content.health.state.points.map(\.line) == [0, 0])
        #expect(content.health.summary == .init(latest: 92, lowest: 92, highest: 93, isEstimated: false))
        #expect(content.battery.map(\.health?.percent) == [92, nil, 93])
    }

    // MARK: - Wrong clocks

    @Test func clockThatWasAhead() {
        let content = content([
            Battery(day: 0, os: 81, cycles: 900, serial: a), Battery(day: 400, os: 80, cycles: 901, serial: a),
            Battery(day: 2, os: 80, cycles: 902, serial: a), Battery(day: 10, os: 100, cycles: 1, serial: b),
            Battery(day: 30, os: 99, cycles: 9, serial: b),
        ], now: 31)
        #expect(content.batteryChangedAt == [date(10)])
        #expect(content.health.state.points.map(\.at) == [0, 2, 10, 30].map(date))
        #expect(content.batteryTimes == date(0)...date(30))
        #expect(content.health.summary == .init(latest: 99, lowest: 99, highest: 100, isEstimated: false))
        #expect(content.cycles.summary == .init(latest: 9, lowest: 1, highest: 9, isEstimated: false))
    }

    @Test func clockThatWasBehind() {
        let content = content([
            Battery(day: 0, os: 81, serial: a), Battery(day: 2, os: 80, serial: a),
            Battery(day: -9_000, os: 100, serial: b), Battery(day: 3, os: 100, serial: b),
            Battery(day: 30, os: 99, serial: b),
        ], now: 31)
        #expect(content.batteryChangedAt == [date(3)])
        #expect(content.batteryTimes == date(0)...date(30))
        #expect(content.health.summary?.latest == 99)
    }

    @Test func clockThatWasAheadLongAgo() {
        let content = content(
            [Battery(day: 0, os: 94), Battery(day: 400, os: 93), Battery(day: 2, os: 92), Battery(day: 60, os: 91)],
            ssd: [(0, 5), (400, 6), (2, 7), (60, 8)], now: 500)
        #expect(content.health.state.points.map(\.value) == [94, 92, 91])
        #expect(content.health.summary?.latest == 91)
        #expect(content.bytesWritten.state.points.map(\.value) == [5, 7, 8])
        #expect(content.storageTimes == date(0)...date(60))
    }

    /// The time of the last record is wrong, but its value is the latest all the same.
    @Test func latestValueDoesNotNeedARightTime() {
        let behind = content([Battery(day: 0, os: 93), Battery(day: 1, os: 92), Battery(day: -9_000, os: 91)])
        #expect(behind.health.state.points.map(\.value) == [93, 92])
        #expect(behind.health.summary == .init(latest: 91, lowest: 91, highest: 93, isEstimated: false))
        let ahead = content([Battery(day: 90, os: 93)], now: 31)
        #expect(ahead.health.state == .single(.init(id: 0, at: date(90), value: 93)))
        #expect(ahead.batteryTimes == nil)
    }

    /// Otherwise a chart could contradict the summary above it without a word.
    @Test func recordsLeftOutOfAChartAreMentioned() {
        let wrong = content([Battery(day: 0, os: 93), Battery(day: -9, os: 92), Battery(day: 1, os: 92)], ssd: [(0, 5), (1, 6)])
        #expect(wrong.health.leavesOutRecords && !wrong.bytesWritten.leavesOutRecords)
        #expect(wrong.cycles.state == .empty && !wrong.cycles.leavesOutRecords)
    }

    /// "The only record" would be wrong, and would hide the change of battery.
    @Test func severalRecordsAreNeverShownAsTheOnlyOne() {
        let change = content([Battery(day: 0, os: 81, serial: a), Battery(day: -9_000, os: 100, serial: b)])
        #expect(change.health.state.points.map(\.value) == [100])
        #expect(text(change.health, of: change) == "현재 배터리: 최근 100%, 최소 100%, 최대 100%")
        let ahead = content([Battery(day: 90, os: 93), Battery(day: 91, os: 92)], now: 31)
        #expect(ahead.health.state == .chart([]))
        #expect(text(ahead.health, of: ahead) == "최근 92%, 최소 92%, 최대 93%")
    }

    // MARK: - After a battery change

    @Test func summaryIsOfTheCurrentBattery() throws {
        let one = content([Battery(day: 0, os: 93, serial: a), Battery(day: 1, os: 92, serial: a)])
        #expect(!one.hasBatteryChanged)
        #expect(text(one.health, of: one) == "최근 92%, 최소 92%, 최대 93%")
        let two = content([
            Battery(day: 0, os: 81, serial: a), Battery(day: 1, os: 100, serial: b), Battery(day: 2, os: 98, serial: b),
        ])
        #expect(two.hasBatteryChanged)
        #expect(two.health.summary == .init(latest: 98, lowest: 98, highest: 100, isEstimated: false))
        #expect(text(two.health, of: two) == "현재 배터리: 최근 98%, 최소 98%, 최대 100%")
    }

    /// The value of the old battery must not pass for that of the new one.
    @Test func currentBatteryWithoutAValue() {
        let content = content([Battery(day: 0, os: 81, cycles: 900, serial: a), Battery(day: 1, cycles: 1, serial: b)])
        #expect(content.health.state.points.map(\.value) == [81])
        #expect(content.health.summary == nil)
        #expect(text(content.health, of: content) == "현재 배터리: 아직 기록이 없습니다.")
        #expect(content.cycles.summary?.latest == 1)
    }

    // MARK: - Axis and marks

    @Test func healthAndCyclesShareTheirTimes() {
        let content = content([
            Battery(day: 0), Battery(day: 1, cycles: 1), Battery(day: 2, os: 93, cycles: 2), Battery(day: 3, os: 92),
            Battery(day: 5),
        ])
        #expect(content.batteryTimes == date(0)...date(5))
    }

    @Test func timesCoverAnHourAtLeast() {
        let content = content([Battery(day: 0, os: 93), Battery(day: 1 / 1_440, os: 92)], ssd: [(0, 5), (1, 6)])
        #expect(content.batteryTimes == after(30 - 1_800)...after(30 + 1_800))
        #expect(content.storageTimes == date(0)...date(1))
    }

    @Test func recordsOfAShortLineAreMarked() {
        func rows(_ days: Range<Int>, _ serial: String) -> [Battery] {
            days.map { Battery(day: Double($0), os: 90, serial: serial) }
        }
        #expect(content(rows(0..<60, a)).health.state.points.allSatisfy { $0.isMarked })
        #expect(content(rows(0..<61, a)).health.state.points.allSatisfy { !$0.isMarked })
        // Each line is counted on its own.
        let both = content(rows(0..<61, a) + rows(61..<63, b)).health.state.points
        #expect(both.map(\.isMarked) == Array(repeating: false, count: 61) + [true, true])
    }

    // MARK: - Reading

    @Test func storedRecordsAreShownWithoutABattery() {
        let empty = content(), stored = content([Battery(day: 0, os: 93)])
        #expect(empty.showsBattery(hasBattery: true) && empty.showsBattery(hasBattery: nil))
        #expect(!empty.showsBattery(hasBattery: false))
        #expect(stored.showsBattery(hasBattery: false))
    }

    @Test func readsTheRecordsOfTheDevice() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        #expect(try HistoryContent.read(store, .device(mac), now: start).battery.isEmpty)
        var reading = try #require(BatteryReading(macProperties: ["CycleCount": 109]))
        try store.recordBattery(reading, of: mac, at: start)
        reading.cycleCount = 110
        try store.recordBattery(reading, of: mac, at: after(60))
        reading.cycleCount = 5
        var other = mac
        other.serial = "TESTDEVICE02"
        try store.recordBattery(reading, of: other, at: start)
        #expect(try HistoryContent.read(store, .device(mac), now: after(60)).battery.map(\.record.measurement.cycleCount) == [110, 109])
    }

    @Test func unreadableHistoryIsAnError() throws {
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        try store.close()
        #expect(throws: (any Error).self) { try HistoryContent.read(store, .device(mac), now: start) }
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
