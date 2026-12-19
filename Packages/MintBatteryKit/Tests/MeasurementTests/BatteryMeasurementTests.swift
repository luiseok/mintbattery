import Foundation
import Testing
@testable import Measurement

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let app = AppVersion(version: "1.2.3", build: "45")

private let mac = DeviceIdentity(kind: .mac, serial: "TESTDEVICE01", hardwareModel: "Mac15,6", osVersion: "27.3.0")
private let phone = DeviceIdentity(kind: .iphone, serial: "TESTDEVICE02", hardwareModel: "iPhone16,1", osVersion: "27.0")

private func systemProfiler(_ capacity: String, _ condition: String) -> OSHealthValues {
    let info = ["sppower_battery_health_maximum_capacity": capacity, "sppower_battery_health": condition, "Foo": "x"]
    let json = try? JSONSerialization.data(withJSONObject: ["SPPowerDataType": [["sppower_battery_health_info": info]]])
    return SystemProfilerHealthReader.parse(json ?? Data())
}

struct BatteryMeasurementTests {
    private func measurement(
        _ change: (inout BatteryReading) -> Void = { _ in }, of device: DeviceIdentity = mac, at date: Date = start
    ) throws -> BatteryMeasurement? {
        var reading = try #require(BatteryReading(macProperties: [
            "Serial": " TESTBATTERY01\n", "CycleCount": 109,
            "BatteryData": ["AppleRawMaxCapacity": 5_000, "NominalChargeCapacity": 5_800, "DesignCapacity": 6_250],
        ]))
        change(&reading)
        return BatteryMeasurement(reading, of: device, at: date, app: app)
    }

    @Test func aMacGivesACompleteMeasurement() throws {
        let m = try #require(try measurement { $0.add(systemProfiler("92%", "Good"), readAt: start.addingTimeInterval(-60)) })
        #expect(m.schemaVersion == 1 && m.measuredAt == start)
        #expect(m.deviceKind == .mac && m.deviceSerial == "TESTDEVICE01")
        #expect(m.hardwareModel == "Mac15,6" && m.osVersion == "27.3.0")
        #expect(m.source == .macLocal && m.batterySerial == "TESTBATTERY01" && m.cycleCount == 109)
        #expect(m.osHealthPercent == 92 && m.osCondition == .normal)
        #expect(m.osReportedAt == start.addingTimeInterval(-60))
        #expect(m.fullChargeCapacityMAh == 5_000 && m.nominalCapacityMAh == 5_800 && m.designCapacityMAh == 6_250)
        #expect(m.estimatedHealthPercent == 80)
        #expect(m.appVersion == "1.2.3" && m.appBuild == "45")
        #expect(try measurement()?.id != measurement()?.id)
    }

    @Test func aPhoneReportsItsHealthWithTheRest() throws {
        let reading = try #require(BatteryReading(
            iosProperties: ["BatteryData": ["CycleCount": 200, "LifetimeData": ["NccpFiltered": 91]]], pack: nil))
        let m = try #require(BatteryMeasurement(reading, of: phone, at: start, app: app))
        #expect(m.deviceKind == .iphone && m.source == .usbIOS && m.osVersion == "27.0")
        #expect(m.osHealthPercent == 91 && m.osReportedAt == start)
        #expect(m.rawValues == #"{"battery":{"BatteryData":{"CycleCount":200,"LifetimeData":{"NccpFiltered":91}}}}"#)
    }

    @Test func withoutAnOSValueThereIsNoTimeOfIt() throws {
        #expect(try measurement()?.osReportedAt == nil)
        #expect(try measurement { $0.add(OSHealthValues(), readAt: start) }?.osReportedAt == nil)
        #expect(try measurement { $0.add(systemProfiler("", ""), readAt: start) }?.osReportedAt == start)
        #expect(try measurement { $0.add(systemProfiler("92%", "?"), readAt: start) }?.osReportedAt == start)
    }

    /// As it may become after a change by Apple: the text is kept, so its time is too.
    @Test func aTextThatMeansNothingKeepsItsTime() throws {
        let earlier = start.addingTimeInterval(-60)
        let m = try #require(try measurement { $0.add(systemProfiler("ninety", "fine"), readAt: earlier) })
        #expect(m.osHealthPercent == nil && m.osCondition == nil && m.osReportedAt == earlier)
        // Too long to be kept, so there is nothing that has a time.
        let long = String(repeating: "9", count: 65)
        #expect(try measurement { $0.add(systemProfiler(long, long), readAt: earlier) }?.osReportedAt == nil)
    }

    @Test func timesAreWholeMilliseconds() throws {
        let m = try #require(try measurement({
            $0.add(systemProfiler("92%", "Good"), readAt: Date(timeIntervalSince1970: 1_800_000_000.1236))
        }, at: Date(timeIntervalSince1970: 1_800_000_001.0004)))
        #expect(m.measuredAt == Date(unixMilliseconds: 1_800_000_001_000))
        #expect(m.osReportedAt == Date(unixMilliseconds: 1_800_000_000_124))
    }

    @Test(arguments: [nil, "", " \n\t", String(repeating: "1", count: 65)])
    func withoutASerialThereIsNoMeasurement(serial: String?) throws {
        var device = mac
        device.serial = serial
        #expect(try measurement(of: device) == nil)
    }

    /// The limits are in bytes: each of these characters takes three.
    @Test func textIsCleaned() throws {
        func text(_ count: Int) -> String { String(repeating: "가", count: count) }
        var device = mac
        device.serial = " TESTDEVICE01\n"
        device.hardwareModel = " \(text(42)) "
        device.osVersion = text(43)
        let m = try #require(try measurement({ $0.batterySerial = " \(text(21)) " }, of: device))
        #expect(m.deviceSerial == "TESTDEVICE01" && m.batterySerial == text(21) && m.hardwareModel == text(42))
        #expect(m.osVersion == text(42))                // every record needs one, so it is cut

        device.hardwareModel = text(43)
        #expect(try measurement({ $0.batterySerial = text(22) }, of: device)?.batterySerial == nil)
        #expect(try measurement(of: device)?.hardwareModel == nil)
        device.hardwareModel = ""
        #expect(try measurement({ $0.batterySerial = " " }, of: device)?.batterySerial == nil)
        #expect(try measurement(of: device)?.hardwareModel == nil)
    }
}

