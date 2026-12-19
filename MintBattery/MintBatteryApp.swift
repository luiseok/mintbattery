import AppKit
import SwiftUI

@main enum Main {
    static func main() {
        // Whoever starts the app could send the USB libraries to another server. Removed here
        // because no other thread can be reading the environment yet.
        unsetenv("USBMUXD_SOCKET_ADDRESS")
        // Tests and previews run inside the app. They must not measure, nor touch the history,
        // the preferences or the menu bar, so they only get an event loop.
        if isTestOrPreview() { NSApplication.shared.run() } else { MintBatteryApp.main() }
    }

    static func isTestOrPreview(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }
}

/// `AppDelegate` opens the windows: the window of a scene would also appear after a launch at
/// login, and only macOS 15 and later can prevent that.
struct MintBatteryApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // An app needs a scene; this one is never opened.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("설정…") { delegate.show(.settings) }.keyboardShortcut(",")
                }
                CommandGroup(replacing: .newItem) {
                    Button("민트배터리 열기") { delegate.show(.main) }
                }
            }
    }
}
