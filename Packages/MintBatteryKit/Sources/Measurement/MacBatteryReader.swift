import Foundation
import IOKit.pwr_mgt

public enum MacBatteryResult: Equatable, Sendable {
    case reading(BatteryReading)
    case noBattery
    /// Says nothing about whether there is a battery.
    case failed
}

public protocol MacBatteryReading: Sendable { func read() -> MacBatteryResult }

/// Reads this Mac's battery from the IOKit `AppleSmartBattery` service. Without a battery, the
/// service does not exist or says so.
public struct MacBatteryReader: MacBatteryReading {
    public init() {}

    public func read() -> MacBatteryResult {
        withIOService(matching: "AppleSmartBattery") { service in
            var propertiesRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let properties = propertiesRef?.takeRetainedValue() as? [String: Any] else { return .failed }
            return Self.result(properties)
        } ?? .noBattery
    }

    static func result(_ properties: [String: Any]) -> MacBatteryResult {
        if let reading = BatteryReading(macProperties: properties) { return .reading(reading) }
        return BatteryReading.bool(properties[kIOPMPSBatteryInstalledKey]) == false ? .noBattery : .failed
    }
}

/// Runs `body` with the first IOKit service matching `name` and releases it afterwards.
func withIOService<T>(matching name: String, _ body: (io_object_t) -> T?) -> T? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    guard service != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(service) }
    return body(service)
}
