import Foundation
import History
import Measurement

/// The health to show for a battery, and when it was read.
public struct HealthValue: Equatable, Sendable {
    public enum Origin: Sendable { case os, estimated }
    public let percent: Double
    public let origin: Origin
    public let checkedAt: Date

    /// What the OS reported, or else the estimate.
    static func reported(
        _ health: HealthValue?, orEstimatedFrom reading: BatteryReading?, at now: Date
    ) -> HealthValue? {
        if let health, health.origin == .os { return health }
        return reading?.estimatedHealthPercent.map { HealthValue(percent: $0, origin: .estimated, checkedAt: now) }
    }
}

/// Whether a value differs from the last known one. A value that could not be read does not.
func isChange<T: Equatable>(_ new: T?, from known: inout T?) -> Bool {
    guard let new else { return false }
    defer { known = new }
    return known != nil && known != new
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
