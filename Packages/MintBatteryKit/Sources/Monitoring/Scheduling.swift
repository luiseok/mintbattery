import Foundation

/// The waits of a monitor between two ticks. Also ends early.
@MainActor final class Pause {
    /// Tests replace this to control the waits. The tolerance lets the system combine wake-ups.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, tolerance: $0 / 10) }
    /// More than one only while calls of `run()` overlap.
    private var waits: Set<Task<Void, Never>> = []

    func callAsFunction(_ duration: Duration) async {
        let task = Task { [wait] in _ = try? await wait(duration) }
        waits.insert(task)
        await task.finish()
        waits.remove(task)
    }

    func end() { waits.forEach { $0.cancel() } }
}

extension Task where Success == Void, Failure == Never {
    /// Waits for the task, and passes on a cancellation of the caller.
    func finish() async {
        await withTaskCancellationHandler { await value } onCancel: { cancel() }
    }
}

/// For calls that wait for a disk or a device. Not on the threads of Swift concurrency: there are only
/// as many as the Mac has cores, and while all of them wait, nothing else goes on.
func offMainActor<T: Sendable, E: Error>(_ body: @escaping @Sendable () throws(E) -> T) async throws(E) -> T {
    let result: Result<T, E> = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Result(catching: body)) }
    }
    return try result.get()
}

/// When something is due again.
struct Schedule {
    private var last: (time: Date, interval: TimeInterval)?
    private var failures = 0

    /// Counts in both directions, so that a corrected clock cannot stop anything for long. Half
    /// a second less is enough: a slight correction must not put a sample off to the next tick.
    /// `limit` shortens a longer interval.
    func isDue(at now: Date, atMost limit: TimeInterval = .infinity) -> Bool {
        guard let last else { return true }
        return abs(now.timeIntervalSince(last.time)) >= min(last.interval, limit) - 0.5
    }

    mutating func succeeded(at now: Date, next interval: TimeInterval) {
        last = (now, interval)
        failures = 0
    }

    /// Tries again after 1, 2, 4, 8, ... minutes, at most an hour. Another failure before that time
    /// changes nothing.
    mutating func failed(at now: Date) {
        guard failures == 0 || isDue(at: now) else { return }
        last = (now, min(60 * pow(2, Double(failures)), 3_600))
        failures += 1
    }
}

/// Counts for each kind of save how many times in a row it failed. Kinds are counted apart,
/// because one that works every few seconds would hide one that fails every hour.
struct SavingFailures: Equatable {
    enum Kind { case battery, sample, storage, pruning }

    private var counts: [Kind: Int] = [:]

    var areLasting: Bool { counts.values.contains { $0 >= 3 } }

    mutating func add(_ kind: Kind, failed: Bool) { counts[kind] = failed ? counts[kind, default: 0] + 1 : 0 }
}
