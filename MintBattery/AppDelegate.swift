import AppKit
import ServiceManagement
import SwiftUI

/// Carries out what `AppLifecycle` decides.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model: AppModel
    private let settings = AppSettings(.standard)
    private let launchAtLogin = LaunchAtLogin(SMAppService.mainApp)
    private lazy var lifecycle = AppLifecycle(settings: settings, launchAtLogin: launchAtLogin) { [unowned self] in
        perform($0)
    }
    private var menuBar: MenuBarController?
    /// The open ones, minimized or not.
    private var windows: [AppWindow: NSWindow] = [:]

    override init() {
        OnlyCopy.yieldToEarlier()   // before anything opens the history
        model = .live()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarController(
            model: model, settings: settings, show: { [unowned self] in show($0) },
            onRemoval: { [unowned self] in lifecycle.setMenuBarItem(shown: false) })
        lifecycle.launched(atLogin: AppLifecycle.isLaunchAtLogin(NSAppleEventManager.shared().currentAppleEvent))
    }

    /// Opening the app again, from Finder, the Dock or a second copy.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show(.main)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool {
        false   // `AppLifecycle` decides
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = windows.first(where: { $0.value === notification.object as? NSWindow })?.key else { return }
        // Opened again, it starts afresh: a serial number that was shown is hidden again. Without
        // its content the window also reports that it cannot be seen.
        windows.removeValue(forKey: window)?.contentView = nil
        lifecycle.windowClosed(window)
    }

    func show(_ window: AppWindow) {
        lifecycle.windowOpened(window)
        let shown = windows[window] ?? makeWindow(window)
        windows[window] = shown
        shown.makeKeyAndOrderFront(nil)   // also restores a minimized window
        // `activate()` is refused to an app that was started without a Dock icon.
        NSApp.activate(ignoringOtherApps: true)
    }

    private func perform(_ action: AppLifecycle.Action) {
        switch action {
        case .showMainWindow: show(.main)
        case .showDockIcon: NSApp.setActivationPolicy(.regular)
        case .hideDockIcon: NSApp.setActivationPolicy(.accessory)
        case .quit: NSApp.terminate(nil)
        }
    }

    private func makeWindow(_ kind: AppWindow) -> NSWindow {
        let size = kind == .main ? NSSize(width: 720, height: 640) : NSSize(width: 480, height: 620)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        switch kind {
        case .main:
            window.styleMask.formUnion([.miniaturizable, .fullSizeContentView])
            let content = NSHostingView(rootView: MainWindow(model: model, settings: settings))
            content.sceneBridgingOptions = .all   // the title and the toolbar
            content.sizingOptions = .minSize
            window.contentView = content
        case .settings:
            window.title = String(localized: "설정")
            let content = NSHostingView(rootView: SettingsView(
                model: model, settings: settings, launchAtLogin: launchAtLogin,
                devices: model.store.map { RecordedDevices(store: $0, mac: model.mac) },
                showMenuBarItem: { [unowned self] in lifecycle.setMenuBarItem(shown: $0) }))
            content.sizingOptions = [.minSize, .maxSize]
            window.contentView = content
        }
        window.center()
        if kind == .main { window.setFrameAutosaveName("main") }   // also restores the last frame
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        return window
    }
}
