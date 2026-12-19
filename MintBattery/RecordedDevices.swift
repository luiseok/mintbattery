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
    /// The records of the devices that were connected since the app started, by UDID. They stay
    /// known after a device is unplugged, and while it is locked.
    private var known: [String: UUID] = [:]
    private let deleteRecords: @Sendable (UUID) throws -> Void

    /// Tests replace `delete` to make it fail.
    init(store: HistoryStore, mac: MacMonitor, usb: USBMonitor, delete: (@Sendable (UUID) throws -> Void)? = nil) {
        self.store = store
        self.mac = mac
        self.usb = usb
        deleteRecords = delete ?? { try store.deleteDevice(id: $0) }
    }

    func refresh() async {
        await query.run { [store, identity = mac.identity] in
            let thisMac = try store.deviceID(of: identity)
            let records = try store.devices()
            let names = DeviceNaming.pastDeviceNames(records.filter { $0.id != thisMac })
            return records.map {
                Device(record: $0, name: names[$0.id] ?? Formatting.deviceName(identity), isThisMac: $0.id == thisMac)
            }
        }
        if case .loaded(let devices) = query.state { loaded = devices }
        for connected in usb.devices { known[connected.id] = device(of: connected)?.id }
    }

    /// Those that are neither this Mac nor connected.
    var past: [Device] {
        let connected = usb.devices.compactMap { device(of: $0)?.id }
        return loaded.filter { !$0.isThisMac && !connected.contains($0.id) }
    }

    func device(knownAs udid: String) -> Device? { known[udid].flatMap { id in loaded.first { $0.id == id } } }

    func connection(of device: Device) -> ConnectedDevice? { usb.devices.first { self.device(of: $0)?.id == device.id } }

    private func device(of connected: ConnectedDevice) -> Device? {
        guard let identity = connected.identity else { return device(knownAs: connected.id) }
        return loaded.first { $0.record.serial == identity.serial && $0.record.kind == identity.kind }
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
