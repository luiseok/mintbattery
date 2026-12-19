import Foundation
import History
import Measurement
import Monitoring
import os
import Testing
@testable import MintBattery

private struct Failed: Error {}

@MainActor struct RecordedDevicesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let store: HistoryStore
    private let mac: MacMonitor
    private let usb: USBMonitor
    private let thisMac = DeviceIdentity(
        kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", marketingName: "MacBook Pro (14-inch)",
        osVersion: "27.3.0")

    init() throws {
        store = try .inMemory(appVersion: "1.0.0")
        let reading = try #require(BatteryReading(macProperties: ["CycleCount": 109, "Voltage": 12_000]))
        for (serial, model) in [("TESTDEVICE02", "iPhone16,1"), ("TESTDEVICE03", "")] {
            let phone = DeviceIdentity(kind: .iphone, serial: serial, hardwareModel: model, osVersion: "26.1")
            try store.recordBattery(reading, of: phone, at: start.addingTimeInterval(-1))
        }
        mac = MacMonitor(
            identity: thisMac, battery: OneBattery(reading: reading), osHealth: NoHealth(), storage: NoStorage(),
            store: store, app: .running)
        usb = USBMonitor(source: FakePhones(), store: store, app: .running)
    }

    /// The list after measuring this Mac once.
    private func list(
        delete: (@Sendable (UUID) throws -> Void)? = nil
    ) async throws -> (RecordedDevices, [RecordedDevices.Device]) {
        await mac.measureNow(now: start)
        let devices = RecordedDevices(store: store, mac: mac, usb: usb, delete: delete)
        await devices.refresh()
        return (devices, devices.loaded)
    }

    @Test func devicesAreNamedByTheirType() async throws {
        let (_, list) = try await list()
        #expect(list.map(\.isThisMac).filter(\.self).count == 1)
        #expect(Set(list.map(\.name)) == ["MacBook Pro", "iPhone 15 Pro", "iPhone"])
        #expect(list.thisMac?.name == "MacBook Pro")
    }

    @Test func deletingAnotherDeviceLeavesThisMacAlone() async throws {
        let (devices, before) = try await list()
        let phone = try #require(before.first { $0.name == "iPhone 15 Pro" })
        let revision = mac.historyRevision
        await devices.delete(phone)
        #expect(devices.problem == nil)
        #expect(!devices.isDeleting)
        #expect(devices.loaded.map(\.id) == before.map(\.id).filter { $0 != phone.id })
        #expect(mac.historyRevision == revision)
    }

    @Test func thisMacStartsANewHistory() async throws {
        let (devices, before) = try await list()
        let old = try #require(before.thisMac)
        let revision = mac.historyRevision
        await devices.delete(old)
        #expect(devices.problem == nil)
        #expect(mac.historyRevision > revision)
        let new = try #require(devices.loaded.thisMac)
        #expect(new.id != old.id)
        #expect(try store.batteryHistory(deviceID: old.id).isEmpty)
        #expect(try store.batteryHistory(deviceID: new.id).count == 1)
    }

    /// The store can throw after the records are gone, when only cleaning the file failed.
    @Test func lateErrorIsNotAFailedDeletion() async throws {
        let (devices, before) = try await list { [store] in
            try store.deleteDevice(id: $0)
            throw HistoryError.notCleaned
        }
        let old = try #require(before.thisMac)
        await devices.delete(old)
        #expect(devices.problem == .notCleaned)
        let new = try #require(devices.loaded.thisMac)
        #expect(new.id != old.id)
    }

    @Test func aDeletedDeviceIsGoneEvenIfTheListCannotBeRead() async throws {
        let (devices, before) = try await list { [store] in
            try store.deleteDevice(id: $0)
            try store.close()
        }
        let phone = try #require(before.first { !$0.isThisMac })
        await devices.delete(phone)
        #expect(devices.query.state == .failed)
        #expect(devices.loaded == before.filter { $0 != phone })
    }

    @Test func failedDeletionIsTold() async throws {
        let (devices, before) = try await list { _ in throw Failed() }
        let revision = mac.historyRevision
        await devices.delete(try #require(before.thisMac))
        #expect(devices.problem == .notDeleted)
        #expect(devices.loaded == before)
        #expect(mac.historyRevision == revision)
    }

    @Test func problemEndsWithTheNextDeletion() async throws {
        let fails = OSAllocatedUnfairLock(initialState: true)
        let (devices, before) = try await list { [store] in
            if fails.withLock({ $0 }) { throw Failed() }
            try store.deleteDevice(id: $0)
        }
        await devices.delete(before[0])
        #expect(devices.problem == .notDeleted)
        fails.withLock { $0 = false }
        await devices.delete(before[0])
        #expect(devices.problem == nil)
    }

    @Test func deletesOffTheMainThread() async throws {
        let usedMainThread = OSAllocatedUnfairLock(initialState: true)
        let (devices, before) = try await list { _ in usedMainThread.withLock { $0 = pthread_main_np() != 0 } }
        await devices.delete(before[0])
        #expect(!usedMainThread.withLock { $0 })
    }

    @Test func confirmationNamesTheDeviceAndTheConsequences() async throws {
        let (devices, list) = try await list()
        let thisMac = try #require(list.thisMac)
        let phone = try #require(list.first { !$0.isThisMac })
        #expect(thisMac.confirmationTitle.contains("MacBook Pro"))
        #expect(devices.confirmationMessage(for: thisMac).contains("되돌릴 수 없습니다"))
        #expect(devices.confirmationMessage(for: thisMac).contains("새 기록을 시작합니다"))
        #expect(devices.confirmationMessage(for: phone).contains("되돌릴 수 없습니다"))
        #expect(!devices.confirmationMessage(for: phone).contains("새 기록을 시작합니다"))
    }
}

extension [RecordedDevices.Device] {
    fileprivate var thisMac: RecordedDevices.Device? { first { $0.isThisMac } }
}
