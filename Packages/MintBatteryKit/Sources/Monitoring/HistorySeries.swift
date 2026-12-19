import Foundation
import History

extension BatteryMeasurement {
    /// The health to show for this record: the OS value, or the estimate if there is none.
    public var health: (percent: Double, isEstimated: Bool)? {
        if let osHealthPercent { return (Double(osHealthPercent), false) }
        return estimatedHealthPercent.map { ($0, true) }
    }
}

/// What the charts show of the records of a battery. Values that could not be read are left out.
public struct HistorySeries: Sendable {
    public struct HealthPoint: Equatable, Sendable {
        public let at: Date
        public let percent: Double
        public let isEstimated: Bool
        /// Points of one group are joined by a line. It ends at an estimate and at another
        /// battery. Nil for an estimate, which is never joined to anything.
        public let lineGroup: Int?
    }

    public let health: [HealthPoint]
    public let cycles: [(Date, Int)]
    /// When a record first named another battery than the last one that named any.
    public let batteryChangedAt: [Date]

    /// Takes the records oldest first.
    public init(_ rows: [BatteryMeasurement]) {
        var health: [HealthPoint] = []
        var changes: [Date] = []
        var serial: String?
        var group = 0
        var isGroupUsed = false

        func endLine() {
            if isGroupUsed { group += 1 }
            isGroupUsed = false
        }

        for row in rows {
            if let new = row.batterySerial {
                if let serial, serial != new {
                    changes.append(row.measuredAt)
                    endLine()
                }
                serial = new
            }
            guard let value = row.health else { continue }
            if value.isEstimated { endLine() } else { isGroupUsed = true }
            health.append(HealthPoint(
                at: row.measuredAt, percent: value.percent, isEstimated: value.isEstimated,
                lineGroup: value.isEstimated ? nil : group))
        }
        self.health = health
        cycles = rows.compactMap { row in row.cycleCount.map { (row.measuredAt, $0) } }
        batteryChangedAt = changes
    }
}
