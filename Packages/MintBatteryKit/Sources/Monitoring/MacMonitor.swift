import Foundation
import History
import Measurement
import Observation

/// The health to show for a battery, and when it was read.
public struct HealthValue: Equatable, Sendable {
    public enum Origin: Sendable { case os, estimated }
    public let percent: Double
    public let origin: Origin
    public let checkedAt: Date
}

/// Decides when this Mac is measured, and records the results. Readers and the store block,
/// so they are only called off the main actor; everything else here happens on it.
@MainActor @Observable public final class MacMonitor {
    public private(set) var identity: DeviceIdentity
    /// Nil on a Mac without a battery, or while the battery cannot be read.
    public private(set) var battery: BatteryReading?
    public private(set) var health: HealthValue?
    public private(set) var storage: StorageReading?
    /// Goes up whenever something was stored: the sign to query the history again.
    public private(set) var historyRevision = 0
    /// Saving failed three times in a row.
    public private(set) var isSavingFailing = false
    /// Whether the window or the menu bar popup is visible.
    public var isVisible = false {
        didSet { if isVisible && !oldValue { waiting?.cancel() } }
    }

    private let batteryReader: any MacBatteryReading
    private let osHealthReader: any OSHealthReading
    private let storageReader: any StorageReadingSource
    private let store: HistoryStore?

    private var ticking: Task<Void, Never>?
    private var measuringNow: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    /// Tests replace this to control the waits of `run()`.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// The last value the OS reported for the current battery, in this run or an earlier one.
    private var osHealth: HealthValue?
    private var osHealthReadFailed = false
    private var cycleCount: Int?
    private var batterySerial: String?
    private var savingFailures = SavingFailures()

    private var osHealthSchedule = Schedule()
    private var storageSchedule = Schedule()
    private var sampleSchedule = Schedule()
    private var pruningSchedule = Schedule()

    public init(
        identity: DeviceIdentity, battery: any MacBatteryReading, osHealth: any OSHealthReading,
        storage: any StorageReadingSource, store: HistoryStore?
    ) {
        self.identity = identity
        batteryReader = battery
        osHealthReader = osHealth
        storageReader = storage
        self.store = store
    }

    // MARK: - When to measure

    /// Reads the battery, and whatever else is due. Returns at once during another measurement.
    public func tick(now: Date) async {
        guard ticking == nil, measuringNow == nil else { return }
        let task = Task {
            await measure(now: now, everything: false)
            ticking = nil
        }
        ticking = task
        await Self.finish(task)
    }

    /// Reads everything, after a running tick has ended. Calls made meanwhile share the result.
    /// Cancelling a caller does not stop the measurement, which others may be waiting for.
    public func measureNow(now: Date) async {
        if let measuringNow { return await measuringNow.value }
        let task = Task {
            await ticking?.value
            await measure(now: now, everything: true)
            measuringNow = nil
        }
        measuringNow = task
        await task.value
    }

