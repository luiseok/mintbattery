import AppKit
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
        .background(WindowVisibility { model.isWindowVisible = $0 })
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
        if let text = model.storeState.notice {
            if model.tab == .status { NoticeBar(text: text) }
        } else if model.mac.isSavingFailing {
            NoticeBar(text: Self.cannotSave)
        } else if settings.needsFirstRunNotice && settings.showsMenuBarItem {
            NoticeBar(text: "창을 닫아도 메뉴 막대에서 계속 기록합니다.", isWarning: false) { settings.endFirstRunNotice() }
                .onAppear { settings.firstRunNoticeAppeared() }
        }
    }

    fileprivate static let cannotSave: LocalizedStringKey = "기록을 저장할 수 없습니다. 측정은 계속됩니다."
}

extension AppModel.StoreState {
    @MainActor fileprivate var notice: LocalizedStringKey? {
        switch self {
        case .ready: nil
        case .newerVersion: "더 새로운 버전에서 만든 기록입니다. 앱을 업데이트하십시오."
        case .unavailable: MainWindow.cannotSave
        }
    }

    /// Instead of what the store would have given.
    @MainActor var tabText: LocalizedStringKey? {
        self == .unavailable ? "기록을 열 수 없습니다. 측정은 계속됩니다." : notice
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

/// Reports whether any part of the window can be seen: not while it is minimized, hidden,
/// covered or on another space. A window that was closed and is opened again keeps its views, so
/// only its own notifications count.
struct WindowVisibility: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private let onChange: @MainActor (Bool) -> Void

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(report), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            report()
        }

        @objc private func report() { onChange(window?.occlusionState.contains(.visible) == true) }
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
