import Foundation
import History
import Measurement
import Monitoring
import Observation

enum SidebarItem: Hashable { case thisMac, connected(udid: String), past(UUID) }

enum DetailTab: Hashable { case status, history, analysis }

/// What the whole app shares: the history file and the monitor that fills it.
@MainActor @Observable final class AppModel {
    enum StoreState: Equatable { case ready, newerVersion, unavailable }

    let mac: MacMonitor
    let store: HistoryStore?
    let storeState: StoreState
    var selection: SidebarItem? = .thisMac
    private var chosenTab = DetailTab.status
    /// Kept here so that it outlasts a change of tab.
    var analysisPeriod = AnalysisPeriod.day
    /// Whether any part of the main window can be seen.
    var isWindowVisible = false { didSet { mac.isVisible = isWindowVisible || isPopupOpen } }
    /// The one of the menu bar item.
    var isPopupOpen = false { didSet { mac.isVisible = isWindowVisible || isPopupOpen } }
    /// Whether the user asked for a measurement that has not finished.
    private(set) var isMeasuring = false

    /// Samples of the battery are all that the analysis shows.
    var tabs: [DetailTab] { mac.hasBattery == false ? [.status, .history] : [.status, .history, .analysis] }
    var tab: DetailTab {
        get { tabs.contains(chosenTab) ? chosenTab : .status }
        set { chosenTab = newValue }
    }

    /// Says when the tabs have to read the history again. Nil while nobody can see them.
    var revisionToShow: Int? { isWindowVisible ? mac.historyRevision : nil }

    /// Without a usable store the app still measures, but records nothing.
    init(
        battery: any MacBatteryReading = MacBatteryReader(),
        osHealth: any OSHealthReading = SystemProfilerHealthReader(),
        storage: any StorageReadingSource = InternalStorageReader(),
        openStore: () throws -> HistoryStore
    ) {
        do {
            store = try openStore()
            storeState = .ready
        } catch HistoryError.newerVersion {
            store = nil
            storeState = .newerVersion
        } catch {
            store = nil
            storeState = .unavailable
        }
        mac = MacMonitor(
            identity: .thisMac(), battery: battery, osHealth: osHealth, storage: storage, store: store, app: .running)
    }

    /// The model of the running app. Call it once: it starts measuring, until the app quits.
    static func live() -> AppModel {
        let model = AppModel {
            try HistoryStore(url: historyFile(), appVersion: AppVersion.running.version)
        }
        Task { await model.mac.run() }
        return model
    }

    /// Debug builds can use another file, `MB_DB_PATH`. Its folder is made private to the user.
    static func historyFile(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if DEBUG
        if let path = environment["MB_DB_PATH"], !path.isEmpty { return URL(filePath: path) }
        #endif
        return URL.applicationSupportDirectory.appending(path: "com.mintreborn.battery/History.sqlite")
    }

    func measureNow() async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        await mac.measureNow(now: .now)
    }
}

extension AppVersion {
    static var running: AppVersion {
        func text(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        return AppVersion(version: text("CFBundleShortVersionString"), build: text("CFBundleVersion"))
    }
}
