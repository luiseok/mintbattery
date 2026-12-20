import Foundation
import History
import Measurement
import Observation

/// Measures the iPhones and iPads connected over USB, and records the results. Each device is
/// read on its own, so that none waits for another. A read that takes too long is given up, but
/// cannot be stopped: until it ends, the device is not read again.
@MainActor @Observable public final class USBMonitor {
    /// In the order in which they were plugged in.
    public private(set) var devices: [ConnectedDevice] = []
    /// What each device said about itself last, by UDID, also after it was unplugged. Tells which
    /// device it is while it is locked. Only in memory, because of the UDIDs and names.
    public private(set) var identities: [String: DeviceIdentity] = [:]
    /// Goes up whenever something was stored: the sign to query the history again.
    public private(set) var historyRevision = 0
    /// Saving what a connected device said failed three times in a row.
    public var isSavingFailing: Bool { devices.contains { $0.savingFailures.areLasting } }
    /// Whether the window or the menu bar popup is visible.
    public var isVisible = false {
        didSet { if isVisible && !oldValue { pause.end() } }
    }

    private let source: any USBDeviceSource
    private let store: HistoryStore?
    private let app: AppVersion
    private let readTimeout: Duration

    /// By UDID, one for each of `devices`, and for those that are not supported.
    private var connections: [String: Connection] = [:]
    private var lists = (begun: 0, shown: 0)
    let pause = Pause()
    /// Whether devices may have changed since `run()` last asked for the list.
    private(set) var hasChanged = false

    private final class Connection {
        /// `denied`: the user does not trust this Mac. Only they may have the device ask again.
        /// `unsupported`: there will be nothing to measure for as long as it is plugged in.
        enum Outcome { case answers, failed, denied, unsupported }

        let attachment: USBAttachment
        let session: any USBSession
        /// For when nothing is visible.
        var schedule = Schedule()
        /// Of the last read. But a denial stays if a later read fails.
        var outcome = Outcome.answers
        /// Takes the result of a read, and ends at the time limit at the latest.
        var measuring: Task<Void, Never>?
        /// Whether a read of the session has not ended yet. It can outlast `measuring`.
        var isReading = false
        var isBusy: Bool { measuring != nil || isReading }
        /// What the device said since it was plugged in. Asked for after a reading was shown and
        /// saved, because a device that does not answer must not cost it.
        var details: DeviceDetails?
        /// Nil once nothing is missing.
        var detailsSchedule: Schedule? = Schedule()
        var serial: String?
        var batterySerial: String?
        /// The last value the OS reported for the battery since the device was plugged in.
        var osHealth: HealthValue?

        init(_ attachment: USBAttachment, session: any USBSession) {
            self.attachment = attachment
            self.session = session
        }

        /// A failed read has to wait for its time even if somebody is looking.
        func isDue(at now: Date, isVisible: Bool) -> Bool {
            guard !isBusy else { return false }
            return switch outcome {
            case .answers: schedule.isDue(at: now, atMost: isVisible ? 5 : .infinity)
            case .failed: schedule.isDue(at: now)
            case .denied, .unsupported: false
            }
        }
    }

    /// `readTimeout` is the limit for one read of a device, however many steps it has.
    public init(
        source: any USBDeviceSource, store: HistoryStore?, app: AppVersion, readTimeout: Duration = .seconds(15)
    ) {
        self.source = source
        self.store = store
        self.app = app
        self.readTimeout = readTimeout
    }

    // MARK: - When to measure

    /// Looks which devices are there, and reads those that are due.
    public func tick(now: Date) async {
        for measuring in await start(now: now) { await measuring.value }
    }

    /// Reads a device also if it is not due. Calls made during a read share its result.
    public func measureNow(udid: String, now: Date) async {
        guard let connection = connections[udid] else { return }
        if !connection.isBusy { measure(connection, now: now) }
        await connection.measuring?.value
    }

    /// Call this after the records of a connected device were deleted.
    public func startNewHistory(udid: String, now: Date) async {
        historyRevision += 1
        // What is running may have saved its values before the deletion.
        await connections[udid]?.measuring?.value
        guard let connection = connections[udid], connection.outcome != .denied else { return }
        // If a read is still going on after its time limit, the first tick after its end measures.
        connection.schedule = Schedule()
        await measureNow(udid: udid, now: now)
    }

    /// Ticks when a device is plugged in or unplugged, and every 5 seconds while visible or every
    /// 60 seconds otherwise, until cancelled. Reads go on meanwhile. `MacMonitor.run()` keeps App
    /// Nap away from the whole app.
    public func run() async {
        let changes = Task { [source] in
            for await _ in source.changes() {
                hasChanged = true
                pause.end()
            }
        }
        defer { changes.cancel() }
        while !Task.isCancelled {
            hasChanged = false
            _ = await start(now: .now)
            if !hasChanged, !Task.isCancelled { await pause(.seconds(isVisible ? 5 : 60)) }
        }
    }

    private func start(now: Date) async -> [Task<Void, Never>] {
        await updateList()
        // The question for the details is still held up, and no reading can begin. One without an
        // answer ends before that.
        for connection in connections.values where connection.measuring == nil && connection.isReading
            && connection.outcome == .answers && connection.schedule.isDue(at: now, atMost: 60) {
            update(connection) { $0.state = .unresponsive }
        }
        return connections.values
            .filter { $0.isDue(at: now, isVisible: isVisible) }
            .map { measure($0, now: now) }
    }

    /// For the tests.
    func isBusy(udid: String) -> Bool { connections[udid]?.isBusy ?? false }

    // MARK: - Devices

