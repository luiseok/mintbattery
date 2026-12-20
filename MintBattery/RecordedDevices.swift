import Foundation
import History
import Measurement
import Monitoring
import Observation

/// The devices that have records, and the deletion of these records.
@MainActor @Observable final class RecordedDevices {
    struct Device: Identifiable, Equatable, Sendable {
        let record: DeviceRecord
        let name: String
        let isThisMac: Bool

        var id: UUID { record.id }
        var confirmationTitle: String { String(localized: "\(name)의 기록을 삭제하시겠습니까?") }
    }

    enum Problem {
        case notDeleted
        /// The records are gone, but their traces may still be in the file.
        case notCleaned
    }

    let query = Query<[Device]>()
    /// What the last query that worked found. Empty before that.
    private(set) var loaded: [Device] = []
    private(set) var isDeleting = false
    private(set) var problem: Problem?

    private let store: HistoryStore
    private let mac: MacMonitor
    private let usb: USBMonitor
    private let deleteRecords: @Sendable (UUID) throws -> Void

    /// Tests replace `delete` to make it fail.
    init(store: HistoryStore, mac: MacMonitor, usb: USBMonitor, delete: (@Sendable (UUID) throws -> Void)? = nil) {
        self.store = store
        self.mac = mac
        self.usb = usb
        deleteRecords = delete ?? { try store.deleteDevice(id: $0) }
    }

    func refresh() async {
        let isNewest = await query.run { [store, identity = mac.identity] in
            let thisMac = try store.deviceID(of: identity)
            let records = try store.devices()
            let names = DeviceNaming.pastDeviceNames(records.filter { $0.id != thisMac })
            return records.map {
                Device(record: $0, name: names[$0.id] ?? Formatting.deviceName(identity), isThisMac: $0.id == thisMac)
            }
        }
        // Otherwise the state can still list a device that was deleted meanwhile.
        if isNewest, case .loaded(let devices) = query.state { loaded = devices }
    }

    /// Those that are neither this Mac nor connected.
    var past: [Device] {
        let connected = usb.devices.compactMap { device(udid: $0.id)?.id }
        return loaded.filter { !$0.isThisMac && !connected.contains($0.id) }
    }

    /// The records of a device that was read since the app started, also if it is unplugged or
    /// locked now.
    func device(udid: String) -> Device? {
        guard let identity = usb.identities[udid] else { return nil }
        return loaded.first { $0.record.serial == identity.serial && $0.record.kind == identity.kind }
    }

    func connection(of device: Device) -> ConnectedDevice? {
        usb.devices.first { self.device(udid: $0.id)?.id == device.id }
    }

    func confirmationMessage(for device: Device) -> String {
        let consequence = String(localized: "이 기기의 기록을 모두 삭제합니다. 삭제한 기록은 되돌릴 수 없습니다.")
        guard device.isThisMac || connection(of: device) != nil else { return consequence }
        return consequence + " " + String(localized: "삭제 후에도 측정을 계속하며 새 기록을 시작합니다.")
    }

    func delete(_ device: Device) async {
        guard !isDeleting else { return }
        isDeleting = true
        problem = nil
        let connection = connection(of: device)
        let outcome: Problem? = await offMainActor { [deleteRecords] in
            do {
                try deleteRecords(device.id)
                return nil
            } catch HistoryError.notCleaned {
                return .notCleaned
            } catch {
                return .notDeleted
            }
        }
        problem = outcome
        if outcome != .notDeleted { loaded.removeAll { $0.id == device.id } }    // also if the query fails
        await refresh()
        isDeleting = false
        guard outcome != .notDeleted else { return }
        if device.isThisMac {
            await mac.startNewHistory(now: .now)
        } else if let connection {
            await usb.startNewHistory(udid: connection.id, now: .now)
        } else {
            return
        }
        await refresh()
    }
}
