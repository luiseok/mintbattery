import Foundation
import Observation

/// What the user chose, kept in the preferences.
@MainActor @Observable final class AppSettings {
    private enum Key {
        static let showsMenuBarItem = "showsMenuBarItem"
        static let menuBarItems = "menuBarItems"
        static let firstRunNoticeShown = "firstRunNoticeShown"
    }

    private let defaults: UserDefaults

    var showsMenuBarItem: Bool { didSet { defaults.set(showsMenuBarItem, forKey: Key.showsMenuBarItem) } }
    var menuBarItems: Set<MenuBarItem> {
        didSet { defaults.set(menuBarItems.map(\.rawValue), forKey: Key.menuBarItems) }
    }
    /// Whether the main window still has to say that the app goes on without it.
    private(set) var needsFirstRunNotice: Bool

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        showsMenuBarItem = defaults.object(forKey: Key.showsMenuBarItem) as? Bool ?? true
        menuBarItems = defaults.stringArray(forKey: Key.menuBarItems)
            .map { Set($0.compactMap(MenuBarItem.init(rawValue:))) } ?? [.charge]
        needsFirstRunNotice = !defaults.bool(forKey: Key.firstRunNoticeShown)
    }

    /// It is not shown again, but stays until the user closes it or the window.
    func firstRunNoticeAppeared() { defaults.set(true, forKey: Key.firstRunNoticeShown) }

    func endFirstRunNotice() { needsFirstRunNotice = !defaults.bool(forKey: Key.firstRunNoticeShown) }
}
