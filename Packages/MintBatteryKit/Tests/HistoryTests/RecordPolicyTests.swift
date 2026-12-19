import Foundation
@testable import Measurement
import Testing
@testable import History

struct RecordPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var last: LastKnownBattery {
        LastKnownBattery(measuredAt: start, cycleCount: 109, osHealthPercent: 92, osCondition: .normal,
            batterySerial: "TESTBATTERY01")
    }

    private func records(
        after seconds: TimeInterval, last: LastKnownBattery? = nil,
        recordsWithinADay: @autoclosure () throws -> Int = 0, _ change: (inout BatteryReading) -> Void = { _ in }
    ) throws -> Bool {
        try RecordPolicy.shouldRecord(
            Sample.measurement(at: start.addingTimeInterval(seconds), change), last: last ?? self.last,
            recordsWithinADay: recordsWithinADay())
    }

    @Test func firstReadingIsRecorded() throws {
        #expect(try RecordPolicy.shouldRecord(Sample.measurement(at: start), last: nil, recordsWithinADay: 0))
        #expect(RecordPolicy.shouldRecord(Sample.storage(), last: nil, at: start))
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
        #expect(try records(after: 60) { $0.osCondition = .serviceRecommended })
        #expect(try records(after: 60) { $0.batterySerial = "TESTBATTERY02" })
    }

    @Test func capacityNoiseDoesNot() throws {
        #expect(try !records(after: 60) { $0.fullChargeCapacityMAh = 5_856 })
    }

    @Test func nilIsNotAChange() throws {
        #expect(try !records(after: 60) { $0.osHealthPercent = nil })
        #expect(try !records(after: 60) { $0.osCondition = nil })
        #expect(try !records(after: 60) { $0.cycleCount = nil })
        #expect(try !records(after: 60) { $0.batterySerial = nil })
    }

    @Test func firstKnownValueIsAChange() throws {
        var unread = last
        unread.osHealthPercent = nil
        #expect(try records(after: 60, last: unread))
        unread = last
        unread.osCondition = nil
        #expect(try records(after: 60, last: unread))
    }

    @Test func clockGoingBackwardsDoesNot() throws {
        #expect(try !records(after: -60))
        #expect(try !records(after: -86_399))
        #expect(try records(after: -60) { $0.osHealthPercent = 91 })
    }

    @Test func clockSetBackADayOrMoreIsDue() throws {
        #expect(try records(after: -86_400))
        #expect(try records(after: -200 * 86_400))
    }

    @Test func readingWithoutValuesIsNeverRecorded() throws {
        let empty: (inout BatteryReading) -> Void = {
            $0.cycleCount = nil
            $0.osHealthPercent = nil
            $0.osCondition = nil
            $0.fullChargeCapacityMAh = nil
            $0.nominalCapacityMAh = nil
            $0.designCapacityMAh = nil
            $0.batterySerial = "TESTBATTERY02"
        }
        #expect(try !RecordPolicy.shouldRecord(Sample.measurement(at: start, empty), last: nil, recordsWithinADay: 0))
        #expect(try !records(after: 60, empty))
        #expect(try !records(after: 86_400, empty))

        let values: [(inout BatteryReading) -> Void] = [
            { $0.cycleCount = 0 }, { $0.osHealthPercent = 92 }, { $0.osCondition = .normal }, { $0.fullChargeCapacityMAh = 5_545 },
            { $0.nominalCapacityMAh = 5_800 }, { $0.designCapacityMAh = 6_249 },
        ]
        for value in values {
            let measurement = try Sample.measurement(at: start) {
                empty(&$0)
                value(&$0)
            }
            #expect(RecordPolicy.shouldRecord(measurement, last: nil, recordsWithinADay: 0))
        }
    }

    /// A device that reports another value every time cannot fill the disk.
    @Test func atMostFiftyRecordsADay() throws {
        #expect(try records(after: 60, recordsWithinADay: 49) { $0.cycleCount = 110 })
        #expect(try !records(after: 60, recordsWithinADay: 50) { $0.cycleCount = 110 })
        #expect(try !records(after: 86_400, recordsWithinADay: 50))
    }

    /// Readings come every few seconds, and nearly all of them are not recorded.
    @Test func recordsAreOnlyCountedWhenItMatters() throws {
        struct Counted: Error {}
        #expect(try !records(after: 60, recordsWithinADay: { throw Counted() }()))
        #expect(throws: Counted.self) { try records(after: 86_400, recordsWithinADay: { throw Counted() }()) }
    }

    @Test func storageWearChangeRecords() {
        func records(_ reading: StorageReading, after seconds: TimeInterval) -> Bool {
            RecordPolicy.shouldRecord(
                reading, last: LastKnownStorage(measuredAt: start, percentageUsed: 2), at: start.addingTimeInterval(seconds))
        }
        #expect(records(Sample.storage { $0.percentageUsed = 3 }, after: 60))
        #expect(!records(Sample.storage { $0.bytesWritten += 1_000_000 }, after: 60))
        #expect(!records(Sample.storage(), after: 86_399))
        #expect(records(Sample.storage(), after: 86_400))
        #expect(!records(Sample.storage(), after: -86_399))
        #expect(records(Sample.storage(), after: -86_400))
    }
}
