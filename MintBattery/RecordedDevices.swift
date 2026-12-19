import Foundation
import History
import Measurement
import Monitoring
import Observation

/// The devices that have records, and the deletion of these records.
@MainActor @Observable final class RecordedDevices {
    struct Device: Identifiable, Equatable, Sendable {
        let id: UUID
        let name: String
        let lastSeenAt: Date
        let isThisMac: Bool

        var confirmationTitle: String { String(localized: "\(name)의 기록을 삭제하시겠습니까?") }

        var confirmationMessage: String {
            let consequence = String(localized: "이 기기의 기록을 모두 삭제합니다. 삭제한 기록은 되돌릴 수 없습니다.")
            guard isThisMac else { return consequence }
            return consequence + " " + String(localized: "앱은 계속 측정하며 새 기록을 시작합니다.")
        }
    }

    enum Problem {
        case notDeleted
        /// The records are gone, but their traces may still be in the file.
        case notCleaned
        case unknown
    }

    let query = Query<[Device]>()
    private(set) var isDeleting = false
    private(set) var problem: Problem?

    private let store: HistoryStore
    private let mac: MacMonitor
    private let deleteRecords: @Sendable (UUID) throws -> Void

    /// Tests replace `delete` to make it fail.
    init(store: HistoryStore, mac: MacMonitor, delete: (@Sendable (UUID) throws -> Void)? = nil) {
        self.store = store
        self.mac = mac
        deleteRecords = delete ?? { try store.deleteDevice(id: $0) }
    }

    func refresh() async {
        await query.run { [store, identity = mac.identity] in
            let thisMac = try store.deviceID(of: identity)
            return try store.devices().map { record in
                let isThisMac = record.id == thisMac
                return Device(
                    id: record.id, name: isThisMac ? Formatting.deviceName(identity) : Formatting.deviceName(record),
                    lastSeenAt: record.lastSeenAt, isThisMac: isThisMac)
            }
        }
    }

    func delete(_ device: Device) async {
        guard !isDeleting else { return }
        isDeleting = true
        problem = nil
        let succeeded = await Self.offMainActor { [deleteRecords] in (try? deleteRecords(device.id)) != nil }
        await refresh()
        isDeleting = false
        // An error can also come after the records are gone, so the list decides.
        let isLeft: Bool? = if case .loaded(let devices) = query.state {
            devices.contains { $0.id == device.id }
        } else { nil }
        if !succeeded { problem = isLeft.map { $0 ? .notDeleted : .notCleaned } ?? .unknown }
        if device.isThisMac && isLeft != true {
            await mac.startNewHistory(now: .now)
            await refresh()
        }
    }

    @concurrent private nonisolated static func offMainActor<T: Sendable>(_ body: @Sendable () -> T) async -> T { body() }
}
