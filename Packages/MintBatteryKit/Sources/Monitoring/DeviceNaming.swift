import Foundation
import History
import Measurement

public enum DeviceNaming {
    /// What to call devices that are not connected: their own names are never stored. Devices with
    /// the same name get the end of their serial number.
    public static func pastDeviceNames(_ devices: [DeviceRecord]) -> [UUID: String] {
        let named = devices.map { (device: $0, name: name($0)) }
        let counts = Dictionary(grouping: named, by: \.name).mapValues(\.count)
        return Dictionary(uniqueKeysWithValues: named.map { device, name in
            (device.id, counts[name] == 1 ? name : "\(name) (\(device.serial.suffix(4)))")
        })
    }

    private static func name(_ device: DeviceRecord) -> String {
        let model = device.hardwareModel
        if !model.isEmpty { return DeviceIdentity.marketingName(of: model) ?? model }
        return switch device.kind {
        case .mac: "Mac"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        }
    }
}
