import Measurement
import Monitoring
import SwiftUI

/// The popup of the menu bar item.
struct MenuBarPanel: View {
    let model: AppModel
    let show: (AppWindow) -> Void

    private var mac: MacMonitor { model.mac }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Many will only ever look here.
            if let text = model.recordingProblem {
                WarningLabel(text: text).fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            BatteryValues(mac: mac) {
                if let condition = mac.condition { row("배터리 상태", Formatting.condition(condition)) }
                charge(mac.battery)
            }
            Divider()
            ForEach(model.usb.devices) {
                connected($0)
                Divider()
            }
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

    @ViewBuilder private func charge(_ battery: BatteryReading?) -> some View {
        if let percent = battery?.chargePercent { row("충전량", Formatting.percent(Double(percent))) }
        if let state = battery?.powerState { row("충전 상태", Formatting.power(state)) }
    }

    @ViewBuilder private func connected(_ device: ConnectedDevice) -> some View {
        Text(model.name(of: device)).font(.headline).lineLimit(1)
        if let problem = device.problem {
            WarningLabel(text: problem).fixedSize(horizontal: false, vertical: true)
        } else if device.checkedAt == nil {
            ReadingRow()
        } else {
            row("성능 최대치", device.health.map { Formatting.health($0) } ?? String(localized: "확인할 수 없음"))
            row("사이클 수", device.battery?.cycleCount.map { Formatting.times($0) } ?? String(localized: "확인할 수 없음"))
            charge(device.battery)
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
