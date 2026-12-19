import AppKit
import SwiftUI

/// Put this in the background of a view to follow the window it is in, and no other. A window
/// that was closed and is opened again keeps its views, so only its notifications tell.
struct WindowProbe: NSViewRepresentable {
    private let notification: Notification.Name
    private let report: @MainActor (NSWindow?) -> Void

    /// Whether any part of the window can be seen: not while it is minimized, hidden, covered or
    /// on another space.
    static func visibility(_ onChange: @escaping @MainActor (Bool) -> Void) -> WindowProbe {
        WindowProbe(notification: NSWindow.didChangeOcclusionStateNotification) {
            onChange($0?.occlusionState.contains(.visible) == true)
        }
    }

    /// When the view gets a window, and whenever the user comes back to it.
    static func activation(_ action: @escaping @MainActor () -> Void) -> WindowProbe {
        WindowProbe(notification: NSWindow.didBecomeKeyNotification) { if $0 != nil { action() } }
    }

    func makeNSView(context: Context) -> NSView { makeView() }
    func updateNSView(_ view: NSView, context: Context) {}
    func makeView() -> NSView { Probe(notification: notification, report: report) }

    private final class Probe: NSView {
        private let notification: Notification.Name
        private let report: @MainActor (NSWindow?) -> Void

        init(notification: Notification.Name, report: @escaping @MainActor (NSWindow?) -> Void) {
            self.notification = notification
            self.report = report
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(reportWindow), name: notification, object: window)
            }
            reportWindow()
        }

        @objc private func reportWindow() { report(window) }
    }
}
