import AppKit
import Observation
import SwiftUI

/// The item in the menu bar and its popup. Not a `MenuBarExtra`, because VoiceOver would read
/// its numbers without saying what they are.
@MainActor final class MenuBarController: NSObject, NSPopoverDelegate {
    private let model: AppModel
    private let settings: AppSettings
    private let onRemoval: () -> Void
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popup = NSPopover()
    private var visibility: NSKeyValueObservation?

    /// `onRemoval` is called when the user has dragged the item out of the menu bar.
    init(
        model: AppModel, settings: AppSettings, show: @escaping (AppWindow) -> Void, onRemoval: @escaping () -> Void
    ) {
        self.model = model
        self.settings = settings
        self.onRemoval = onRemoval
        super.init()
        item.behavior = .removalAllowed
        item.button?.image = NSImage(resource: .menuBarIcon)
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(togglePopup)
        popup.behavior = .transient
        popup.delegate = self
        popup.contentViewController = NSHostingController(rootView: MenuBarPanel(mac: model.mac) { [popup] in
            popup.close()
            show($0)
        })
        update()
        visibility = item.observe(\.isVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.visibilityChanged() }
        }
    }

    private func visibilityChanged() {
        if !item.isVisible && settings.showsMenuBarItem { onRemoval() }
    }

    /// Runs again whenever something changes that it has read.
    private func update() {
        withObservationTracking {
            let (items, battery, health) = (settings.menuBarItems, model.mac.battery, model.mac.health)
            let text = LifecycleRules.menuBarText(items: items, battery: battery, health: health) ?? ""
            // Every tick brings a new reading, and most change nothing here. Setting the same
            // values again would draw the menu bar for nothing.
            if let button = item.button, button.title != text {
                button.title = text
                button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            }
            let label = LifecycleRules.menuBarDescription(items: items, battery: battery, health: health)
            if item.button?.accessibilityLabel() != label { item.button?.setAccessibilityLabel(label) }
            // The system remembers an item that was dragged out, so this is also needed at launch.
            if item.isVisible != settings.showsMenuBarItem { item.isVisible = settings.showsMenuBarItem }
        } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
    }

    @objc private func togglePopup() {
        guard let button = item.button else { return }
        if popup.isShown {
            popup.performClose(nil)
        } else {
            popup.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popup.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillShow(_ notification: Notification) { model.isPopupOpen = true }
    func popoverDidClose(_ notification: Notification) { model.isPopupOpen = false }
}
