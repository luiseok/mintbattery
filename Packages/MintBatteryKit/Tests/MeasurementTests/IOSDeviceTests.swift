import Foundation
@testable import Measurement
import Testing

struct IOSDeviceTests {
    private let phone = [
        "DeviceName": "Test Phone", "ProductType": "iPhone16,1", "ProductVersion": "26.1", "SerialNumber": "TESTDEVICE01",
    ]

    @Test func identity() {
        #expect(DeviceIdentity(iosProperties: phone) == DeviceIdentity(
            kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", deviceName: "Test Phone", osVersion: "26.1"))
        #expect(DeviceIdentity(iosProperties: phone.merging(["ProductType": "iPad13,19"]) { $1 })?.kind == .ipad)
    }

    /// Without them nothing can be recorded, and the kind decides in whose history it would go.
    @Test(arguments: ["ProductType", "ProductVersion"]) func modelAndVersionAreNeeded(key: String) {
        for value: Any? in [nil, "", " ", 17, String(repeating: "X", count: 129)] {
            var properties: [String: Any] = phone
            properties[key] = value
            #expect(DeviceIdentity(iosProperties: properties) == nil)
        }
    }

    @Test func otherKindsOfDevicesAreNotMeasured() {
        #expect(DeviceIdentity(iosProperties: phone.merging(["ProductType": "iPod9,1"]) { $1 }) == nil)
    }

    @Test func nameAndSerialCanBeMissing() {
        for value: Any? in [nil, "", " \n", 17, String(repeating: "X", count: 129)] {
            var properties: [String: Any] = phone
            properties["DeviceName"] = value
            properties["SerialNumber"] = value
            let identity = DeviceIdentity(iosProperties: properties)
            #expect(identity != nil && identity?.deviceName == nil && identity?.serial == nil)
        }
    }
}
