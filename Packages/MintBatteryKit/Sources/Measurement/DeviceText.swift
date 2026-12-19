import Foundation

/// Text comes from the measured device, which may send anything. It is trimmed, and blank or
/// overlong text counts as unread, so that no device can fill the disk.
package enum DeviceText {
    package static func serial(_ text: String?) -> String? { usable(text, maxBytes: 64) }

    package static func other(_ text: String?) -> String? { usable(text, maxBytes: 128) }

    private static func usable(_ text: String?, maxBytes: Int) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return text.isEmpty || text.utf8.count > maxBytes ? nil : text
    }

    /// Every record needs an OS version, so an overlong one is cut instead.
    package static func osVersion(_ text: String) -> String {
        var version = text.prefix(128)
        while version.utf8.count > 128 { version.removeLast() }
        return String(version)
    }
}
