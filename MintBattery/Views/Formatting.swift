import Foundation
import History
import Measurement
import Monitoring

/// Turns measured values into text. The app passes no locale and follows the user's.
enum Formatting {
    /// Decimal units, as for the size of a disk: "45.7TB", "940GB".
    static func bytes(_ count: Int64, locale: Locale = .current) -> String {
        let count = Double(count)
        // From 999.5, rounding to a whole number would give "1,000GB".
        if count >= 999.5e9 { return number(count / 1e12, fractionDigits: 0...1, locale) + "TB" }
        if count >= 999.5e6 { return number(count / 1e9, locale) + "GB" }
        return number(count / 1e6, locale) + "MB"
    }

    /// Binary units, as for the size of memory.
    static func memory(_ count: Int64, locale: Locale = .current) -> String {
        number(Double(count) / 1_073_741_824, locale) + "GB"
    }

    static func health(_ health: HealthValue, locale: Locale = .current) -> String {
        self.health(health.percent, isEstimated: health.origin == .estimated, locale: locale)
    }

    static func health(_ percent: Double, isEstimated: Bool, locale: Locale = .current) -> String {
        let percent = self.percent(percent, locale: locale)
        return isEstimated ? String(localized: "\(percent) (추정)", locale: locale) : percent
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

    static func voltage(_ millivolts: Double, locale: Locale = .current) -> String {
        number(millivolts / 1_000, fractionDigits: 2...2, locale) + " V"
    }

    static func current(_ milliamperes: Double, locale: Locale = .current) -> String {
        number(milliamperes, locale) + " mA"
    }

    static func summary(latest: String, lowest: String, highest: String, locale: Locale = .current) -> String {
        String(localized: "최근 \(latest), 최소 \(lowest), 최대 \(highest)", locale: locale)
    }

    /// After a battery change, a summary says of which battery it is.
    static func currentBattery(_ summary: String, locale: Locale = .current) -> String {
        String(localized: "현재 배터리: \(summary)", locale: locale)
    }

    static func power(_ state: PowerState) -> String {
        switch state {
        case .charging: String(localized: "충전 중")
        case .full: String(localized: "완전 충전됨")
        case .pluggedNotCharging: String(localized: "전원 연결됨 (충전 안 됨)")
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

    /// Always with the date: what a record says must not depend on the day it is looked at.
    static func recordedAt(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(
            date: .numeric, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// A label of a time axis: as short as its range allows.
    static func axisTime(
        _ date: Date, in range: ClosedRange<Date>, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let hours = range.upperBound.timeIntervalSince(range.lowerBound) / 3_600
        let isOneYear = calendar.isDate(range.lowerBound, equalTo: range.upperBound, toGranularity: .year)
        if hours > 8_784 { return date.formatted(style.year().month(.defaultDigits)) }
        let day = date.formatted(
            isOneYear ? style.month(.abbreviated).day() : style.year().month(.defaultDigits).day())
        if hours > 96 { return day }
        let time = date.formatted(style.hour().minute())
        return isOneYear && hours <= 24 ? time : "\(day)\n\(time)"
    }

    /// Only the last four characters; nothing of a serial number that is no longer than that.
    static func maskedSerial(_ serial: String) -> String {
        let visible = serial.count > 4 ? serial.suffix(4) : ""
        return String(repeating: "*", count: serial.count - visible.count) + visible
    }

    /// "MacBook Pro" for a "MacBook Pro (14-inch, Nov 2023)".
    static func deviceName(_ identity: DeviceIdentity) -> String {
        guard let name = identity.marketingName else { return identity.hardwareModel }
        return name.range(of: " (").map { String(name[..<$0.lowerBound]) } ?? name
    }

    /// A device that is not connected is known by its model only.
    static func deviceName(_ record: DeviceRecord) -> String {
        if !record.hardwareModel.isEmpty { return record.hardwareModel }
        return switch record.kind {
        case .mac: "Mac"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        }
    }

    private static func number(
        _ value: Double, fractionDigits: ClosedRange<Int> = 0...0, _ locale: Locale
    ) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }
}
