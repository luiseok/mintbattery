import AppKit
import Testing
@testable import MintBattery

/// A window that is never on screen and says what the test wants.
private final class FakeWindow: NSWindow {
    private var isSeen = false
    override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    func setSeen(_ isSeen: Bool) {
        self.isSeen = isSeen
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
}

@MainActor struct WindowVisibilityTests {
    @MainActor private final class Reports { var all: [Bool] = [] }

    private let reports = Reports()
    private let probe: WindowVisibility.Probe
    private let window = FakeWindow()

    init() {
        let reports = reports
        probe = WindowVisibility.Probe { reports.all.append($0) }
        window.contentView = probe
    }

    /// The same view stays in the window, so that only the window says that it is open again.
    @Test func closedAndOpenedAgain() {
        #expect(reports.all == [false])
        window.setSeen(true)
        window.setSeen(false)
        window.setSeen(true)
        #expect(reports.all == [false, true, false, true])
    }

    @Test func viewInAVisibleWindow() {
        window.setSeen(true)
        window.contentView = nil
        #expect(reports.all.last == false)
        window.contentView = probe
        #expect(reports.all.last == true)
    }

    @Test func onlyTheOwnWindowCounts() {
        FakeWindow().setSeen(true)
        #expect(reports.all == [false])

        let other = FakeWindow()
        window.contentView = nil
        other.contentView = probe
        let count = reports.all.count
        window.setSeen(true)
        #expect(reports.all.count == count)
        other.setSeen(true)
        #expect(reports.all.last == true)
    }
}
