import Foundation
import History
import Measurement

/// The health to show for a battery, and when it was read.
public struct HealthValue: Equatable, Sendable {
    public enum Origin: Sendable { case os, estimated }
    public let percent: Double
    public let origin: Origin
    public let checkedAt: Date
}

extension HistoryStore {
    /// The last health the OS reported before the app started or the device was connected. Look
    /// it up every time, because a serial number read later can show that it belongs to an
    /// earlier battery. When that fails, what is `shown` stays.
    func storedHealth(
        of device: DeviceIdentity, batterySerial: String?, insteadOf shown: HealthValue?
    ) async -> HealthValue? {
        let lookup = await offMainActor {
            Result { try self.lastKnownOSHealth(of: device, batterySerial: batterySerial) }
        }
        guard case .success(let known) = lookup else { return shown }
        guard let known else { return shown?.origin == .os ? nil : shown }
        return HealthValue(percent: Double(known.percent), origin: .os, checkedAt: known.reportedAt)
    }
}
