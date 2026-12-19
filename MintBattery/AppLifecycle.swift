import AppKit
import Measurement
import Monitoring

/// What the menu bar can show beside the icon, in this order.
enum MenuBarItem: String, CaseIterable {
    case charge, health, cycles

    var metric: ChartMetric {
        switch self {
        case .charge: .charge
        case .health: .health
        case .cycles: .cycles
        }
    }
}

enum AppWindow { case main, settings }

enum WindowCloseAction { case hideDockIcon, quit }

enum LifecycleRules {
    /// Without a menu bar item the app must not go on: nobody would see that it runs.
    static func onLastWindowClosed(menuBarEnabled: Bool) -> WindowCloseAction {
        menuBarEnabled ? .hideDockIcon : .quit
    }

    static func opensWindowAtLaunch(launchedAtLogin: Bool) -> Bool { !launchedAtLogin }

    static func canLaunchAtLogin(menuBarEnabled: Bool) -> Bool { menuBarEnabled }

    /// Nil if there is nothing to show but the icon. Values that could not be read are left out.
    static func menuBarText(
        items: Set<MenuBarItem>, battery: BatteryReading?, health: HealthValue?, locale: Locale = .current
    ) -> String? {
        let values = menuBarValues(items: items, battery: battery, health: health, locale: locale)
        return values.isEmpty ? nil : values.map(\.text).joined(separator: ", ")
    }

    /// For VoiceOver: numbers alone do not say what they are.
    static func menuBarDescription(
        items: Set<MenuBarItem>, battery: BatteryReading?, health: HealthValue?, locale: Locale = .current
    ) -> String {
        let values = menuBarValues(items: items, battery: battery, health: health, locale: locale)
        return ([String(localized: "민트배터리", locale: locale)] + values.map { "\($0.item.metric.title) \($0.text)" })
            .joined(separator: ", ")
    }

    private static func menuBarValues(
        items: Set<MenuBarItem>, battery: BatteryReading?, health: HealthValue?, locale: Locale
    ) -> [(item: MenuBarItem, text: String)] {
        guard let battery else { return [] }
        return MenuBarItem.allCases.filter(items.contains).compactMap { item in
            let text = switch item {
            case .charge: battery.chargePercent.map { Formatting.percent(Double($0), locale: locale) }
            case .health: health.map { Formatting.health($0, locale: locale) }
            case .cycles: battery.cycleCount.map { Formatting.times($0, locale: locale) }
            }
            return text.map { (item, $0) }
        }
    }
}

/// Decides what follows when windows or the menu bar item come and go. `perform` does it.
@MainActor final class AppLifecycle {
    enum Action { case showMainWindow, showDockIcon, hideDockIcon, quit }

    private let settings: AppSettings
    private let launchAtLogin: LaunchAtLogin
    private let perform: (Action) -> Void
    /// Minimized windows are open, too.
    private var openWindows: Set<AppWindow> = []

    init(settings: AppSettings, launchAtLogin: LaunchAtLogin, perform: @escaping (Action) -> Void) {
        self.settings = settings
        self.launchAtLogin = launchAtLogin
        self.perform = perform
    }

    /// Whether the event that started the app says that it was started at login.
    static func isLaunchAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func launched(atLogin: Bool) {
        if LifecycleRules.opensWindowAtLaunch(launchedAtLogin: atLogin) {
            perform(.showMainWindow)
        } else if !settings.showsMenuBarItem {
            // The login item outlasted the menu bar item, or was added in System Settings.
            setMenuBarItem(shown: false)
        }
    }

    func windowOpened(_ window: AppWindow) {
        if openWindows.isEmpty { perform(.showDockIcon) }
        openWindows.insert(window)
    }

    func windowClosed(_ window: AppWindow) {
        openWindows.remove(window)
        if window == .main { settings.endFirstRunNotice() }
        if openWindows.isEmpty { lastWindowClosed() }
    }

    /// Also for an item that the user dragged out of the menu bar.
    func setMenuBarItem(shown: Bool) {
        settings.showsMenuBarItem = shown
        if !LifecycleRules.canLaunchAtLogin(menuBarEnabled: shown) { launchAtLogin.remove() }
        if !shown && openWindows.isEmpty { lastWindowClosed() }
    }

    private func lastWindowClosed() {
        switch LifecycleRules.onLastWindowClosed(menuBarEnabled: settings.showsMenuBarItem) {
        case .hideDockIcon: perform(.hideDockIcon)
        case .quit: perform(.quit)
        }
    }
}
