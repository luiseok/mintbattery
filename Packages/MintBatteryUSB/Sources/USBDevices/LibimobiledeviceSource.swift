import CUSBBridge
import Foundation
import Measurement
import Monitoring
import os

/// The iPhones and iPads connected by cable. Nothing is done before the first call.
public struct LibimobiledeviceSource: USBDeviceSource {
    private static let queue = DispatchQueue(label: "MintBattery.USBDevices")
    private static let listeners = OSAllocatedUnfairLock<[UUID: AsyncStream<Void>.Continuation]>(initialState: [:])

    public init() {}

    public func attachedDevices() async -> [USBAttachment]? {
        await Self.queue.result {
            var list: UnsafeMutablePointer<mb_usb_attachment_t>?
            var count = 0
            guard mb_usb_list(&list, &count) else { return nil }
            defer { mb_usb_free(list) }
            // Goes on for as long as the app runs. Tried again with the next list if it fails.
            _ = mb_usb_watch { Self.listeners.withLock { $0.values.forEach { $0.yield() } } }
            var udids: Set<String> = []
            return UnsafeBufferPointer(start: list, count: count).compactMap { item in
                let udid = withUnsafeBytes(of: item.udid) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                // Between unplugging and plugging in again the system can list a device twice.
                return udids.insert(udid).inserted ? USBAttachment(udid: udid, connection: item.connection) : nil
            }
        }
    }

    public func session(for attachment: USBAttachment) -> any USBSession { DeviceSession(attachment) }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        Self.listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { _ in Self.listeners.withLock { $0[id] = nil } }
        return stream
    }
}

/// Owns the connection to a device. Every call for the device is made on `queue`, so a call that
/// hangs holds up only what comes after it for the same device.
final class DeviceSession: USBSession {
    private let attachment: USBAttachment
    private let queue = DispatchQueue(label: "MintBattery.USBDevice")
    /// Used only on `queue`.
    private nonisolated(unsafe) var device: OpaquePointer?
    private nonisolated(unsafe) var isClosed = false

    init(_ attachment: USBAttachment) { self.attachment = attachment }

    func read() async -> USBReadResult {
        await queue.result { [self] in
            let (result, answer) = ask(mb_usb_read)
            return switch result {
            case MB_USB_OK: Self.result(of: answer)
            case MB_USB_NEEDS_TRUST: .needsTrust
            case MB_USB_TRUST_DENIED: .deniedTrust
            default: .failed
            }
        }
    }

    func readDetails() async -> DeviceDetails? {
        await queue.result { [self] in
            let (result, answer) = ask(mb_usb_read_details)
            return result == MB_USB_OK ? DeviceDetails(iosProperties: Self.properties(in: answer)) : nil
        }
    }

    private typealias Question = (
        OpaquePointer?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, UnsafeMutablePointer<Int>?
    ) -> mb_usb_result_t

    /// Only on `queue`. The answer is empty unless the result is `MB_USB_OK`.
    private func ask(_ question: Question) -> (mb_usb_result_t, Data) {
        if device == nil, !isClosed { device = mb_usb_open(attachment.udid, attachment.connection) }
        guard let device else { return (MB_USB_FAILED, Data()) }
        var xml: UnsafeMutablePointer<CChar>?
        var length = 0
        let result = question(device, &xml, &length)
        defer { mb_usb_free(xml) }
        return (result, xml.map { Data(bytes: $0, count: length) } ?? Data())
    }

    /// Empty if `xml` cannot be read.
    private static func properties(in xml: Data) -> [String: Any] {
        // A single string with broken UTF-8 would otherwise make everything unreadable.
        let valid = Data(String(decoding: xml, as: UTF8.self).utf8)
        return (try? PropertyListSerialization.propertyList(from: valid, format: nil)) as? [String: Any] ?? [:]
    }

    func close() {
        queue.async { [self] in
            isClosed = true
            mb_usb_close(device)
            device = nil
        }
    }

    /// What `mb_usb_read` gave.
    static func result(of xml: Data) -> USBReadResult {
        let answer = properties(in: xml)
        guard let properties = answer["Identity"] as? [String: Any] else { return .failed }
        guard let identity = DeviceIdentity(iosProperties: properties) else {
            return DeviceIdentity.isOtherKind(iosProperties: properties) ? .unsupported : .failed
        }
        let battery = answer["Battery"] as? [String: Any]
        let pack = answer["BatteryPack"] as? [String: Any]
        return .ok(identity, battery.flatMap { BatteryReading(iosProperties: $0, pack: pack) })
    }
}

extension DispatchQueue {
    /// Runs a call that blocks, without blocking the caller's thread.
    fileprivate func result<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in async { continuation.resume(returning: body()) } }
    }
}
