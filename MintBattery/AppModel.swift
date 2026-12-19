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
        mac = MacMonitor(identity: .thisMac(), battery: battery, osHealth: osHealth, storage: storage, store: store)
    }

    /// The model of the running app. Call it once: it starts measuring, until the app quits.
    /// Quits at once if the user already runs another copy, which would write to the same history.
    static func live() -> AppModel {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if let other = earlierCopy() {
            reopen(other)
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
            .first { $0 != own && !$0.isTerminated && isEarlier(Copy($0), than: Copy(own)) }
    }

    /// Makes the other copy show its window, as opening it in Finder would.
    private static func reopen(_ other: NSRunningApplication) {
        guard let url = other.bundleURL else { return }
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)   // the request would end with this copy
    }

    struct Copy {
        /// Missing for a copy that was not started through LaunchServices, as in a debugger.
        let launchDate: Date?
        let processID: pid_t
    }

    /// Of two copies exactly one is earlier, so that never both quit. Process IDs mostly go up.
    static func isEarlier(_ other: Copy, than own: Copy) -> Bool {
        if let otherDate = other.launchDate, let ownDate = own.launchDate, otherDate != ownDate {
            return otherDate < ownDate
        }
        return other.processID < own.processID
    }

    func measureNow() async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        await mac.measureNow(now: .now)
    }
}

extension AppModel.Copy {
    init(_ app: NSRunningApplication) {
        self.init(launchDate: app.launchDate, processID: app.processIdentifier)
    }
}
