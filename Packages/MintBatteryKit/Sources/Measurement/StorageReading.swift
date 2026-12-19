import CStorageBridge
import Foundation

/// Lifetime health counters of the internal SSD.
public struct StorageReading: Equatable, Sendable {
    /// Raw NVMe wear indicator; may exceed 100.
    public var percentageUsed: Int
    public var bytesWritten: Int64
    public var bytesRead: Int64
    public var powerCycles: Int64
    public var powerOnHours: Int64
    public var model: String?
    public var manufacturer: String?

    public init(percentageUsed: Int, bytesWritten: Int64, bytesRead: Int64, powerCycles: Int64,
                powerOnHours: Int64, model: String? = nil, manufacturer: String? = nil) {
        self.percentageUsed = percentageUsed
        self.bytesWritten = bytesWritten
        self.bytesRead = bytesRead
        self.powerCycles = powerCycles
        self.powerOnHours = powerOnHours
        self.model = model
        self.manufacturer = manufacturer
    }
}

/// `read()` can block for a fraction of a second; keep it off the main thread.
public protocol StorageReadingSource: Sendable { func read() -> StorageReading? }

/// Reads the internal NVMe SSD through IOKit. Any failure is nil.
public struct InternalStorageReader: StorageReadingSource {
    public init() {}

    public func read() -> StorageReading? {
        var raw = mb_nvme_smart()
        guard mb_read_internal_nvme_smart(&raw) == 1 else { return nil }
        return StorageReading(raw: raw)
    }
}

extension StorageReading {
    /// Nil when no bytes written are reported: a drive in use cannot have written
    /// nothing, so zero means "not reported".
    init?(raw: mb_nvme_smart) {
        guard raw.bytesWritten > 0 else { return nil }
        percentageUsed = Int(raw.percentageUsed)
        bytesWritten = Self.clamped(raw.bytesWritten)
        bytesRead = Self.clamped(raw.bytesRead)
        powerCycles = Self.clamped(raw.powerCycles)
        powerOnHours = Self.clamped(raw.powerOnHours)
        var rawModel = raw.modelName
        var rawVendor = raw.manufacturer
        model = Self.text(&rawModel)
        manufacturer = Self.text(&rawVendor)
    }

    private static func clamped(_ value: UInt64) -> Int64 { Int64(clamping: value) }

    /// Fixed-size C buffer to trimmed text; blank is nil.
    private static func text<T>(_ buffer: inout T) -> String? {
        withUnsafeBytes(of: &buffer) { bytes in
            // Never read past the buffer even if the terminator is missing.
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            let value = String(decoding: bytes[..<end], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }
}
