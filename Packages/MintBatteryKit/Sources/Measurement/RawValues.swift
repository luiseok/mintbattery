import CoreFoundation
import Foundation

/// A property exactly as it was read. Only what JSON holds without loss: whole numbers,
/// booleans and short texts, and dictionaries of them.
enum RawValue: Equatable, Sendable {
    case integer(Int64)
    case unsigned(UInt64)                   // beyond Int64
    case boolean(Bool)
    case text(String)
    case group([String: RawValue])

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

    subscript(key: String) -> RawValue? {
        if case .group(let values) = self { values[key] } else { nil }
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
        case .group(let values): try container.encode(values)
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
    var values: Set<String>
    var groups: [String: RawKeys] = [:]

    func pick(from properties: [String: Any]) -> RawValue {
        var kept: [String: RawValue] = [:]
        for key in values { kept[key] = RawValue(properties[key]) }
        for (key, inner) in groups { kept[key] = (properties[key] as? [String: Any]).map(inner.pick) }
        return .group(kept)
    }
}

/// The keys that the interpretation looks at. It gets nothing but these, so it cannot use a
/// value that is not kept.
extension RawKeys {
    private static let shared: Set<String> = [
        "Amperage", "AppleRawMaxCapacity", "CurrentCapacity", "CycleCount", "DesignCapacity", "ExternalConnected",
        "FullyCharged", "IsCharging", "MaxCapacity", "NominalChargeCapacity", "Serial", "Voltage",
    ]
    /// A top-level FullChargeCapacity can be a percentage on iPads, so that key is only read here.
    private static let iosBatteryData = RawKeys(
        values: shared.union(["FullChargeCapacity"]), groups: ["LifetimeData": RawKeys(values: ["NccpFiltered"])])

    static let mac = RawKeys(
        values: shared.union(["BatteryInstalled"]), groups: ["BatteryData": RawKeys(values: shared)])
    static let ios = RawKeys(values: shared.union(["BatteryInstalled"]), groups: ["BatteryData": iosBatteryData])
    static let pack = RawKeys(values: shared, groups: ["BatteryData": iosBatteryData])
}
