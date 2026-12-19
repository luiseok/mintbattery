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

@MainActor struct WindowProbeTests {
    @MainActor private final class Reports { var all: [Bool] = [] }

    private let reports = Reports()
    private let probe: NSView
    private let window = FakeWindow()

    init() {
        let reports = reports
        probe = WindowProbe.visibility { reports.all.append($0) }.makeView()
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

    @Test func activationOfTheOwnWindow() {
        var count = 0
        let probe = WindowProbe.activation { count += 1 }.makeView()
        #expect(count == 0)
        window.contentView = probe
        #expect(count == 1)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: FakeWindow())
        #expect(count == 1)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(count == 2)
        window.contentView = nil
        #expect(count == 2)
    }
}
