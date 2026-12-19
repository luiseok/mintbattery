import Foundation
import Testing
@testable import Measurement

struct OSHealthReaderTests {
    private func json(_ capacity: String?) -> Data {
        let info = capacity.map { "{\"sppower_battery_health_maximum_capacity\": \"\($0)\"}" } ?? "{}"
        return Data("{\"SPPowerDataType\": [{\"_name\": \"x\"}, {\"sppower_battery_health_info\": \(info)}]}".utf8)
    }

    @Test func parsesMaximumCapacity() {
        #expect(SystemProfilerHealthReader.parse(json("92%")) == 92)
        #expect(SystemProfilerHealthReader.parse(json("92 %")) == 92)
        #expect(SystemProfilerHealthReader.parse(json("100%")) == 100)
        #expect(SystemProfilerHealthReader.parse(json("1%")) == 1)
        #expect(SystemProfilerHealthReader.parse(json(nil)) == nil)
        #expect(SystemProfilerHealthReader.parse(json("")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("Unknown")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("0%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("140%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("92.5%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("-5%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("92%%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("%92%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("9%2")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("92 percent")) == nil)
        #expect(SystemProfilerHealthReader.parse(json("%")) == nil)
        #expect(SystemProfilerHealthReader.parse(json(String(repeating: "9", count: 400) + "%")) == nil)
        #expect(SystemProfilerHealthReader.parse(Data("not json".utf8)) == nil)
        #expect(SystemProfilerHealthReader.parse(Data("{\"SPPowerDataType\": 5}".utf8)) == nil)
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
        for text in cases { #expect(SystemProfilerHealthReader.parse(json(text)) == 92, "\(text.unicodeScalars.map(\.value))") }
    }

    @Test func requestsAShorterHelperTimeLimit() {
        func limit(_ timeout: Duration) -> [String] { SystemProfilerHealthReader.arguments(timeout: timeout) }
        #expect(limit(.seconds(10)) == ["-timeout", "9", "SPPowerDataType", "-json"])
        #expect(limit(.milliseconds(1500)) == ["-timeout", "1", "SPPowerDataType", "-json"])
        #expect(limit(.milliseconds(200)) == ["-timeout", "1", "SPPowerDataType", "-json"])
    }

    // Every process test uses a short, finite `sleep` with its own duration, then
    // checks that nothing it started is left, and kills leftovers if it fails.

    @Test func timesOut() async throws {
        let marker = "sleep 31.01"
        defer { _ = try? Self.pgrep(marker, kill: true) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker)"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readPercent() == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        try await Self.expectGone(marker)
    }

    @Test func limitHoldsWhenTerminationIsIgnored() async throws {
        let marker = "sleep 31.02"
        defer { _ = try? Self.pgrep(marker, kill: true) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; \(marker); true"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readPercent() == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        try await Self.expectGone(marker)
    }

    @Test func limitHoldsWhileADescendantKeepsStdoutOpen() async throws {
        let marker = "sleep 31.03"
        defer { _ = try? Self.pgrep(marker, kill: true) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker) & wait"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readPercent() == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        try await Self.expectGone(marker)
    }

    @Test func timeoutLeavesNoDescendantBehind() async throws {
        let marker = "sleep 31.04"
        defer { _ = try? Self.pgrep(marker, kill: true) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker) & trap '' TERM; wait"], timeout: .milliseconds(300))
        #expect(await reader.readPercent() == nil)
        try await Self.expectGone(marker)
    }

    @Test func cancellationStopsTheProcess() async throws {
        let marker = "sleep 31.05"
        defer { _ = try? Self.pgrep(marker, kill: true) }
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "\(marker)"], timeout: .seconds(20))
        let start = ContinuousClock.now
        let task = Task { await reader.readPercent() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(await task.value == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        try await Self.expectGone(marker)
    }

    @Test func readsLargeOutputAndParsesIt() async {
        // Output well beyond the pipe buffer must not deadlock the child.
        let script = "printf '{\"SPPowerDataType\":[{\"sppower_battery_health_info\":"
            + "{\"sppower_battery_health_maximum_capacity\":\"88%%\"},\"pad\":\"'; "
            + "head -c 1000000 /dev/zero | tr '\\0' a; printf '\"}]}'"
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", script], timeout: .seconds(10))
        #expect(await reader.readPercent() == 88)
    }

    @Test func failureYieldsNil() async {
        let missing = SystemProfilerHealthReader(
            executable: "/nonexistent/tool", arguments: [], timeout: .seconds(2))
        #expect(await missing.readPercent() == nil)
        let failing = SystemProfilerHealthReader(
            executable: "/usr/bin/false", arguments: [], timeout: .seconds(2))
        #expect(await failing.readPercent() == nil)
    }

    /// Waits up to 2 seconds for no process matching `marker` to exist.
    private static func expectGone(_ marker: String) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while try pgrep(marker, kill: false), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try !pgrep(marker, kill: false), "left a process running: \(marker)")
    }

    /// Whether a process whose command line contains `pattern` exists; optionally kills it.
    private static func pgrep(_ pattern: String, kill: Bool) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: kill ? "/usr/bin/pkill" : "/usr/bin/pgrep")
        process.arguments = ["-f", pattern]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
