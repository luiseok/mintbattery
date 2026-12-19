import Foundation
import Measurement
import Monitoring

/// Turns measured values into text. The app passes no locale and follows the user's.
enum Formatting {
    /// Decimal units, as for the size of a disk: "45.7TB", "940GB".
    static func bytes(_ count: Int64, locale: Locale = .current) -> String {
        let count = Double(count)
        // From 999.5, rounding to a whole number would give "1,000GB".
        if count >= 999.5e9 { return number(count / 1e12, maximumFractionDigits: 1, locale) + "TB" }
        if count >= 999.5e6 { return number(count / 1e9, locale) + "GB" }
        return number(count / 1e6, locale) + "MB"
    }

    /// Binary units, as for the size of memory.
    static func memory(_ count: Int64, locale: Locale = .current) -> String {
        number(Double(count) / 1_073_741_824, locale) + "GB"
    }

    static func health(_ health: HealthValue, locale: Locale = .current) -> String {
        let percent = percent(health.percent, locale: locale)
        return switch health.origin {
        case .os: percent
        case .estimated: String(localized: "\(percent) (추정)", locale: locale)
        }
    }

    static func percent(_ value: Double, locale: Locale = .current) -> String {
        (value / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    static func times(_ count: Int, locale: Locale = .current) -> String {
        String(localized: "\(count)회", locale: locale)
    }

    static func hours(_ count: Int, locale: Locale = .current) -> String {
        String(localized: "\(count)시간", locale: locale)
    }

    static func capacity(_ full: Int, design: Int?, locale: Locale = .current) -> String {
        let full = number(Double(full), locale)
        guard let design else { return "\(full) mAh" }
        return "\(full) / \(number(Double(design), locale)) mAh"
    }

    static func power(_ state: PowerState) -> String {
        switch state {
        case .charging: String(localized: "충전 중")
        case .full: String(localized: "완전 충전")
        case .pluggedNotCharging: String(localized: "전원 연결됨(충전 안 함)")
        case .onBattery: String(localized: "배터리 사용 중")
        }
    }

    static func condition(_ condition: BatteryCondition) -> String {
        switch condition {
        case .normal: String(localized: "정상")
        case .serviceRecommended: String(localized: "서비스 권장")
        }
    }

    /// The time, with the date unless it is today.
    static func checkedAt(
        _ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        date.formatted(Date.FormatStyle(
            date: calendar.isDate(date, inSameDayAs: now) ? .omitted : .numeric, time: .shortened,
            locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// Only the last four characters; nothing of a serial number that is no longer than that.
    static func maskedSerial(_ serial: String) -> String {
        let visible = serial.count > 4 ? serial.suffix(4) : ""
        return String(repeating: "•", count: serial.count - visible.count) + visible
    }

    /// "MacBook Pro" for a "MacBook Pro (14-inch, Nov 2023)".
    static func deviceName(_ identity: DeviceIdentity) -> String {
        guard let name = identity.marketingName else { return identity.hardwareModel }
        return name.range(of: " (").map { String(name[..<$0.lowerBound]) } ?? name
    }

    private static func number(_ value: Double, maximumFractionDigits: Int = 0, _ locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(0...maximumFractionDigits)).locale(locale))
    }
}
