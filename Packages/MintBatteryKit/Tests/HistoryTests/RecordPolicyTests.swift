import Foundation
import Measurement
import Testing
@testable import History

struct RecordPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var last: LastKnownBattery {
        LastKnownBattery(measuredAt: start, cycleCount: 109, osHealthPercent: 92, batterySerial: "TESTBATTERY01")
    }

    private func records(
        after seconds: TimeInterval, last: LastKnownBattery? = nil, _ change: (inout BatteryReading) -> Void = { _ in }
    ) throws -> Bool {
        try RecordPolicy.shouldRecord(
            Sample.battery(change), last: last ?? self.last, at: start.addingTimeInterval(seconds))
    }

    @Test func firstReadingIsRecorded() throws {
        #expect(try RecordPolicy.shouldRecord(Sample.battery(), last: nil, at: start))
        #expect(RecordPolicy.shouldRecord(Sample.storage(), lastPercentageUsed: nil, lastAt: nil, at: start))
    }

    @Test func unchangedWithinADayIsNot() throws {
        #expect(try !records(after: 86_399))
    }

    @Test func unchangedAfterADayIs() throws {
        #expect(try records(after: 86_400))
    }

    @Test func eachTriggerRecords() throws {
        #expect(try records(after: 60) { $0.cycleCount = 110 })
        #expect(try records(after: 60) { $0.osHealthPercent = 91 })
        #expect(try records(after: 60) { $0.batterySerial = "TESTBATTERY02" })
    }

    @Test func capacityNoiseDoesNot() throws {
        #expect(try !records(after: 60) { $0.fullChargeCapacityMAh = 5_856 })
    }

    @Test func nilIsNotAChange() throws {
        #expect(try !records(after: 60) { $0.osHealthPercent = nil })
        #expect(try !records(after: 60) { $0.cycleCount = nil })
        #expect(try !records(after: 60) { $0.batterySerial = nil })
    }

    @Test func firstKnownValueIsAChange() throws {
        var unread = last
        unread.osHealthPercent = nil
        #expect(try records(after: 60, last: unread))
    }

    @Test func clockGoingBackwardsDoesNot() throws {
        #expect(try !records(after: -60))
        #expect(try !records(after: -10 * 86_400))
        #expect(try records(after: -60) { $0.osHealthPercent = 91 })
    }

    @Test func storageWearChangeRecords() {
        func records(_ reading: StorageReading, after seconds: TimeInterval) -> Bool {
            RecordPolicy.shouldRecord(
                reading, lastPercentageUsed: 2, lastAt: start, at: start.addingTimeInterval(seconds))
        }
        #expect(records(Sample.storage { $0.percentageUsed = 3 }, after: 60))
        #expect(!records(Sample.storage { $0.bytesWritten += 1_000_000 }, after: 60))
        #expect(!records(Sample.storage(), after: 86_399))
        #expect(records(Sample.storage(), after: 86_400))
        #expect(!records(Sample.storage(), after: -10 * 86_400))
    }
}
