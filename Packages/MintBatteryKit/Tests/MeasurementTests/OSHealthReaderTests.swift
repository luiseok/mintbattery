import Foundation
import Testing
@testable import Measurement

struct OSHealthReaderTests {
    private func json(_ capacity: String?, condition: String? = nil) -> Data {
        let fields = [
            capacity.map { "\"sppower_battery_health_maximum_capacity\": \"\($0)\"" },
            condition.map { "\"sppower_battery_health\": \"\($0)\"" },
        ].compactMap { $0 }.joined(separator: ", ")
        return Data("{\"SPPowerDataType\": [{\"_name\": \"x\"}, {\"sppower_battery_health_info\": {\(fields)}}]}".utf8)
    }

    private func percent(_ capacity: String?) -> Int? { SystemProfilerHealthReader.parse(json(capacity)).percent }

    @Test func parsesMaximumCapacity() {
        #expect(percent("92%") == 92)
        #expect(percent("92 %") == 92)
        #expect(percent("100%") == 100)
        #expect(percent("1%") == 1)
        #expect(percent(nil) == nil)
        #expect(percent("") == nil)
        #expect(percent("Unknown") == nil)
        #expect(percent("0%") == nil)
        #expect(percent("140%") == nil)
        #expect(percent("92.5%") == nil)
        #expect(percent("-5%") == nil)
        #expect(percent("92%%") == nil)
        #expect(percent("%92%") == nil)
        #expect(percent("9%2") == nil)
        #expect(percent("92 percent") == nil)
        #expect(percent("%") == nil)
        #expect(percent(String(repeating: "9", count: 400) + "%") == nil)
        #expect(SystemProfilerHealthReader.parse(Data("not json".utf8)) == .init())
        #expect(SystemProfilerHealthReader.parse(Data("{\"SPPowerDataType\": 5}".utf8)) == .init())
    }

    @Test func parsesLocalizedText() {
        let cases = [
            "92\u{00A0}%",                       // de_DE, fr_FR, es_ES
            "%92",                                 // tr_TR
            "%\u{00A0}92",                        // eu_ES
            "\u{0669}\u{0662}\u{066A}\u{061C}", // ar_EG: Arabic-Indic digits, U+066A, U+061C
            "\u{06F9}\u{06F2}\u{066A}",         // fa_IR: Extended Arabic-Indic digits
            "\u{FF19}\u{FF12}\u{FF05}",         // fullwidth
            "\u{200E}92\u{202F}%\u{200F}",
        ]
        for text in cases { #expect(percent(text) == 92, "\(text.unicodeScalars.map(\.value))") }
    }

    @Test func parsesTheCondition() {
        func condition(_ text: String?) -> BatteryCondition? {
            SystemProfilerHealthReader.parse(json("92%", condition: text)).condition
        }
        #expect(condition("Good") == .normal)
        #expect(condition("Fair") == .serviceRecommended)
        #expect(condition(nil) == nil)
        #expect(condition("") == nil)
        #expect(condition("정상") == nil)          // translated text is not guessed
        #expect(condition("Gut") == nil)
    }

    /// The texts are kept as they are, whatever they mean.
    @Test func eitherValueMayBeMissing() {
        func expect(
            _ percent: Int?, _ condition: BatteryCondition?, from capacity: String?, _ text: String?,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            var raw: [String: RawValue] = [:]
            raw["sppower_battery_health_maximum_capacity"] = capacity.map(RawValue.text)
            raw["sppower_battery_health"] = text.map(RawValue.text)
            #expect(
                SystemProfilerHealthReader.parse(json(capacity, condition: text))
                    == OSHealthValues(percent: percent, condition: condition, raw: raw.isEmpty ? nil : .group(raw)),
                sourceLocation: sourceLocation)
        }
        expect(92, .normal, from: "92%", "Good")
        expect(nil, .normal, from: nil, "Good")
        expect(nil, .serviceRecommended, from: "garbage", "Fair")
        expect(92, nil, from: "92%", "???")
        expect(nil, nil, from: nil, nil)
    }

