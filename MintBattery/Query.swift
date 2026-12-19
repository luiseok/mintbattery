import Foundation
import Observation

/// Reads something from the history for a view, off the main actor. The result of the newest
/// read wins, whichever finishes last. Until it is there, the result before it stays.
@MainActor @Observable final class Query<Value: Equatable & Sendable> {
    enum State: Equatable { case loading, failed, loaded(Value) }

    /// Views are not updated for an equal state: `Observable` compares what is `Equatable`.
    private(set) var state = State.loading
    private var newestRead = 0

    func run(_ read: @escaping @Sendable () throws -> Value) async {
        newestRead += 1
        let number = newestRead
        let value = try? await Self.offMainActor(read)
        guard number == newestRead else { return }
        state = value.map(State.loaded) ?? .failed
    }

    @concurrent private nonisolated static func offMainActor(
        _ read: @Sendable () throws -> Value
    ) async throws -> Value {
        try read()
    }
}
