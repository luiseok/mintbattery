import Foundation
import History
import Measurement
import Observation

/// Decides when this Mac is measured, and records the results. Readers and the store block,
/// so they are only called off the main actor; everything else here happens on it.
@MainActor @Observable public final class MacMonitor {
    public private(set) var identity: DeviceIdentity
    /// Nil on a Mac without a battery, or while the battery cannot be read.
    public private(set) var battery: BatteryReading?
    /// True once the battery was read, false if the Mac says that it has none, and nil as long
    /// as neither is known.
    public private(set) var hasBattery: Bool?
    public private(set) var health: HealthValue?
    /// The condition macOS last reported for the current battery in this run. Kept when a
    /// later read fails; nil while the battery cannot be read.
    public var condition: BatteryCondition? { battery == nil ? nil : osCondition }
    public private(set) var storage: StorageReading?
    /// Whether the first measurement has finished. Until then, a missing value may still come.
    public private(set) var hasMeasured = false
    /// Goes up whenever something was stored: the sign to query the history again.
    public private(set) var historyRevision = 0
    /// Saving something, such as the samples, failed three times in a row.
    public private(set) var isSavingFailing = false
    /// Whether the window or the menu bar popup is visible.
    public var isVisible = false {
        didSet { if isVisible && !oldValue { pause.end() } }
    }

    private let batteryReader: any MacBatteryReading
    private let osHealthReader: any OSHealthReading
    private let storageReader: any StorageReadingSource
    private let store: HistoryStore?
    private let app: AppVersion

    private var ticking: Task<Void, Never>?
    private var measuringNow: Task<Void, Never>?
    let pause = Pause()

    /// The last value the OS reported for the current battery since the app started.
    private var osHealth: HealthValue?
    private var osCondition: BatteryCondition?
    /// What the latest attempt gave, which is all that a measurement may carry, and its time.
    private var lastAttempt: (values: OSHealthValues, at: Date)?
    private var cycleCount: Int?
    private var batterySerial: String?
    private var savingFailures = SavingFailures()

    private var osHealthSchedule = Schedule()
    private var storageSchedule = Schedule()
    private var sampleSchedule = Schedule()
    private var pruningSchedule = Schedule()

    public init(
        identity: DeviceIdentity, battery: any MacBatteryReading, osHealth: any OSHealthReading,
        storage: any StorageReadingSource, store: HistoryStore?, app: AppVersion
    ) {
        self.identity = identity
        batteryReader = battery
        osHealthReader = osHealth
        storageReader = storage
        self.store = store
        self.app = app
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
        await task.finish()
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

    /// Call this after the records of this Mac were deleted. Records everything again at once,
    /// because the next reading of the SSD can be an hour away.
    public func startNewHistory(now: Date) async {
        historyRevision += 1
        // What is running may have saved its values before the deletion.
        while let running = measuringNow ?? ticking { await running.value }
        sampleSchedule = Schedule()
        await measureNow(now: now)
    }

    /// Ticks every 5 seconds while visible and every 60 seconds otherwise, until cancelled.
    public func run() async {
        // Without this, App Nap would delay the ticks of an app without a visible window.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Recording battery measurements")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        while !Task.isCancelled {
            // Ours would be skipped. This is mostly the last tick of a cancelled run.
            if let ticking {
                await ticking.value
                continue
            }
            await tick(now: .now)
            if Task.isCancelled { return }
            await pause(.seconds(isVisible ? 5 : 60))
        }
    }

    // MARK: - Measuring

    private func measure(now: Date, everything: Bool) async {
        var stored = false
        defer { if stored { historyRevision += 1 } }
        /// Whether something was stored, or nil if that failed or there is no store.
        func save(_ kind: SavingFailures.Kind, _ call: @escaping @Sendable (HistoryStore) throws -> Bool) async -> Bool? {
            guard let store else { return nil }
            let result = await offMainActor { try? call(store) }
            savingFailures.add(kind, failed: result == nil)
            isSavingFailing = savingFailures.areLasting
            if result == true { stored = true }
            return result
        }

        let result = await offMainActor { [batteryReader] in batteryReader.read() }
        let reading: BatteryReading? = if case .reading(let reading) = result { reading } else { nil }
        battery = reading
        switch result {
        case .reading: hasBattery = true
        case .noBattery: hasBattery = hasBattery ?? false
        case .failed: break
        }
        if let reading {
            noteChanges(in: reading)
            if let osHealth { health = osHealth }
        } else {
            health = nil
        }

        // Before this tick's sample, whose time may be wrong; see `pruneSamples`.
        if pruningSchedule.isDue(at: now),
           await save(.pruning, {
               try $0.pruneSamples(keeping: 30 * 86_400, now: now)
               return false
           }) != nil {
            pruningSchedule.succeeded(at: now, next: 86_400)
        }

        if var reading {
            // Also updates when the device was last seen, so that an unchanged battery needs no
            // second commit.
            if sampleSchedule.isDue(at: now),
               await save(.sample, { [identity, reading] in try $0.recordSample(reading, of: identity, at: now) }) == true {
                sampleSchedule.succeeded(at: now, next: 60)
            }

            if osHealth == nil, let store {
                health = await store.storedHealth(of: identity, batterySerial: batterySerial, insteadOf: health)
            }
            if everything || osHealthSchedule.isDue(at: now) {
                let values = await osHealthReader.readHealth()
                if values.percent == nil, Task.isCancelled { return }   // Unknown rather than unreadable: stays due.
                lastAttempt = (values, now)
                if let read = values.condition { osCondition = read }
                // Without a percentage the read counts as failed, even with a condition.
                if let percent = values.percent {
                    osHealthSchedule.succeeded(at: now, next: 3_600)
                    osHealth = HealthValue(percent: Double(percent), origin: .os, checkedAt: now)
                    health = osHealth
                } else {
                    osHealthSchedule.failed(at: now)
                }
            }
            if health?.origin != .os {
                health = reading.estimatedHealthPercent.map {
                    HealthValue(percent: $0, origin: .estimated, checkedAt: now)
                }
            }

            if let lastAttempt { reading.add(lastAttempt.values, readAt: lastAttempt.at) }
            if let measurement = BatteryMeasurement(reading, of: identity, at: now, app: app) {
                _ = await save(.battery) { try $0.recordBattery(measurement) }
            }
        }

        if everything || storageSchedule.isDue(at: now) {
            var succeeded = false
            if let reading = await offMainActor({ [storageReader] in storageReader.read() }) {
                storage = reading
                let saved = await save(.storage) { [identity] in try $0.recordStorage(reading, of: identity, at: now) }
                succeeded = saved != nil || store == nil
            }
            if succeeded { storageSchedule.succeeded(at: now, next: 3_600) } else { storageSchedule.failed(at: now) }
        }
        hasMeasured = true
    }

    /// Makes the OS health due when the battery was replaced or went through a cycle.
    private func noteChanges(in reading: BatteryReading) {
        if Self.isChange(reading.batterySerial, from: &batterySerial) {
            osHealth = nil
            health = nil
            osCondition = nil
            lastAttempt = nil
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
}
