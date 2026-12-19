import Foundation

/// What one run of `system_profiler` reports about the battery. Each value that could not be
/// read is nil.
public struct OSHealthValues: Equatable, Sendable {
    public var percent: Int?
    public var condition: BatteryCondition?
    /// The texts that the values were made of. Nil if `system_profiler` gave none.
    var raw: RawValue?

    public init(percent: Int? = nil, condition: BatteryCondition? = nil) {
        self.init(percent: percent, condition: condition, raw: nil)
    }

    init(percent: Int?, condition: BatteryCondition?, raw: RawValue?) {
        self.percent = percent
        self.condition = condition
        self.raw = raw
    }
}

public protocol OSHealthReading: Sendable { func readHealth() async -> OSHealthValues }

/// Reads the OS-reported maximum capacity and condition from `system_profiler`. Any failure is nil.
public struct SystemProfilerHealthReader: OSHealthReading {
    private let executable: String
    private let arguments: [String]
    private let timeout: Duration

    public init(timeout: Duration = .seconds(10)) {
        self.init(executable: "/usr/sbin/system_profiler", arguments: Self.arguments(timeout: timeout), timeout: timeout)
    }

    /// Lets tests substitute the executable.
    init(executable: String, arguments: [String], timeout: Duration) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
    }

    public func readHealth() async -> OSHealthValues {
        guard let output = await ProcessRunner.run(executable, arguments, timeout: timeout) else { return OSHealthValues() }
        return Self.parse(output)
    }

    /// Asks system_profiler to stop gathering a second before our own limit, so its
    /// helper process ends by itself (at least one second).
    static func arguments(timeout: Duration) -> [String] {
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return ["-timeout", String(max(1, Int(seconds.rounded(.up)) - 1)), "SPPowerDataType", "-json"]
    }

    static func parse(_ json: Data) -> OSHealthValues {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return OSHealthValues() }
        for item in items {
            guard let info = item["sppower_battery_health_info"] as? [String: Any] else { continue }
            // Unlike the percentage, the condition is not formatted for the region: the JSON
            // holds the untranslated key (Good), while the plain text and the app show a translation.
            let capacityKey = "sppower_battery_health_maximum_capacity", conditionKey = "sppower_battery_health"
            return OSHealthValues(
                percent: (info[capacityKey] as? String).flatMap(percent),
                condition: (info[conditionKey] as? String).flatMap(BatteryCondition.init(systemProfilerText:)),
                raw: RawKeys(values: [capacityKey, conditionKey]).pick(from: info))
        }
        return OSHealthValues()
    }

    /// A whole number from 1 to 100 in any decimal script, with at most one percent
    /// sign (U+0025, U+066A, U+FF05) before or after it. Whitespace and format marks
    /// are ignored, since `system_profiler` formats the text for the user's region.
    private static func percent(_ text: String) -> Int? {
        let percentSigns: Set<UInt32> = [0x25, 0x66A, 0xFF05]
        var value = 0, digitCount = 0, signCount = 0, signAfterDigits = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .format { continue }
            if percentSigns.contains(scalar.value) {
                signCount += 1
                signAfterDigits = digitCount > 0
            } else if scalar.properties.numericType == .decimal, let digit = scalar.properties.numericValue {
                if signAfterDigits { return nil }   // "9%2"
                digitCount += 1
                value = value * 10 + Int(digit)
                if value > 100 { return nil }       // also keeps long digit strings from overflowing
            } else {
                return nil
            }
        }
        return digitCount > 0 && signCount <= 1 && value >= 1 ? value : nil
    }
}
