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
    public var osCondition: BatteryCondition?   // Mac only; read from system_profiler, not from the device
    public var fullChargeCapacityMAh: Int?   // AppleRawMaxCapacity
    public var nominalCapacityMAh: Int?
    public var designCapacityMAh: Int?
    public var chargePercent: Int?
    public var voltageMV: Int?
    public var amperageMA: Int?
    public var powerState: PowerState?       // nil when the state cannot be determined

    /// Full charge capacity as a percentage of design capacity. Always an estimate.
    public var estimatedHealthPercent: Double? {
        guard let full = fullChargeCapacityMAh, full > 0,
              let design = designCapacityMAh, design > 0 else { return nil }
        let percent = Double(full) / Double(design) * 100
        // A new battery can exceed its design capacity; far beyond that is a bad read.
        return percent <= 150 ? percent : nil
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
        // `containers` is ordered by precedence; the first entry is the top level.
        let all = containers.compactMap { $0 }
        if Self.bool(power["BatteryInstalled"]) == false { return nil }

        func integer(_ key: String, signed: Bool = false, where isValid: (Int) -> Bool = { _ in true }) -> Int? {
            all.lazy.compactMap { Self.integer($0[key], signed: signed) }.first(where: isValid)
        }
        func flag(_ key: String) -> Bool? {
            all.lazy.compactMap { Self.bool($0[key]) }.first
        }

        self.source = source
        designCapacityMAh = integer("DesignCapacity", where: Self.isCapacity)
        nominalCapacityMAh = integer("NominalChargeCapacity", where: Self.isCapacity)
        fullChargeCapacityMAh = fullChargeSources.lazy
            .flatMap { dict, keys in keys.lazy.compactMap { Self.integer(dict?[$0], signed: false) } }
            .first(where: Self.isCapacity)
        cycleCount = integer("CycleCount") { $0 != Self.invalidRead }
        voltageMV = integer("Voltage") { $0 > 0 && $0 != Self.invalidRead }
        amperageMA = integer("Amperage", signed: true)
        chargePercent = all.lazy.compactMap(Self.chargePercent).first
        batterySerial = all.lazy
            .compactMap { $0["Serial"] as? String }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        osHealthPercent = healthContainers.lazy
            .compactMap { ($0?["LifetimeData"] as? [String: Any])?["NccpFiltered"] }
            .compactMap { Self.integer($0, signed: false) }
            .first { (1...100).contains($0) }

        let charging = flag("IsCharging")
        let external = flag("ExternalConnected")
        let fully = flag("FullyCharged")
        if external == true && fully == true {
            powerState = .full
        } else if charging == true {
            powerState = .charging
        } else if external == true {
            powerState = .pluggedNotCharging
        } else if external == false {
            powerState = .onBattery
        } else {
            powerState = nil
        }

        guard designCapacityMAh != nil || nominalCapacityMAh != nil || fullChargeCapacityMAh != nil
                || chargePercent != nil || cycleCount != nil || osHealthPercent != nil else { return nil }
    }

    /// The firmware reports 0xFFFF when a read failed.
    private static let invalidRead = 0xFFFF

    private static func isCapacity(_ value: Int) -> Bool { value > 0 && value != invalidRead }

    /// `CurrentCapacity` is a percent when `MaxCapacity` is 100 or absent, and a raw
    /// value relative to `MaxCapacity` otherwise. Unusable values are nil so the
    /// lookup moves on to the next container.
    private static func chargePercent(in dict: [String: Any]) -> Int? {
        guard let current = integer(dict["CurrentCapacity"], signed: false) else { return nil }
        let percent: Double
        if let max = integer(dict["MaxCapacity"], signed: false), max > 0, max != 100 {
            percent = (Double(current) / Double(max) * 100).rounded()
        } else {
            percent = Double(current)
        }
        // Range-check before converting: Int(Double) traps on huge device-supplied values.
        return (0...100).contains(percent) ? Int(percent) : nil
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

    /// A real boolean, or the number 0 or 1 (macOS 27.3 stores some flags that way).
    private static func bool(_ raw: Any?) -> Bool? {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        switch integer(raw, signed: false) {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }
}
