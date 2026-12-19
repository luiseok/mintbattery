import Foundation
@testable import Measurement
import Testing
@testable import History
@testable import Monitoring

private let a = "TESTBATTERY01", b = "TESTBATTERY02"

private func day(_ number: Double) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000).addingTimeInterval(number * 86_400)
}

struct HistorySeriesTests {
    private struct Values {
        var day: Double?
        var os: Int?
        var estimate: Int?
        var serial: String?
    }

    /// Recorded in this order, one a day unless a row has a day of its own.
    private func series(_ values: [Values], now: Double = 1_000) -> HistorySeries {
        HistorySeries(values.enumerated().map { number, value in
            var reading = BatteryReading(macProperties: ["CycleCount": 1])!
            reading.osHealthPercent = value.os
            reading.batterySerial = value.serial
            (reading.fullChargeCapacityMAh, reading.designCapacityMAh) = (value.estimate, 100)
            let device = DeviceIdentity(
                kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", osVersion: "27.3.0")
            let measurement = BatteryMeasurement(
                reading, of: device, at: day(value.day ?? Double(number)), app: AppVersion(version: "1.0.0", build: "1"))!
            return BatteryRecord(seq: Int64(number), deviceID: UUID(), measurement: measurement)
        }, now: day(now))
    }

    @Test func noRows() {
        #expect(series([]).rows.isEmpty && series([]).batteryChangedAt.isEmpty)
    }

    // MARK: - Health

    @Test func estimatesAreForBatteriesWithoutAnOSValue() {
        let mixed = series([Values(os: 93, estimate: 95), Values(estimate: 94), Values(os: 92, estimate: 91)])
        #expect(mixed.rows.map(\.health) == [
            .init(percent: 93, isEstimated: false), nil, .init(percent: 92, isEstimated: false),
        ])
        let estimated = series([Values(estimate: 95), Values(), Values(estimate: 94)])
        #expect(estimated.rows.map(\.health) == [
            .init(percent: 95, isEstimated: true), nil, .init(percent: 94, isEstimated: true),
        ])
    }

    /// The OS value may come after the estimates, and before the serial number is known.
    @Test func oneOSValueRulesOutEveryEstimateOfItsBattery() {
        let later = series([Values(estimate: 95), Values(estimate: 94, serial: a), Values(os: 93, serial: a)])
        #expect(later.rows.map(\.health?.percent) == [nil, nil, 93])
        let unnamed = series([Values(os: 93), Values(estimate: 94, serial: a)])
        #expect(unnamed.rows.map(\.health?.percent) == [93, nil])
    }

    @Test func batteriesAreJudgedOneByOne() {
        let rows = series([
            Values(os: 81, serial: a), Values(estimate: 99, serial: b), Values(estimate: 98, serial: b),
            Values(estimate: 82, serial: a),                         // the first battery is back
        ]).rows
        #expect(rows.map(\.health?.percent) == [81, 99, 98, nil])
        #expect(rows.map(\.health?.isEstimated) == [false, true, true, nil])
    }

    /// Nor does it matter that the clock was wrong when the OS value was recorded.
    @Test func anOSValueOutsideTheChartCountsToo() {
        let rows = series([Values(estimate: 95), Values(day: 400, os: 93), Values(day: 2, estimate: 94)], now: 31).rows
        #expect(rows.map(\.isInChart) == [true, false, true])
        #expect(rows.map(\.health?.percent) == [nil, 93, nil])
    }

    // MARK: - Batteries

    @Test func detectsBatteryChange() {
        let series = series([Values(serial: a), Values(), Values(serial: a), Values(serial: b), Values(serial: b)])
        #expect(series.rows.map(\.battery) == [0, 0, 0, 1, 1])
        #expect(series.rows.map(\.startsBattery) == [false, false, false, true, false])
        #expect(series.rows.map(\.isOfCurrentBattery) == [false, false, false, true, true])
        #expect(series.batteryChangedAt == [day(3)])
    }

    @Test func batteryChangeIsFoundAcrossUnreadSerials() {
        #expect(series([Values(), Values(serial: a)]).rows.map(\.battery) == [0, 0])
        let series = series([Values(serial: a), Values(), Values(serial: b), Values(serial: a)])
        #expect(series.rows.map(\.battery) == [0, nil, 1, 2])
        #expect(series.rows.map(\.isOfCurrentBattery) == [true, false, false, true])
        #expect(series.batteryChangedAt == [day(2), day(3)])
    }

    /// It may already be the new battery, whose values must not pass for those of the old one.
    @Test func recordsBetweenTwoBatteriesBelongToNeither() {
        let rows = series([
            Values(estimate: 81, serial: a), Values(os: 100), Values(estimate: 99), Values(estimate: 98, serial: b),
        ]).rows
        #expect(rows.map(\.battery) == [0, nil, nil, 1])
        #expect(rows.map(\.startsBattery) == [false, false, false, true])
        #expect(rows.map(\.health) == [
            .init(percent: 81, isEstimated: true), .init(percent: 100, isEstimated: false), nil,
            .init(percent: 98, isEstimated: true),
        ])
    }

    // MARK: - Wrong clocks

    @Test func clockThatWasAhead() {
        let series = series([
            Values(day: 0, serial: a), Values(day: 400, serial: a), Values(day: 2, serial: a),
            Values(day: 10, serial: b), Values(day: 30, serial: b),
        ], now: 31)
        #expect(series.rows.map(\.isInChart) == [true, false, true, true, true])
        #expect(series.batteryChangedAt == [day(10)])
        #expect(series.rows.map(\.isOfCurrentBattery) == [false, false, false, true, true])
    }

    @Test func clockThatWasBehind() {
        let series = series([
            Values(day: 0, serial: a), Values(day: 2, serial: a), Values(day: -9_000, serial: b),
            Values(day: 3, serial: b), Values(day: 30, serial: b),
        ], now: 31)
        #expect(series.rows.map(\.isInChart) == [true, true, false, true, true])
        #expect(series.batteryChangedAt == [day(3)])
        #expect(series.rows.map(\.startsBattery) == [false, false, true, false, false])
    }

    /// Nothing tells a wrong time that has passed meanwhile from a right one, but the order.
    @Test func clockThatWasAheadLongAgo() {
        let series = series([Values(day: 0), Values(day: 400), Values(day: 2), Values(day: 60)], now: 500)
        #expect(series.rows.map(\.isInChart) == [true, false, true, true])
    }

    /// No record of the battery in between has a time that can be shown.
    @Test func aChangeNeedsARecordOnEachSide() {
        let between = series([Values(day: 0, serial: a), Values(day: -9, serial: b), Values(day: 5, serial: a)])
        #expect(between.rows.map(\.battery) == [0, 1, 2])
        #expect(between.batteryChangedAt == [day(5)])
        let first = series([Values(day: 900, serial: a), Values(day: 1, serial: b)], now: 31)
        #expect(first.batteryChangedAt.isEmpty)
    }
}

struct TimesInOrderTests {
    private func kept(_ days: [Double], now: Double = 1_000) -> [Int] {
        ChartSeries.inOrder(days.map(day), now: day(now))
    }

    @Test func rightTimesAreKept() {
        #expect(kept([]) == [])
        #expect(kept([5]) == [0])
        #expect(kept([1, 2, 2, 2, 3]) == [0, 1, 2, 3, 4])
        #expect(kept([1, 31], now: 31) == [0, 1])
        #expect(kept([32, 33], now: 31) == [])
    }

    @Test func fewestAreLeftOut() {
        #expect(kept([0, 400, 401, 2, 3, 4, 500]) == [0, 3, 4, 5, 6])
        #expect(kept([0, -9, -8, 2, 3, -7, 4]) == [1, 2, 3, 4, 6])
        #expect(kept([5, 4, 3, 2, 1]) == [4])
        // As many either way: a clock that was set is more likely to be right afterwards.
        #expect(kept([0, 400, 2]) == [0, 2])
    }
}
