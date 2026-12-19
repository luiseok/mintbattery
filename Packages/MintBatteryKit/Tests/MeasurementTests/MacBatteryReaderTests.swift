import Testing
@testable import Measurement

@Test func missingBatteryIsNotAFailedRead() throws {
    let properties: [String: Any] = ["BatteryInstalled": true, "CycleCount": 109]
    let reading = try #require(BatteryReading(macProperties: properties))
    #expect(MacBatteryReader.result(properties) == .reading(reading))
    #expect(MacBatteryReader.result(["BatteryInstalled": false, "CycleCount": 0]) == .noBattery)
    #expect(MacBatteryReader.result(["BatteryInstalled": true]) == .failed)
    #expect(MacBatteryReader.result([:]) == .failed)
}
