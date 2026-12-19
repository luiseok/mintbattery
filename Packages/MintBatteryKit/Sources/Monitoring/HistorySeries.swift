import Foundation
import History

/// The records of a battery with what only the whole history tells about them.
public struct HistorySeries: Equatable, Sendable {
    public struct Health: Equatable, Sendable {
        public let percent: Double
        public let isEstimated: Bool
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let record: BatteryMeasurement
        /// The OS value. The estimate only if the OS never gave a value for this battery.
        public let health: Health?
        /// 0 for the first battery, and one more after each change.
        public let battery: Int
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
    public init(_ records: [BatteryMeasurement], now: Date) {
        // A record without a serial number counts for the battery named last, or else first.
        var serial = records.lazy.compactMap(\.batterySerial).first
        let serials = records.map { record in
            serial = record.batterySerial ?? serial
            return serial
        }
        let withOSValue = Set(zip(records, serials).lazy.filter { $0.0.osHealthPercent != nil }.map(\.1))
        let inChart = Set(ChartSeries.inOrder(records.map(\.measuredAt), now: now))

        var battery = 0
        rows = records.indices.map { i in
            let starts = i > 0 && serials[i] != serials[i - 1]
            if starts { battery += 1 }
            let health = if withOSValue.contains(serials[i]) {
                records[i].osHealthPercent.map { Health(percent: Double($0), isEstimated: false) }
            } else {
                records[i].estimatedHealthPercent.map { Health(percent: $0, isEstimated: true) }
            }
            return Row(
                record: records[i], health: health, battery: battery, startsBattery: starts,
                isOfCurrentBattery: serials[i] == serials.last, isInChart: inChart.contains(i))
        }
        let charted = rows.filter(\.isInChart)
        batteryChangedAt = zip(charted, charted.dropFirst())
            .filter { $0.battery != $1.battery }.map(\.1.record.measuredAt)
    }
}
