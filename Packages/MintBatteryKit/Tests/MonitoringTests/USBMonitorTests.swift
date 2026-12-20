import Foundation
@testable import Measurement
import Testing
@testable import History
@testable import Monitoring

private let hour: TimeInterval = 3_600
private let day: TimeInterval = 86_400
private let phone = "TESTUDID01"
private let pad = "TESTUDID02"

@MainActor @Suite(.timeLimit(.minutes(1)))
struct USBMonitorTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let usb = FakeUSB()
    private let store: HistoryStore
    private let monitor: USBMonitor

    private static let app = AppVersion(version: "1.0.0", build: "7")

    init() throws {
        store = try HistoryStore.inMemory(appVersion: "1.0.0")
        monitor = USBMonitor(source: usb, store: store, app: Self.app)
    }

    /// A monitor that gives up after a moment. Only for reads that a test holds up.
    private func impatient() -> USBMonitor {
        USBMonitor(source: usb, store: store, app: Self.app, readTimeout: .milliseconds(50))
    }

    private func identity(serial: String? = "TESTDEVICE01", model: String = "iPhone16,1") -> DeviceIdentity {
        DeviceIdentity(
            kind: model.hasPrefix("iPad") ? .ipad : .iphone, serial: serial, hardwareModel: model,
            deviceName: "Test Phone", osVersion: "26.1")
    }

    /// `AppleRawMaxCapacity` is 80 % of `DesignCapacity`.
    private func reading(health: Int? = 92, cycles: Int = 109, battery: String? = "TESTBATTERY01") throws -> BatteryReading {
        var data: [String: Any] = ["AppleRawMaxCapacity": 2_800, "DesignCapacity": 3_500]
        data["LifetimeData"] = health.map { ["NccpFiltered": $0] }
        var properties: [String: Any] = ["CycleCount": cycles, "CurrentCapacity": 85, "BatteryData": data]
        properties["Serial"] = battery
        return try #require(BatteryReading(iosProperties: properties, pack: nil))
    }

    /// Plugs in a device that answers.
    private func plugIn(
        _ udid: String = phone, serial: String? = "TESTDEVICE01", model: String = "iPhone16,1"
    ) throws {
        usb.answer(udid, .ok(identity(serial: serial, model: model), try reading()))
        usb.plugIn(udid)
    }

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func states(_ monitor: USBMonitor) -> [String: ConnectedDevice.State] {
        Dictionary(uniqueKeysWithValues: monitor.devices.map { ($0.id, $0.state) })
    }

    private func rows(serial: String = "TESTDEVICE01") throws -> [BatteryMeasurement] {
        guard let device = try store.devices().first(where: { $0.serial == serial }) else { return [] }
        return try store.batteryHistory(deviceID: device.id).map(\.measurement)
    }

    /// Returns once `condition` holds. The time limit of the suite ends a wait for nothing.
    private func until(_ condition: () throws -> Bool) async throws {
        while try !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    // MARK: - Recording

    @Test func recordsOnConnectUsingSamePolicy() async throws {
        try plugIn()
        await monitor.tick(now: start)
        let device = try #require(monitor.devices.first)
        #expect(monitor.devices.count == 1 && device.id == phone && device.state == .ready)
        #expect(device.identity == identity())
        #expect(device.battery == (try reading()))
        #expect(monitor.historyRevision == 1)

        usb.unplug(phone)
        await monitor.tick(now: after(60))
        usb.plugIn(phone)
        await monitor.tick(now: after(hour))
        #expect(usb.reads(phone) == 2)
        #expect(monitor.historyRevision == 1)

        let row = try #require(try rows().first)
        #expect(try rows().count == 1)
        #expect(row.source == .usbIOS && row.deviceKind == .iphone && row.hardwareModel == "iPhone16,1")
        #expect(row.measuredAt == start && row.osReportedAt == start && row.osHealthPercent == 92)
        #expect(row.osVersion == "26.1" && row.appVersion == "1.0.0" && row.appBuild == "7")
        #expect(row.rawValues.contains(#""NccpFiltered":92"#))
        #expect(!row.rawValues.contains("Test Phone"))
    }

    private let details = DeviceDetails(
        storageBytes: 256_000_000_000, storageModel: "TESTSSD01", storageManufacturer: "TESTVENDOR", isCellular: false)

    private func details(of identity: DeviceIdentity?) -> DeviceDetails? {
        identity.map {
            DeviceDetails(
                storageBytes: $0.storageBytes, storageModel: $0.storageModel, storageManufacturer: $0.storageManufacturer,
                isCellular: $0.isCellular)
        }
    }

    @Test func detailsAreAskedForOnceAndRecorded() async throws {
        usb.answer(phone, .ok(identity(), try reading()))
        usb.answerDetails(phone, details)
        usb.plugIn(phone)
        for hours in 0..<3 { await monitor.tick(now: after(Double(hours) * hour)) }
        #expect(usb.reads(phone) == 3 && usb.sessions(phone).map(\.detailReads) == [1])
        // The values stay although the later readings do not have them.
        #expect(details(of: monitor.devices.first?.identity) == details)
        #expect(details(of: monitor.identities[phone]) == details)
        let device = try #require(try store.devices().first)
        #expect(device.storageModel == "TESTSSD01" && device.storageBytes == 256_000_000_000 && device.isCellular == false)
        #expect(try rows().count == 1)
        #expect(monitor.historyRevision == 2)      // the battery and the details

        // A new history has them too.
        try store.deleteDevice(id: device.id)
        await monitor.startNewHistory(udid: phone, now: after(4 * hour))
        #expect(try store.devices().first?.storageModel == "TESTSSD01")
        #expect(usb.sessions(phone).map(\.detailReads) == [1])
    }

    @Test func missingDetailsAreAskedForAgainAfterAnHour() async throws {
        usb.answer(phone, .ok(identity(), try reading()))
        usb.plugIn(phone)
        monitor.isVisible = true
        await monitor.tick(now: start)
        usb.answerDetails(phone, DeviceDetails(isCellular: false))
        await monitor.tick(now: after(5))
        #expect(usb.sessions(phone).map(\.detailReads) == [1])
        await monitor.tick(now: after(hour))
        #expect(usb.sessions(phone).map(\.detailReads) == [2])
        #expect(monitor.historyRevision == 2)      // the views learn also of this one value
        usb.answerDetails(phone, details)
        for hours in 2..<5 { await monitor.tick(now: after(Double(hours) * hour)) }
        #expect(usb.sessions(phone).map(\.detailReads) == [3])
        #expect(details(of: monitor.devices.first?.identity) == details)
    }

    /// Like those of the device while it is not connected.
    @Test func recordedDetailsAreShownUntilTheDeviceAnswers() async throws {
        try store.recordDetails(details, of: identity(), at: start)
        usb.answer(phone, .ok(identity(), try reading()))
        usb.plugIn(phone)
        await monitor.tick(now: after(hour))
        #expect(details(of: monitor.devices.first?.identity) == details)

        // Nothing of the old storage is shown beside the new one.
        usb.answerDetails(phone, DeviceDetails(storageModel: "TESTSSD02"))
        await monitor.tick(now: after(2 * hour))
        #expect(details(of: monitor.devices.first?.identity) == DeviceDetails(storageModel: "TESTSSD02", isCellular: false))
    }

    @Test func detailsCountWithoutABattery() async throws {
        usb.answer(phone, .ok(identity(), nil))
        usb.answerDetails(phone, details)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        #expect(try store.devices().first?.storageModel == "TESTSSD01")
        #expect(monitor.historyRevision == 1)
    }

    @Test func detailsAreShownWhenSavingFails() async throws {
        usb.answer(phone, .ok(identity(), try reading()))
        usb.answerDetails(phone, details)
        usb.plugIn(phone)
        try store.close()
        await monitor.tick(now: start)
        #expect(details(of: monitor.devices.first?.identity) == details)
    }

    /// The battery counts without them.
    @Test func aDeviceThatDoesNotAnswerAboutItsDetailsIsMeasured() async throws {
        let monitor = impatient()
        let gate = Gate()
        usb.answer(phone, .ok(identity(), try reading()))
        usb.holdDetails(phone, at: gate)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        #expect(monitor.devices.first?.state == .ready && monitor.devices.first?.battery != nil)
        #expect(try rows().count == 1)

        // Nothing else is asked until the question has ended. If that takes long, it is shown.
        await monitor.tick(now: after(59))
        #expect(usb.reads(phone) == 1 && monitor.devices.first?.state == .ready)
        await monitor.tick(now: after(60))
        #expect(usb.reads(phone) == 1 && monitor.devices.first?.state == .unresponsive)
        usb.holdDetails(phone, at: nil)
        gate.open()
        try await until { !monitor.isBusy(udid: phone) }
        await monitor.tick(now: after(2 * hour))
        #expect(usb.reads(phone) == 2 && monitor.devices.first?.state == .ready)
        #expect(usb.sessions(phone).first?.overlapped == false)
    }

    @Test func changesAndDaysAreRecorded() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .ok(identity(), try reading(cycles: 110)))
        await monitor.tick(now: after(hour))
        await monitor.tick(now: after(hour + day))
        #expect(try rows().map(\.measuredAt) == [0, hour, hour + day].map(after))
        #expect(monitor.historyRevision == 3)
    }

    @Test func aDeviceWithoutASerialIsShownButNotRecorded() async throws {
        try plugIn(serial: nil)
        await monitor.tick(now: start)
        #expect(monitor.devices.first?.battery?.cycleCount == 109)
        #expect(try store.devices().isEmpty)
        #expect(!monitor.isSavingFailing)
    }

    /// A device could otherwise write into the histories of others.
    @Test func aChangedSerialCountsAsAFailedRead() async throws {
        try plugIn()
        await monitor.tick(now: start)
        for (number, serial) in ["TESTDEVICE02", nil].enumerated() {
            usb.answer(phone, .ok(identity(serial: serial), try reading(cycles: 500)))
            await monitor.measureNow(udid: phone, now: after(Double(number + 1) * 10))
            #expect(states(monitor) == [phone: .unresponsive])
            #expect(monitor.devices.first?.battery?.cycleCount == 109)
        }
        #expect(try store.devices().map(\.serial) == ["TESTDEVICE01"])
        #expect(try rows().count == 1)

        // Plugged in anew it may be another device.
        try plugIn(serial: "TESTDEVICE02")
        await monitor.tick(now: after(30))
        #expect(states(monitor) == [phone: .ready])
        #expect(try rows(serial: "TESTDEVICE02").count == 1)
    }

    @Test func missingStoreStillMeasures() async throws {
        let monitor = USBMonitor(source: usb, store: nil, app: Self.app)
        try plugIn()
        await monitor.tick(now: start)
        #expect(monitor.devices.first?.health?.percent == 92)
        #expect(monitor.historyRevision == 0 && !monitor.isSavingFailing)
    }

    @Test func lastingFailuresToSaveAreReported() async throws {
        try plugIn()
        try store.breakWrites(on: "battery_measurements")
        for minute in [0, 1, 3] {                       // tried again although nobody looks
            #expect(!monitor.isSavingFailing)
            await monitor.tick(now: after(Double(minute) * 60))
        }
        #expect(usb.reads(phone) == 3)
        #expect(monitor.isSavingFailing)
        #expect(states(monitor) == [phone: .ready])     // the device is not to blame
        try store.repairWrites(on: "battery_measurements")
        await monitor.tick(now: after(7 * 60))
        #expect(!monitor.isSavingFailing)
        #expect(try rows().count == 1)
    }

    /// What goes wrong with one device says nothing about another, or about the next connection.
    @Test func failuresToSaveAreCountedForEachConnection() async throws {
        try plugIn()
        try plugIn(pad, serial: "TESTDEVICE02", model: "iPad13,19")
        try store.breakWrites(on: "battery_measurements")
        for minute in [0.0, 1] { await monitor.tick(now: after(minute * 60)) }
        #expect(usb.reads(phone) == 2 && usb.reads(pad) == 2)
        #expect(!monitor.isSavingFailing)
        usb.plugIn(pad)                                 // begins anew
        await monitor.tick(now: after(2 * 60))
        #expect(!monitor.isSavingFailing)
        await monitor.tick(now: after(3 * 60))
        #expect(usb.reads(phone) == 3)
        #expect(monitor.isSavingFailing)
        usb.unplug(phone)
        await monitor.tick(now: after(3 * 60 + 5))
        #expect(!monitor.isSavingFailing)
    }

    /// The device is fine, so whoever looks sees its present values.
    @Test func aFailureToSaveDoesNotHoldUpTheWindow() async throws {
        try plugIn()
        try store.breakWrites(on: "battery_measurements")
        await monitor.tick(now: start)
        monitor.isVisible = true
        for second in [5.0, 10, 15] { await monitor.tick(now: after(second)) }
        #expect(usb.reads(phone) == 4)
    }

    /// Looking must not put off the next attempt: a short trouble would otherwise cost an hour.
    @Test func looksDoNotDelayTheNextAttemptToSave() async throws {
        try plugIn()
        await monitor.tick(now: start)
        try store.breakWrites(on: "battery_measurements")
        usb.answer(phone, .ok(identity(), try reading(cycles: 110)))
        monitor.isVisible = true
        for second in 1...8 { await monitor.tick(now: after(Double(second) * 5)) }
        #expect(usb.reads(phone) == 9)
        monitor.isVisible = false
        try store.repairWrites(on: "battery_measurements")
        await monitor.tick(now: after(60))
        #expect(usb.reads(phone) == 9)
        await monitor.tick(now: after(65))              // a minute after the first failure
        #expect(try rows().map(\.cycleCount) == [109, 110])
    }

    @Test func newHistoryStartsAtOnce() async throws {
        try plugIn()
        await monitor.tick(now: start)
        try store.deleteDevice(id: try #require(try store.devices().first).id)
        await monitor.startNewHistory(udid: phone, now: after(5))
        #expect(try rows().map(\.measuredAt) == [after(5)])
        // Whoever shows the history must drop the deleted one even if nothing can be recorded.
        let revision = monitor.historyRevision
        usb.answer(phone, .needsTrust)
        await monitor.startNewHistory(udid: phone, now: after(10))
        #expect(monitor.historyRevision == revision + 1)
    }

    @Test func newHistoryStartsAsSoonAsAHungReadEnds() async throws {
        let monitor = impatient()
        try plugIn()
        await monitor.tick(now: start)
        let gate = Gate()
        usb.hold(phone, at: gate)
        await monitor.measureNow(udid: phone, now: after(5))
        try store.deleteDevice(id: try #require(try store.devices().first).id)
        await monitor.startNewHistory(udid: phone, now: after(6))
        await monitor.tick(now: after(7))
        #expect(usb.reads(phone) == 2)
        usb.hold(phone, at: nil)
        gate.open()
        try await until { !monitor.isBusy(udid: phone) }
        #expect(try store.devices().isEmpty)
        await monitor.tick(now: after(8))
        #expect(try rows().map(\.measuredAt) == [after(8)])
    }

    // MARK: - Health

    @Test func reportedHealthAndEstimateStaySeparate() async throws {
        try plugIn()
        usb.answer(phone, .ok(identity(), try reading(health: nil)))
        await monitor.tick(now: start)
        #expect(monitor.devices.first?.health == HealthValue(percent: 80, origin: .estimated, checkedAt: start))
        #expect(try rows().last?.osHealthPercent == nil)

        usb.answer(phone, .ok(identity(), try reading()))
        await monitor.tick(now: after(hour))
        let reported = HealthValue(percent: 92, origin: .os, checkedAt: after(hour))
        #expect(monitor.devices.first?.health == reported)

        // Once there was a reported value, an estimate never takes its place, nor is it recorded again.
        usb.answer(phone, .ok(identity(), try reading(health: nil, cycles: 110)))
        await monitor.tick(now: after(2 * hour))
        #expect(monitor.devices.first?.health == reported)
        #expect(try rows().map(\.osHealthPercent) == [nil, 92, nil])
    }

    @Test func reportedHealthOutlastsTheConnection() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .ok(identity(), try reading(health: nil)))
        usb.plugIn(phone)
        await monitor.tick(now: after(hour))
        #expect(monitor.devices.first?.health == HealthValue(percent: 92, origin: .os, checkedAt: start))
        // Still so when the file can no longer be read.
        try store.close()
        await monitor.tick(now: after(2 * hour))
        #expect(monitor.devices.first?.health == HealthValue(percent: 92, origin: .os, checkedAt: start))
    }

    @Test func aNewBatteryDoesNotInheritTheHealth() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .ok(identity(), try reading(health: nil, battery: "TESTBATTERY02")))
        await monitor.tick(now: after(hour))
        #expect(monitor.devices.first?.health?.origin == .estimated)
    }

    @Test func aNewBatteryDoesNotInheritTheHealthWithoutAStore() async throws {
        let monitor = USBMonitor(source: usb, store: nil, app: Self.app)
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .ok(identity(), try reading(health: nil, battery: "TESTBATTERY02")))
        await monitor.tick(now: after(hour))
        #expect(monitor.devices.first?.health?.origin == .estimated)
    }

    @Test func withoutABatteryThereIsNoHealth() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .ok(identity(), nil))
        await monitor.tick(now: after(hour))
        let device = try #require(monitor.devices.first)
        #expect(device.state == .ready && device.battery == nil && device.health == nil)
        #expect(try rows().count == 1)
    }

    // MARK: - Devices that cannot be read

    @Test func lockedDeviceAsksForTrustThenRecovers() async throws {
        usb.answer(phone, .needsTrust)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        #expect(states(monitor) == [phone: .needsTrust])
        #expect(try store.devices().isEmpty)
        await monitor.tick(now: after(59))
        #expect(usb.reads(phone) == 1)
        await monitor.tick(now: after(60))
        #expect(usb.reads(phone) == 2)
        monitor.isVisible = true
        await monitor.tick(now: after(61))
        usb.answer(phone, .ok(identity(), try reading()))
        await monitor.tick(now: after(66))
        #expect(states(monitor) == [phone: .ready])
        #expect(try rows().count == 1)
    }

    /// Another read would bring up the dialog again.
    @Test func afterADenialOnlyTheUserAsksAgain() async throws {
        usb.answer(phone, .deniedTrust)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        #expect(states(monitor) == [phone: .deniedTrust])
        for seconds in [60, hour, 30 * day] { await monitor.tick(now: after(seconds)) }
        monitor.isVisible = true
        for seconds in [1.0, 6, 60] { await monitor.tick(now: after(30 * day + seconds)) }
        await monitor.startNewHistory(udid: phone, now: after(31 * day))
        #expect(usb.reads(phone) == 1)

        await monitor.measureNow(udid: phone, now: after(32 * day))
        #expect(usb.reads(phone) == 2)
        usb.answer(phone, .failed)                      // must not lead to later attempts either
        await monitor.measureNow(udid: phone, now: after(32 * day + 5))
        monitor.isVisible = false
        monitor.isVisible = true
        await monitor.tick(now: after(33 * day))
        #expect(usb.reads(phone) == 3)
        usb.plugIn(phone)
        await monitor.tick(now: after(34 * day))
        #expect(usb.reads(phone) == 4)
    }

    @Test(arguments: [USBReadResult.failed, .deniedTrust], [true, false])
    func aDeviceThatRecoversIsReadByItselfAgain(from problem: USBReadResult, isLocked: Bool) async throws {
        usb.answer(phone, problem)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        usb.answer(phone, isLocked ? .needsTrust : .ok(identity(), try reading()))
        await monitor.measureNow(udid: phone, now: after(5))
        monitor.isVisible = true
        await monitor.tick(now: after(10))
        #expect(usb.reads(phone) == 3)
    }

    /// A small reply of a device can cost gigabytes of memory, even before the user trusts it.
    @Test func failedReadsBackOff() async throws {
        usb.plugIn(phone)
        var minutes: [Int] = []
        for second in stride(from: 0, through: 40 * 60, by: 5) {
            let before = usb.reads(phone)
            monitor.isVisible = false
            monitor.isVisible = true                    // looking does not help
            await monitor.tick(now: after(Double(second)))
            if usb.reads(phone) > before { minutes.append(second / 60) }
        }
        #expect(minutes == [0, 1, 3, 7, 15, 31])
        #expect(states(monitor) == [phone: .unresponsive])

        // Until the user asks, or plugs it in again.
        await monitor.measureNow(udid: phone, now: after(41 * 60))
        #expect(usb.reads(phone) == 7)
        try plugIn()
        await monitor.tick(now: after(41 * 60 + 5))
        #expect(states(monitor) == [phone: .ready])
    }

    /// Such as an iPod touch. There is nothing to show or to advise.
    @Test func unsupportedDevicesAreLeftAlone() async throws {
        usb.answer(phone, .unsupported)
        usb.plugIn(phone)
        await monitor.tick(now: start)
        #expect(monitor.devices.isEmpty)
        monitor.isVisible = true
        for seconds in [5, 60, hour, 30 * day] { await monitor.tick(now: after(seconds)) }
        #expect(monitor.devices.isEmpty)
        #expect(usb.reads(phone) == 1 && usb.sessions(phone).count == 1)

        usb.plugIn(phone)
        await monitor.tick(now: after(30 * day + 5))
        #expect(usb.reads(phone) == 2)
        #expect(usb.sessions(phone).map(\.closed).sorted() == [0, 1])
        usb.unplug(phone)
        await monitor.tick(now: after(30 * day + 10))
        #expect(usb.sessions(phone).map(\.closed) == [1, 1])
    }

    @Test func aFailedReadKeepsTheLastValues() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.answer(phone, .failed)
        await monitor.measureNow(udid: phone, now: after(5))
        let device = try #require(monitor.devices.first)
        #expect(device.state == .unresponsive && device.battery?.cycleCount == 109 && device.health?.percent == 92)
    }

    @Test func unpluggedDeviceDisappears() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.unplug(phone)
        await monitor.tick(now: after(5))
        #expect(monitor.devices.isEmpty)
        #expect(usb.sessions(phone).map(\.closed) == [1])
    }

    /// So that it is known which device it is. It does not count as read itself.
    @Test func identitiesOutlastTheConnection() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.unplug(phone)
        await monitor.tick(now: after(5))
        #expect(monitor.identities == [phone: identity()])
        usb.answer(phone, .needsTrust)
        usb.plugIn(phone)
        await monitor.tick(now: after(10))
        #expect(monitor.identities == [phone: identity()])
        #expect(monitor.devices.map(\.identity) == [nil])
        try plugIn(serial: "TESTDEVICE02")
        await monitor.tick(now: after(15))
        #expect(monitor.identities == [phone: identity(serial: "TESTDEVICE02")])
    }

    @Test func anUnreadableListChangesNothing() async throws {
        try plugIn()
        await monitor.tick(now: start)
        usb.loseList()
        await monitor.tick(now: after(5))
        #expect(states(monitor) == [phone: .ready])
        #expect(usb.sessions(phone).map(\.closed) == [0])
    }

    /// It goes at once, without passing for a device that does not respond.
    @Test func unpluggedMidReadDoesNotStick() async throws {
        let gate = Gate()
        usb.hold(phone, at: gate)
        usb.plugIn(phone)
        let tick = Task { await monitor.tick(now: start) }
        await gate.arrival()
        #expect(states(monitor) == [phone: .reading])
        usb.unplug(phone)
        gate.open()
        await tick.value
        #expect(monitor.devices.isEmpty)
        #expect(usb.sessions(phone).map(\.closed) == [1])
    }

    /// Otherwise it would bring back records that were deleted meanwhile.
    @Test func aLateAnswerOfAnOldConnectionIsNotUsed() async throws {
        let gate = Gate()
        try plugIn()
        await monitor.tick(now: start)
        usb.hold(phone, at: gate)
        let late = Task { await monitor.measureNow(udid: phone, now: after(5)) }
        await gate.arrival()
        usb.unplug(phone)
        await monitor.tick(now: after(10))
        try store.deleteDevice(id: try #require(try store.devices().first).id)
        let revision = monitor.historyRevision
        gate.open()
        await late.value
        #expect(try store.devices().isEmpty)
        #expect(monitor.devices.isEmpty && monitor.historyRevision == revision)
    }

    @Test(arguments: [true, false]) func aLateAnswerDoesNotReachTheNewConnection(isSupported: Bool) async throws {
        let gate = Gate()
        usb.hold(phone, at: gate)
        try plugIn()
        if !isSupported { usb.answer(phone, .unsupported) }
        let tick = Task { await monitor.tick(now: start) }
        await gate.arrival()
        usb.hold(phone, at: nil)
        usb.answer(phone, .ok(identity(), try reading(cycles: 110)))
        usb.plugIn(phone)
        await monitor.tick(now: after(5))
        gate.open()
        await tick.value
        #expect(monitor.devices.first?.battery?.cycleCount == 110)
        #expect(monitor.devices.first?.health?.checkedAt == after(5))
        #expect(try rows().map(\.cycleCount) == [110])
    }

    /// While the history is asked for the last reported health.
    @Test func aConnectionCanEndWhileItsAnswerIsProcessed() async throws {
        usb.answer(phone, .ok(identity(), try reading(health: nil)))
        usb.plugIn(phone)
        let (holds, hold) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let database = store.database
        let blocked = Task {
            try await offMainActor {
                try database.write { _ in
                    hold.finish()
                    release.wait()
                }
            }
        }
        for await _ in holds {}
        let tick = Task { await monitor.tick(now: start) }
        try await until { usb.reads(phone) == 1 }
        try await Task.sleep(for: .milliseconds(50))    // by now it waits for the database
        usb.unplug(phone)
        await monitor.tick(now: after(5))
        release.signal()
        try await blocked.value
        await tick.value
        #expect(try store.devices().isEmpty)
        #expect(monitor.historyRevision == 0 && monitor.identities.isEmpty)
    }

    /// The source promises not to.
    @Test func aDeviceListedTwiceIsThereOnce() async throws {
        try plugIn()
        usb.listTwice(phone)
        for seconds in [0, hour] { await monitor.tick(now: after(seconds)) }
        #expect(monitor.devices.map(\.id) == [phone])
        #expect(usb.sessions(phone).map(\.reads) == [2])
    }

    @Test func anOldListDoesNotReplaceANewerOne() async throws {
        let gate = Gate()
        try plugIn()
        usb.holdNextList(at: gate)
        let slow = Task { await monitor.tick(now: start) }
        await gate.arrival()
        usb.unplug(phone)
        await monitor.tick(now: after(5))
        gate.open()
        await slow.value
        #expect(monitor.devices.isEmpty && usb.sessions(phone).isEmpty)
    }

    // MARK: - Reads that do not end

    @Test func hungReadBecomesUnresponsive() async throws {
        let monitor = impatient()
        usb.hold(phone, at: Gate())
        try plugIn()
        await monitor.tick(now: start)                  // returns although the read goes on
        #expect(states(monitor) == [phone: .unresponsive])
        #expect(try store.devices().isEmpty)
    }

    @Test func hungDeviceIsNotReadAgainUntilDone() async throws {
        let monitor = impatient()
        let gate = Gate()
        usb.hold(phone, at: gate)
        try plugIn()
        await monitor.tick(now: start)
        await monitor.tick(now: after(day))
        await monitor.measureNow(udid: phone, now: after(day + 5))
        #expect(usb.reads(phone) == 1)

        usb.hold(phone, at: nil)
        gate.open()
        // The late answer is not used, but the device can be read again.
        try await until { !monitor.isBusy(udid: phone) }
        #expect(usb.reads(phone) == 1)
        #expect(try store.devices().isEmpty)
        await monitor.measureNow(udid: phone, now: after(day + 10))
        #expect(states(monitor) == [phone: .ready])
        let session = try #require(usb.sessions(phone).first)
        #expect(session.reads == 2 && !session.overlapped)
    }

    @Test func hungDeviceWorksAgainAfterItIsPluggedInAnew() async throws {
        let monitor = impatient()
        usb.hold(phone, at: Gate())                     // never opened
        try plugIn()
        await monitor.tick(now: start)
        usb.hold(phone, at: nil)
        usb.plugIn(phone)                               // out only for a moment, between two lists
        await monitor.tick(now: after(5))
        #expect(states(monitor) == [phone: .ready])
        #expect(usb.sessions(phone).map(\.closed) == [1, 0])
    }

    @Test func twoDevicesAreIndependent() async throws {
        try plugIn()
        usb.answer(pad, .needsTrust)
        usb.plugIn(pad)
        await monitor.tick(now: start)
        #expect(monitor.devices.count == 2)
        #expect(states(monitor) == [phone: .ready, pad: .needsTrust])

        usb.answer(phone, .failed)
        usb.answer(pad, .ok(identity(serial: "TESTDEVICE02", model: "iPad13,19"), try reading(cycles: 20)))
        await monitor.tick(now: after(hour))
        #expect(states(monitor) == [phone: .unresponsive, pad: .ready])
        #expect(try rows().map(\.cycleCount) == [109])
        #expect(try rows(serial: "TESTDEVICE02").map(\.cycleCount) == [20])
    }

    @Test func hungDeviceDoesNotDelayAnother() async throws {
        let gate = Gate()
        usb.hold(phone, at: gate)
        try plugIn()
        try plugIn(pad, serial: "TESTDEVICE02", model: "iPad13,19")
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let run = Task { await monitor.run() }
        // The limit is 15 seconds, so that without it nothing below could happen in time.
        #expect(await waits.next() == .seconds(60))
        try await until { try rows(serial: "TESTDEVICE02").count == 1 }
        #expect(states(monitor) == [phone: .reading, pad: .ready])
        // Nor one that comes later.
        try plugIn("TESTUDID03", serial: "TESTDEVICE03")
        try await until { try rows(serial: "TESTDEVICE03").count == 1 }
        #expect(states(monitor)[phone] == .reading)
        run.cancel()
        gate.open()
        await run.value
    }

    @Test func sessionIsKeptUntilUnplugged() async throws {
        try plugIn()
        await monitor.tick(now: start)
        await monitor.tick(now: after(hour))
        await monitor.measureNow(udid: phone, now: after(hour + 5))
        #expect(usb.sessions(phone).map(\.reads) == [3])
        usb.unplug(phone)
        await monitor.tick(now: after(hour + 10))
        usb.plugIn(phone)
        await monitor.tick(now: after(hour + 15))
        #expect(usb.sessions(phone).map(\.reads) == [3, 1])
        #expect(usb.sessions(phone).map(\.closed) == [1, 0])
    }

    // MARK: - When to read

    @Test func readsEveryFiveSecondsOnlyWhileVisible() async throws {
        try plugIn()
        for seconds in [0.0, 60, 3_599] { await monitor.tick(now: after(seconds)) }
        #expect(usb.reads(phone) == 1)
        await monitor.tick(now: after(hour))
        #expect(usb.reads(phone) == 2)
        monitor.isVisible = true
        for seconds in [1.0, 5, 6, 10] { await monitor.tick(now: after(hour + seconds)) }
        #expect(usb.reads(phone) == 4)
        monitor.isVisible = false
        for seconds in [15.0, 70, 3_609] { await monitor.tick(now: after(hour + seconds)) }
        #expect(usb.reads(phone) == 4)
        await monitor.tick(now: after(2 * hour + 10))
        #expect(usb.reads(phone) == 5)
    }

    @Test func callsDuringAReadShareIt() async throws {
        let gate = Gate()
        usb.hold(phone, at: gate)
        try plugIn()
        let tick = Task { await monitor.tick(now: start) }
        await gate.arrival()
        let pressed = Task { await monitor.measureNow(udid: phone, now: after(1)) }
        await monitor.tick(now: after(2))               // nothing to start, so it does not wait
        gate.open()
        await tick.value
        await pressed.value
        #expect(usb.reads(phone) == 1)
        #expect(states(monitor) == [phone: .ready])
        await monitor.measureNow(udid: "TESTUDID09", now: after(3))     // not there
    }

    /// There is no wait yet that the change could end.
    @Test func aChangeDuringTheListIsNotMissed() async throws {
        let gate = Gate()
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        usb.holdNextList(at: gate)
        let run = Task { await monitor.run() }
        await gate.arrival()
        // Again if nobody listens to changes yet.
        try await until {
            try plugIn()
            return monitor.hasChanged
        }
        gate.open()
        #expect(await waits.next() == .seconds(60))
        #expect(monitor.devices.map(\.id) == [phone])
        run.cancel()
        await run.value
    }

    @Test func runFollowsChangesAndVisibility() async throws {
        let waits = FakeWait()
        monitor.pause.wait = waits.wait
        let run = Task { await monitor.run() }
        #expect(await waits.next() == .seconds(60))
        #expect(monitor.devices.isEmpty)
        try plugIn()                                    // ends the wait
        #expect(await waits.next() == .seconds(60))
        #expect(monitor.devices.map(\.id) == [phone])
        monitor.isVisible = true
        #expect(await waits.next() == .seconds(5))
        usb.unplug(phone)
        #expect(await waits.next() == .seconds(5))
        #expect(monitor.devices.isEmpty)
        run.cancel()
        await run.value
    }
}
