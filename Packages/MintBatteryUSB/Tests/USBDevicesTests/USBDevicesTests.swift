import CUSBBridge
import Foundation
import History
import Measurement
import Monitoring
import os
import Testing
@testable import USBDevices

private var battery: [String: Any] { [
    "Serial": "TESTBATTERY01", "CycleCount": 109, "CurrentCapacity": 85,
    // Registries give negative numbers like this.
    "Amperage": NSNumber(value: UInt64(bitPattern: -512)),
    "BatteryData": [
        "AppleRawMaxCapacity": 2_800, "DesignCapacity": 3_500, "LifetimeData": ["NccpFiltered": 92],
    ] as [String: Any],
] }
private let identity = [
    "DeviceName": "Test Phone", "ProductType": "iPhone16,1", "ProductVersion": "26.1", "SerialNumber": "TESTDEVICE01",
]

extension USBReadResult {
    /// What was read. Throws if the result is another.
    fileprivate func ok() throws -> (identity: DeviceIdentity, battery: BatteryReading?) {
        let read: (DeviceIdentity, BatteryReading?)? = if case .ok(let identity, let battery) = self { (identity, battery) } else { nil }
        return try #require(read, "\(self)")
    }
}

struct AnswerTests {
    private func result(_ answer: [String: Any]) -> USBReadResult { DeviceSession.result(of: FakeUSBService.xml(answer)) }

    @Test func normal() throws {
        let (device, battery) = try result(["Identity": identity, "Battery": battery]).ok()
        let reading = try #require(battery)
        #expect(device.kind == .iphone && device.serial == "TESTDEVICE01" && device.osVersion == "26.1")
        #expect(reading.cycleCount == 109 && reading.osHealthPercent == 92 && reading.source == .usbIOS)
        #expect(reading.batterySerial == "TESTBATTERY01" && reading.amperageMA == -512)
    }

    @Test func packFillsTheGaps() throws {
        let answer = ["Identity": identity, "Battery": ["CycleCount": 109], "BatteryPack": battery]
        #expect(try result(answer).ok().battery?.osHealthPercent == 92)
    }

    @Test func noBattery() throws {
        let device = try #require(DeviceIdentity(iosProperties: identity))
        #expect(result(["Identity": identity]) == .ok(device, nil))
        #expect(result(["Identity": identity, "Battery": "none"]) == .ok(device, nil))
    }

    @Test func brokenAnswersFail() {
        let whole = FakeUSBService.xml(["Identity": identity, "Battery": battery])
        for xml in [Data(), whole.prefix(whole.count / 2), Data("<plist>".utf8), FakeUSBService.xml(["a", "b"])] {
            #expect(DeviceSession.result(of: xml) == .failed)
        }
        #expect(result(["Battery": battery]) == .failed)
        #expect(result(["Identity": "none"]) == .failed)
    }

    /// Only a device that says what it is. Anything else may be an iPhone in trouble.
    @Test(arguments: [
        ("iPod9,1", USBReadResult.unsupported), ("AppleTV5,3", .unsupported), ("", .failed), (nil, .failed),
    ] as [(String?, USBReadResult)]) func otherKindsOfDevicesAreNotSupported(type: String?, expected: USBReadResult) {
        var other: [String: Any] = identity
        other["ProductType"] = type
        for version in ["26.1", nil] {
            other["ProductVersion"] = version
            #expect(result(["Identity": other, "Battery": battery]) == expected)
        }
    }
}

