import History
import Measurement
import Monitoring
import SwiftUI

/// The current values of the shown device, or the last recorded ones if it is not connected.
struct StatusView: View {
    let model: AppModel

    var body: some View {
        switch model.shown {
        case .thisMac: MacStatus(model: model)
        case .connected(let udid):
            if let device = model.usb.devices.first(where: { $0.id == udid }) {
                ConnectedStatus(model: model, device: device)
            }
        case .past(let id):
            if let store = model.store, let device = model.recorded?.loaded.first(where: { $0.id == id }) {
                PastStatus(model: model, store: store, device: device).id(id)
            }
        }
    }
}

private struct MacStatus: View {
    let model: AppModel

    private var mac: MacMonitor { model.mac }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("배터리") { battery }
                ChargeSection(battery: mac.battery)
                Section("SSD") { storage }
                DeviceSection(identity: mac.identity)
            }
            .formStyle(.grouped)
            CheckedFooter(model: model, health: mac.health)
        }
    }

    private var battery: some View {
        BatteryValues(mac: mac) {
            if let battery = mac.battery { CapacityRow(full: battery.fullChargeCapacityMAh, design: battery.designCapacityMAh) }
            if let condition = mac.condition { ValueRow("배터리 상태", Formatting.condition(condition)) }
        }
    }

    @ViewBuilder private var storage: some View {
        if let storage = mac.storage {
            StorageNameRows(manufacturer: storage.manufacturer, model: storage.model)
            ValueRow("수명 사용률", Formatting.percent(Double(storage.percentageUsed)))
            ValueRow("누적 쓰기량", Formatting.bytes(storage.bytesWritten))
            ValueRow("누적 사용 시간", Formatting.hours(Int(storage.powerOnHours)))
            ValueRow("전원 켜짐 횟수", Formatting.times(Int(storage.powerCycles)))
        } else if mac.hasMeasured {
            Text("SSD 정보를 불러올 수 없습니다.").foregroundStyle(.secondary)
        } else {
            ReadingRow()
        }
    }
}

private struct ConnectedStatus: View {
    let model: AppModel
    let device: ConnectedDevice

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("배터리") {
                    // Values that were read before stay below it.
                    if let problem = device.problem { WarningLabel(text: problem) }
                    if device.identity != nil { battery } else if device.state == .reading { ReadingRow() }
                }
                ChargeSection(battery: device.battery)
                if let identity = device.identity {
                    StorageSection(identity: identity)
                    DeviceSection(identity: identity)
                }
            }
            .formStyle(.grouped)
            CheckedFooter(model: model, health: device.health)
        }
    }

    @ViewBuilder private var battery: some View {
        if let battery = device.battery {
            MainValues(health: device.health.map { Formatting.health($0) }, cycles: battery.cycleCount)
            CapacityRow(full: battery.fullChargeCapacityMAh, design: battery.designCapacityMAh)
        } else {
            Text("배터리 정보를 불러올 수 없습니다.").foregroundStyle(.secondary)
        }
    }
}

extension ConnectedDevice {
    /// Why it cannot be read, and what to do about it.
    @MainActor var problem: LocalizedStringKey? {
        switch state {
        case .reading, .ready: nil
        case .needsTrust: "기기 잠금을 풀고, 신뢰를 묻는 창이 뜨면 '신뢰'를 누르세요."
        case .deniedTrust: "이 Mac을 신뢰하지 않아 측정할 수 없습니다. 케이블을 다시 연결하고 '신뢰'를 누르세요."
        case .unresponsive: "기기가 응답하지 않습니다. 케이블을 다시 연결하세요."
        }
    }
}

private struct PastStatus: View {
    let model: AppModel
    let store: HistoryStore
    let device: RecordedDevices.Device
    @State private var query = Query<HistoryContent>()

    private struct Request: Equatable {
        let revision, attempt: Int
    }

    var body: some View {
        Group {
            switch query.state {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed: ReadFailure { query.retry() }
            case .loaded(let content): form(content)
            }
        }
        .task(id: model.revisionToShow.map { Request(revision: $0, attempt: query.attempt) }) {
            guard model.revisionToShow != nil else { return }
            await query.run { [store, id = device.id] in try HistoryContent.read(store, .record(id), now: .now) }
        }
    }

