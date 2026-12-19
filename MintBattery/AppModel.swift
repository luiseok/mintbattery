import Foundation
import History
import Measurement
import Monitoring
import Observation
import USBDevices

enum SidebarItem: Hashable { case thisMac, connected(udid: String), past(UUID) }

enum DetailTab: Hashable { case status, history, analysis }

/// What the whole app shares: the history file and the monitors that fill it.
@MainActor @Observable final class AppModel {
    enum StoreState: Equatable { case ready, newerVersion, unavailable }

    let mac: MacMonitor
    let usb: USBMonitor
    let store: HistoryStore?
    let storeState: StoreState
    /// Nil without a usable store.
    let recorded: RecordedDevices?
    /// What the user chose, which may be gone; see `shown`.
    var selection = SidebarItem.thisMac
    private var chosenTab = DetailTab.status
    /// Kept here so that it outlasts a change of tab.
    var analysisPeriod = AnalysisPeriod.day
    /// Whether any part of the main window can be seen.
    var isWindowVisible = false { didSet { visibilityChanged() } }
    /// The one of the menu bar item.
    var isPopupOpen = false { didSet { visibilityChanged() } }
    /// The devices for which the user asked for a measurement that has not finished.
    private var measuring: Set<SidebarItem> = []
    var isMeasuring: Bool { measuring.contains(shown) }

    /// Samples of the battery are all that the analysis shows, and only this Mac has them.
    var tabs: [DetailTab] {
        shown != .thisMac || mac.hasBattery == false ? [.status, .history] : [.status, .history, .analysis]
    }
    var tab: DetailTab {
        get { tabs.contains(chosenTab) ? chosenTab : .status }
        set { chosenTab = newValue }
    }

    /// Says when the tabs have to read the history again. Nil while nobody can see them.
    var revisionToShow: Int? { isWindowVisible ? mac.historyRevision + usb.historyRevision : nil }

    /// The device that the window shows. One that is unplugged or plugged in stays on the screen,
    /// and one that is gone gives way to this Mac.
    var shown: SidebarItem {
        switch selection {
        case .thisMac: return .thisMac
        case .connected(let udid):
            if usb.devices.contains(where: { $0.id == udid }) { return selection }
            return recorded?.device(udid: udid).map { .past($0.id) } ?? .thisMac
        case .past(let id):
            guard let recorded, let device = recorded.loaded.first(where: { $0.id == id }) else { return .thisMac }
            return recorded.connection(of: device).map { .connected(udid: $0.id) } ?? selection
        }
    }

    var shownHistory: HistorySource {
        switch shown {
        case .thisMac: .device(mac.identity)
        case .connected(let udid): .device(usb.identities[udid])
        case .past(let id): .record(id)
        }
    }

    var title: String {
        switch shown {
        case .thisMac: Formatting.deviceName(mac.identity)
        case .connected(let udid): usb.devices.first { $0.id == udid }.map(name) ?? ""
        case .past(let id): recorded?.loaded.first { $0.id == id }?.name ?? ""
        }
    }

    /// Its own name if it is known, or else that of its model.
    func name(of device: ConnectedDevice) -> String {
        guard let identity = device.identity else {
            return recorded?.device(udid: device.id)?.name ?? String(localized: "iPhone 또는 iPad")
        }
        return identity.deviceName ?? identity.marketingName ?? identity.hardwareModel
    }

    /// Without a usable store the app still measures, but records nothing.
    init(
        battery: any MacBatteryReading = MacBatteryReader(),
        osHealth: any OSHealthReading = SystemProfilerHealthReader(),
        storage: any StorageReadingSource = InternalStorageReader(),
        usb source: any USBDeviceSource = LibimobiledeviceSource(),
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
        usb = USBMonitor(source: source, store: store, app: .running)
        recorded = store.map { [mac, usb] in RecordedDevices(store: $0, mac: mac, usb: usb) }
    }

    /// The model of the running app. Call it once: it starts measuring, until the app quits.
    static func live() -> AppModel {
        let model = AppModel {
            try HistoryStore(url: historyFile(), appVersion: AppVersion.running.version)
        }
        Task { await model.mac.run() }
        Task { await model.usb.run() }
        return model
    }

    /// Debug builds can use another file, `MB_DB_PATH`. Its folder is made private to the user.
    static func historyFile(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if DEBUG
        if let path = environment["MB_DB_PATH"], !path.isEmpty { return URL(filePath: path) }
        #endif
        return URL.applicationSupportDirectory.appending(path: "com.mintreborn.battery/History.sqlite")
    }

    private func visibilityChanged() {
        mac.isVisible = isWindowVisible || isPopupOpen
        usb.isVisible = mac.isVisible
    }

    /// A connected device gets a new record, with another ID, so the window has to follow the
    /// connection from now on.
    func deleteRecords(of device: RecordedDevices.Device) async {
        if case .connected = shown { selection = shown }
        await recorded?.delete(device)
    }

    /// Measures the device that the window shows.
    func measureNow() async {
        let device = shown
        guard measuring.insert(device).inserted else { return }
        defer { measuring.remove(device) }
        switch device {
        case .thisMac: await mac.measureNow(now: .now)
        case .connected(let udid): await usb.measureNow(udid: udid, now: .now)
        case .past: break
        }
    }
}

extension AppVersion {
    static var running: AppVersion {
        func text(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        return AppVersion(version: text("CFBundleShortVersionString"), build: text("CFBundleVersion"))
    }
}
