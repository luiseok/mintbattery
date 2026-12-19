import Foundation
import Testing
@testable import Monitoring

struct ChartSeriesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Samples at the given seconds after `start`, valued by `value`.
    private func series(_ seconds: [TimeInterval], value: (Int) -> Double = { Double($0) }) -> [(Date, Double)] {
        seconds.enumerated().map { (start.addingTimeInterval($0.element), value($0.offset)) }
    }

    /// One sample every `step` seconds over `[from, to]`.
    private func run(from: TimeInterval, to: TimeInterval, step: TimeInterval = 10) -> [TimeInterval] {
        Array(stride(from: from, through: to, by: step))
    }

    private func seconds(_ point: ChartPoint) -> TimeInterval { point.at.timeIntervalSince(start) }

    @Test func emptySeries() {
        #expect(ChartSeries.points([]).isEmpty)
        #expect(ChartSeries.points([], maxPoints: 0).isEmpty)
    }

    @Test func shortSeriesIsUntouched() {
        let input = series(run(from: 0, to: 90, step: 10)) { Double($0) * 1.5 }
        let points = ChartSeries.points(input)
        #expect(points.count == 10)
        for (point, sample) in zip(points, input) {
            #expect(point.at == sample.0)
            #expect(point.mean == sample.1 && point.min == sample.1 && point.max == sample.1)
            #expect(point.segment == 0)
        }
        // Exactly as many samples as points are allowed is still untouched.
        #expect(ChartSeries.points(input, maxPoints: 10).count == 10)
        #expect(ChartSeries.points(input, maxPoints: 9).count == 9)
    }

    @Test func breaksLineAfterGap() {
        let points = ChartSeries.points(series([0, 60, 120, 120 + 8 * 3_600]))
        #expect(points.map(\.segment) == [0, 0, 0, 1])

        // A distance of exactly the gap does not break the line; a hair more does.
        #expect(ChartSeries.points(series([0, 180])).map(\.segment) == [0, 0])
        #expect(ChartSeries.points(series([0, 180.5])).map(\.segment) == [0, 1])
        #expect(ChartSeries.points(series([0, 60]), gap: 30).map(\.segment) == [0, 1])
    }

    @Test func capsPointCount() {
        // 30 days at one sample a minute.
        let input = series(run(from: 0, to: 43_199 * 60, step: 60)) { sin(Double($0) / 500) * 100 }
        #expect(input.count == 43_200)
        let clock = ContinuousClock()
        var points: [ChartPoint] = []
        let elapsed = clock.measure { points = ChartSeries.points(input, gap: 180, maxPoints: 500) }

        #expect(!points.isEmpty && points.count <= 500)
        #expect(points.map(\.min).min() == input.map(\.1).min())
        #expect(points.map(\.max).max() == input.map(\.1).max())
        #expect(points.allSatisfy { $0.min <= $0.mean && $0.mean <= $0.max })
        #expect(zip(points, points.dropFirst()).allSatisfy { $0.at < $1.at })
        #expect(elapsed < .milliseconds(500))
    }

    @Test func meanOfABucketIsTheMeanOfItsSamples() {
        // One segment of 10 samples reduced to 2 buckets: 0...4 and 5...9.
        let points = ChartSeries.points(series(run(from: 0, to: 90, step: 10)), maxPoints: 2)
        #expect(points.count == 2)
        #expect(points.map(\.mean) == [2, 7])
        #expect(points.map(\.min) == [0, 5])
        #expect(points.map(\.max) == [4, 9])
        #expect(points.map(seconds) == [20, 70])
    }

    @Test func neverMergesAcrossSegments() {
        // Three bursts with hours between them.
        let bursts: [ClosedRange<TimeInterval>] = [0...1_000, 10_000...11_000, 20_000...21_000]
        let times = bursts.flatMap { run(from: $0.lowerBound, to: $0.upperBound) }
        let points = ChartSeries.points(series(times), maxPoints: 50)

        #expect(points.count <= 50)
        #expect(Set(points.map(\.segment)) == [0, 1, 2])
        #expect(points.map(\.segment) == points.map(\.segment).sorted())
        for point in points {
            #expect(bursts[point.segment].contains(seconds(point)))
        }
        for (a, b) in zip(points, points.dropFirst()) { #expect(a.at < b.at) }
    }

    @Test func pointsFollowDuration() {
        // A lasts three times as long as B.
        let times = run(from: 0, to: 3_000) + run(from: 10_000, to: 11_000)
        let points = ChartSeries.points(series(times), maxPoints: 40)
        let a = points.filter { $0.segment == 0 }.count
        let b = points.filter { $0.segment == 1 }.count
        #expect(a + b == 40)
        #expect(a > 2 * b && b >= 1)
    }

    @Test func everySegmentKeepsAPoint() {
        // A long run next to two short ones: the short ones must not vanish.
        let times = run(from: 0, to: 100_000, step: 60) + [200_000, 300_000, 300_030]
        let points = ChartSeries.points(series(times), maxPoints: 20)
        #expect(points.count <= 20)
        #expect(Set(points.map(\.segment)) == [0, 1, 2])
        #expect(points.last?.max == Double(times.count - 1))
    }

    @Test func manyIsolatedSamplesDoNotFlattenALongRun() {
        // A Mac that wakes up briefly every 20 minutes, and 10 hours of use.
        let wakes = (0..<600).map { Double($0) * 1_200 }
        let times = wakes + run(from: 1_000_000, to: 1_036_000, step: 60)
        let points = ChartSeries.points(series(times), maxPoints: 500)
        #expect(points.filter { $0.segment < 600 }.count == 600)
        #expect(points.filter { $0.segment == 600 }.count > 200)
        #expect(points.count <= 601 + 250)
    }

    @Test func everySegmentKeepsAPointBeyondTheLimit() {
        let times = (0..<10).map { Double($0) * 1_000 }
        let points = ChartSeries.points(series(times), maxPoints: 3)
        #expect(points.map(\.segment) == Array(0..<10))
        #expect(points.map(\.mean) == (0..<10).map(Double.init))

        // The same when every segment holds several samples.
        let pairs = (0..<10).flatMap { [Double($0) * 1_000, Double($0) * 1_000 + 10] }
        let merged = ChartSeries.points(series(pairs), maxPoints: 3)
        #expect(Set(merged.map(\.segment)) == Set(0..<10))
        #expect(merged.count <= 10 + 3 / 2)
        #expect(merged.map(\.min).min() == 0 && merged.map(\.max).max() == 19)
    }

    @Test func degenerateInputDoesNotCrash() {
        let dense = series(run(from: 0, to: 990))
        for limit in [1, 0, -5, Int.min, Int.max] {
            let points = ChartSeries.points(dense, maxPoints: limit)
            #expect(points.count == (limit == Int.max ? 100 : 1))
            #expect(points.map(\.min).min() == 0 && points.map(\.max).max() == 99)
        }

        // One sample, duplicate times, and a segment without duration.
        let single = ChartSeries.points(series([5]), maxPoints: 0)
        #expect(single.count == 1 && single[0].mean == 0 && single[0].at == start.addingTimeInterval(5))
        let same = ChartSeries.points(series([5, 5, 5, 5, 5]), maxPoints: 2)
        #expect(same.count == 1)
        #expect(same[0].mean == 2 && same[0].min == 0 && same[0].max == 4 && same[0].at == start.addingTimeInterval(5))
        let mixed = ChartSeries.points(series([0, 0, 0, 10_000, 10_000, 10_000]), maxPoints: 3)
        #expect(mixed.map(\.segment) == [0, 1] && mixed.map(\.mean) == [1, 4])

        // A gap that is never exceeded, or always.
        #expect(ChartSeries.points(dense, gap: .infinity, maxPoints: 5).count == 5)
        #expect(ChartSeries.points(dense, gap: -1, maxPoints: 5).count == 100)
    }
}
