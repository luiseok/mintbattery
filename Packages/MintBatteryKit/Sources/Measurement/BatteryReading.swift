import Foundation

public enum MeasurementSource: String, Sendable { case macLocal = "mac_local", usbIOS = "usb_ios" }

public enum PowerState: Sendable { case charging, full, pluggedNotCharging, onBattery }

/// What one read of a battery gave. A value that could not be read is `nil`, never 0.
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
    /// When the OS values were read, if that was not together with the rest.
    private(set) var osReportedAt: Date?
    /// What the values above were made of, by the dictionary it was read from.
    var raw: [String: RawValue]

    /// Full charge capacity as a percentage of design capacity. Always an estimate.
    public var estimatedHealthPercent: Double? {
        Self.estimatedHealthPercent(full: fullChargeCapacityMAh, design: designCapacityMAh)
    }

    static func estimatedHealthPercent(full: Int?, design: Int?) -> Double? {
        guard let full, full > 0, let design, design > 0 else { return nil }
        let percent = Double(full) / Double(design) * 100
        // A new battery can exceed its design capacity; far beyond that is a bad read.
        return percent <= 150 ? percent : nil
    }

    public init?(macProperties: [String: Any]) {
        self.init(source: .macLocal, raw: ["battery": RawKeys.mac.pick(from: macProperties)])
    }

    public init?(iosProperties: [String: Any], pack: [String: Any]?) {
        var raw = ["battery": RawKeys.ios.pick(from: iosProperties)]
        raw["pack"] = pack.map(RawKeys.pack.pick)
        self.init(source: .usbIOS, raw: raw)
    }

    /// Adds what macOS says about the battery of this Mac, which the battery itself does not report.
    public mutating func add(_ os: OSHealthValues, readAt: Date) {
        osHealthPercent = os.percent
        osCondition = os.condition
        osReportedAt = readAt
        raw["system_profiler"] = os.raw
    }

    private init?(source: MeasurementSource, raw: [String: RawValue]) {
        let top = raw["battery"], pack = raw["pack"]
        if top?["BatteryInstalled"]?.flag == false { return nil }
        // Ordered by precedence. Not every one has every key; see `RawKeys`.
        let all = [top, top?["BatteryData"], pack?["BatteryData"], pack].compactMap { $0 }

        func integer(_ key: String, signed: Bool = false, where isValid: (Int) -> Bool = { _ in true }) -> Int? {
            all.lazy.compactMap { $0[key]?.integer(signed: signed) }.first(where: isValid)
        }
        func flag(_ key: String) -> Bool? {
            all.lazy.compactMap { $0[key]?.flag }.first
        }

        self.source = source
        self.raw = raw
        designCapacityMAh = integer("DesignCapacity", where: Self.isCapacity)
        nominalCapacityMAh = integer("NominalChargeCapacity", where: Self.isCapacity)
        fullChargeCapacityMAh = all.lazy
            .flatMap { [$0["AppleRawMaxCapacity"], $0["FullChargeCapacity"]] }
            .compactMap { $0?.integer() }
            .first(where: Self.isCapacity)
        cycleCount = integer("CycleCount") { $0 != Self.invalidRead }
        voltageMV = integer("Voltage") { $0 > 0 && $0 != Self.invalidRead }
        amperageMA = integer("Amperage", signed: true)
        chargePercent = all.lazy.compactMap(Self.chargePercent).first
        batterySerial = all.lazy
            .compactMap { $0["Serial"]?.text }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        osHealthPercent = all.lazy
            .compactMap { $0["LifetimeData"]?["NccpFiltered"]?.integer() }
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
    private static func chargePercent(in group: RawValue) -> Int? {
        guard let current = group["CurrentCapacity"]?.integer() else { return nil }
        let percent: Double
        if let max = group["MaxCapacity"]?.integer(), max > 0, max != 100 {
            percent = (Double(current) / Double(max) * 100).rounded()
        } else {
            percent = Double(current)
        }
        // Range-check before converting: Int(Double) traps on huge device-supplied values.
        return (0...100).contains(percent) ? Int(percent) : nil
    }
}