    private func updateList() async {
        lists.begun += 1
        let number = lists.begun
        guard let attachments = await source.attachedDevices(), number > lists.shown else { return }
        lists.shown = number
        for (udid, connection) in connections where !attachments.contains(connection.attachment) {
            connection.session.close()
            connections[udid] = nil
            devices.removeAll { $0.id == udid }
        }
        for attachment in attachments where connections[attachment.udid] == nil {
            connections[attachment.udid] = Connection(attachment, session: source.session(for: attachment))
            devices.append(ConnectedDevice(id: attachment.udid))
        }
    }

    /// False once the device has been unplugged, also if it is there again. What was read before
    /// may then no longer be used: the user may have deleted the records of the device.
    private func isCurrent(_ connection: Connection) -> Bool { connections[connection.attachment.udid] === connection }

    private func update(_ connection: Connection, _ change: (inout ConnectedDevice) -> Void) {
        guard isCurrent(connection),
              let index = devices.firstIndex(where: { $0.id == connection.attachment.udid }) else { return }
        change(&devices[index])
    }

    // MARK: - Measuring

    @discardableResult
    private func measure(_ connection: Connection, now: Date) -> Task<Void, Never> {
        let task = Task {
            await take(await limited(connection) { await $0.read() }, from: connection, now: now)
            connection.measuring = nil
        }
        connection.measuring = task
        return task
    }

    /// Nil if the read did not end in time. What it gives later is not used.
    private func limited<T: Sendable>(
        _ connection: Connection, _ read: @escaping @Sendable (any USBSession) async -> T
    ) async -> T? {
        let (results, first) = AsyncStream<T?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        connection.isReading = true
        Task {
            first.yield(await read(connection.session))
            connection.isReading = false
        }
        let limit = Task { [readTimeout] in
            try? await Task.sleep(for: readTimeout)
            first.yield(nil)
        }
        defer { limit.cancel() }
        for await result in results { return result }
        return nil
    }

    private func take(_ result: USBReadResult?, from connection: Connection, now: Date) async {
        switch result {
        case .ok(let identity, let reading) where connection.serial == nil || connection.serial == identity.serial:
            connection.serial = identity.serial
            connection.outcome = .answers
            var isSaved = await show(identity, reading, of: connection, now: now)
            if connection.detailsSchedule?.isDue(at: now) == true, isCurrent(connection) {
                connection.detailsSchedule?.succeeded(at: now, next: 3_600)
                if let details = await limited(connection, { await $0.readDetails() }) ?? nil {
                    let known = (connection.details ?? DeviceDetails()).followed(by: details)
                    connection.details = known
                    if known.isComplete { connection.detailsSchedule = nil }
                    isSaved = await show(identity, reading, of: connection, now: now)
                }
            }
            if isSaved {
                connection.schedule.succeeded(at: now, next: 3_600)
            } else {
                connection.schedule.failed(at: now)
            }
        case .needsTrust:
            connection.outcome = .answers
            connection.schedule.succeeded(at: now, next: 60)
            update(connection) { $0.state = .needsTrust }
        case .deniedTrust:
            connection.outcome = .denied
            update(connection) { $0.state = .deniedTrust }
        case .unsupported:
            connection.outcome = .unsupported
            if isCurrent(connection) { devices.removeAll { $0.id == connection.attachment.udid } }
        case .ok, .failed, nil:
            // The serial number may not change: a device could write into the histories of others.
            if connection.outcome != .denied { connection.outcome = .failed }
            connection.schedule.failed(at: now)
            await updateList()      // it may just have been unplugged
            update(connection) { $0.state = .unresponsive }
        }
    }

    /// Returns false if the reading should have been saved but was not.
    private func show(
        _ identity: DeviceIdentity, _ reading: BatteryReading?, of connection: Connection, now: Date
    ) async -> Bool {
        var health = devices.first { $0.id == connection.attachment.udid }?.health
        if isChange(reading?.batterySerial, from: &connection.batterySerial) {
            connection.osHealth = nil
            health = nil
        }
        if let percent = reading?.osHealthPercent {
            connection.osHealth = HealthValue(percent: Double(percent), origin: .os, checkedAt: now)
        }
        if let reported = connection.osHealth {
            health = reported
        } else if let store {
            health = await store.storedHealth(of: identity, batterySerial: connection.batterySerial, insteadOf: health)
        }
        health = .reported(health, orEstimatedFrom: reading, at: now)
        // What the device has not said yet is shown as it was recorded.
        let details = connection.details
        var shown = identity
        if let details, details.isComplete || store == nil {
            shown.add(details)
        } else if let store {
            let recorded = await offMainActor { try? store.knownDetails(of: identity) } ?? DeviceDetails()
            shown.add(recorded.followed(by: details ?? DeviceDetails()))
        }
        guard isCurrent(connection) else { return true }
        identities[connection.attachment.udid] = shown
        update(connection) { [shown] in
            $0.state = .ready
            $0.identity = shown
            $0.battery = reading
            $0.health = reading == nil ? nil : health
        }

        let measurement = reading.flatMap { BatteryMeasurement($0, of: identity, at: now, app: app) }
        guard let store, measurement != nil || details != nil else { return true }
        let stored: Bool? = await offMainActor {
            do {
                let hasNewDetails = try details.map { try store.recordDetails($0, of: identity, at: now) } ?? false
                return try measurement.map { try store.recordBattery($0) } ?? false || hasNewDetails
            } catch {
                return nil
            }
        }
        update(connection) { $0.savingFailures.add(.battery, failed: stored == nil) }
        if stored == true { historyRevision += 1 }
        return stored != nil
    }
}
