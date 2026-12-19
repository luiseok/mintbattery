import CStorageBridge
import Testing
@testable import Measurement

struct StorageReadingTests {
    private func fill<T>(_ buffer: inout T, with text: String) {
        withUnsafeMutableBytes(of: &buffer) { bytes in
            bytes.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in text.utf8.prefix(bytes.count).enumerated() { bytes[i] = byte }
        }
    }

    private func text(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    @Test func convertsRawCounters() {
        var raw = mb_nvme_smart()
        raw.percentageUsed = 2
        raw.bytesWritten = 45_700_000_000_000
        raw.bytesRead = 61_000_000_000_000
        raw.powerCycles = 349
        raw.powerOnHours = 1_854
        fill(&raw.modelName, with: "TESTSSD01")
        fill(&raw.manufacturer, with: "TESTVENDOR")
        let reading = StorageReading(raw: raw)
        #expect(reading == StorageReading(
            percentageUsed: 2, bytesWritten: 45_700_000_000_000, bytesRead: 61_000_000_000_000,
            powerCycles: 349, powerOnHours: 1_854, model: "TESTSSD01", manufacturer: "TESTVENDOR"))
    }

    @Test func keepsWearAbove100() {
        var raw = mb_nvme_smart()
        raw.percentageUsed = 255
        raw.bytesWritten = 1
        #expect(StorageReading(raw: raw)?.percentageUsed == 255)
    }

    @Test func clampsOversizedCounters() {
        var raw = mb_nvme_smart()
        raw.bytesWritten = .max
        raw.bytesRead = .max
        raw.powerCycles = .max
        raw.powerOnHours = .max
        let reading = StorageReading(raw: raw)
        #expect(reading?.bytesWritten == .max)
        #expect(reading?.bytesRead == .max)
        #expect(reading?.powerCycles == .max)
        #expect(reading?.powerOnHours == .max)
    }

    @Test func emptyNamesBecomeNil() {
        var raw = mb_nvme_smart()
        raw.bytesWritten = 1
        let reading = StorageReading(raw: raw)
        #expect(reading?.model == nil)
        #expect(reading?.manufacturer == nil)
    }

    @Test func namesAreTrimmedAndBlankBecomesNil() {
        var raw = mb_nvme_smart()
        raw.bytesWritten = 1
        fill(&raw.modelName, with: "  TESTSSD01 \n")
        fill(&raw.manufacturer, with: "    ")
        let reading = StorageReading(raw: raw)
        #expect(reading?.model == "TESTSSD01")
        #expect(reading?.manufacturer == nil)
    }

    @Test func unterminatedNameStaysInsideTheBuffer() {
        var raw = mb_nvme_smart()
        raw.bytesWritten = 1
        withUnsafeMutableBytes(of: &raw.modelName) { _ = $0.initializeMemory(as: UInt8.self, repeating: UInt8(ascii: "A")) }
        #expect(StorageReading(raw: raw)?.model == String(repeating: "A", count: 64))
    }

    @Test func counterConversionSaturatesInsteadOfWrapping() {
        #expect(mb_nvme_counter([349, 0]) == 349)
        #expect(mb_nvme_counter([5, 1]) == .max)              // high word set
        #expect(mb_nvme_data_units_to_bytes([89_257, 0]) == 89_257 * 512_000)
        let limit = UInt64.max / 512_000
        #expect(mb_nvme_data_units_to_bytes([limit, 0]) == limit * 512_000)
        #expect(mb_nvme_data_units_to_bytes([limit + 1, 0]) == .max)  // multiply would wrap
        #expect(mb_nvme_data_units_to_bytes([0, 1]) == .max)
    }

    @Test func zeroBytesWrittenMeansNotReported() {
        var raw = mb_nvme_smart()
        raw.percentageUsed = 1
        raw.powerCycles = 5
        #expect(StorageReading(raw: raw) == nil)
    }

    @Test func canBuildAReadingOutsideTheModule() {
        let reading = StorageReading(percentageUsed: 1, bytesWritten: 2, bytesRead: 3, powerCycles: 4, powerOnHours: 5)
        #expect(reading.model == nil && reading.manufacturer == nil)
    }

    @Test func longNamesAreCutAtACharacterBoundary() {
        var buffer = [CChar](repeating: 0x7f, count: 8)
        // 6 ASCII bytes then "é" (2 bytes): cutting at 7 bytes would split it.
        mb_copy_name("aaaaaaé", &buffer, buffer.count)
        #expect(text(buffer) == "aaaaaa")
        mb_copy_name("  TESTSSD01   ", &buffer, buffer.count)
        #expect(text(buffer) == "TESTSSD")
    }

    @Test func parallelReadsAgree() async {
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { InternalStorageReader().read() != nil } }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(Set(results).count == 1)
    }

    @Test func aReadingHasSaneValues() {
        // Virtual Macs and runners without SMART data return nil.
        guard let reading = InternalStorageReader().read() else { return }
        #expect(reading.bytesWritten > 0)
        #expect((0...255).contains(reading.percentageUsed))
    }
}
