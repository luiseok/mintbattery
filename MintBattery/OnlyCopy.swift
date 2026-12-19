import AppKit
import os

/// Two copies of the same user would write to the same history.
enum OnlyCopy {
    /// Quits if an earlier copy runs and shows its window, as if it was opened in Finder. Takes its
    /// place if it cannot: it may be quitting, or was moved, deleted or replaced while it ran.
    static func yieldToEarlier() {
        guard let other = earlier() else { return }
        if showWindow(of: other) { exit(0) }
        other.terminate()
        for _ in 0..<50 where isRunning(other) { usleep(100_000) }
        if isRunning(other) { exit(0) }
    }

    private static func showWindow(of other: NSRunningApplication) -> Bool {
        guard let url = other.bundleURL else { return false }
        let opened = OSAllocatedUnfairLock<pid_t?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { app, _ in
            let processID = app?.processIdentifier
            opened.withLock { $0 = processID }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)   // the request would end with this copy
        return opened.withLock { $0 } == other.processIdentifier
    }

    /// `isTerminated` needs the main run loop, which does not run yet.
    private static func isRunning(_ app: NSRunningApplication) -> Bool { kill(app.processIdentifier, 0) == 0 }

    /// Other users' apps are not listed.
    private static func earlier() -> NSRunningApplication? {
        let own = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first { $0 != own && !$0.isTerminated && isEarlier(Copy($0), than: Copy(own)) }
    }

    struct Copy {
        /// Missing for a copy that was not started through LaunchServices, as in a debugger.
        let launchDate: Date?
        let processID: pid_t
    }

    /// Of two copies exactly one is earlier, so that never both quit. Process IDs mostly go up.
    static func isEarlier(_ other: Copy, than own: Copy) -> Bool {
        if let otherDate = other.launchDate, let ownDate = own.launchDate, otherDate != ownDate {
            return otherDate < ownDate
        }
        return other.processID < own.processID
    }
}

extension OnlyCopy.Copy {
    init(_ app: NSRunningApplication) {
        self.init(launchDate: app.launchDate, processID: app.processIdentifier)
    }
}
