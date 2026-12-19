import Foundation
import Measurement
import Testing
@testable import History
@testable import Monitoring

struct HistorySeriesTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// The time of the row with this number: one row a day.
    private func day(_ number: Int) -> Date { Self.start.addingTimeInterval(Double(number) * 86_400) }

    private struct Values {
        var os: Int?
        var estimate: Double?
        var cycles: Int?
        var serial: String?
    }

    private func rows(_ values: [Values]) -> [BatteryMeasurement] {
        values.enumerated().map { number, value in
            BatteryMeasurement(
                id: UUID(), deviceID: UUID(), measuredAt: day(number), cycleCount: value.cycles,
                osHealthPercent: value.os, osCondition: nil, estimatedHealthPercent: value.estimate,
                fullChargeCapacityMAh: nil, nominalCapacityMAh: nil, designCapacityMAh: nil,
                batterySerial: value.serial, source: .macLocal, osVersion: "27.3.0", appVersion: "1.0.0")
        }
    }

    @Test func noRows() {
        let series = HistorySeries([])
        #expect(series.health.isEmpty && series.cycles.isEmpty && series.batteryChangedAt.isEmpty)
    }

    @Test func estimatedPointsAreNotConnected() {
        let series = HistorySeries(rows([Values(os: 93, estimate: 95), Values(estimate: 94), Values(os: 92, estimate: 91)]))
        #expect(series.health.map(\.lineGroup) == [0, nil, 1])
        #expect(series.health.map(\.isEstimated) == [false, true, false])
        #expect(series.health.map(\.percent) == [93, 94, 92])   // the OS value wins over the estimate
        #expect(series.health.map(\.at) == [day(0), day(1), day(2)])
    }

    @Test func groupsAreNumberedWithoutHoles() {
        let series = HistorySeries(rows([
            Values(estimate: 95), Values(os: 93), Values(os: 93), Values(estimate: 94), Values(estimate: 94), Values(os: 92),
        ]))
        #expect(series.health.map(\.lineGroup) == [nil, 0, 0, nil, nil, 1])
    }

    @Test func missingValuesAreSkipped() {
        let series = HistorySeries(rows([Values(os: 93, cycles: 108), Values(), Values(cycles: 109), Values(os: 92)]))
        #expect(series.cycles.map(\.0) == [day(0), day(2)])
        #expect(series.cycles.map(\.1) == [108, 109])
        // An unread value is no reason to interrupt the line.
        #expect(series.health.map(\.at) == [day(0), day(3)])
        #expect(series.health.map(\.lineGroup) == [0, 0])
    }

    @Test func detectsBatteryChange() {
        let series = HistorySeries(rows([
            Values(serial: "TESTBATTERY01"), Values(), Values(serial: "TESTBATTERY01"), Values(serial: "TESTBATTERY02"),
            Values(serial: "TESTBATTERY02"),
        ]))
        #expect(series.batteryChangedAt == [day(3)])
    }

    @Test func batteryChangeIsFoundAcrossUnreadSerials() {
        #expect(HistorySeries(rows([Values(), Values(serial: "TESTBATTERY01")])).batteryChangedAt.isEmpty)
        let series = HistorySeries(rows([
            Values(serial: "TESTBATTERY01"), Values(), Values(serial: "TESTBATTERY02"), Values(serial: "TESTBATTERY01"),
        ]))
        #expect(series.batteryChangedAt == [day(2), day(3)])
    }

    @Test func lineEndsAtBatteryChange() {
        let series = HistorySeries(rows([
            Values(os: 81, serial: "TESTBATTERY01"), Values(os: 80), Values(os: 100, serial: "TESTBATTERY02"),
            Values(os: 100, serial: "TESTBATTERY02"),
        ]))
        #expect(series.health.map(\.lineGroup) == [0, 0, 1, 1])
    }
}
