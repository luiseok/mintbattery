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
    #expect(BatteryReading(macProperties: ["CycleCount": "109"])?.cycleCount == nil)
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
    #expect(try state(["IsCharging": false]) == .onBattery)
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
