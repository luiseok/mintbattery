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
    /// Whether the user asked for a measurement that has not finished.
    private(set) var isMeasuring = false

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
    /// Tests run inside the app, and must neither touch the user's history nor measure.
    static func live() -> AppModel {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if isRunningTests { return AppModel { try .inMemory(appVersion: version) } }
        let model = AppModel {
            let file = URL.applicationSupportDirectory.appending(path: "com.mintreborn.battery/History.sqlite")
            return try HistoryStore(url: file, appVersion: version)
        }
        Task { await model.mac.run() }
        return model
    }

    static var isRunningTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    func measureNow() async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        await mac.measureNow(now: .now)
    }
}
