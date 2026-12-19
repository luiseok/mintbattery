import Foundation

/// One point of a chart line: the mean of the samples it stands for, and their range.
public struct ChartPoint: Equatable, Sendable {
    public let at: Date
    public let mean, min, max: Double
    /// Points of one segment are joined by a line; a new segment starts after a gap.
    public let segment: Int
}

public enum ChartSeries {
    /// The positions of the records that a chart can show, given the times of all in the order
    /// of recording. A clock can be wrong for a while, ahead or behind. So this leaves out the
    /// records later than `now`, and of the rest as few as possible for the times never to go
    /// backwards. If there is a choice, the records made later stay.
    public static func inOrder(_ times: [Date], now: Date) -> [Int] {
        // For each length, the run of that length that ends earliest: the position of its last record.
        var ends: [Int] = []
        var previous = [Int?](repeating: nil, count: times.count)
        for i in times.indices where times[i] <= now {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if times[ends[middle]] <= times[i] { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[i] = ends[low - 1] }
            if low < ends.count { ends[low] = i } else { ends.append(i) }
        }
        guard let last = ends.last else { return [] }
        return sequence(first: last) { previous[$0] }.reversed()
    }

    /// Reduces samples in time order to at most `maxPoints` points, never merging samples
    /// across a gap. Fewer samples than that stay as they are.
    ///
    /// Each segment gets one point, and more in proportion to its duration. At least half of
    /// `maxPoints` is shared out by duration, so that many isolated samples, as from a Mac
    /// waking up briefly at night, cannot flatten the long segments. Only then does the count
    /// exceed `maxPoints`. A segment is cut into buckets of equal duration, and each non-empty
    /// bucket gives one point at the mean time of its samples.
    public static func points(_ samples: [(Date, Double)], gap: TimeInterval = 180, maxPoints: Int = 500) -> [ChartPoint] {
        let segments = split(samples, gap: gap)
        if samples.count <= maxPoints {
            return segments.enumerated().flatMap { number, range in
                samples[range].map { ChartPoint(at: $0.0, mean: $0.1, min: $0.1, max: $0.1, segment: number) }
            }
        }
        let allotment = allot(maxPoints, to: segments.map { duration(of: samples[$0]) })
        return zip(segments, allotment).enumerated().flatMap { number, item in
            bucketed(samples[item.0], into: item.1, segment: number)
        }
    }

    /// The index ranges of the runs of samples that are close enough to be joined.
    private static func split(_ samples: [(Date, Double)], gap: TimeInterval) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var from = 0
        for i in samples.indices.dropFirst() where samples[i].0.timeIntervalSince(samples[i - 1].0) > gap {
            ranges.append(from..<i)
            from = i
        }
        if from < samples.count { ranges.append(from..<samples.count) }
        return ranges
    }

    private static func duration(of run: ArraySlice<(Date, Double)>) -> TimeInterval {
        guard let first = run.first, let last = run.last else { return 0 }
        return Swift.max(0, last.0.timeIntervalSince(first.0))
    }

    /// Every segment gets one point; the points left over, or half of the total if that is
    /// more, are shared out by duration, the largest remainders first.
    private static func allot(_ total: Int, to durations: [TimeInterval]) -> [Int] {
        var counts = [Int](repeating: 1, count: durations.count)
        let sum = durations.reduce(0, +)
        let spare = Swift.max(total / 2, total > durations.count ? total - durations.count : 0)
        guard spare > 0, sum > 0 else { return counts }
        let shares = durations.map { Double(spare) * $0 / sum }
        for i in counts.indices { counts[i] += Int(shares[i]) }
        let order = shares.indices.sorted { shares[$0] - shares[$0].rounded(.down) > shares[$1] - shares[$1].rounded(.down) }
        for i in order.prefix(spare + counts.count - counts.reduce(0, +)) { counts[i] += 1 }
        return counts
    }

    private static func bucketed(_ run: ArraySlice<(Date, Double)>, into count: Int, segment: Int) -> [ChartPoint] {
        guard let origin = run.first?.0 else { return [] }
        let span = duration(of: run)
        // More buckets than samples would only be empty.
        let buckets = Swift.min(count, run.count)
        var sums = [(time: Double, value: Double, min: Double, max: Double, n: Int)](
            repeating: (0, 0, .infinity, -.infinity, 0), count: buckets)
        for (date, value) in run {
            let offset = date.timeIntervalSince(origin)
            let i = span > 0 ? Swift.min(buckets - 1, Swift.max(0, Int(offset / span * Double(buckets)))) : 0
            sums[i].time += offset
            sums[i].value += value
            sums[i].min = Swift.min(sums[i].min, value)
            sums[i].max = Swift.max(sums[i].max, value)
            sums[i].n += 1
        }
        return sums.filter { $0.n > 0 }.map {
            ChartPoint(
                at: origin.addingTimeInterval($0.time / Double($0.n)), mean: $0.value / Double($0.n),
                min: $0.min, max: $0.max, segment: segment)
        }
    }
}
