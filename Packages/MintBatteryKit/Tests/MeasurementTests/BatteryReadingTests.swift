import Foundation
import Testing
@testable import Measurement

/// macOS 27.3 layout: capacities exist only inside BatteryData.
private var nested: [String: Any] { [
    "Serial": "TESTBATTERY01", "CycleCount": 109, "Voltage": 12_500, "Amperage": -850,
    "CurrentCapacity": 85, "IsCharging": false, "ExternalConnected": false, "FullyCharged": false,
    "BatteryData": ["AppleRawMaxCapacity": 5856, "NominalChargeCapacity": 6008, "DesignCapacity": 6249],
] }

@Test func readsCapacitiesFromBatteryData() throws {
    let r = try #require(BatteryReading(macProperties: nested))
    #expect(r.source == .macLocal && r.batterySerial == "TESTBATTERY01" && r.voltageMV == 12_500)
    #expect(r.fullChargeCapacityMAh == 5856 && r.nominalCapacityMAh == 6008 && r.designCapacityMAh == 6249)
    #expect(r.cycleCount == 109 && r.chargePercent == 85 && r.amperageMA == -850)
    #expect(r.osHealthPercent == nil && r.powerState == .onBattery)
    #expect(abs(try #require(r.estimatedHealthPercent) - 93.71) < 0.01)
}

@Test func prefersTopLevelOnOlderMacOS() throws {
    var p = nested
    p["AppleRawMaxCapacity"] = 5545
    let r = try #require(BatteryReading(macProperties: p))
    #expect(r.fullChargeCapacityMAh == 5545)
}

@Test func unsignedAmperageBecomesNegative() throws {
    var p = nested
    p["Amperage"] = NSNumber(value: UInt64.max - 849)
    let r = try #require(BatteryReading(macProperties: p))
    #expect(r.amperageMA == -850)
}

@Test func missingValuesStayNil() throws {
    let r = try #require(BatteryReading(macProperties: ["CycleCount": 3]))
    #expect(r.cycleCount == 3)
    #expect(r.batterySerial == nil && r.osHealthPercent == nil && r.fullChargeCapacityMAh == nil)
    #expect(r.nominalCapacityMAh == nil && r.designCapacityMAh == nil && r.chargePercent == nil)
    #expect(r.voltageMV == nil && r.amperageMA == nil && r.powerState == nil)
    #expect(r.estimatedHealthPercent == nil)
}

@Test func zeroDesignCapacityGivesNoEstimate() throws {
    var p = nested
    p["BatteryData"] = ["AppleRawMaxCapacity": 5856, "DesignCapacity": 0]
    let r = try #require(BatteryReading(macProperties: p))
    #expect(r.designCapacityMAh == nil && r.estimatedHealthPercent == nil)
}

@Test func rejectsUnrelatedDictionary() {
    #expect(BatteryReading(macProperties: ["Foo": 1]) == nil)
    #expect(BatteryReading(macProperties: [:]) == nil)
}

@Test func wrongTypesAreIgnored() throws {
    #expect(BatteryReading(macProperties: ["CycleCount": "109"]) == nil)
    let r = try #require(BatteryReading(macProperties: ["CycleCount": "109", "Voltage": "x", "CurrentCapacity": 50]))
    #expect(r.cycleCount == nil && r.voltageMV == nil && r.chargePercent == 50)
}

@Test func outOfRangeChargePercentIsIgnored() throws {
    let r = try #require(BatteryReading(macProperties: ["CycleCount": 3, "CurrentCapacity": 101]))
    #expect(r.chargePercent == nil)
}

@Test func powerStates() throws {
    func state(_ p: [String: Any]) throws -> PowerState? {
        try #require(BatteryReading(macProperties: ["CycleCount": 1].merging(p) { $1 })).powerState
    }
    #expect(try state(["IsCharging": true, "ExternalConnected": true]) == .charging)
    #expect(try state(["ExternalConnected": true, "FullyCharged": true]) == .full)
    #expect(try state(["ExternalConnected": true]) == .pluggedNotCharging)
    #expect(try state(["ExternalConnected": false]) == .onBattery)
    #expect(try state(["IsCharging": false]) == nil)
    #expect(try state(["ExternalConnected": "no", "IsCharging": false]) == nil)
    #expect(try state([:]) == nil)
}

