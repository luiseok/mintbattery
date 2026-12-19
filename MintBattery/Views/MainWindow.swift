import SwiftUI

struct MainWindow: View {
    @Bindable var model: AppModel
    let settings: AppSettings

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
                detail
            }
            .navigationTitle(Formatting.deviceName(model.mac.identity))
            .toolbar {
                ToolbarItem {
                    Picker("보기", selection: $model.tab) {
                        ForEach(model.tabs, id: \.self) { Text($0.title) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .frame(minWidth: 620, minHeight: 360)   // the history tab beside the widest sidebar needs 605
        .background(WindowProbe.visibility { model.isWindowVisible = $0 })
    }

    /// The history and the analysis need the store. Without it they say why they are empty.
    @ViewBuilder private var detail: some View {
        if model.tab == .status {
            StatusView(model: model)
        } else if let store = model.store {
            if model.tab == .history {
                HistoryView(model: model, store: store)
            } else {
                AnalysisView(model: model, store: store)
            }
        } else if let text = model.storeState.tabText {
            UnavailableText(text: text)
        }
    }

    @ViewBuilder private var notice: some View {
        if let text = model.recordingProblem {
            // The other tabs say themselves why they are empty.
            if model.store != nil || model.tab == .status { NoticeBar(text: text) }
        } else if settings.needsFirstRunNotice && settings.showsMenuBarItem {
            NoticeBar(text: "창을 닫아도 메뉴 막대에서 계속 기록합니다.", isWarning: false) { settings.endFirstRunNotice() }
                .onAppear { settings.firstRunNoticeAppeared() }
        }
    }
}

extension AppModel {
    /// Why nothing is recorded at present. Nil if all is well.
    var recordingProblem: LocalizedStringKey? {
        storeState.notice ?? (mac.isSavingFailing ? StoreState.cannotSave : nil)
    }
}

extension AppModel.StoreState {
    @MainActor fileprivate static let cannotSave: LocalizedStringKey = "기록을 저장할 수 없습니다. 상태 측정은 계속 진행됩니다."

    @MainActor fileprivate var notice: LocalizedStringKey? {
        switch self {
        case .ready: nil
        case .newerVersion: "상위 버전에서 저장된 기록입니다. 앱을 업데이트하세요."
        case .unavailable: Self.cannotSave
        }
    }

    /// Instead of what the store would have given.
    @MainActor var tabText: LocalizedStringKey? {
        self == .unavailable ? "기록을 불러올 수 없습니다. 상태 측정은 계속 진행됩니다." : notice
    }
}

extension DetailTab {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .status: "상태"
        case .history: "기록"
        case .analysis: "분석"
        }
    }
}

private struct NoticeBar: View {
    let text: LocalizedStringKey
    var isWarning = true
    var onConfirm: (() -> Void)?

    var body: some View {
        HStack {
            if isWarning { WarningLabel(text: text) } else { Text(text) }
            Spacer()
            if let onConfirm { Button("확인", action: onConfirm) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct WarningLabel: View {
    let text: LocalizedStringKey

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
        }
    }
}
