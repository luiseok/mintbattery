import AppKit
import History
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    let launchAtLogin: LaunchAtLogin
    /// Not set directly: the item also decides about the launch at login and quitting.
    let showMenuBarItem: (Bool) -> Void
    @State private var shownLicense: License?

    var body: some View {
        Form {
            Section("일반") { launch }
            Section("메뉴 막대") { menuBar }
            Section("기록") {
                if let store = model.store {
                    DeviceList(devices: RecordedDevices(store: store, mac: model.mac))
                } else if let text = model.storeState.tabText {
                    Text(text).foregroundStyle(.secondary)
                }
            }
            Section("오픈소스 라이선스") {
                ForEach(License.all) { license in
                    LabeledContent(license.name) {
                        Button("보기") { shownLicense = license }.accessibilityLabel("\(license.name) 라이선스 보기")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 360, maxHeight: .infinity)
        .sheet(item: $shownLicense) { LicenseText(license: $0) }
        .onWindowActivation { launchAtLogin.refresh() }
    }

    @ViewBuilder private var launch: some View {
        Toggle("로그인 시 자동 실행", isOn: Binding { launchAtLogin.isOn } set: { launchAtLogin.set($0) })
            .disabled(!LifecycleRules.canLaunchAtLogin(menuBarEnabled: settings.showsMenuBarItem))
        if let problem = launchAtLogin.problem {
            LabeledContent {
                Button("시스템 설정 열기") { SMAppService.openSystemSettingsLoginItems() }
            } label: {
                WarningLabel(text: problem.text)
            }
        }
    }

    @ViewBuilder private var menuBar: some View {
        Toggle(isOn: Binding { settings.showsMenuBarItem } set: { showMenuBarItem($0) }) {
            Text("메뉴 막대에 표시")
            Text("끄면 로그인 시 자동 실행도 꺼지고, 창을 모두 닫을 때 앱이 종료됩니다.")
        }
        if model.mac.hasBattery != false {   // without a battery there is only the icon
            LabeledContent("아이콘 옆에 표시할 항목") {
                VStack(alignment: .leading) {
                    ForEach(MenuBarItem.allCases, id: \.self) { item in
                        Toggle(item.metric.title, isOn: isChosen(item))
                    }
                }
                .toggleStyle(.checkbox)
            }
            .disabled(!settings.showsMenuBarItem)
        }
    }

    private func isChosen(_ item: MenuBarItem) -> Binding<Bool> {
        Binding {
            settings.menuBarItems.contains(item)
        } set: {
            if $0 { settings.menuBarItems.insert(item) } else { settings.menuBarItems.remove(item) }
        }
    }
}

/// The devices that have records, each with a button that deletes them.
private struct DeviceList: View {
    @State var devices: RecordedDevices
    @State private var chosen: RecordedDevices.Device?
    @State private var isConfirming = false

    var body: some View {
        Group {
            switch devices.query.state {
            case .loading: ProgressView().controlSize(.small)
            case .failed: Text("기록을 읽을 수 없습니다.").foregroundStyle(.secondary)
            case .loaded(let list):
                if list.isEmpty { Text("아직 기록이 없습니다.").foregroundStyle(.secondary) }
                ForEach(list) { row($0) }
            }
            if let problem = devices.problem { WarningLabel(text: problem.text) }
        }
        .task { await devices.refresh() }
        .onWindowActivation { Task { await devices.refresh() } }
        .alert(chosen?.confirmationTitle ?? "", isPresented: $isConfirming, presenting: chosen) { device in
            Button("삭제", role: .destructive) { Task { await devices.delete(device) } }
            Button("취소", role: .cancel) {}
        } message: {
            Text($0.confirmationMessage)
        }
    }

    private func row(_ device: RecordedDevices.Device) -> some View {
        LabeledContent {
            Button("기록 삭제…") {
                chosen = device
                isConfirming = true
            }
            .disabled(devices.isDeleting)
            .accessibilityLabel("\(device.name) 기록 삭제")
        } label: {
            Text(device.name)
            if device.isThisMac { Text("이 Mac") }
            Text("마지막 확인 \(Formatting.recordedAt(device.lastSeenAt))")
        }
    }
}

private struct LicenseText: View {
    let license: License
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(license.text ?? "").textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            Divider()
            HStack {
                Text(license.name).foregroundStyle(.secondary)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 420)
    }
}

extension LaunchAtLogin.Problem {
    fileprivate var text: LocalizedStringKey {
        switch self {
        case .needsApproval: "로그인할 때 실행하려면 시스템 설정에서 허용해야 합니다."
        case .cannotTurnOn: "로그인 시 자동 실행을 켤 수 없습니다."
        case .cannotTurnOff: "로그인 시 자동 실행을 끌 수 없습니다."
        }
    }
}

extension RecordedDevices.Problem {
    fileprivate var text: LocalizedStringKey {
        switch self {
        case .notDeleted: "기록을 삭제하지 못했습니다."
        case .notCleaned: "기록은 삭제했지만 파일 정리를 마치지 못했습니다. 앱을 다시 실행하면 정리합니다."
        case .unknown: "기록이 삭제되었는지 확인할 수 없습니다."
        }
    }
}

extension View {
    /// What the view shows can have changed while the user was in another app or window.
    fileprivate func onWindowActivation(_ action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in action() }
    }
}
