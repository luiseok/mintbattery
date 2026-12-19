import Measurement
import Monitoring
import SwiftUI

/// The current values of this Mac.
struct StatusView: View {
    let model: AppModel

    private var mac: MacMonitor { model.mac }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("배터리") { battery }
                if let battery = mac.battery, battery.chargePercent != nil || battery.powerState != nil {
                    Section("충전") { charge(battery) }
                }
                Section("SSD") { storage }
                Section("기기 정보") { device }
            }
            .formStyle(.grouped)
            footer
        }
    }

    private var battery: some View {
        BatteryValues(mac: mac) {
            if let battery = mac.battery, let full = battery.fullChargeCapacityMAh {
                ValueRow("측정 용량", Formatting.capacity(full, design: battery.designCapacityMAh))
            }
            if let condition = mac.condition { ValueRow("배터리 상태", Formatting.condition(condition)) }
        }
    }

    @ViewBuilder private func charge(_ battery: BatteryReading) -> some View {
        if let percent = battery.chargePercent { ValueRow("충전량", Formatting.percent(Double(percent))) }
        if let state = battery.powerState { ValueRow("충전 상태", Formatting.power(state)) }
    }

    @ViewBuilder private var storage: some View {
        if let storage = mac.storage {
            ValueRow("사용률", Formatting.percent(Double(storage.percentageUsed)))
            ValueRow("쓴 양", Formatting.bytes(storage.bytesWritten))
            ValueRow("켜짐", Formatting.hours(Int(storage.powerOnHours)))
            ValueRow("전원 사이클", Formatting.times(Int(storage.powerCycles)))
        } else if mac.hasMeasured {
            Text("SSD 정보를 읽을 수 없습니다.").foregroundStyle(.secondary)
        } else {
            ReadingRow()
        }
    }

    @ViewBuilder private var device: some View {
        let identity = mac.identity
        if let name = identity.marketingName { ValueRow("모델", name) }
        if !identity.hardwareModel.isEmpty { ValueRow("모델 식별자", identity.hardwareModel) }
        if let chip = identity.chip { ValueRow("칩", chip) }
        if let memory = identity.memoryBytes { ValueRow("메모리", Formatting.memory(memory)) }
        if let storage = identity.storageBytes { ValueRow("저장 용량", Formatting.bytes(storage)) }
        if let serial = identity.serial { SerialRow(serial: serial) }
    }

    private var footer: some View {
        HStack {
            if let health = mac.health {
                Text("성능 상태 확인 \(Formatting.checkedAt(health.checkedAt, now: .now))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isMeasuring {
                ProgressView().controlSize(.small).accessibilityLabel("측정 중")
            }
            Button("다시 측정") { Task { await model.measureNow() } }
                .disabled(model.isMeasuring)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// What the window and the popup say about the battery, before the details of each.
struct BatteryValues<Details: View>: View {
    let mac: MacMonitor
    @ViewBuilder let details: Details

    var body: some View {
        if mac.hasBattery == false {
            Text("이 Mac에는 배터리가 없습니다.").foregroundStyle(.secondary)
        } else if mac.hasBattery == nil && !mac.hasMeasured {
            ReadingRow()
        } else {
            // The two values that matter most. They are never hidden, even when unreadable.
            HStack(alignment: .top) {
                Metric(
                    title: "성능 상태", value: mac.health.map { Formatting.health($0) }, isReading: !mac.hasMeasured)
                Metric(title: "사이클", value: mac.battery?.cycleCount.map { Formatting.times($0) })
            }
            details
        }
    }
}

private struct Metric: View {
    let title: LocalizedStringKey
    let value: String?
    var isReading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(.secondary)
            if let value {
                Text(value).font(.title).monospacedDigit()
            } else {
                Text(isReading ? "확인 중" : "읽을 수 없음").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ValueRow: View {
    let title: LocalizedStringKey
    let value: String

    init(_ title: LocalizedStringKey, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent(title) { Text(value).monospacedDigit() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct ReadingRow: View {
    var body: some View {
        HStack {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("확인 중").foregroundStyle(.secondary)
        }
    }
}

/// Shows the serial number only after a click, so that it does not end up in screenshots.
private struct SerialRow: View {
    let serial: String
    @State private var isRevealed = false

    var body: some View {
        LabeledContent {
            Button {
                isRevealed.toggle()
            } label: {
                HStack {
                    Text(isRevealed ? serial : Formatting.maskedSerial(serial)).monospaced()
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("시리얼")
            .accessibilityValue(isRevealed ? Text(serial) : Text("가려짐"))
            .accessibilityHint(isRevealed ? "누르면 가립니다." : "누르면 표시합니다.")
        } label: {
            Text("시리얼").accessibilityHidden(true)   // the button has the same label
        }
    }
}
