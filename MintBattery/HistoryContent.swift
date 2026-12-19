import Foundation
import History
import Measurement
import Monitoring

/// Whose history to show.
enum HistorySource: Equatable, Sendable {
    /// Nil if it is not known yet which device it is.
    case device(DeviceIdentity?)
    case record(UUID)
}

/// What the history tab shows of a device.
struct HistoryContent: Equatable, Sendable {
    struct Point: Identifiable, Equatable, Sendable {
        let id: Int64
        let at: Date
        let value: Double
        var isEstimated = false
        /// The battery. Its points are joined by a line unless they are estimates. Nil if it is
        /// not known which battery it was.
        var line: Int? = 0
        /// Whether the line has so few points that each gets a dot. Without dots a straight
        /// line over months would look as if the app had measured all the time.
        var isMarked = false
    }

    /// Of all records, also those that the chart leaves out, because only their times are wrong.
    /// After a battery change only of the records of the current battery.
    struct Summary: Equatable, Sendable {
        let latest, lowest, highest: Double
        let isEstimated: Bool
    }

    struct Series: Equatable, Sendable {
        let state: ChartState<Point>
        /// Nil if there is no value, or none of the current battery.
        let summary: Summary?
        /// Whether a record has the value but a time that the chart cannot show.
        let leavesOutRecords: Bool

        func summaryText(_ metric: ChartMetric, isAfterChange: Bool, locale: Locale = .current) -> String {
            guard let summary else {
                return String(localized: "현재 배터리: 아직 기록이 없습니다.", locale: locale)
            }
            func text(_ value: Double) -> String {
                metric.text(value, isEstimated: summary.isEstimated, locale: locale)
            }
            let range = Formatting.summary(
                latest: text(summary.latest), lowest: text(summary.lowest), highest: text(summary.highest),
                locale: locale)
            return isAfterChange ? Formatting.currentBattery(range, locale: locale) : range
        }
    }

    /// A record that has the value.
    private struct Value {
        var point: Point
        let isInChart, isCurrent: Bool
    }

    /// Newest first, as in the tables. They have every record.
    let battery: [HistorySeries.Row]
    let storage: [StorageMeasurement]
    let health, cycles, bytesWritten: Series
    let hasBatteryChanged: Bool
    let batteryChangedAt: [Date]
    /// The time axes, of at least an hour. Nil if there is nothing to show in a chart.
    let batteryTimes, storageTimes: ClosedRange<Date>?

    /// Takes the records in the order of recording.
    init(battery: [BatteryRecord], storage: [StorageMeasurement], now: Date) {
        let history = HistorySeries(battery, now: now)
        func series(_ value: (HistorySeries.Row) -> (Double, isEstimated: Bool)?) -> Series {
            Self.series(history.rows.compactMap { row in
                value(row).map {
                    Value(
                        point: Point(
                            id: row.id, at: row.record.measurement.measuredAt, value: $0.0, isEstimated: $0.isEstimated,
                            line: row.battery),
                        isInChart: row.isInChart, isCurrent: row.isOfCurrentBattery)
                }
            })
        }
        health = series { row in row.health.map { ($0.percent, $0.isEstimated) } }
        cycles = series { row in row.record.measurement.cycleCount.map { (Double($0), false) } }
        hasBatteryChanged = history.rows.contains(where: \.startsBattery)
        batteryChangedAt = history.batteryChangedAt
        batteryTimes = Self.axis(history.rows.filter(\.isInChart).map(\.record.measurement.measuredAt))
        self.battery = history.rows.reversed()

        let inChart = ChartSeries.inOrder(storage.map(\.measuredAt), now: now)
        let positions = Set(inChart)
        bytesWritten = Self.series(storage.enumerated().map { position, row in
            Value(
                point: Point(id: row.seq, at: row.measuredAt, value: Double(row.reading.bytesWritten)),
                isInChart: positions.contains(position), isCurrent: true)
        })
        storageTimes = Self.axis(inChart.map { storage[$0].measuredAt })
        self.storage = storage.reversed()
    }

    private static func series(_ values: [Value]) -> Series {
        let current = values.filter(\.isCurrent).map(\.point)
        var points = values.filter(\.isInChart).map(\.point)
        let sizes = Dictionary(points.map { ($0.line, 1) }, uniquingKeysWith: +)
        for i in points.indices {
            let line = points[i].line
            points[i].isMarked = !points[i].isEstimated && (line == nil || sizes[line, default: 0] <= 60)
        }
        let leavesOutRecords = !values.allSatisfy(\.isInChart)
        guard let latest = current.last, let lowest = current.map(\.value).min(),
              let highest = current.map(\.value).max()
        else {
            // All there is belongs to an earlier battery. A single value would pass for the current one's.
            return Series(
                state: values.isEmpty ? .empty : .chart(points), summary: nil, leavesOutRecords: leavesOutRecords)
        }
        return Series(
            state: values.count > 1 ? .chart(points) : .single(latest),
            summary: Summary(
                latest: latest.value, lowest: lowest, highest: highest, isEstimated: latest.isEstimated),
            leavesOutRecords: leavesOutRecords)
    }

    /// From the first to the last time, and at least an hour, or the labels would all be the same.
    private static func axis(_ times: [Date]) -> ClosedRange<Date>? {
        guard let first = times.first, let last = times.last else { return nil }
        let margin = max(0, (3_600 - last.timeIntervalSince(first)) / 2)
        return first.addingTimeInterval(-margin)...last.addingTimeInterval(margin)
    }

    /// Of the current battery. Not from `cycles`, whose `Double` can be too large for an `Int`.
    var latestCycleCount: Int? {
        battery.lazy.filter(\.isOfCurrentBattery).compactMap(\.record.measurement.cycleCount).first
    }

    /// A Mac whose battery is not found any more still has its records.
    func showsBattery(hasBattery: Bool?) -> Bool { hasBattery != false || !battery.isEmpty }

    /// Empty for a device of which nothing was recorded.
    static func read(_ store: HistoryStore, _ source: HistorySource, now: Date) throws -> HistoryContent {
        let id: UUID? = switch source {
        case .device(let identity): try identity.flatMap(store.deviceID)
        case .record(let id): id
        }
        guard let id else {
            return HistoryContent(battery: [], storage: [], now: now)
        }
        return HistoryContent(
            battery: try store.batteryHistory(deviceID: id), storage: try store.storageHistory(deviceID: id), now: now)
    }
}