// MARK: iOS

private var ios: [String: Any] { [
    "CurrentCapacity": 70, "FullChargeCapacity": 100,
    "BatteryData": [
        "FullChargeCapacity": 7300, "DesignCapacity": 7600, "CycleCount": 200,
        "LifetimeData": ["NccpFiltered": 91],
    ] as [String: Any],
] }

@Test func iosUsesReportedHealth() throws {
    let r = try #require(BatteryReading(iosProperties: ios, pack: nil))
    #expect(r.source == .usbIOS && r.osHealthPercent == 91)
}

@Test func theOSConditionIsNotInTheDeviceProperties() throws {
    #expect(try #require(BatteryReading(macProperties: nested)).osCondition == nil)
    #expect(try #require(BatteryReading(iosProperties: ios, pack: nil)).osCondition == nil)
}

@Test func iosRejectsOutOfRangeHealth() throws {
    var p = ios
    var bd = try #require(p["BatteryData"] as? [String: Any])
    bd["LifetimeData"] = ["NccpFiltered": 0xFFFF]
    p["BatteryData"] = bd
    let r = try #require(BatteryReading(iosProperties: p, pack: nil))
    #expect(r.osHealthPercent == nil)
    #expect(abs(try #require(r.estimatedHealthPercent) - 96.05) < 0.01)
}

@Test func iPadTopLevelFullChargeCapacityIsIgnored() throws {
    let r = try #require(BatteryReading(iosProperties: ios, pack: nil))
    #expect(r.fullChargeCapacityMAh == 7300)
    // Top level alone is never a capacity.
    let only = try #require(BatteryReading(iosProperties: ["FullChargeCapacity": 100, "CycleCount": 5], pack: nil))
    #expect(only.fullChargeCapacityMAh == nil)
}

@Test func iosFallsBackToPack() throws {
    let pack: [String: Any] = ["BatteryData": ["DesignCapacity": 7600]]
    let r = try #require(BatteryReading(iosProperties: ["CycleCount": 5], pack: pack))
    #expect(r.designCapacityMAh == 7600)
}

@Test func iosHealthFallsBackToPackLifetimeData() throws {
    let pack: [String: Any] = ["BatteryData": ["LifetimeData": ["NccpFiltered": 88]]]
    let r = try #require(BatteryReading(iosProperties: ["CycleCount": 5], pack: pack))
    #expect(r.osHealthPercent == 88)
}

@Test func macIgnoresNccpFiltered() throws {
    var p = nested
    p["BatteryData"] = ["AppleRawMaxCapacity": 5856, "LifetimeData": ["NccpFiltered": 91]]
    let r = try #require(BatteryReading(macProperties: p))
    #expect(r.osHealthPercent == nil)
}

// MARK: Fix round 1

@Test func healthOnlyReadingIsKept() throws {
    let r = try #require(BatteryReading(iosProperties: ["BatteryData": ["LifetimeData": ["NccpFiltered": 90]]], pack: nil))
    #expect(r.osHealthPercent == 90)
    #expect(BatteryReading(macProperties: ["Voltage": 12_000, "Amperage": -5, "Serial": "TESTBATTERY01",
                                           "ExternalConnected": true]) == nil)
}

@Test func powerFlagsReadFromBatteryDataAsNumbers() throws {
    let p: [String: Any] = ["CycleCount": 1, "ExternalConnected": true,
                            "BatteryData": ["FullyCharged": 1]]
    #expect(try #require(BatteryReading(macProperties: p)).powerState == .full)
    let q: [String: Any] = ["CycleCount": 1, "ExternalConnected": false, "BatteryData": ["FullyCharged": 0]]
    #expect(try #require(BatteryReading(macProperties: q)).powerState == .onBattery)
    let bad: [String: Any] = ["CycleCount": 1, "ExternalConnected": 2]
    #expect(try #require(BatteryReading(macProperties: bad)).powerState == nil)
}

