import Foundation
import GRDB
@testable import History
@testable import Measurement
import os

/// A reader that returns what the test sets, counts its calls and notices the main thread.
final class FakeReader<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var reads = 0
        var usedMainThread = false
        var gate: Gate?
        var condition: BatteryCondition? = .normal   // only for the OS health reader
        var isMissing = false                        // only for the battery reader
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ value: Value?) { state = OSAllocatedUnfairLock(initialState: State(value: value)) }

    var value: Value? {
        get { state.withLock { $0.value } }
        set { state.withLock { $0.value = newValue } }
    }

    /// What an OS health reader reports besides the percentage.
    var condition: BatteryCondition? {
        get { state.withLock { $0.condition } }
        set { state.withLock { $0.condition = newValue } }
    }

    /// Whether a battery reader without a value reports that there is no battery.
    var isMissing: Bool {
        get { state.withLock { $0.isMissing } }
        set { state.withLock { $0.isMissing = newValue } }
    }

    /// Holds up `read()` of the OS health reader.
    var gate: Gate? {
        get { state.withLock { $0.gate } }
        set { state.withLock { $0.gate = newValue } }
    }

    var reads: Int { state.withLock { $0.reads } }
    var usedMainThread: Bool { state.withLock { $0.usedMainThread } }

    func read() -> Value? {
        state.withLock {
            $0.reads += 1
            if pthread_main_np() != 0 { $0.usedMainThread = true }
            return $0.value
        }
    }
}

extension FakeReader: MacBatteryReading where Value == BatteryReading {
    /// Without a value, the read fails unless the battery is missing.
    func read() -> MacBatteryResult {
        let reading: BatteryReading? = read()
        return reading.map(MacBatteryResult.reading) ?? (isMissing ? .noBattery : .failed)
    }
}
extension FakeReader: StorageReadingSource where Value == StorageReading {}
extension FakeReader: OSHealthReading where Value == Int {
    /// Like the real reader, returns nil when it is cancelled.
    func readHealth() async -> OSHealthValues {
        let percent = read()
        let condition = self.condition
        await gate?.pass()
        guard !Task.isCancelled, percent != nil || condition != nil else { return OSHealthValues() }
        return OSHealthValues(percent: percent, condition: condition, raw: .text("read \(reads)"))
    }
}

/// Holds up whoever passes it until the test opens it or, unless told otherwise, the task is
/// cancelled.
final class Gate: Sendable {
    private let entries: AsyncStream<Void>
    private let entry: AsyncStream<Void>.Continuation
    private let inside = OSAllocatedUnfairLock<[AsyncStream<Void>.Continuation]>(initialState: [])

    private let opensOnCancellation: Bool

    init(opensOnCancellation: Bool = true) {
        (entries, entry) = AsyncStream.makeStream()
        self.opensOnCancellation = opensOnCancellation
    }

    func pass() async {
        let (opened, continuation) = AsyncStream<Void>.makeStream()
        inside.withLock { $0.append(continuation) }
        entry.yield()
        // A new task does not inherit the cancellation.
        if opensOnCancellation { for await _ in opened {} } else { await Task { for await _ in opened {} }.value }
    }

    /// Returns once somebody waits at the gate. Each arrival counts once.
    func arrival() async {
        for await _ in entries { return }
    }

    /// Lets everybody through who is waiting now.
    func open() {
        inside.withLock {
            $0.forEach { $0.finish() }
            $0 = []
        }
    }
}

/// Replaces the waiting of `run()`. Each wait lasts until the test ends it or it is cancelled.
final class FakeWait: Sendable {
    private let gate = Gate()
    private let durations = OSAllocatedUnfairLock<[Duration]>(initialState: [])
    private let cancellations = OSAllocatedUnfairLock(initialState: 0)

    var count: Int { durations.withLock { $0.count } }

    /// How many waits were cancelled instead of ended by the test.
    var cancelled: Int { cancellations.withLock { $0 } }

    func wait(_ duration: Duration) async {
        durations.withLock { $0.append(duration) }
        await gate.pass()
        if Task.isCancelled { cancellations.withLock { $0 += 1 } }
    }

    /// The length of the next wait, once it has begun.
    func next() async -> Duration? {
        await gate.arrival()
        return durations.withLock { $0.last }
    }

    func end() { gate.open() }
}

extension HistoryStore {
    /// Makes one kind of write fail while everything else works, until `repairWrites`.
    func breakWrites(_ operation: String = "INSERT", on table: String) throws {
        try database.write {
            try $0.execute(sql: """
                CREATE TRIGGER broken_\(table) BEFORE \(operation) ON \(table)
                BEGIN SELECT RAISE(ABORT, 'broken'); END
                """)
        }
    }

    func repairWrites(on table: String) throws {
        try database.write { try $0.execute(sql: "DROP TRIGGER broken_\(table)") }
    }
}
