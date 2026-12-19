import Foundation
import Measurement
import Testing
@testable import History
@testable import Monitoring

struct DeviceNamingTests {
    private func device(_ model: String, serial: String, kind: DeviceKind = .iphone) -> DeviceRecord {
        DeviceRecord(
            id: UUID(), kind: kind, serial: serial, hardwareModel: model, chip: nil, memoryBytes: nil,
            storageBytes: nil, firstSeenAt: .distantPast, lastSeenAt: .distantPast)
    }

    private func names(_ devices: [DeviceRecord]) -> [String?] {
        let names = DeviceNaming.pastDeviceNames(devices)
        return devices.map { names[$0.id] }
    }

    @Test func marketingNames() {
        #expect(DeviceNaming.marketingName("iPhone16,1") == "iPhone 15 Pro")
        #expect(DeviceNaming.marketingName("iPad13,19") == "iPad (10th generation)")
        #expect(DeviceNaming.marketingName("iPhone99,1") == nil)
        #expect(DeviceNaming.marketingName("") == nil)
    }

    /// Some iPads add a letter for the size of their memory.
    @Test func memoryVariantsHaveTheSameName() {
        #expect(DeviceNaming.marketingName("iPad16,3-A") == "iPad Pro 11-inch (M4)")
        #expect(DeviceNaming.marketingName("iPad16,3") == "iPad Pro 11-inch (M4)")
    }

    @Test func pastNames() {
        #expect(names([
            device("iPhone16,1", serial: "TESTDEVICE01"), device("iPhone99,1", serial: "TESTDEVICE02"),
            device("", serial: "TESTDEVICE03"), device("", serial: "TESTDEVICE04", kind: .ipad),
            device("Mac15,6", serial: "TESTDEVICE05", kind: .mac),
        ]) == ["iPhone 15 Pro", "iPhone99,1", "iPhone", "iPad", "Mac15,6"])
    }

    /// Two identifiers can have one name.
    @Test func equalNamesAreToldApartBySerial() {
        #expect(names([
            device("iPad13,18", serial: "TESTDEVICE01", kind: .ipad), device("iPad13,19", serial: "TESTDEVICE02", kind: .ipad),
            device("iPhone16,1", serial: "TESTDEVICE03"),
        ]) == ["iPad (10th generation) (CE01)", "iPad (10th generation) (CE02)", "iPhone 15 Pro"])
    }
}
