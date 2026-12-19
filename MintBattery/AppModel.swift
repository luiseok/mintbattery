import AppKit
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
    var isWindowVisible = false { didSet { mac.isVisible = isWindowVisible } }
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
        mac = MacMonitor(identity: .thisMac(), battery: battery, osHealth: osHealth, storage: storage, store: store)
    }

    /// The model of the running app. Call it once: it starts measuring, until the app quits.
    /// Quits at once if the user already runs another copy, which would write to the same history.
    /// Tests and previews run inside the app, and must neither touch the history nor measure.
    static func live() -> AppModel {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if isTestOrPreview() { return AppModel { try .inMemory(appVersion: version) } }
        if let other = earlierCopy() {
            other.activate()
            exit(0)
        }
        let model = AppModel {
            try HistoryStore(url: historyFile(), appVersion: version)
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

    static func isTestOrPreview(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// Another copy of the same user. Other users' apps are not listed.
    private static func earlierCopy() -> NSRunningApplication? {
        let own = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first { $0 != own && !$0.isTerminated && isEarlier($0.launchDate, than: own.launchDate) }
    }

    /// Two copies started together must not both quit. The launch date is missing for a copy
    /// that was not started through LaunchServices.
    static func isEarlier(_ other: Date?, than own: Date?) -> Bool {
        (other ?? .distantPast) < (own ?? .distantFuture)
    }

    func measureNow() async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        await mac.measureNow(now: .now)
    }
}
