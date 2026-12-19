import Foundation
import IOKit

public protocol MacBatteryReading: Sendable { func read() -> BatteryReading? }

/// Reads this Mac's battery from the IOKit `AppleSmartBattery` service.
/// Returns nil on a Mac without a battery or when the service cannot be read.
public struct MacBatteryReader: MacBatteryReading {
    public init() {}

    public func read() -> BatteryReading? {
        withIOService(matching: "AppleSmartBattery") { service in
            var propertiesRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let properties = propertiesRef?.takeRetainedValue() as? [String: Any] else { return nil }
            return BatteryReading(macProperties: properties)
        }
    }
}

/// Runs `body` with the first IOKit service matching `name` and releases it afterwards.
func withIOService<T>(matching name: String, _ body: (io_object_t) -> T?) -> T? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    guard service != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(service) }
    return body(service)
}
