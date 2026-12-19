import AppKit

/// Two copies of the same user would write to the same history.
enum OnlyCopy {
    /// Quits if an earlier copy runs, and makes that one show its window as opening it in Finder would.
    static func yieldToEarlier() {
        guard let other = earlier() else { return }
        if let url = other.bundleURL {
            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in done.signal() }
            _ = done.wait(timeout: .now() + 5)   // the request would end with this copy
        }
        exit(0)
    }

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