@Test func zeroHealthFallsThrough() throws {
    let p: [String: Any] = ["BatteryData": ["LifetimeData": ["NccpFiltered": 0], "DesignCapacity": 100,
                                            "FullChargeCapacity": 95]]
    let pack: [String: Any] = ["BatteryData": ["LifetimeData": ["NccpFiltered": 88]]]
    #expect(try #require(BatteryReading(iosProperties: p, pack: pack)).osHealthPercent == 88)
    let r = try #require(BatteryReading(iosProperties: p, pack: nil))
    #expect(r.osHealthPercent == nil && r.estimatedHealthPercent == 95)
}

/// The raw value stays as it was read.
@Test(arguments: [(0, 0), (100_000, 100_000), (100_001, nil), (Int.max, nil)] as [(Int, Int?)])
func implausibleCycleCountsCountAsNotRead(sent: Int, count: Int?) throws {
    let p: [String: Any] = ["CycleCount": sent, "CurrentCapacity": 85]
    for r in [BatteryReading(macProperties: p), BatteryReading(iosProperties: p, pack: nil)] {
        let reading = try #require(r)
        #expect(reading.cycleCount == count)
        #expect(reading.raw["battery"]?["CycleCount"] == .integer(Int64(sent)))
    }
}

@Test func blankSerialIsSkipped() throws {
    var p = nested
    p["Serial"] = "  "
    #expect(try #require(BatteryReading(macProperties: p)).batterySerial == nil)
    var bd = try #require(p["BatteryData"] as? [String: Any])
    bd["Serial"] = "TESTBATTERY02"
    p["BatteryData"] = bd
    #expect(try #require(BatteryReading(macProperties: p)).batterySerial == "TESTBATTERY02")
    let r = try #require(BatteryReading(iosProperties: ["CycleCount": 1, "Serial": ""], pack: ["Serial": "TESTBATTERY03"]))
    #expect(r.batterySerial == "TESTBATTERY03")
}

@Test func chargePercentHandlesRawCapacityUnits() throws {
    func percent(_ p: [String: Any]) throws -> Int? {
        try #require(BatteryReading(macProperties: ["CycleCount": 1].merging(p) { $1 })).chargePercent
    }
    #expect(try percent(["CurrentCapacity": 4904, "BatteryData": ["CurrentCapacity": 85]]) == 85)
    #expect(try percent(["CurrentCapacity": 90, "MaxCapacity": 1446]) == 6)
    #expect(try percent(["CurrentCapacity": 70, "MaxCapacity": 100]) == 70)
    #expect(try percent(["CurrentCapacity": 4904]) == nil)
    #expect(try percent(["CurrentCapacity": 2000, "MaxCapacity": 1000]) == nil)
}

@Test func batteryNotInstalledIsRejected() {
    #expect(BatteryReading(macProperties: nested.merging(["BatteryInstalled": false]) { $1 }) == nil)
    #expect(BatteryReading(iosProperties: ["CycleCount": 3, "BatteryInstalled": false], pack: nil) == nil)
    #expect(BatteryReading(macProperties: nested.merging(["BatteryInstalled": true]) { $1 }) != nil)
}

@Test func sentinelValuesFallThrough() throws {
    let p: [String: Any] = [
        "CycleCount": 0xFFFF, "Voltage": 0xFFFF, "DesignCapacity": 0xFFFF, "NominalChargeCapacity": 0xFFFF,
        "AppleRawMaxCapacity": 0xFFFF,
        "BatteryData": ["CycleCount": 12, "Voltage": 12_000, "DesignCapacity": 6000,
                        "NominalChargeCapacity": 5900, "AppleRawMaxCapacity": 5800],
    ]
    let r = try #require(BatteryReading(macProperties: p))
    #expect(r.cycleCount == 12 && r.voltageMV == 12_000 && r.designCapacityMAh == 6000)
    #expect(r.nominalCapacityMAh == 5900 && r.fullChargeCapacityMAh == 5800)
    let zero = try #require(BatteryReading(macProperties: ["CycleCount": 1, "Voltage": 0]))
    #expect(zero.voltageMV == nil)
    let only = try #require(BatteryReading(macProperties: ["CycleCount": 1, "AppleRawMaxCapacity": 0xFFFF]))
    #expect(only.fullChargeCapacityMAh == nil)
}

