import Foundation
import IOKit
import SystemConfiguration

public enum DeviceKind: String, Sendable {
    case mac, iphone, ipad

    /// From what a device calls its model. Nil for other kinds, such as an iPod touch.
    init?(iosModel model: String) {
        if model.hasPrefix("iPhone") { self = .iphone } else if model.hasPrefix("iPad") { self = .ipad } else { return nil }
    }
}

public struct DeviceIdentity: Equatable, Sendable {
    public let kind: DeviceKind
    public var serial: String?
    public var hardwareModel: String        // "Mac15,6"
    public var marketingName: String?       // display only, never stored
    public var deviceName: String?          // display only, never stored
    public var chip: String?
    public var memoryBytes: Int64?
    public var storageBytes: Int64?
    /// What an iPhone or iPad says about its storage. For a Mac, `StorageReading` has it.
    public var storageModel: String?
    public var storageManufacturer: String?
    /// Whether the product can use cellular networks, not whether it does. Nil for a Mac.
    public var isCellular: Bool?
    public var osVersion: String

    /// Without a marketing name, the one of the hardware model is used if it is known.
    public init(
        kind: DeviceKind, serial: String? = nil, hardwareModel: String, marketingName: String? = nil,
        deviceName: String? = nil, chip: String? = nil, memoryBytes: Int64? = nil,
        storageBytes: Int64? = nil, storageModel: String? = nil, storageManufacturer: String? = nil,
        isCellular: Bool? = nil, osVersion: String
    ) {
        self.kind = kind
        self.serial = serial
        self.hardwareModel = hardwareModel
        self.marketingName = marketingName ?? Self.marketingName(of: hardwareModel)
        self.deviceName = deviceName
        self.chip = chip
        self.memoryBytes = memoryBytes
        self.storageBytes = storageBytes
        self.storageModel = storageModel
        self.storageManufacturer = storageManufacturer
        self.isCellular = isCellular
        self.osVersion = osVersion
    }

    /// From what an iPhone or iPad says about itself, with the keys of lockdown. Nil for other
    /// kinds of devices, and if the model or the version is missing.
    public init?(iosProperties properties: [String: Any]) {
        func text(_ key: String, _ usable: (String?) -> String?) -> String? { usable(properties[key] as? String) }
        guard let model = text("ProductType", DeviceText.other), let kind = DeviceKind(iosModel: model),
              let version = text("ProductVersion", DeviceText.other) else { return nil }
        self.init(
            kind: kind, serial: text("SerialNumber", DeviceText.serial), hardwareModel: model,
            deviceName: text("DeviceName", DeviceText.other), osVersion: version)
    }

    public mutating func add(_ details: DeviceDetails) {
        storageBytes = details.storageBytes
        storageModel = details.storageModel
        storageManufacturer = details.storageManufacturer
        isCellular = details.isCellular
    }

    /// Whether a device with these properties says that it is neither an iPhone nor an iPad.
    public static func isOtherKind(iosProperties properties: [String: Any]) -> Bool {
        DeviceText.other(properties["ProductType"] as? String).map { DeviceKind(iosModel: $0) == nil } ?? false
    }

    public static func thisMac() -> DeviceIdentity {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceIdentity(
            kind: .mac,
            serial: platformString("IOPlatformSerialNumber"),
            hardwareModel: sysctlString("hw.model") ?? "",
            marketingName: productName(),
            // The local computer name from SystemConfiguration; no network lookup.
            deviceName: SCDynamicStoreCopyComputerName(nil, nil) as String?,
            chip: sysctlString("machdep.cpu.brand_string"),
            memoryBytes: sysctlInt64("hw.memsize"),
            storageBytes: startupDiskBytes(),
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return nonBlank(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    private static func sysctlInt64(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return value
    }

    private static func platformString(_ key: String) -> String? {
        withIOService(matching: "IOPlatformExpertDevice") { service in
            let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue()
            return (value as? String).flatMap(nonBlank)
        }
    }

    /// `product-name` is a NUL-terminated byte string under `IODeviceTree:/product`.
    private static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        return nonBlank(String(decoding: data.prefix { $0 != 0 }, as: UTF8.self))
    }

    /// Total capacity of the startup volume. On APFS this is the size of the whole
    /// internal container (what `diskutil info /` reports as TotalSize), not free space.
    private static func startupDiskBytes() -> Int64? {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey])
        return values?.volumeTotalCapacity.flatMap { $0 > 0 ? Int64($0) : nil }
    }

    static func nonBlank(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}

/// What an iPhone or iPad is asked apart from its battery, because it hardly ever changes. See
/// `DeviceIdentity`.
public struct DeviceDetails: Equatable, Sendable {
    public var storageBytes: Int64?
    public var storageModel: String?
    public var storageManufacturer: String?
    public var isCellular: Bool?

    public init(
        storageBytes: Int64? = nil, storageModel: String? = nil, storageManufacturer: String? = nil,
        isCellular: Bool? = nil
    ) {
        self.storageBytes = storageBytes
        self.storageModel = storageModel
        self.storageManufacturer = storageManufacturer
        self.isCellular = isCellular
    }

    /// What is known after `next` was read: the last value of each that was read. But nothing about
    /// the storage from before a change, because that can be of another storage.
    public func followed(by next: DeviceDetails) -> DeviceDetails {
        func differs<T: Equatable>(_ old: T?, _ new: T?) -> Bool { old != nil && new != nil && old != new }
        var known = next
        known.isCellular = next.isCellular ?? isCellular
        if differs(storageModel, next.storageModel) || differs(storageManufacturer, next.storageManufacturer)
            || differs(storageBytes, next.storageBytes) { return known }
        known.storageModel = next.storageModel ?? storageModel
        known.storageManufacturer = next.storageManufacturer ?? storageManufacturer
        known.storageBytes = next.storageBytes ?? storageBytes
        return known
    }

    public var isComplete: Bool {
        storageBytes != nil && storageModel != nil && storageManufacturer != nil && isCellular != nil
    }

    /// With the keys of `mb_usb_read_details`. A capacity counts from 1 GB to 1,000 TB.
    public init(iosProperties properties: [String: Any]) {
        storageBytes = (properties["TotalDiskCapacity"] as? NSNumber).flatMap { Int64(exactly: $0) }
            .flatMap { (1_000_000_000...1_000_000_000_000_000).contains($0) ? $0 : nil }
        storageModel = DeviceText.other(properties["Model"] as? String)
        storageManufacturer = DeviceText.other(properties["Manufacturer"] as? String)
        isCellular = properties["TelephonyCapability"] as? Bool
    }
}
