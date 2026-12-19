import Measurement
import Monitoring
import SwiftUI

/// The popup of the menu bar item.
struct MenuBarPanel: View {
    let mac: MacMonitor
    let show: (AppWindow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            battery
            Divider()
            HStack {
                Button("민트배터리 열기") { show(.main) }
                Spacer()
                Button("설정") { show(.settings) }
                Button("종료") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    /// With the same words as `StatusView`.
    @ViewBuilder private var battery: some View {
        if mac.hasBattery == false {
            NoBatteryText()
        } else if mac.hasBattery == nil && !mac.hasMeasured {
            ReadingRow()
        } else {
            MainValues(mac: mac)
            if let condition = mac.condition { row("배터리 상태", Formatting.condition(condition)) }
            if let percent = mac.battery?.chargePercent { row("충전량", Formatting.percent(Double(percent))) }
            if let state = mac.battery?.powerState { row("충전 상태", Formatting.power(state)) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
