import SwiftUI

struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section("이 Mac") {
                    Text(Formatting.deviceName(model.mac.identity)).tag(SidebarItem.thisMac)
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 260)
        } detail: {
            VStack(spacing: 0) {
                notice
                StatusView(model: model)
            }
            .navigationTitle(Formatting.deviceName(model.mac.identity))
        }
        .frame(minWidth: 520, minHeight: 360)
        .onAppear { model.mac.isVisible = true }
        .onDisappear { model.mac.isVisible = false }
    }

    @ViewBuilder private var notice: some View {
        if model.storeState == .newerVersion {
            NoticeBar(text: "더 새로운 버전에서 만든 기록입니다. 앱을 업데이트하십시오.")
        } else if model.storeState == .unavailable || model.mac.isSavingFailing {
            NoticeBar(text: "기록을 저장할 수 없습니다. 측정은 계속됩니다.")
        }
    }
}

private struct NoticeBar: View {
    let text: LocalizedStringKey

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
