import Foundation
import History
import Measurement
import Monitoring
import os
import Testing
@testable import MintBattery

/// Devices that answer at once.
final class FakePhones: USBDeviceSource {
    private struct Session: USBSession {
        let result: USBReadResult
        let reads: OSAllocatedUnfairLock<Int>
        func read() async -> USBReadResult {
            reads.withLock { $0 += 1 }
            return result
        }
        func readDetails() async -> DeviceDetails? { nil }
        func close() {}
    }

    /// Of all devices.
    let reads = OSAllocatedUnfairLock(initialState: 0)
    private let state = OSAllocatedUnfairLock<[(attachment: USBAttachment, result: USBReadResult)]>(initialState: [])

    func plugIn(_ udid: String, _ result: USBReadResult) {
        state.withLock { $0.append((USBAttachment(udid: udid, connection: 1), result)) }
    }

    func unplug(_ udid: String) { state.withLock { $0.removeAll { $0.attachment.udid == udid } } }

    func attachedDevices() async -> [USBAttachment]? { state.withLock { $0.map(\.attachment) } }
    func session(for attachment: USBAttachment) -> any USBSession {
        Session(result: state.withLock { $0.first { $0.attachment == attachment }?.result } ?? .failed, reads: reads)
    }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
}

/// What the window makes of devices that come and go.
@MainActor struct ConnectedDevicesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let phones = FakePhones()
    private let model: AppModel
    private let recorded: RecordedDevices

    init() throws {
        let battery = OneBattery(reading: try #require(BatteryReading(macProperties: ["CycleCount": 200])))
        model = AppModel(battery: battery, osHealth: NoHealth(), storage: NoStorage(), usb: phones) {
            try .inMemory(appVersion: "1.0.0")
        }
        recorded = try #require(model.recorded)
    }

    private func phone(_ serial: String = "TESTDEVICE01", name: String? = "Test Phone") throws -> USBReadResult {
        .ok(
            DeviceIdentity(kind: .iphone, serial: serial, hardwareModel: "iPhone16,1", deviceName: name, osVersion: "26.1"),
            try #require(BatteryReading(iosProperties: ["CycleCount": 109], pack: nil)))
    }

    /// What `run()` and the window do after a change.
    private func update(after seconds: TimeInterval = 0) async {
        await model.usb.tick(now: start.addingTimeInterval(seconds))
        await recorded.refresh()
    }

    @Test func aDeviceIsConnectedOrPast() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        #expect(model.usb.devices.map(model.name) == ["Test Phone"])
        #expect(recorded.past.isEmpty)

        phones.unplug("TESTUDID01")
        await update(after: 5)
        #expect(recorded.past.map(\.name) == ["iPhone 15 Pro"])     // its own name was not kept
    }

    @Test func thisMacIsNeverPast() async {
        await model.measureNow()
        await recorded.refresh()
        #expect(recorded.past.isEmpty)
    }

    @Test func theSelectionStaysWithTheDevice() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        model.selection = .connected(udid: "TESTUDID01")
        #expect(model.shown == .connected(udid: "TESTUDID01"))
        #expect(model.title == "Test Phone")

        phones.unplug("TESTUDID01")
        await update(after: 5)
        let past = try #require(recorded.past.first)
        #expect(model.shown == .past(past.id))
        #expect(model.title == "iPhone 15 Pro")

        model.selection = .past(past.id)
        phones.plugIn("TESTUDID01", try phone())
        await update(after: 10)
        #expect(model.shown == .connected(udid: "TESTUDID01"))
    }

    /// Until it is read, or when it is locked, only earlier connections tell which device it is.
    @Test func aKnownDeviceIsNotListedTwiceWhileLocked() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        phones.unplug("TESTUDID01")
        await update(after: 5)
        phones.plugIn("TESTUDID01", .needsTrust)
        await update(after: 10)
        #expect(recorded.past.isEmpty)
        #expect(model.usb.devices.map(model.name) == ["iPhone 15 Pro"])
    }

    @Test func aFailedQueryForgetsNothing() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        model.selection = .connected(udid: "TESTUDID01")
        let device = try #require(recorded.loaded.first)

        try model.store?.close()
        await update(after: 5)
        #expect(recorded.query.state == .failed)
        #expect(recorded.past.isEmpty)
        #expect(recorded.connection(of: device)?.id == "TESTUDID01")
        phones.unplug("TESTUDID01")
        await update(after: 10)
        #expect(recorded.past == [device])
        #expect(model.shown == .past(device.id))
        phones.plugIn("TESTUDID01", .needsTrust)
        await update(after: 15)
        #expect(recorded.past.isEmpty)
        #expect(model.usb.devices.map(model.name) == ["iPhone 15 Pro"])
    }

    @Test func withoutRecordsThisMacIsShownInstead() async throws {
        phones.plugIn("TESTUDID01", .needsTrust)
        await update()
        model.selection = .connected(udid: "TESTUDID01")
        #expect(model.shown == .connected(udid: "TESTUDID01"))
        phones.unplug("TESTUDID01")
        await update(after: 5)
        #expect(model.shown == .thisMac)
        model.selection = .past(UUID())
        #expect(model.shown == .thisMac)
    }

    @Test func namesOfDevices() async throws {
        phones.plugIn("TESTUDID01", try phone("TESTDEVICE01", name: nil))
        phones.plugIn("TESTUDID02", .needsTrust)
        await update()
        let names = Dictionary(uniqueKeysWithValues: model.usb.devices.map { ($0.id, model.name(of: $0)) })
        #expect(names["TESTUDID01"] == "iPhone 15 Pro")
        #expect(names["TESTUDID02"]?.isEmpty == false)
        #expect(names["TESTUDID02"]?.contains("TESTUDID") == false)
    }

    @Test func onlyMacsHaveAnAnalysis() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        model.tab = .analysis
        model.selection = .connected(udid: "TESTUDID01")
        #expect(model.tabs == [.status, .history])
        #expect(model.tab == .status)
        model.selection = .thisMac
        #expect(model.tab == .analysis)
    }

    @Test func theButtonMeasuresTheShownDevice() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        model.selection = .connected(udid: "TESTUDID01")
        let before = phones.reads.withLock { $0 }
        await model.measureNow()
        #expect(phones.reads.withLock { $0 } == before + 1)
        #expect(model.mac.battery == nil)
    }

    @Test func devicesFollowTheWindowAndThePopup() {
        model.isWindowVisible = true
        model.isPopupOpen = true
        model.isWindowVisible = false
        #expect(model.usb.isVisible)
        model.isPopupOpen = false
        #expect(!model.usb.isVisible)
    }

    @Test func recordsOfDevicesAreShownAndMissingOnesTold() async throws {
        model.isWindowVisible = true
        let before = try #require(model.revisionToShow)
        phones.plugIn("TESTUDID01", try phone())
        await update()
        #expect(try #require(model.revisionToShow) > before)

        try model.store?.close()
        for second in 1...3 { await model.usb.measureNow(udid: "TESTUDID01", now: start.addingTimeInterval(Double(second))) }
        #expect(model.recordingProblem != nil)
    }

    @Test func deletingAConnectedDeviceStartsANewHistory() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        let old = try #require(recorded.loaded.first)
        #expect(recorded.confirmationMessage(for: old).contains("새 기록을 시작합니다"))
        await recorded.delete(old)
        let new = try #require(recorded.loaded.first)
        #expect(new.id != old.id)
        #expect(try model.store?.batteryHistory(deviceID: new.id).count == 1)
        #expect(recorded.past.isEmpty)
    }

    /// Also if it was chosen while it was not connected: its records have a new ID afterwards.
    @Test func theWindowStaysWithAConnectedDeviceWhoseRecordsAreDeleted() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        phones.unplug("TESTUDID01")
        await update(after: 5)
        let past = try #require(recorded.past.first)
        model.selection = .past(past.id)
        phones.plugIn("TESTUDID01", try phone())
        await update(after: 10)
        await model.deleteRecords(of: past)
        #expect(model.shown == .connected(udid: "TESTUDID01"))

        phones.unplug("TESTUDID01")
        await update(after: 15)
        let new = try #require(recorded.past.first)
        #expect(new.id != past.id)
        #expect(model.shown == .past(new.id))
    }

    @Test func deletingAPastDeviceRemovesIt() async throws {
        phones.plugIn("TESTUDID01", try phone())
        await update()
        phones.unplug("TESTUDID01")
        await update(after: 5)
        let past = try #require(recorded.past.first)
        model.selection = .past(past.id)
        #expect(!recorded.confirmationMessage(for: past).contains("새 기록을 시작합니다"))
        await model.deleteRecords(of: past)
        #expect(recorded.past.isEmpty)
        #expect(model.shown == .thisMac)
    }

    /// The history of a phone never shows up for another device.
    @Test func historyIsThatOfTheDevice() async throws {
        await model.measureNow()
        phones.plugIn("TESTUDID01", try phone())
        await update()
        let store = try #require(model.store)
        func cycles(of item: SidebarItem) throws -> [Int?] {
            model.selection = item
            return try HistoryContent.read(store, model.shownHistory, now: .now).battery
                .map(\.record.measurement.cycleCount)
        }
        #expect(try cycles(of: .thisMac) == [200])
        #expect(try cycles(of: .connected(udid: "TESTUDID01")) == [109])

        phones.unplug("TESTUDID01")
        await update(after: 5)
        #expect(try cycles(of: .past(try #require(recorded.past.first).id)) == [109])

        phones.plugIn("TESTUDID01", .needsTrust)        // known from before
        phones.plugIn("TESTUDID02", .needsTrust)
        await update(after: 10)
        #expect(try cycles(of: .connected(udid: "TESTUDID01")) == [109])
        #expect(try cycles(of: .connected(udid: "TESTUDID02")) == [])
    }

    /// `THIRD_PARTY_NOTICES.md` says that they are there, for everybody who wants to replace them.
    @Test func librariesAreInTheApp() throws {
        let frameworks = try #require(Bundle.main.privateFrameworksURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: frameworks.path)
        // Xcode 26 puts its own for the tests there, too.
        #expect(Set(files.filter { $0.hasSuffix(".dylib") && !$0.hasPrefix("libXCTest") }) == [
            "libcrypto.3.dylib", "libimobiledevice-1.0.6.dylib", "libimobiledevice-glue-1.0.0.dylib",
            "libplist-2.0.12.dylib", "libssl.3.dylib", "libusbmuxd-2.0.7.dylib",
        ])
    }
}