    /// Ticks every 5 seconds while visible and every 60 seconds otherwise, until cancelled.
    public func run() async {
        // Without this, App Nap would delay the ticks of an app without a visible window.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Recording battery measurements")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        while !Task.isCancelled {
            await tick(now: .now)
            let task = Task { [wait, isVisible] in _ = try? await wait(.seconds(isVisible ? 5 : 60)) }
            waiting = task   // `isVisible` cancels it to end the wait early
            await Self.finish(task)
            waiting = nil
        }
    }

    /// Waits for a task, and passes on a cancellation of the caller.
    private static func finish(_ task: Task<Void, Never>) async {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: - Measuring

    private func measure(now: Date, everything: Bool) async {
        var stored = false
        var results: [Bool] = []
        defer {
            if stored { historyRevision += 1 }
            // A tick that had nothing to save says nothing about saving.
            if !results.isEmpty { savingFailures.add(failed: results.contains(false)) }
            isSavingFailing = savingFailures.areLasting
        }
        /// The result of a store call, or nil if it failed or there is no store.
        func save<T: Sendable>(_ call: @escaping @Sendable (HistoryStore) throws -> T) async -> T? {
            guard let store else { return nil }
            let result = await Self.offMainActor { try? call(store) }
            results.append(result != nil)
            return result
        }

        battery = await Self.offMainActor { [batteryReader] in batteryReader.read() }
        if let battery { noteChanges(in: battery) }
        if battery == nil { health = nil } else if let osHealth { health = osHealth }

        if var reading = battery {
            if everything || osHealthSchedule.isDue(at: now) {
                let percent = await osHealthReader.readPercent()
                // Cancelled: the value is unknown rather than unreadable, and stays due.
                if percent == nil && Task.isCancelled { return }
                osHealthReadFailed = percent == nil
                osHealthSchedule.wait(percent == nil ? 60 : 3_600, from: now)
                if let percent {
                    osHealth = HealthValue(percent: Double(percent), origin: .os, checkedAt: now)
                    health = osHealth
                }
            }

            reading.osHealthPercent = osHealthReadFailed ? nil : osHealth.map { Int($0.percent) }
            let recorded = await save { [identity, reading] in try $0.recordBattery(reading, of: identity, at: now) }
            if recorded == true { stored = true }

            // Only now does the store know about a new battery and leave out the old one's value.
            if osHealth == nil, recorded != nil {
                osHealth = await save { [identity] in
                    try $0.lastKnownOSHealth(of: identity).map {
                        HealthValue(percent: Double($0.percent), origin: .os, checkedAt: $0.measuredAt)
                    }
                } ?? nil
            }
            health = osHealth ?? reading.estimatedHealthPercent.map {
                HealthValue(percent: $0, origin: .estimated, checkedAt: now)
            }

            if sampleSchedule.isDue(at: now),
               await save({ [identity, reading] in try $0.recordSample(reading, of: identity, at: now) }) == true {
                stored = true
                sampleSchedule.wait(60, from: now)
            }
        }

        if everything || storageSchedule.isDue(at: now) {
            var succeeded = false
            if let reading = await Self.offMainActor({ [storageReader] in storageReader.read() }) {
                storage = reading
                let recorded = await save { [identity] in try $0.recordStorage(reading, of: identity, at: now) }
                if recorded == true { stored = true }
                succeeded = recorded != nil || store == nil
            }
            storageSchedule.wait(succeeded ? 3_600 : 60, from: now)
        }

        if pruningSchedule.isDue(at: now),
           await save({ try $0.pruneSamples(olderThan: now.addingTimeInterval(-30 * 86_400)) }) != nil {
            pruningSchedule.wait(86_400, from: now)
        }
    }

    /// Makes the OS health due when the battery was replaced or went through a cycle.
    private func noteChanges(in reading: BatteryReading) {
        if Self.isChange(reading.batterySerial, from: &batterySerial) {
            osHealth = nil
            health = nil
            osHealthSchedule = Schedule()
        }
        if Self.isChange(reading.cycleCount, from: &cycleCount) { osHealthSchedule = Schedule() }
    }

    /// Whether a value differs from the last known one. A value that could not be read does not.
    private static func isChange<T: Equatable>(_ new: T?, from known: inout T?) -> Bool {
        guard let new else { return false }
        defer { known = new }
        return known != nil && known != new
    }

    private nonisolated static func offMainActor<T: Sendable>(_ body: @Sendable () -> T) async -> T { body() }
}

/// When something is due again.
private struct Schedule {
    private var last: (time: Date, interval: TimeInterval)?

    /// Counts in both directions, so that a corrected clock cannot stop anything for long.
    func isDue(at now: Date) -> Bool {
        guard let last else { return true }
        return abs(now.timeIntervalSince(last.time)) >= last.interval
    }

    mutating func wait(_ interval: TimeInterval, from now: Date) { last = (now, interval) }
}

/// Counts the ticks in a row in which something could not be saved.
struct SavingFailures {
    private var count = 0

    var areLasting: Bool { count >= 3 }

    mutating func add(failed: Bool) { count = failed ? count + 1 : 0 }
}
