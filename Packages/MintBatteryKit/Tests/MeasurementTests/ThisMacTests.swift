import Foundation
import Testing
@testable import Measurement

struct ThisMacTests {
    @Test func thisMacHasModelAndChip() {
        let mac = DeviceIdentity.thisMac()
        #expect(mac.kind == .mac)
        #expect(mac.hardwareModel.contains("Mac"))   // "VirtualMac2,1" on a hosted runner
        #expect(mac.chip?.isEmpty == false)
        #expect((mac.memoryBytes ?? 0) > 0)
        #expect((mac.storageBytes ?? 0) > 0)
        #expect(!mac.osVersion.isEmpty)
    }

    @Test func blankTextIsNil() {
        #expect(DeviceIdentity.nonBlank("") == nil)
        #expect(DeviceIdentity.nonBlank(" \n\t") == nil)
        #expect(DeviceIdentity.nonBlank("TESTDEVICE01") == "TESTDEVICE01")
    }

    @Test func macBatteryReaderConformsAndDoesNotCrash() {
        // Desktop Macs have no battery, so only the type is asserted there.
        let reader: any MacBatteryReading = MacBatteryReader()
        if case .reading(let reading) = reader.read() { #expect(reading.source == .macLocal) }
    }

    /// Run with MB_LIVE=1 to compare against System Settings > Battery.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MB_LIVE"] == "1"))
    func liveReading() async throws {
        let health = await SystemProfilerHealthReader().readHealth()
        guard case .reading(let reading) = MacBatteryReader().read() else {
            Issue.record("no battery, or unreadable")
            return
        }
        let percent = try #require(health.percent)
        #expect((1...100).contains(percent))
        #expect((reading.cycleCount ?? -1) >= 0)
        print("osHealthPercent=\(percent) condition=\(health.condition?.rawValue ?? "nil") cycleCount=\(reading.cycleCount.map(String.init) ?? "nil")")
        // A virtual Mac has no SMART data, so the SSD is optional here.
        if let ssd = InternalStorageReader().read() {
            print("ssd percentageUsed=\(ssd.percentageUsed) terabytesWritten=\(Double(ssd.bytesWritten) / 1e12) powerCycles=\(ssd.powerCycles) powerOnHours=\(ssd.powerOnHours)")
        } else {
            print("ssd=nil")
        }
    }
}
