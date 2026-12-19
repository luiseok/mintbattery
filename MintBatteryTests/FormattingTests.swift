import Foundation
import Measurement
import Testing
@testable import MintBattery
@testable import Monitoring

struct FormattingTests {
    private let korean = Locale(identifier: "ko_KR")
    private let german = Locale(identifier: "de_DE")

    @Test func terabytes() {
        #expect(Formatting.bytes(45_700_000_000_000, locale: korean) == "45.7TB")
        #expect(Formatting.bytes(940_000_000_000, locale: korean) == "940GB")
        #expect(Formatting.bytes(45_700_000_000_000, locale: german) == "45,7TB")
    }

    @Test func bytesNeverRoundIntoAWrongUnit() {
        #expect(Formatting.bytes(999_499_999_999, locale: korean) == "999GB")
        #expect(Formatting.bytes(999_500_000_000, locale: korean) == "1TB")
        #expect(Formatting.bytes(1_234_000_000_000_000, locale: korean) == "1,234TB")
        #expect(Formatting.bytes(400_000_000, locale: korean) == "400MB")
    }

    @Test func memoryIsBinary() {
        #expect(Formatting.memory(18 * 1_073_741_824, locale: korean) == "18GB")
    }

    @Test func healthText() {
        func text(_ percent: Double, _ origin: HealthValue.Origin) -> String {
            Formatting.health(HealthValue(percent: percent, origin: origin, checkedAt: .now), locale: korean)
        }
        #expect(text(92, .os) == "92%")
        #expect(text(93.71, .estimated) == "94% (추정)")
    }

    @Test func counts() {
        #expect(Formatting.times(109, locale: korean) == "109회")
        #expect(Formatting.hours(1_854, locale: korean) == "1,854시간")
        #expect(Formatting.percent(2, locale: korean) == "2%")
    }

    @Test func powerStates() {
        #expect(Formatting.power(.full) == "완전 충전됨")
        #expect(Formatting.power(.pluggedNotCharging) == "전원 연결됨 (충전 안 됨)")
        #expect(Formatting.power(.onBattery) == "배터리 사용 중")
    }

    @Test func condition() {
        #expect(Formatting.condition(.normal) == "정상")
        #expect(Formatting.condition(.serviceRecommended) == "서비스 권장")
    }

    @Test func capacity() {
        #expect(Formatting.capacity(5_856, design: 6_249, locale: korean) == "5,856 / 6,249 mAh")
        #expect(Formatting.capacity(5_856, design: nil, locale: korean) == "5,856 mAh")
    }

    @Test func checkedAtHasTheDateUnlessItIsToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Seoul"))
        let checked = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 16, minute: 20)))
        func text(minutesLater minutes: Double) -> String {
            Formatting.checkedAt(
                checked, now: checked.addingTimeInterval(minutes * 60), calendar: calendar, locale: korean)
        }
        #expect(text(minutesLater: 459) == "오후 4:20")
        #expect(text(minutesLater: 460) == "2026. 12. 19. 오후 4:20")
    }

    @Test func maskedSerial() {
        #expect(Formatting.maskedSerial("TESTDEVICE01") == "********CE01")
        #expect(Formatting.maskedSerial("CE012") == "*E012")
        #expect(Formatting.maskedSerial("CE01") == "****")
        #expect(Formatting.maskedSerial("01") == "**")
    }

    @Test func deviceName() {
        func name(_ marketingName: String?) -> String {
            Formatting.deviceName(DeviceIdentity(
                kind: .mac, hardwareModel: "Mac15,6", marketingName: marketingName, osVersion: "27.3.0"))
        }
        #expect(name("MacBook Pro (14-inch, Nov 2023)") == "MacBook Pro")
        #expect(name("Mac mini") == "Mac mini")
        #expect(name(nil) == "Mac15,6")
    }

    @Test func electricity() {
        #expect(Formatting.voltage(12_346, locale: korean) == "12.35 V")
        #expect(Formatting.voltage(12_000, locale: german) == "12,00 V")
        #expect(Formatting.current(-1_234, locale: korean) == "-1,234 mA")
        #expect(Formatting.current(0, locale: korean) == "0 mA")
    }

    @Test func chartTexts() {
        #expect(ChartMetric.health.text(92, locale: korean) == "92%")
        #expect(ChartMetric.health.text(93.71, isEstimated: true, locale: korean) == "94% (추정)")
        #expect(ChartMetric.cycles.text(109, locale: korean) == "109회")
        #expect(ChartMetric.bytesWritten.text(45_700_000_000_000, locale: korean) == "45.7TB")
        #expect(ChartMetric.voltage.text(12_340, locale: korean) == "12.34 V")
        #expect(ChartMetric.current.text(-500, locale: korean) == "-500 mA")
        #expect(ChartMetric.charge.text(85, locale: korean) == "85%")
        #expect(Formatting.summary(latest: "92%", lowest: "91%", highest: "95%", locale: korean)
            == "최근 92%, 최소 91%, 최대 95%")
    }

    /// A record keeps its date, even when it is from today.
    @Test func chartTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Seoul"))
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(
                year: year, month: month, day: day, hour: hour, minute: minute)))
        }
        /// The label of the start of the range.
        func axis(_ start: Date, hours: Double) -> String {
            Formatting.axisTime(
                start, in: start...start.addingTimeInterval(hours * 3_600), calendar: calendar, locale: korean)
        }
        let march = try date(2026, 3, 9, 16, 20)
        #expect(Formatting.recordedAt(march, calendar: calendar, locale: korean) == "2026. 3. 9. 오후 4:20")
        #expect(axis(march, hours: 1) == "오후 4:20")
        #expect(axis(march, hours: 24) == "오후 4:20")
        #expect(axis(march, hours: 48) == "3월 9일\n오후 4:20")
        #expect(axis(march, hours: 30 * 24) == "3월 9일")

        // Over the end of a year, however short the range is.
        let december = try date(2026, 12, 31, 23, 40)
        #expect(axis(december, hours: 1) == "2026. 12. 31.\n오후 11:40")
        #expect(axis(december, hours: 48) == "2026. 12. 31.\n오후 11:40")
        #expect(axis(december, hours: 30 * 24) == "2026. 12. 31.")
        #expect(axis(march, hours: 800 * 24) == "2026. 3.")
        let january = try date(2026, 1, 1)
        #expect(axis(january, hours: 364 * 24) == "1월 1일")
    }

    @Test func summaries() {
        #expect(Formatting.currentBattery("최근 98%", locale: korean) == "현재 배터리: 최근 98%")
    }
}