/// Runs the C code and the libraries against a made-up service.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FakeServiceTests {
    private let source = LibimobiledeviceSource()
    private let service: FakeUSBService

    /// One for all tests, because the subscription to its events lasts as long as the process.
    private static let shared: Result<FakeUSBService, any Error> = Result {
        _ = environmentAfterFirstCall
        let service = try FakeUSBService()
        setenv("USBMUXD_SOCKET_ADDRESS", "UNIX:\(service.path)", 1)
        atexit { _ = try? unlink(FakeServiceTests.shared.get().path) }
        return service
    }

    /// Our first call goes to the real service of this Mac, but only asks for the list.
    private static let environmentAfterFirstCall: String? = {
        setenv("USBMUXD_SOCKET_ADDRESS", "UNIX:/nonexistent", 1)
        var list: UnsafeMutablePointer<mb_usb_attachment_t>?
        var count = 0
        _ = mb_usb_list(&list, &count)
        mb_usb_free(list)
        return getenv("USBMUXD_SOCKET_ADDRESS").map { String(cString: $0) }
    }()

    init() throws {
        service = try Self.shared.get()
        service.reset()
    }

    private func device(_ connection: Int = 1, serial: String = "TESTDEVICE01") -> FakeUSBService.Device {
        var device = FakeUSBService.Device(connection: connection, registry: ["AppleSmartBattery": battery])
        device.identity["SerialNumber"] = serial
        return device
    }

    /// Plugs the device in and reads it once.
    private func read(_ device: FakeUSBService.Device) async throws -> USBReadResult {
        service.plugIn("TESTUDID01", device)
        let session = source.session(for: try #require(await source.attachedDevices()?.first))
        defer { session.close() }
        return await session.read()
    }

    /// Returns once `condition` holds. The time limit of the suite ends a wait for nothing.
    private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func anotherServerIsNotUsed() { #expect(Self.environmentAfterFirstCall == nil) }

    @Test func listsDevicesWithoutAskingThem() async throws {
        #expect(await source.attachedDevices() == [])
        service.plugIn("TESTUDID01", device(7))
        service.plugIn("TESTUDID02", device(8))
        let attached = try #require(await source.attachedDevices())
        #expect(Set(attached) == [
            USBAttachment(udid: "TESTUDID01", connection: 7), USBAttachment(udid: "TESTUDID02", connection: 8),
        ])
        #expect(service.requests.isEmpty)
        try await until { service.openConnections <= 1 }   // at most the subscription
    }

    @Test func aDeviceListedTwiceIsAttachedOnce() async throws {
        var twice = device(7)
        twice.otherConnection = 8
        service.plugIn("TESTUDID01", twice)
        let attached = try #require(await source.attachedDevices())
        #expect(attached == [USBAttachment(udid: "TESTUDID01", connection: 7)])
        // It is the one that `mb_usb_open` finds, which fails for any other.
        let session = source.session(for: try #require(attached.first))
        defer { session.close() }
        #expect(try await session.read().ok().battery?.cycleCount == 109)
    }

    @Test func readsTheBattery() async throws {
        let (identity, battery) = try await read(device()).ok()
        let reading = try #require(battery)
        #expect(identity == DeviceIdentity(
            kind: .iphone, serial: "TESTDEVICE01", hardwareModel: "iPhone16,1", deviceName: "Test Phone", osVersion: "26.1"))
        #expect(reading.osHealthPercent == 92 && reading.cycleCount == 109 && reading.amperageMA == -512)
        #expect(service.requests.filter { $0 == "StartSession" }.count == 1)
    }

    /// As devices answer. The numbers that identify the storage stay in C.
    private var storage: [String: Any] { [
        "Model Number": "TESTSSD01", "Serial Number": "TESTSTORAGE01",
        "Controller Characteristics": ["vendor-name": "TESTVENDOR      ", "controller-unique-id": "TESTSTORAGE01"],
    ] }

    /// With everything there is to know.
    private func pad() -> FakeUSBService.Device {
        var pad = device()
        pad.identity.merge(["TotalDiskCapacity": 256_000_000_000, "TelephonyCapability": true] as [String: Any]) { $1 }
        pad.registry["IONVMeController"] = storage
        return pad
    }

    private func readDetails(_ device: FakeUSBService.Device) async throws -> DeviceDetails? {
        service.plugIn("TESTUDID01", device)
        let session = source.session(for: USBAttachment(udid: "TESTUDID01", connection: 1))
        defer { session.close() }
        // The battery is read before and after, with the same session.
        #expect(try await session.read().ok().battery?.cycleCount == 109)
        let details = await session.readDetails()
        #expect(try await session.read().ok().battery?.cycleCount == 109)
        return details
    }

    @Test func readsTheDetails() async throws {
        #expect(try await readDetails(pad()) == DeviceDetails(
            storageBytes: 256_000_000_000, storageModel: "TESTSSD01", storageManufacturer: "TESTVENDOR", isCellular: true))
        #expect(try await readDetails(device()) == DeviceDetails())

        // A reading of the battery does not wait for them.
        service.reset()
        service.plugIn("TESTUDID01", pad())
        let handle = try #require(mb_usb_open("TESTUDID01", 1))
        defer { mb_usb_close(handle) }
        var xml: UnsafeMutablePointer<CChar>?
        var length = 0
        #expect(mb_usb_read(handle, &xml, &length) == MB_USB_OK)
        mb_usb_free(xml)
        #expect(!service.requests.contains { $0.contains("Capa") || $0.contains("NVMe") })

        #expect(mb_usb_read_details(handle, &xml, &length) == MB_USB_OK)
        defer { mb_usb_free(xml) }
        let text = String(decoding: Data(bytes: try #require(xml), count: length), as: UTF8.self)
        #expect(text.contains("TESTSSD01") && !text.contains("TESTSTORAGE01"))
    }

    /// What was read before counts, and nothing is asked after it.
    @Test func lostConnectionsEndTheDetails() async throws {
        for (step, expected) in [
            ("GetValue TelephonyCapability", DeviceDetails()), ("GetValue TotalDiskCapacity", DeviceDetails(isCellular: true)),
            ("IORegistry IONVMeController", DeviceDetails(storageBytes: 256_000_000_000, isCellular: true)),
        ] {
            var odd = pad()
            odd.dropped = [step]
            #expect(try await readDetails(odd) == expected, "\(step)")
            odd.dropped = []
            odd.raw = [step: FakeUSBService.frame(Data("not a property list".utf8))]
            #expect(try await readDetails(odd) == expected, "\(step)")
        }
    }

    @Test func refusedDetailsAreLeftOut() async throws {
        for error in ["MissingValue", "GetProhibited", "InvalidService"] {
            var odd = pad()
            odd.raw["GetValue TotalDiskCapacity"] = FakeUSBService.frame(
                FakeUSBService.xml(["Request": "GetValue", "Error": error]))
            #expect(try await readDetails(odd) == DeviceDetails(
                storageModel: "TESTSSD01", storageManufacturer: "TESTVENDOR", isCellular: true), "\(error)")
        }
    }

    @Test func oddStorageIsNoProblem() async throws {
        for odd in [["Model Number": 5, "Controller Characteristics": "none"], ["Other": true],
                    ["Controller Characteristics": ["vendor-name": ["a"]]]] as [[String: Any]] {
            var other = device()
            other.registry["IONVMeController"] = odd
            #expect(try await readDetails(other) == DeviceDetails())
        }
    }

    /// It is not asked again for trust because of them.
    @Test func detailsNeverAskForTrust() async throws {
        var new = pad()
        new.record = FakeUSBService.xml(["HostID": "TESTHOST"])
        new.trustedHost = nil
        new.identity["DevicePublicKey"] = Data(Self.publicKey.utf8)
        service.reset()
        service.plugIn("TESTUDID01", new)
        let session = source.session(for: USBAttachment(udid: "TESTUDID01", connection: 1))
        defer { session.close() }
        #expect(await session.readDetails() == nil)
        #expect(!service.requests.contains("Pair"))
    }

    @Test func otherEntriesAreTried() async throws {
        var old = device()
        old.registry = ["AppleSmartBattery": [:], "AppleARMPMUCharger": battery]
        #expect(try await read(old).ok().battery?.cycleCount == 109)
        old.registry = ["AppleSmartBattery": ["CycleCount": 5], "AppleSmartBatteryPack": battery]
        let reading = try await read(old).ok().battery
        #expect(reading?.cycleCount == 5 && reading?.osHealthPercent == 92)
    }

    @Test func aMissingLevelIsNoProblem() async throws {
        var other = device()
        other.raw["IORegistry AppleSmartBattery"] = FakeUSBService.frame(
            FakeUSBService.xml(["Status": "Success", "Diagnostics": battery]))
        #expect(try await read(other).ok().battery?.cycleCount == 109)
    }

    @Test func aDeviceWithoutABatteryIsRead() async throws {
        var other = device()
        other.registry = [:]
        #expect(try await read(other).ok().battery == nil)
    }

    @Test func anotherKindOfDeviceIsNotSupported() async throws {
        var other = device()
        other.identity["ProductType"] = "AppleTV5,3"
        other.registry = [:]
        #expect(try await read(other) == .unsupported)
    }

    @Test(arguments: [
        ("PasswordProtected", USBReadResult.needsTrust), ("InvalidHostID", .needsTrust),
        ("PairingDialogResponsePending", .needsTrust), ("UserDeniedPairing", .deniedTrust),
    ]) func refusals(error: String, result: USBReadResult) async throws {
        var locked = device()
        locked.errors = ["StartService": error]
        #expect(try await read(locked) == result)
        locked.errors = ["StartSession": error, "Pair": error]
        locked.identity["DevicePublicKey"] = Data(Self.publicKey.utf8)
        #expect(try await read(locked) == result)
    }

    /// Without a record of an earlier pairing, or with one that the device has forgotten, it shows
    /// its dialog. Only a new pairing replaces the record.
    @Test(arguments: [nil, FakeUSBService.xml(["HostID": "TESTHOST"])])
    func aDeviceThatDoesNotKnowThisMacIsAskedForTrust(record: Data?) async throws {
        var new = device()
        new.record = record
        new.trustedHost = nil
        new.identity["DevicePublicKey"] = Data(Self.publicKey.utf8)
        for (error, result) in [
            ("PasswordProtected", USBReadResult.needsTrust), ("PairingDialogResponsePending", .needsTrust),
            ("UserDeniedPairing", .deniedTrust), ("InvalidService", .failed),
        ] {
            new.errors = ["Pair": error]
            service.reset()
            #expect(try await read(new) == result)
            #expect(service.requests.filter { $0 == "Pair" }.count == 1)
            #expect(service.record("TESTUDID01") == record)
        }
        new.errors = [:]
        service.reset()
        #expect(try await read(new).ok().battery?.cycleCount == 109)
        #expect(service.requests.filter { $0 == "Pair" }.count == 1)
        let saved = try #require(service.record("TESTUDID01"))
        #expect(saved != record)

        // Known from now on.
        new.record = saved
        new.trustedHost = try #require(
            (PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: Any])?["HostID"] as? String)
        service.reset()
        #expect(try await read(new).ok().battery?.cycleCount == 109)
        #expect(!service.requests.contains("Pair"))
    }

    /// Made for this test. Its private half was thrown away.
    private static let publicKey = """
        -----BEGIN RSA PUBLIC KEY-----
        MIGJAoGBAMswAE3X1Na1CuiH2XZHTBRzLNQCjk+QFhkJLyT1rRzinjD62Chp5cWK
        h7b2gKEYtaRevIeeg6+r2y01rsvsg5rveaqvR4Ve7/j5ZvuJswElodqFMZWJSVVl
        e6hKwObSuXrmvTME2r1Hb52ezOWkmTyOIiJ8dG/tpR20rEOvOcd3AgMBAAE=
        -----END RSA PUBLIC KEY-----

        """

    @Test func otherErrorsDoNot() async throws {
        var broken = device()
        broken.errors = ["StartSession": "InvalidService"]
        #expect(try await read(broken) == .failed)
    }

    /// No answer, or a connection that ends, at any step. Never taken for a missing battery.
    @Test(arguments: [
        "QueryType", "StartSession", "GetValue SerialNumber", "StartService", "IORegistry AppleSmartBattery", "Goodbye",
    ]) func lostConnectionsFail(step: String) async throws {
        var lost = device()
        if step == "Goodbye" { lost.registry = [:] }
        lost.dropped = [step]
        #expect(try await read(lost) == .failed)
        #expect(try await read(device()).ok().battery?.cycleCount == 109)
    }

    /// Although the device goes on answering: the next reply could belong to this question.
    @Test(arguments: ["GetValue SerialNumber", "IORegistry AppleSmartBattery"])
    func brokenRepliesFail(step: String) async throws {
        let whole = FakeUSBService.xml(["Status": "Success"])
        let replies = [
            FakeUSBService.frame(Data()), FakeUSBService.frame(Data("not a property list".utf8)),
            FakeUSBService.frame(whole.prefix(whole.count / 2)),
            FakeUSBService.frame(Data("bplist00\u{1}\u{2}\u{3}".utf8)),
        ]
        for (number, reply) in replies.enumerated() {
            var broken = device()
            broken.raw = [step: reply]
            #expect(try await read(broken) == .failed, "\(number)")
        }
    }

    /// Control characters and broken UTF-8, like half a character at the end of a name.
    @Test(arguments: [[1], [0], [0xFF], [0xED, 0xA0, 0x80], [0xEA, 0xB0]] as [[UInt8]])
    func oddCharactersAreNoProblem(odd: [UInt8]) async throws {
        func reply(_ value: [String: Any]) -> Data {
            var xml = FakeUSBService.xml(value)
            if let place = xml.range(of: Data("@".utf8)) { xml.replaceSubrange(place, with: odd) }
            return FakeUSBService.frame(xml)
        }
        var other = device()
        other.raw["GetValue DeviceName"] = reply(["Request": "GetValue", "Value": "Test@"])
        let (identity, reading) = try await read(other).ok()
        #expect(identity.deviceName?.hasPrefix("Test") == true && reading?.cycleCount == 109)

        other = device()
        let properties = battery.merging(["Unused": "@"]) { $1 }
        other.raw["IORegistry AppleSmartBattery"] = reply(["Status": "Success", "Diagnostics": ["IORegistry": properties]])
        #expect(try await read(other).ok().battery?.cycleCount == 109)
    }

    /// A binary property list can hold U+0000, at which a string ends for C. libplist has an
    /// assertion against that, which would end the app. `QueryType` comes before any pairing.
    @Test func stringsWithANullDoNotEndTheProcess() async throws {
        func reply(_ value: [String: Any]) -> Data { FakeUSBService.frame(FakeUSBService.data(value, .binary)) }
        let properties = battery.merging(["Unused": "\u{D55C}\0\u{AE00}"]) { $1 }
        let success: [String: Any] = ["Status": "Success\0\u{D55C}", "Diagnostics": ["IORegistry": properties]]
        for (step, answer) in [
            ("QueryType", ["Request": "QueryType", "Type": "com.apple.mobile.lockdown\0\u{D55C}"]),
            ("IORegistry AppleSmartBattery", success),
            ("Goodbye", ["Status": "\0\u{D55C}"]),
        ] as [(String, [String: Any])] {
            var odd = device()
            odd.raw = [step: reply(answer)]
            #expect(try await read(odd).ok().battery?.cycleCount == 109, "\(step)")
        }
    }

    /// One megabyte is far more than a battery has to say.
    @Test func tooLongAnswersFail() async throws {
        var long = device()
        long.registry["AppleSmartBattery"]?["Padding"] = String(repeating: "X", count: 1_100_000)
        #expect(try await read(long) == .failed)

        // A device can send a short binary property list, which holds equal strings only once.
        let repeated = battery.merging(["Padding": Array(repeating: String(repeating: "X", count: 1_000), count: 1_100)]) { $1 }
        let short = FakeUSBService.data(["Status": "Success", "Diagnostics": ["IORegistry": repeated]], .binary)
        #expect(short.count < 10_000)
        long.raw["IORegistry AppleSmartBattery"] = FakeUSBService.frame(short)
        #expect(try await read(long) == .failed)
    }

    @Test func aStaleSessionDoesNotReadTheNewConnection() async throws {
        service.plugIn("TESTUDID01", device(1))
        let first = source.session(for: USBAttachment(udid: "TESTUDID01", connection: 1))
        service.plugIn("TESTUDID01", device(2))
        #expect(await first.read() == .failed)
        #expect(service.requests.isEmpty)
        first.close()
    }

    @Test func aClosedSessionReadsNothing() async throws {
        service.plugIn("TESTUDID01", device(1))
        let session = source.session(for: USBAttachment(udid: "TESTUDID01", connection: 1))
        session.close()
        #expect(await session.read() == .failed)
        #expect(service.requests.isEmpty)
    }

    @Test func changesAreAnnounced() async throws {
        _ = await source.attachedDevices()
        try await until { service.isWatched }
        var changes = source.changes().makeAsyncIterator()
        service.plugIn("TESTUDID01", device())
        _ = await changes.next()
        service.unplug("TESTUDID01")
        _ = await changes.next()
    }

    /// With the monitor: the time limit, quick replugging, and one hung device beside another.
    @Test func aHungDeviceWorksAgainAfterItIsPluggedInAnew() async throws {
        var hung = device(1)
        hung.ignored = ["StartSession"]
        service.plugIn("TESTUDID01", hung)
        service.plugIn("TESTUDID02", device(2, serial: "TESTDEVICE02"))
        let store = try HistoryStore.inMemory(appVersion: "1.0.0")
        let monitor = await USBMonitor(
            source: source, store: store, app: AppVersion(version: "1.0.0", build: "7"), readTimeout: .seconds(2))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await monitor.tick(now: start)
        #expect(await monitor.devices.first { $0.id == "TESTUDID01" }?.state == .unresponsive)
        #expect(await monitor.devices.first { $0.id == "TESTUDID02" }?.state == .ready)

        // The hung connection stays open meanwhile.
        service.plugIn("TESTUDID01", device(3))
        await monitor.tick(now: start.addingTimeInterval(5))
        #expect(await monitor.devices.first { $0.id == "TESTUDID01" }?.state == .ready)
        #expect(try store.devices().count == 2)
    }

    @Test func manyDevicesAreReadAtOnce() async throws {
        for number in 1...6 { service.plugIn("TESTUDID0\(number)", device(number, serial: "TESTDEVICE0\(number)")) }
        let attached = try #require(await source.attachedDevices())
        #expect(attached.count == 6)
        for _ in 0..<5 {
            let results = await withTaskGroup(of: USBReadResult.self) { group in
                for attachment in attached {
                    let session = source.session(for: attachment)
                    group.addTask {
                        defer { session.close() }
                        return await session.read()
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            #expect(results.count == 6)
            for result in results { #expect(try result.ok().battery?.cycleCount == 109) }
        }
    }
}