    /// A value is never without the text that it was made of.
    @Test func longTextCountsAsUnread() {
        func text(_ count: Int) -> String { "92%" + String(repeating: " ", count: count - 3) }
        #expect(percent(text(64)) == 92)
        #expect(SystemProfilerHealthReader.parse(json(text(65))) == .init())
    }

    @Test func requestsAShorterHelperTimeLimit() {
        func limit(_ timeout: Duration) -> [String] { SystemProfilerHealthReader.arguments(timeout: timeout) }
        #expect(limit(.seconds(10)) == ["-timeout", "9", "SPPowerDataType", "-json"])
        #expect(limit(.milliseconds(1500)) == ["-timeout", "1", "SPPowerDataType", "-json"])
        #expect(limit(.milliseconds(200)) == ["-timeout", "1", "SPPowerDataType", "-json"])
    }

    // Every process test uses a finite `sleep` with its own duration, then checks that nothing it
    // started is left, and kills leftovers if it fails. The `sleep` is much longer than the limit
    // of the test, which a slow machine needs.

    @Test func timesOut() async throws {
        let marker = "sleep 60.01"
        defer { TestProcesses.kill(marker) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker)"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readHealth() == .init())
        #expect(ContinuousClock.now - start < .seconds(15))
        try await Self.expectGone(marker)
    }

    @Test func limitHoldsWhenTerminationIsIgnored() async throws {
        let marker = "sleep 60.02"
        defer { TestProcesses.kill(marker) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; \(marker); true"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readHealth() == .init())
        #expect(ContinuousClock.now - start < .seconds(15))
        try await Self.expectGone(marker)
    }

    @Test func limitHoldsWhileADescendantKeepsStdoutOpen() async throws {
        let marker = "sleep 60.03"
        defer { TestProcesses.kill(marker) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker) & wait"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readHealth() == .init())
        #expect(ContinuousClock.now - start < .seconds(15))
        try await Self.expectGone(marker)
    }

    @Test func timeoutLeavesNoDescendantBehind() async throws {
        let marker = "sleep 60.04"
        defer { TestProcesses.kill(marker) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker) & trap '' TERM; wait"], timeout: .milliseconds(300))
        #expect(await reader.readHealth() == .init())
        try await Self.expectGone(marker)
    }

    @Test func cancellationStopsTheProcess() async throws {
        let marker = "sleep 60.05"
        defer { TestProcesses.kill(marker) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker)"], timeout: .seconds(20))
        let start = ContinuousClock.now
        let task = Task { await reader.readHealth() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(await task.value == .init())
        #expect(ContinuousClock.now - start < .seconds(15))
        try await Self.expectGone(marker)
    }

    @Test func readsLargeOutputAndParsesIt() async {
        // Output well beyond the pipe buffer must not deadlock the child.
        let script = "printf '{\"SPPowerDataType\":[{\"sppower_battery_health_info\":"
            + "{\"sppower_battery_health_maximum_capacity\":\"88%%\",\"sppower_battery_health\":\"Good\"},\"pad\":\"'; "
            + "head -c 1000000 /dev/zero | tr '\\0' a; printf '\"}]}'"
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", script], timeout: .seconds(10))
        let values = await reader.readHealth()
        #expect(values.percent == 88 && values.condition == .normal)
    }

    @Test func failureYieldsNil() async {
        let missing = SystemProfilerHealthReader(
            executable: "/nonexistent/tool", arguments: [], timeout: .seconds(2))
        #expect(await missing.readHealth() == .init())
        let failing = SystemProfilerHealthReader(
            executable: "/usr/bin/false", arguments: [], timeout: .seconds(2))
        #expect(await failing.readHealth() == .init())
    }

    /// Waits up to 15 seconds for no process matching `marker` to exist.
    private static func expectGone(_ marker: String) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while try TestProcesses.exists(marker), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try !TestProcesses.exists(marker), "left a process running: \(marker)")
    }
}
