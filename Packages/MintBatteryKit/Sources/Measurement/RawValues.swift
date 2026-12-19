import CoreFoundation
import Foundation

/// A property exactly as it was read. Only what JSON holds without loss: whole numbers,
/// booleans and short texts, and dictionaries of them.
enum RawValue: Equatable, Sendable {
    case integer(Int64)
    case unsigned(UInt64)                   // beyond Int64
    case boolean(Bool)
    case text(String)
    case group([String: RawValue], forLater: [String: RawValue] = [:])

    /// Nil for anything else, also for a dictionary: only `RawKeys` says what is kept of one.
    /// Text comes from the device, which may send anything, so a long one is not kept either.
    init?(_ property: Any?) {
        if let text = property as? String {
            guard text.utf8.count <= 64 else { return nil }
            self = .text(text)
        } else if let number = property as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .boolean(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                return nil
            } else if let value = Int64(exactly: number) {
                self = .integer(value)
            } else if let value = UInt64(exactly: number) {
                self = .unsigned(value)
            } else {
                return nil
            }
        } else {
            return nil
        }
    }

    /// A value for later is not found: the interpretation must not use it.
    subscript(key: String) -> RawValue? {
        if case .group(let values, _) = self { values[key] } else { nil }
    }

    var text: String? {
        if case .text(let text) = self { text } else { nil }
    }

    /// IORegistry integers can arrive as unsigned 64-bit two's complement, so signed fields are
    /// reinterpreted. A negative number in an unsigned field is nil.
    func integer(signed: Bool = false) -> Int? {
        let value: Int64
        switch self {
        case .integer(let number): value = number
        case .unsigned(let number): value = Int64(bitPattern: number)
        default: return nil
        }
        return value < 0 && !signed ? nil : Int(value)
    }

    /// A real boolean, or the number 0 or 1 (macOS 27.3 stores some flags that way).
    var flag: Bool? {
        switch self {
        case .boolean(let value): value
        case .integer(0): false
        case .integer(1): true
        default: nil
        }
    }
}

extension RawValue: Encodable {
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .integer(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .group(let values, let forLater): try container.encode(values.merging(forLater) { used, _ in used })
        }
    }

    /// Equal values give the same bytes.
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding fails for fractions that are not finite, and there are none.
        return String(decoding: (try? encoder.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// What is kept of a dictionary: the values of some keys, and groups inside it. Anything else,
/// such as the name of a device, is dropped.
struct RawKeys: Sendable {
    /// The interpretation looks at these and `texts`, and gets nothing else. So it cannot use a
    /// value that is not kept.
    var numbers: Set<String> = []
    var texts: Set<String> = []
    /// Numbers that nothing uses yet. They are kept because a battery cannot be asked again
    /// about the past.
    var forLater: Set<String> = []
    var groups: [String: RawKeys] = [:]

    func pick(from properties: [String: Any]) -> RawValue {
        func number(_ key: String) -> (String, RawValue)? {
            guard let value = RawValue(properties[key]), value.text == nil else { return nil }
            return (key, value)
        }
        var kept = Dictionary(uniqueKeysWithValues: numbers.compactMap(number))
        for key in texts { kept[key] = RawValue(properties[key]) }
        for (key, inner) in groups { kept[key] = (properties[key] as? [String: Any]).map(inner.pick) }
        return .group(kept, forLater: Dictionary(uniqueKeysWithValues: forLater.compactMap(number)))
    }
}

extension RawKeys {
    private static let shared: Set<String> = [
        "Amperage", "AppleRawMaxCapacity", "CurrentCapacity", "CycleCount", "DesignCapacity", "ExternalConnected",
        "FullyCharged", "IsCharging", "MaxCapacity", "NominalChargeCapacity", "Voltage",
    ]
    private static let sharedForLater: Set<String> = [
        "AbsoluteCapacity", "AppleRawBatteryVoltage", "AppleRawCurrentCapacity", "BatteryHealthMetric",
        "DesignCycleCount9C", "InstantAmperage", "ManufactureDate", "MaximumCapacityPercent",
        "PermanentFailureStatus", "RemainingCapacity", "Temperature", "TrueRemainingCapacity", "UpdateTime",
        "VirtualTemperature",
    ]
    private static let lifetimeForLater: Set<String> = [
        "AverageTemperature", "CycleCountLastQmax", "MaximumTemperature", "MinimumTemperature", "TotalOperatingTime",
    ]

    private static func battery(
        _ numbers: Set<String> = [], forLater: Set<String> = [], groups: [String: RawKeys]
    ) -> RawKeys {
        RawKeys(
            numbers: shared.union(numbers), texts: ["Serial"], forLater: sharedForLater.union(forLater), groups: groups)
    }

    static let mac = battery(["BatteryInstalled"], forLater: ["FullChargeCapacity"], groups: [
        "BatteryData": battery(forLater: ["FullChargeCapacity"], groups: [
            "LifetimeData": RawKeys(forLater: lifetimeForLater.union(["NccpFiltered"])),
        ]),
    ])
    /// At the top level of iPads FullChargeCapacity can be a percentage, so there it is not a capacity.
    static let ios = battery(["BatteryInstalled"], forLater: ["FullChargeCapacity"], groups: iosBatteryData)
    static let pack = battery(forLater: ["FullChargeCapacity"], groups: iosBatteryData)

    private static let iosBatteryData = [
        "BatteryData": battery(["FullChargeCapacity"], groups: [
            "LifetimeData": RawKeys(numbers: ["NccpFiltered"], forLater: lifetimeForLater),
        ]),
    ]
}
