import Foundation

public protocol OSHealthReading: Sendable { func readPercent() async -> Int? }

/// Reads the OS-reported maximum capacity from `system_profiler`. Any failure is nil.
public struct SystemProfilerHealthReader: OSHealthReading {
    private let executable: String
    private let arguments: [String]
    private let timeout: Duration

    public init(timeout: Duration = .seconds(10)) {
        self.init(executable: "/usr/sbin/system_profiler", arguments: ["SPPowerDataType", "-json"], timeout: timeout)
    }

    /// Lets tests substitute the executable.
    init(executable: String, arguments: [String], timeout: Duration) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
    }

    public func readPercent() async -> Int? {
        guard let output = await ProcessRunner.run(executable, arguments, timeout: timeout) else { return nil }
        return Self.parse(output)
    }

    static func parse(_ json: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for item in items {
            guard let info = item["sppower_battery_health_info"] as? [String: Any],
                  let text = info["sppower_battery_health_maximum_capacity"] as? String else { continue }
            return percent(text)
        }
        return nil
    }

    /// A whole number from 1 to 100 with an optional space and percent sign.
    private static func percent(_ text: String) -> Int? {
        var digits = Substring(text)
        if digits.hasSuffix("%") { digits = digits.dropLast() }
        if digits.hasSuffix(" ") { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let value = Int(digits), (1...100).contains(value) else { return nil }
        return value
    }
}
