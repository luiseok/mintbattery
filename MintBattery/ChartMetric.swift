import Charts
import Foundation

/// What there is to show of one value. A chart needs at least two records.
enum ChartState<Point> {
    case empty, single(Point), chart([Point])

    /// Takes only the records that have the value, oldest first.
    init(_ points: [Point]) {
        switch points.count {
        case 0: self = .empty
        case 1: self = .single(points[0])
        default: self = .chart(points)
        }
    }
}

extension ChartState: Sendable where Point: Sendable {}
extension ChartState: Equatable where Point: Equatable {}

/// A value that has a chart. Plotted in the unit in which it is stored.
enum ChartMetric {
    case health, cycles, bytesWritten   // history
    case voltage, current, charge       // analysis

    var title: String {
        switch self {
        case .health: String(localized: "성능 최대치")
        case .cycles: String(localized: "사이클 수")
        case .bytesWritten: String(localized: "SSD 누적 쓰기량")
        case .voltage: String(localized: "전압")
        case .current: String(localized: "전류")
        case .charge: String(localized: "충전량")
        }
    }

    func text(_ value: Double, isEstimated: Bool = false, locale: Locale = .current) -> String {
        switch self {
        case .health: Formatting.health(value, isEstimated: isEstimated, locale: locale)
        case .cycles: Formatting.times(Int(Self.whole(value)), locale: locale)
        case .bytesWritten: Formatting.bytes(Self.whole(value), locale: locale)
        case .voltage: Formatting.voltage(value, locale: locale)
        case .current: Formatting.current(value, locale: locale)
        case .charge: Formatting.percent(value, locale: locale)
        }
    }

    /// Devices can report any number, and an axis goes beyond it. `Int64(value)` would trap.
    private static func whole(_ value: Double) -> Int64 { Int64(max(-9e18, min(9e18, value))) }

    /// There are no parts of a cycle to label.
    var valueMarks: AxisMarkValues {
        self == .cycles ? .automatic(minimumStride: 1, desiredCount: 4) : .automatic(desiredCount: 4)
    }

    /// The range of the value axis. Never so narrow that the smallest change the text can show
    /// looks like a cliff, or that two labels are the same.
    func domain(lowest: Double, highest: Double) -> ClosedRange<Double> {
        switch self {
        case .health:
            max(0, min(80, ((lowest - 1) / 10).rounded(.down) * 10))...max(100, (highest / 10).rounded(.up) * 10)
        case .charge: 0...100
        case .cycles: Self.range(lowest, highest, atLeast: 5)
        case .bytesWritten: Self.range(lowest, highest, atLeast: highest < 1e12 ? 5e9 : 5e11)
        case .voltage: Self.range(lowest, highest, atLeast: 100)
        case .current: Self.range(min(0, lowest), max(0, highest), atLeast: 100)
        }
    }

    /// With a margin of 5% or more. Where zero cuts it off, the range moves up and stays as wide.
    private static func range(_ lowest: Double, _ highest: Double, atLeast width: Double) -> ClosedRange<Double> {
        let margin = max((highest - lowest) * 0.05, (width - (highest - lowest)) / 2)
        let start = lowest < 0 ? lowest - margin : max(0, lowest - margin)
        return start...(start + (highest - lowest) + 2 * margin)
    }
}
