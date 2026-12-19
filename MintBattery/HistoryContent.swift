import Foundation
import History
import Measurement
import Monitoring

/// What the history tab shows of a device.
struct HistoryContent: Sendable {
    struct Point: Equatable, Sendable {
        let at: Date
        let value: Double
        /// Points with the same number are joined by a line. Nil for an estimate.
        let line: Int?
        /// Whether the line has no other point, so that it would be invisible.
        var isAlone = false

        var isEstimated: Bool { line == nil }
    }

    /// Newest first, as in the tables.
    let battery: [BatteryMeasurement]
    let storage: [StorageMeasurement]
    let health, cycles, bytesWritten: ChartState<Point>
    let batteryChangedAt: [Date]

    /// Takes the records oldest first.
    init(battery: [BatteryMeasurement], storage: [StorageMeasurement]) {
        let series = HistorySeries(battery)
        /// Which battery was in use: 0 for the first one, 1 for the one after it, ...
        func batteryNumber(at date: Date) -> Int { series.batteryChangedAt.count { $0 <= date } }
        self.battery = battery.reversed()
        self.storage = storage.reversed()
        health = Self.state(series.health.map { Point(at: $0.at, value: $0.percent, line: $0.lineGroup) })
        cycles = Self.state(series.cycles.map { Point(at: $0.0, value: Double($0.1), line: batteryNumber(at: $0.0)) })
        bytesWritten = Self.state(storage.map {
            Point(at: $0.measuredAt, value: Double($0.reading.bytesWritten), line: 0)
        })
        batteryChangedAt = series.batteryChangedAt
    }

    private static func state(_ points: [Point]) -> ChartState<Point> {
        let sizes = Dictionary(points.map { ($0.line, 1) }, uniquingKeysWith: +)
        return ChartState(points.map { point in
            var point = point
            point.isAlone = !point.isEstimated && sizes[point.line] == 1
            return point
        })
    }

    /// Empty for a device of which nothing was recorded.
    static func read(_ store: HistoryStore, _ device: DeviceIdentity) throws -> HistoryContent {
        guard let id = try store.deviceID(of: device) else { return HistoryContent(battery: [], storage: []) }
        return HistoryContent(
            battery: try store.batteryHistory(deviceID: id), storage: try store.storageHistory(deviceID: id))
    }
}