@Test func implausibleEstimateIsNil() throws {
    func estimate(_ full: Int) throws -> Double? {
        try #require(BatteryReading(macProperties: ["BatteryData": ["AppleRawMaxCapacity": full, "DesignCapacity": 100]]))
            .estimatedHealthPercent
    }
    #expect(try estimate(150) == 150)
    #expect(try estimate(103) == 103)
    #expect(try estimate(151) == nil)
}

@Test func nonIntegerNumbersAreRejected() throws {
    let r = try #require(BatteryReading(macProperties: [
        "CycleCount": true, "Voltage": 12.5, "Amperage": false, "CurrentCapacity": 50,
    ]))
    #expect(r.cycleCount == nil && r.voltageMV == nil && r.amperageMA == nil)
    #expect(BatteryReading(macProperties: ["CycleCount": 1.0]) == nil)
}

@Test func negativeValuesInUnsignedFieldsAreRejected() throws {
    let r = try #require(BatteryReading(macProperties: [
        "CycleCount": 5, "Voltage": -1, "BatteryData": ["Voltage": 12_000, "AppleRawMaxCapacity": -5],
    ]))
    #expect(r.voltageMV == 12_000 && r.fullChargeCapacityMAh == nil)
    #expect(BatteryReading(macProperties: ["CycleCount": -3]) == nil)
}

@Test func iosLookupPrecedence() throws {
    let top: [String: Any] = ["CycleCount": 1, "DesignCapacity": 7000,
                              "BatteryData": ["CycleCount": 2, "DesignCapacity": 7100, "Serial": "TESTBATTERY02"]]
    let pack: [String: Any] = ["CycleCount": 4, "DesignCapacity": 7300, "Serial": "TESTBATTERY04",
                               "BatteryData": ["CycleCount": 3, "DesignCapacity": 7200, "Serial": "TESTBATTERY03"]]
    let r = try #require(BatteryReading(iosProperties: top, pack: pack))
    #expect(r.cycleCount == 1 && r.designCapacityMAh == 7000 && r.batterySerial == "TESTBATTERY02")
    var noTop = top
    noTop["CycleCount"] = nil
    noTop["DesignCapacity"] = nil
    let s = try #require(BatteryReading(iosProperties: noTop, pack: pack))
    #expect(s.cycleCount == 2 && s.designCapacityMAh == 7100)
    var bare = noTop
    bare["BatteryData"] = ["Foo": 1]
    let t = try #require(BatteryReading(iosProperties: bare, pack: pack))
    #expect(t.cycleCount == 3 && t.designCapacityMAh == 7200 && t.batterySerial == "TESTBATTERY03")
}

@Test func packTopLevelFallback() throws {
    let r = try #require(BatteryReading(iosProperties: ["CycleCount": 1],
                                        pack: ["AppleRawMaxCapacity": 7000, "Serial": "TESTBATTERY04"]))
    #expect(r.fullChargeCapacityMAh == 7000 && r.batterySerial == "TESTBATTERY04")
    // A pack's top-level FullChargeCapacity is not mAh either.
    let q = try #require(BatteryReading(iosProperties: ["CycleCount": 1], pack: ["FullChargeCapacity": 100]))
    #expect(q.fullChargeCapacityMAh == nil)
}

// MARK: Fix round 2

@Test func extremeChargeValuesDoNotTrap() throws {
    let extreme: [String: Any] = ["CycleCount": 5, "CurrentCapacity": Int.max, "MaxCapacity": 2]
    let mac = try #require(BatteryReading(macProperties: extreme))
    #expect(mac.chargePercent == nil && mac.cycleCount == 5)
    let ios = try #require(BatteryReading(iosProperties: extreme, pack: nil))
    #expect(ios.chargePercent == nil && ios.cycleCount == 5)
    let huge = try #require(BatteryReading(macProperties: ["CycleCount": 5, "CurrentCapacity": NSNumber(value: UInt64.max), "MaxCapacity": 1]))
    #expect(huge.chargePercent == nil)
}
