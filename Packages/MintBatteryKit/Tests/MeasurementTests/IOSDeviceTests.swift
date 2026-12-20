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

    @Test(arguments: [
        ("iPhone16,1", "iPhone 15 Pro"), ("iPad13,19", "iPad (10th generation)"), ("iPhone99,1", nil), ("", nil),
        // Some iPads add a letter for the size of their memory.
        ("iPad16,3", "iPad Pro 11-inch (M4)"), ("iPad16,3-A", "iPad Pro 11-inch (M4)"),
    ] as [(String, String?)]) func marketingNames(model: String, name: String?) {
        #expect(DeviceIdentity.marketingName(of: model) == name)
        #expect(DeviceIdentity(kind: .iphone, hardwareModel: model, osVersion: "26.1").marketingName == name)
    }

    @Test func aGivenMarketingNameIsKept() {
        let identity = DeviceIdentity(kind: .iphone, hardwareModel: "iPhone16,1", marketingName: "Other", osVersion: "26.1")
        #expect(identity.marketingName == "Other")
    }

    /// Without them nothing can be recorded, and the kind decides in whose history it would go.
    @Test(arguments: ["ProductType", "ProductVersion"]) func modelAndVersionAreNeeded(key: String) {
        for value: Any? in [nil, "", " ", 17, String(repeating: "X", count: 129)] {
            var properties: [String: Any] = phone
            properties[key] = value
            #expect(DeviceIdentity(iosProperties: properties) == nil)
        }
    }

    /// They are told apart from devices that do not say what they are.
    @Test(arguments: [("iPod9,1", true), ("AppleTV5,3", true), ("iPad13,19", false), ("", false)])
    func otherKindsOfDevicesAreNotMeasured(model: String, isOther: Bool) {
        let properties = phone.merging(["ProductType": model]) { $1 }
        #expect(DeviceIdentity.isOtherKind(iosProperties: properties) == isOther)
        if isOther { #expect(DeviceIdentity(iosProperties: properties) == nil) }
    }

    @Test func details() {
        // As devices send them, with spaces at the end.
        let details = DeviceDetails(iosProperties: [
            "TotalDiskCapacity": 256_000_000_000, "TelephonyCapability": true, "Model": "TESTSSD01",
            "Manufacturer": "TESTVENDOR      ",
        ])
        #expect(details == DeviceDetails(
            storageBytes: 256_000_000_000, storageModel: "TESTSSD01", storageManufacturer: "TESTVENDOR", isCellular: true))
        #expect(DeviceDetails(iosProperties: ["TelephonyCapability": false]) == DeviceDetails(isCellular: false))
        #expect(DeviceDetails(iosProperties: [:]) == DeviceDetails())

        var identity = DeviceIdentity(kind: .ipad, serial: "TESTDEVICE01", hardwareModel: "iPad13,6", osVersion: "27.4")
        identity.add(details)
        #expect(identity.storageModel == "TESTSSD01" && identity.storageManufacturer == "TESTVENDOR")
        #expect(identity.storageBytes == 256_000_000_000 && identity.isCellular == true)
        #expect(identity.serial == "TESTDEVICE01")
    }

    @Test func oddDetailsCountAsUnread() {
        let long = String(repeating: "X", count: 129)
        let odd: [Any] = [
            "", " ", -1, 5, 0.5, Double.infinity, Double.nan, UInt64.max, Int64.max, Data(), [1], ["a": 1], long,
        ]
        for value in odd {
            let details = DeviceDetails(iosProperties: [
                "TotalDiskCapacity": value, "TelephonyCapability": value, "Model": value, "Manufacturer": value,
            ])
            #expect(details == DeviceDetails(), "\(value)")
        }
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
