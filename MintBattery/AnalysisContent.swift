import Foundation
import History
import Measurement
import Monitoring

enum AnalysisPeriod: CaseIterable {
    case day, week, month

    var duration: TimeInterval {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        }
    }
}

/// What the analysis tab shows of the samples of one period.
struct AnalysisContent: Equatable, Sendable {
    struct Series: Equatable, Sendable {
        let state: ChartState<ChartPoint>
        /// The last sample itself; the last point can be the mean of several.
        let latest: Double?
        /// The segments that have one point only, so that their line would be invisible.
        let loneSegments: Set<Int>

        init(_ samples: [(Date, Double)]) {
            let points = ChartSeries.points(samples)
            state = ChartState(points)
            latest = samples.last?.1
            let sizes = Dictionary(points.map { ($0.segment, 1) }, uniquingKeysWith: +)
            loneSegments = Set(sizes.filter { $0.value == 1 }.keys)
        }
    }

    let period: AnalysisPeriod
    let start, end: Date
    let voltage, current, charge: Series

    init(_ samples: [BatterySample], period: AnalysisPeriod, now: Date) {
        func series(_ value: KeyPath<BatterySample, Int?>) -> Series {
            Series(samples.compactMap { sample in sample[keyPath: value].map { (sample.at, Double($0)) } })
        }
        self.period = period
        start = now.addingTimeInterval(-period.duration)
        end = now
        voltage = series(\.voltageMV)
        current = series(\.amperageMA)
        charge = series(\.chargePercent)
    }

    /// Empty for a device of which nothing was recorded.
    static func read(
        _ store: HistoryStore, _ device: DeviceIdentity, period: AnalysisPeriod, now: Date
    ) throws -> AnalysisContent {
        let samples = try store.deviceID(of: device).map {
            try store.samples(deviceID: $0, from: now.addingTimeInterval(-period.duration), through: now)
        }
        return AnalysisContent(samples ?? [], period: period, now: now)
    }
}
