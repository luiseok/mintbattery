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
        #expect(SystemProfilerHealthReader.parse(Data("not json".utf8)) == nil)
        #expect(SystemProfilerHealthReader.parse(Data("{\"SPPowerDataType\": 5}".utf8)) == nil)
    }

    @Test func timesOut() async {
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sleep", arguments: ["30"], timeout: .milliseconds(200))
        let start = ContinuousClock.now
        let result = await reader.readPercent()
        #expect(result == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func killsAProcessThatIgnoresTermination() async {
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; while :; do :; done"],
            timeout: .milliseconds(200))
        let start = ContinuousClock.now
        #expect(await reader.readPercent() == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func cancellationStopsTheProcess() async {
        let reader = SystemProfilerHealthReader(
            executable: "/bin/sleep", arguments: ["30"], timeout: .seconds(20))
        let start = ContinuousClock.now
        let task = Task { await reader.readPercent() }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(await task.value == nil)
        #expect(ContinuousClock.now - start < .seconds(3))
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
}