struct RawValueTests {
    private func rawValues(_ reading: BatteryReading?) throws -> String {
        let reading = try #require(reading)
        return try #require(BatteryMeasurement(reading, of: mac, at: start, app: app)).rawValues
    }

    /// Values that mean nothing are kept, and so is where each one was.
    @Test func aMacKeepsWhatWasRead() throws {
        var reading = try #require(BatteryReading(macProperties: [
            "Serial": " TESTBATTERY01", "CycleCount": 109, "Voltage": 0xFFFF, "Amperage": UInt64.max - 849,
            "CurrentCapacity": 300, "MaxCapacity": 100, "IsCharging": false, "ExternalConnected": 1,
            "FullyCharged": 2, "BatteryInstalled": true,
            "BatteryData": ["AppleRawMaxCapacity": 0, "DesignCapacity": 6_249, "Voltage": -1],
        ]))
        reading.add(systemProfiler("140%", "Good"), readAt: start)
        #expect(reading.voltageMV == nil && reading.chargePercent == nil && reading.fullChargeCapacityMAh == nil)
        #expect(reading.osHealthPercent == nil && reading.amperageMA == -850)
        let expected = #"{"battery":{"Amperage":18446744073709550766,"#
            + #""BatteryData":{"AppleRawMaxCapacity":0,"DesignCapacity":6249,"Voltage":-1},"#
            + #""BatteryInstalled":true,"CurrentCapacity":300,"CycleCount":109,"ExternalConnected":1,"FullyCharged":2,"#
            + #""IsCharging":false,"MaxCapacity":100,"Serial":" TESTBATTERY01","Voltage":65535},"#
            + #""system_profiler":{"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"140%"}}"#
        #expect(try rawValues(reading) == expected)
    }

    @Test func aPhoneKeepsItsFourDictionariesApart() throws {
        let reading = BatteryReading(
            iosProperties: [
                "CycleCount": 0xFFFF,
                "BatteryData": ["FullChargeCapacity": 7_300, "LifetimeData": ["NccpFiltered": 300]],
            ],
            pack: ["CycleCount": 4, "BatteryData": ["CycleCount": 3, "LifetimeData": ["NccpFiltered": 0]]])
        #expect(try rawValues(reading) == #"{"battery":{"BatteryData":{"FullChargeCapacity":7300,"#
            + #""LifetimeData":{"NccpFiltered":300}},"CycleCount":65535},"#
            + #""pack":{"BatteryData":{"CycleCount":3,"LifetimeData":{"NccpFiltered":0}},"CycleCount":4}}"#)
    }

    @Test func nothingElseGetsIn() throws {
        let name: [String: Any] = ["DeviceName": "TESTNAME", "CycleCount": 7]
        let unwanted: [String: Any] = [
            "DeviceName": "TESTNAME", "Serial": name, "Voltage": [name], "Amperage": 1.5, "MaxCapacity": Date(),
            "DesignCapacity": Data([1]), "IsCharging": NSNull(), "pack": name, "system_profiler": name,
            "NominalChargeCapacity": "TESTNAME", "FullyCharged": "1", "Temperature": "TESTNAME", "UpdateTime": Date(),
            "ManufactureDate": 1.5, "VirtualTemperature": name,
        ]
        let top = unwanted.merging(["LifetimeData": ["NccpFiltered": 91]]) { $1 }   // not where it belongs
        let lifetime: [String: Any] = ["NccpFiltered": 91, "DeviceName": "TESTNAME", "MaximumTemperature": "TESTNAME"]
        let data = unwanted.merging(["LifetimeData": lifetime]) { $1 }
        let properties = top.merging(["CycleCount": 1, "BatteryData": data]) { $1 }

        let kept = #"{"BatteryData":{"LifetimeData":{"NccpFiltered":91}},"CycleCount":1}"#
        #expect(try rawValues(BatteryReading(macProperties: properties)) == #"{"battery":\#(kept)}"#)
        #expect(try rawValues(BatteryReading(iosProperties: properties, pack: properties))
            == #"{"battery":\#(kept),"pack":\#(kept)}"#)
    }

    /// A long text is neither kept nor used, so that no device can fill the disk.
    @Test func longTextIsLeftOut() throws {
        let fitting = String(repeating: "가", count: 21) + "1"        // 64 bytes
        func reading(_ serial: String) -> BatteryReading? {
            BatteryReading(macProperties: ["CycleCount": 1, "Serial": serial])
        }
        #expect(try rawValues(reading(fitting)) == #"{"battery":{"CycleCount":1,"Serial":"\#(fitting)"}}"#)
        #expect(try rawValues(reading(fitting + "2")) == #"{"battery":{"CycleCount":1}}"#)
        #expect(reading(fitting + "2")?.batterySerial == nil)
        #expect(try rawValues(reading(String(repeating: "9", count: 10_000_000))).utf8.count < 100)

        var long = try #require(reading("TESTBATTERY01"))
        long.add(systemProfiler("92%" + String(repeating: " ", count: 100), "Good"), readAt: start)
        #expect(long.osHealthPercent == nil && long.osCondition == .normal)
        #expect(try rawValues(long).contains(#""system_profiler":{"sppower_battery_health":"Good"}"#))
    }

    @Test func hostileTextStaysText() throws {
        let serial = "\",\"a\":1}\\/\u{0}\u{1F}\n\u{2028}\u{7F}é가"
        let json = try rawValues(BatteryReading(macProperties: ["CycleCount": 1, "Serial": serial]))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        #expect(root["battery"]?["Serial"] as? String == serial)
        #expect(root["battery"]?.count == 2)
        #expect(!json.unicodeScalars.contains { $0.value < 0x20 })
    }

    /// Also when they come from a property list, as those of a phone do.
    @Test(arguments: [PropertyListSerialization.PropertyListFormat.xml, .binary])
    func integersKeepTheirValue(format: PropertyListSerialization.PropertyListFormat) throws {
        let sent: [String: Any] = [
            "CycleCount": UInt64.max, "Voltage": UInt64(Int64.max) + 1, "Amperage": Int64.min, "DesignCapacity": Int64.max,
            "NominalChargeCapacity": 0, "ExternalConnected": true, "IsCharging": 1,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: sent, format: format, options: 0)
        let read = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(try rawValues(BatteryReading(iosProperties: read, pack: nil)) == #"{"battery":{"Amperage":-9223372036854775808,"#
            + #""CycleCount":18446744073709551615,"DesignCapacity":9223372036854775807,"ExternalConnected":true,"#
            + #""IsCharging":1,"NominalChargeCapacity":0,"Voltage":9223372036854775808}}"#)
    }

    @Test func theOrderOfTheKeysDoesNotMatter() throws {
        let pairs: [(String, Any)] = [
            ("Voltage", 1), ("CycleCount", 2), ("Serial", "TESTBATTERY01"), ("FullyCharged", true), ("Amperage", 3),
        ]
        let texts = try (0..<20).map { _ in
            try rawValues(BatteryReading(macProperties: Dictionary(uniqueKeysWithValues: pairs.shuffled())))
        }
        #expect(Set(texts).count == 1)
    }

    /// The interpretation sees nothing else. This is the other direction: every key that counts
    /// can change the result.
    @Test func everyInterpretedKeyCounts() throws {
        // Enough for a reading, and what some keys need to count at all.
        let base: [String: Any] = ["CurrentCapacity": 50, "ExternalConnected": true]
        let values: [String: Any] = [
            "Amperage": -5, "AppleRawMaxCapacity": 5_000, "BatteryInstalled": false, "CurrentCapacity": 60,
            "CycleCount": 3, "DesignCapacity": 6_000, "ExternalConnected": false, "FullChargeCapacity": 4_000,
            "FullyCharged": true, "IsCharging": true, "MaxCapacity": 200, "NccpFiltered": 90,
            "NominalChargeCapacity": 5_500, "Serial": "TESTBATTERY01", "Voltage": 12_000,
        ]
        func check(_ keys: RawKeys, _ read: ([String: Any]) -> BatteryReading?) throws {
            let before = read(base)
            for key in keys.numbers.union(keys.texts) {
                let value = try #require(values[key], "\(key)")
                var after = read(base.merging([key: value]) { $1 })
                after?.raw = before?.raw ?? [:]
                #expect(after != before, "\(key)")
            }
            for (name, inner) in keys.groups { try check(inner) { read([name: $0]) } }
        }
        try check(.mac) { BatteryReading(macProperties: $0) }
        try check(.ios) { BatteryReading(iosProperties: $0, pack: nil) }
        try check(.pack) { BatteryReading(iosProperties: [:], pack: $0) }
    }

    /// What has no use yet is kept where it was, and changes nothing.
    @Test func keysForLaterAreKeptButDoNotCount() throws {
        func check(_ keys: RawKeys, _ read: ([String: Any]) -> BatteryReading?) throws {
            let before = try #require(read([:]))
            for key in keys.forLater {
                var after = try #require(read([key: 91]))
                #expect(try rawValues(after).contains(#""\#(key)":91"#), "\(key)")
                after.raw = before.raw
                #expect(after == before, "\(key)")
            }
            for (name, inner) in keys.groups { try check(inner) { read([name: $0]) } }
        }
        func withCycles(_ properties: [String: Any]) -> [String: Any] { properties.merging(["CycleCount": 1]) { $1 } }
        try check(.mac) { BatteryReading(macProperties: withCycles($0)) }
        try check(.ios) { BatteryReading(iosProperties: withCycles($0), pack: nil) }
        try check(.pack) { BatteryReading(iosProperties: ["CycleCount": 1], pack: $0) }
    }

    @Test func keysForLaterStayInTheirDictionary() throws {
        let lifetime = ["AverageTemperature": 25, "CycleCountLastQmax": 8, "MaximumTemperature": 41, "MinimumTemperature": -3,
                        "TotalOperatingTime": 9_000, "NccpFiltered": 91]
        let mac = try #require(BatteryReading(macProperties: [
            "CycleCount": 109, "Temperature": 3_021, "FullChargeCapacity": 100, "PermanentFailureStatus": false,
            "BatteryData": ["Temperature": 3_022, "ManufactureDate": UInt64.max, "LifetimeData": lifetime],
        ]))
        #expect(mac.osHealthPercent == nil && mac.fullChargeCapacityMAh == nil)
        #expect(try rawValues(mac) == #"{"battery":{"BatteryData":{"LifetimeData":{"AverageTemperature":25,"#
            + #""CycleCountLastQmax":8,"MaximumTemperature":41,"MinimumTemperature":-3,"NccpFiltered":91,"#
            + #""TotalOperatingTime":9000},"ManufactureDate":18446744073709551615,"Temperature":3022},"#
            + #""CycleCount":109,"FullChargeCapacity":100,"PermanentFailureStatus":false,"Temperature":3021}}"#)
    }

    /// Bounds what a hostile device can make the app store with one record.
    @Test func theLargestRawTextIsSmall() throws {
        let number = Int64.min                                      // 20 characters, as many as UInt64.max
        let text = String(repeating: "\u{1}", count: 64)            // each is written as \u0001
        func filled(_ keys: RawKeys) -> [String: Any] {
            var result: [String: Any] = [:]
            for key in keys.numbers.union(keys.forLater) { result[key] = number }
            for key in keys.texts { result[key] = text }
            for (name, inner) in keys.groups { result[name] = filled(inner) }
            return result
        }
        /// The same with text under every key.
        func flooded(_ keys: RawKeys) -> [String: Any] {
            var result = filled(keys).mapValues { $0 is [String: Any] ? $0 : text }
            for (name, inner) in keys.groups { result[name] = flooded(inner) }
            return result
        }
        // Something has to be usable, or there is no reading.
        func usable(_ properties: [String: Any]) -> [String: Any] { properties.merging(["DesignCapacity": Int64.max]) { $1 } }
        let phone = try rawValues(BatteryReading(iosProperties: usable(filled(.ios)), pack: filled(.pack))).utf8.count
        var reading = try #require(BatteryReading(macProperties: usable(filled(.mac))))
        reading.add(systemProfiler(text, text), readAt: start)
        let mac = try rawValues(reading).utf8.count
        #expect((4_000..<8_000).contains(phone) && (2_000..<phone).contains(mac), "\(phone) and \(mac) bytes")

        #expect(try rawValues(BatteryReading(iosProperties: usable(flooded(.ios)), pack: flooded(.pack))).utf8.count < 2_000)
    }
}