    private func form(_ content: HistoryContent) -> some View {
        let last = content.battery.first?.record.measurement
        return VStack(spacing: 0) {
            Form {
                Section("배터리") {
                    if let last {
                        MainValues(
                            health: content.health.summary.map {
                                Formatting.health($0.latest, isEstimated: $0.isEstimated)
                            },
                            cycles: content.latestCycleCount)
                        CapacityRow(full: last.fullChargeCapacityMAh, design: last.designCapacityMAh)
                    } else {
                        Text("아직 기록이 없습니다.").foregroundStyle(.secondary)
                    }
                }
                let identity = DeviceIdentity(device.record)
                StorageSection(identity: identity)
                DeviceSection(identity: identity)
            }
            .formStyle(.grouped)
            if let last {
                Footer {
                    Text("마지막 기록: \(Formatting.recordedAt(last.measuredAt))").foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }
}

extension DeviceIdentity {
    /// What is known of a device that is not connected.
    fileprivate init(_ record: DeviceRecord) {
        self.init(
            kind: record.kind, serial: record.serial, hardwareModel: record.hardwareModel, chip: record.chip,
            memoryBytes: record.memoryBytes, storageBytes: record.storageBytes, storageModel: record.storageModel,
            storageManufacturer: record.storageManufacturer, isCellular: record.isCellular, osVersion: "")
    }
}

// MARK: - Parts

private struct ChargeSection: View {
    let battery: BatteryReading?

    var body: some View {
        if let battery, battery.chargePercent != nil || battery.powerState != nil {
            Section("충전") {
                if let percent = battery.chargePercent { ValueRow("충전량", Formatting.percent(Double(percent))) }
                if let state = battery.powerState { ValueRow("충전 상태", Formatting.power(state)) }
            }
        }
    }
}

private struct StorageNameRows: View {
    let manufacturer, model: String?

    var body: some View {
        if let manufacturer { ValueRow("제조사", manufacturer) }
        if let model { ValueRow("모델명", model) }
    }
}

/// Of an iPhone or iPad. Its capacity is among the values of the device, as for a Mac.
private struct StorageSection: View {
    let identity: DeviceIdentity

    var body: some View {
        if identity.storageManufacturer != nil || identity.storageModel != nil {
            Section("저장 장치") {
                StorageNameRows(manufacturer: identity.storageManufacturer, model: identity.storageModel)
            }
        }
    }
}

private struct DeviceSection: View {
    let identity: DeviceIdentity

    var body: some View {
        Section("기기 정보") {
            if let name = identity.marketingName { ValueRow("모델", name) }
            if !identity.hardwareModel.isEmpty { ValueRow("모델 식별자", identity.hardwareModel) }
            if let chip = identity.chip { ValueRow("칩", chip) }
            if let memory = identity.memoryBytes { ValueRow("메모리", Formatting.memory(memory)) }
            if let storage = identity.storageBytes { ValueRow("저장 용량", Formatting.bytes(storage)) }
            // Every iPhone is.
            if identity.kind == .ipad, let isCellular = identity.isCellular {
                ValueRow("셀룰러", isCellular ? String(localized: "지원") : String(localized: "지원 안 함"))
            }
            if let serial = identity.serial { SerialRow(serial: serial) }
        }
    }
}

private struct CapacityRow: View {
    let full, design: Int?

    var body: some View {
        if let full { ValueRow("최대 충전 용량", Formatting.capacity(full, design: design)) }
    }
}

/// When the health was read, and the button that reads the device again.
private struct CheckedFooter: View {
    let model: AppModel
    let health: HealthValue?

    var body: some View {
        Footer {
            if let health {
                Text("성능 최대치 확인: \(Formatting.checkedAt(health.checkedAt, now: .now))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isMeasuring {
                ProgressView().controlSize(.small).accessibilityLabel("측정 중")
            }
            Button("다시 측정") { Task { await model.measureNow() } }
                .disabled(model.isMeasuring)
        }
    }
}

private struct Footer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack { content }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
    }
}

/// What the window and the popup say about the battery of this Mac, before the details of each.
struct BatteryValues<Details: View>: View {
    let mac: MacMonitor
    @ViewBuilder let details: Details

    var body: some View {
        if mac.hasBattery == false {
            Text("이 Mac에는 배터리가 없습니다.").foregroundStyle(.secondary)
        } else if mac.hasBattery == nil && !mac.hasMeasured {
            ReadingRow()
        } else {
            MainValues(
                health: mac.health.map { Formatting.health($0) }, cycles: mac.battery?.cycleCount,
                isReadingHealth: !mac.hasMeasured)
            details
        }
    }
}

/// The two values that matter most. They are never hidden, even when unreadable.
private struct MainValues: View {
    let health: String?
    let cycles: Int?
    var isReadingHealth = false

    var body: some View {
        HStack(alignment: .top) {
            Metric(title: "성능 최대치", value: health, isReading: isReadingHealth)
            Metric(title: "사이클 수", value: cycles.map { Formatting.times($0) })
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
                Text(isReading ? "확인 중" : "확인할 수 없음").font(.title2).foregroundStyle(.secondary)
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

struct ReadingRow: View {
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
    /// The same row can show another device later, whose number was not clicked.
    @State private var revealedSerial: String?

    private var isRevealed: Bool { revealedSerial == serial }

    var body: some View {
        LabeledContent {
            Button {
                revealedSerial = isRevealed ? nil : serial
            } label: {
                HStack {
                    Text(isRevealed ? serial : Formatting.maskedSerial(serial)).monospaced()
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("일련번호")
            .accessibilityValue(isRevealed ? Text(serial) : Text("숨겨짐"))
            .accessibilityHint(isRevealed ? "일련번호를 숨기려면 클릭하세요." : "일련번호를 표시하려면 클릭하세요.")
        } label: {
            Text("일련번호").accessibilityHidden(true)   // the button has the same label
        }
    }
}
