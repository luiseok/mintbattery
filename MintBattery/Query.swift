import Foundation
import Observation

/// Reads something from the history for a view, off the main actor. The result of the newest
/// read wins, whichever finishes last. Until it is there, the result before it stays.
@MainActor @Observable final class Query<Value: Equatable & Sendable> {
    enum State: Equatable { case loading, failed, loaded(Value) }

    /// Views are not updated for an equal state: `Observable` compares what is `Equatable`.
    private(set) var state = State.loading
    /// Counts the retries. It belongs into the ID of the task that calls `run`.
    private(set) var attempt = 0
    private var newestRead = 0
    private var progressEnds = ContinuousClock.now

    /// Long enough to be noticed.
    static var shortestProgress: Duration { .milliseconds(500) }

    /// Shows progress until the next read has ended: a second failure would otherwise look as if
    /// the button did nothing.
    func retry() {
        state = .loading
        progressEnds = .now + Self.shortestProgress
        attempt += 1
    }

    /// Returns whether `state` has the result. It has not if a newer read was started meanwhile.
    @discardableResult func run(_ read: @escaping @Sendable () throws -> Value) async -> Bool {
        newestRead += 1
        let number = newestRead
        let value = try? await offMainActor(read)
        try? await Task.sleep(until: progressEnds, clock: .continuous)
        guard number == newestRead else { return false }
        state = value.map(State.loaded) ?? .failed
        return true
    }
}

@concurrent nonisolated func offMainActor<T: Sendable>(_ body: @Sendable () throws -> T) async rethrows -> T {
    try body()
}
