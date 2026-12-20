import Foundation
import Observation
import os
import Testing
@testable import MintBattery

private struct Unreadable: Error {}

/// A read that lasts until the test ends it.
private struct HeldRead: Sendable {
    let started = AsyncStream<Void>.makeStream()
    let finish = DispatchSemaphore(value: 0)

    func callAsFunction(_ result: Result<Int, any Error>) throws -> Int {
        started.continuation.yield()
        finish.wait()
        return try result.get()
    }

    func start() async { for await _ in started.stream { return } }
}

extension Query {
    fileprivate var value: Value? { if case .loaded(let value) = state { value } else { nil } }
    fileprivate var isLoading: Bool { if case .loading = state { true } else { false } }
    fileprivate var hasFailed: Bool { if case .failed = state { true } else { false } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct QueryTests {
    private let query = Query<Int>()

    @Test func readsOffTheMainThread() async {
        #expect(query.isLoading)
        let usedMainThread = OSAllocatedUnfairLock(initialState: true)
        await query.run {
            usedMainThread.withLock { $0 = pthread_main_np() != 0 }
            return 1
        }
        #expect(query.value == 1)
        #expect(!usedMainThread.withLock { $0 })
    }

    @Test func failureIsNotAnEmptyResult() async {
        await query.run { throw Unreadable() }
        #expect(query.hasFailed)
        await query.run { 1 }
        #expect(query.value == 1)
        await query.run { throw Unreadable() }
        #expect(query.hasFailed)
    }

    @Test(arguments: [Result<Int, any Error>.success(30), .failure(Unreadable())])
    func lateReadIsIgnored(result: Result<Int, any Error>) async {
        let slow = HeldRead()
        let first = Task { await query.run { try slow(result) } }
        await slow.start()
        #expect(await query.run { 24 })
        #expect(query.value == 24)
        slow.finish.signal()
        #expect(await !first.value)
        #expect(query.value == 24)
    }

    @Test func resultStaysWhileReadingAgain() async {
        await query.run { 1 }
        let slow = HeldRead()
        let second = Task { await query.run { try slow(.success(2)) } }
        await slow.start()
        #expect(query.value == 1)
        slow.finish.signal()
        await second.value
        #expect(query.value == 2)
    }

    /// Every record makes the views read again, and most change nothing that they show.
    @Test func unchangedResultIsNotPublished() async {
        func publishes(_ read: @escaping @Sendable () throws -> Int) async -> Bool {
            let published = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { _ = query.state } onChange: { published.withLock { $0 = true } }
            await query.run(read)
            return published.withLock { $0 }
        }
        #expect(await publishes { 1 })
        #expect(await !publishes { 1 })
        #expect(await publishes { 2 })
        #expect(await publishes { throw Unreadable() })
        #expect(await !publishes { throw Unreadable() })
        #expect(await publishes { 2 })
    }

    /// A second failure would otherwise look as if the button did nothing.
    @Test func retryShowsProgress() async {
        await query.run { throw Unreadable() }
        let pressed = ContinuousClock.now
        query.retry()
        #expect(query.isLoading && query.attempt == 1)
        await query.run { throw Unreadable() }
        #expect(query.hasFailed)
        #expect(ContinuousClock.now - pressed >= Query<Int>.shortestProgress)

        let later = ContinuousClock.now
        await query.run { 1 }
        #expect(query.value == 1)
        #expect(ContinuousClock.now - later < Query<Int>.shortestProgress)
    }
}
