import Foundation
import Measurement

public enum USBReadResult: Equatable, Sendable {
    /// Without a reading, the device did not say anything about its battery.
    case ok(DeviceIdentity, BatteryReading?)
    /// The device is locked, or the user has not trusted this Mac on it yet.
    case needsTrust
    /// The user chose not to trust this Mac. Another read could ask again.
    case deniedTrust
    /// Neither an iPhone nor an iPad.
    case unsupported
    case failed
}

/// A device from being plugged in until it is unplugged.
public struct USBAttachment: Hashable, Sendable {
    public let udid: String
    /// Differs each time the device is plugged in, so that a short interruption is noticed.
    public let connection: UInt32

    public init(udid: String, connection: UInt32) {
        self.udid = udid
        self.connection = connection
    }
}

public protocol USBDeviceSource: Sendable {
    /// At most one for each UDID. Nil if the list cannot be read.
    func attachedDevices() async -> [USBAttachment]?
    func session(for attachment: USBAttachment) -> any USBSession
    /// An element when a device may have been plugged in or unplugged. Some changes can be missed.
    func changes() -> AsyncStream<Void>
}

public protocol USBSession: Sendable {
    /// May take as long as the device wants, and cannot be cancelled.
    func read() async -> USBReadResult
    /// What does not change. Nil if the device did not say anything. As slow as it wants, too.
    func readDetails() async -> DeviceDetails?
    /// Returns at once. What belongs to the session is freed when a running read has ended.
    func close()
}

public struct ConnectedDevice: Identifiable, Equatable, Sendable {
    public enum State: Sendable { case reading, ready, needsTrust, deniedTrust, unresponsive }

    /// The UDID. Never store, log or show it.
    public let id: String
    public internal(set) var state = State.reading
    /// This and the values below are from the last successful read. Nil until there was one.
    public internal(set) var identity: DeviceIdentity?
    public internal(set) var battery: BatteryReading?
    public internal(set) var health: HealthValue?
    var savingFailures = SavingFailures()
}
