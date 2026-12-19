import CoreFoundation
import Foundation

public enum MeasurementSource: String, Sendable { case macLocal = "mac_local", usbIOS = "usb_ios" }

public enum PowerState: Sendable { case charging, full, pluggedNotCharging, onBattery }

/// One battery measurement. A value that could not be read is `nil`, never 0.
public struct BatteryReading: Equatable, Sendable {
    public let source: MeasurementSource
    public var batterySerial: String?
    public var cycleCount: Int?
    public var osHealthPercent: Int?
    public var fullChargeCapacityMAh: Int?   // AppleRawMaxCapacity
    public var nominalCapacityMAh: Int?
    public var designCapacityMAh: Int?
    public var chargePercent: Int?
    public var voltageMV: Int?
    public var amperageMA: Int?
    public var powerState: PowerState?       // nil when none of the three power keys exist

    /// Full charge capacity as a percentage of design capacity. Always an estimate.
    public var estimatedHealthPercent: Double? {
        guard let full = fullChargeCapacityMAh, full > 0,
              let design = designCapacityMAh, design > 0 else { return nil }
        return Double(full) / Double(design) * 100
    }

    public init?(macProperties: [String: Any]) {
        let batteryData = macProperties["BatteryData"] as? [String: Any]
        self.init(
            source: .macLocal, containers: [macProperties, batteryData], healthContainers: [],
            fullChargeSources: [(macProperties, ["AppleRawMaxCapacity"]), (batteryData, ["AppleRawMaxCapacity"])],
            power: macProperties)
    }

    public init?(iosProperties: [String: Any], pack: [String: Any]?) {
        let batteryData = iosProperties["BatteryData"] as? [String: Any]
        let packData = pack?["BatteryData"] as? [String: Any]
        // Lookup order: top level, BatteryData, pack BatteryData, pack top level.
        // A top-level FullChargeCapacity can be a percentage on iPads, so that key
        // is only read from BatteryData dictionaries.
        let raw = ["AppleRawMaxCapacity"]
        let withFull = ["AppleRawMaxCapacity", "FullChargeCapacity"]
        self.init(
            source: .usbIOS, containers: [iosProperties, batteryData, packData, pack],
            healthContainers: [batteryData, packData],
            fullChargeSources: [(iosProperties, raw), (batteryData, withFull), (packData, withFull), (pack, raw)],
            power: iosProperties)
    }

    private init?(
        source: MeasurementSource, containers: [[String: Any]?], healthContainers: [[String: Any]?],
        fullChargeSources: [([String: Any]?, [String])], power: [String: Any]
    ) {
        let all = containers.compactMap { $0 }

        func value(_ key: String, signed: Bool = false) -> Int? {
            all.lazy.compactMap { Self.integer($0[key], signed: signed) }.first
        }
        func positive(_ key: String) -> Int? {
            all.lazy.compactMap { Self.integer($0[key], signed: false) }.first { $0 > 0 }
        }

        self.source = source
        designCapacityMAh = positive("DesignCapacity")
        nominalCapacityMAh = positive("NominalChargeCapacity")
        fullChargeCapacityMAh = fullChargeSources.lazy
            .flatMap { dict, keys in keys.lazy.compactMap { Self.integer(dict?[$0], signed: false) } }
            .first { $0 > 0 }
        cycleCount = value("CycleCount")
        voltageMV = value("Voltage")
        amperageMA = value("Amperage", signed: true)
        chargePercent = value("CurrentCapacity").flatMap { (0...100).contains($0) ? $0 : nil }
        batterySerial = all.lazy.compactMap { $0["Serial"] as? String }.first
        osHealthPercent = healthContainers.lazy
            .compactMap { ($0?["LifetimeData"] as? [String: Any])?["NccpFiltered"] }
            .compactMap { Self.integer($0, signed: false) }
            .first { (0...100).contains($0) }

        let charging = power["IsCharging"] as? Bool
        let external = power["ExternalConnected"] as? Bool
        let fully = power["FullyCharged"] as? Bool
        if charging == nil && external == nil && fully == nil {
            powerState = nil
        } else if external == true && fully == true {
            powerState = .full
        } else if charging == true {
            powerState = .charging
        } else if external == true {
            powerState = .pluggedNotCharging
        } else {
            powerState = .onBattery
        }

        guard designCapacityMAh != nil || nominalCapacityMAh != nil || fullChargeCapacityMAh != nil
                || chargePercent != nil || cycleCount != nil else { return nil }
    }

    /// IORegistry integers can arrive as unsigned 64-bit two's complement, so signed
    /// fields are reinterpreted. Booleans, floats and strings are not integers.
    private static func integer(_ raw: Any?, signed: Bool) -> Int? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              CFNumberIsFloatType(number) == false else { return nil }
        let value = Int(truncatingIfNeeded: number.int64Value)
        return value < 0 && !signed ? nil : value
    }
}
