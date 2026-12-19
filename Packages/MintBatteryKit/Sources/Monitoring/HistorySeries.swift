import Foundation
import History

/// The records of a battery with what only the whole history tells about them.
public struct HistorySeries: Equatable, Sendable {
    public struct Health: Equatable, Sendable {
        public let percent: Double
        public let isEstimated: Bool
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let record: BatteryRecord
        /// The OS value. The estimate only if the OS never gave a value for this battery.
        public let health: Health?
        /// 0 for the first battery, and one more after each change. Nil if the serial number
        /// was not read just when the battery changed: the record may be of either one.
        public let battery: Int?
        /// Whether this record was the first to name another battery than the one before.
        public let startsBattery: Bool
        public let isOfCurrentBattery: Bool
        /// Whether charts can show it; see `ChartSeries.inOrder`.
        public let isInChart: Bool

        public var id: Int64 { record.seq }
    }

    /// In the order of recording, like the records.
    public let rows: [Row]
    /// For each change the first record after it that charts can show.
    public let batteryChangedAt: [Date]

    /// Takes the records in the order of recording.
    public init(_ records: [BatteryRecord], now: Date) {
        let measurements = records.map(\.measurement)
        // Without a serial number of its own, a record is of the battery named before and after it.
        let before = Self.carryingOver(measurements.map(\.batterySerial))
        let after = Array(Self.carryingOver(measurements.reversed().map(\.batterySerial)).reversed())
        let serials = zip(before, after).map { $0 ?? $1 }
        let isKnown = records.indices.map {
            measurements[$0].batterySerial != nil || before[$0] == nil || after[$0] == nil || before[$0] == after[$0]
        }
        let withOSValue = Set(
            records.indices.filter { isKnown[$0] && measurements[$0].osHealthPercent != nil }.map { serials[$0] })
        let inChart = Set(ChartSeries.inOrder(measurements.map(\.measuredAt), now: now))

        var battery = 0
        rows = records.indices.map { i in
            let starts = i > 0 && serials[i] != serials[i - 1]
            if starts { battery += 1 }
            let health = if !isKnown[i] || withOSValue.contains(serials[i]) {
                measurements[i].osHealthPercent.map { Health(percent: Double($0), isEstimated: false) }
            } else {
                measurements[i].estimatedHealthPercent.map { Health(percent: $0, isEstimated: true) }
            }
            return Row(
                record: records[i], health: health, battery: isKnown[i] ? battery : nil, startsBattery: starts,
                isOfCurrentBattery: isKnown[i] && serials[i] == serials.last, isInChart: inChart.contains(i))
        }
        let charted = rows.filter { $0.isInChart && $0.battery != nil }
        batteryChangedAt = zip(charted, charted.dropFirst())
            .filter { $0.battery != $1.battery }.map(\.1.record.measurement.measuredAt)
    }

    private static func carryingOver(_ serials: [String?]) -> [String?] {
        var last: String?
        return serials.map { serial in
            last = serial ?? last
            return last
        }
    }
}
