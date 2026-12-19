import Foundation
import Testing
@testable import MintBattery

/// Preferences of one test. In a file in the temporary folder: one in the preferences folder would
/// stay there, because the system writes it again after it was deleted.
final class TestDefaults {
    private let name = FileManager.default.temporaryDirectory.appending(path: "MintBattery-\(UUID().uuidString)").path
    let suite: UserDefaults

    init() { suite = UserDefaults(suiteName: name)! }
    deinit { suite.removePersistentDomain(forName: name) }
}

@MainActor struct AppSettingsTests {
    private let defaults = TestDefaults()

    private func settings() -> AppSettings { AppSettings(defaults.suite) }

    @Test func firstRun() {
        #expect(settings().showsMenuBarItem)
        #expect(settings().menuBarItems == [.charge])
        #expect(settings().needsFirstRunNotice)
    }

    @Test func choicesAreKept() {
        let first = settings()
        first.showsMenuBarItem = false
        first.menuBarItems = [.cycles, .health]
        #expect(!settings().showsMenuBarItem)
        #expect(settings().menuBarItems == [.cycles, .health])
    }

    /// The icon alone is a choice, too, and not the same as no choice.
    @Test func noItemIsKept() {
        settings().menuBarItems = []
        #expect(settings().menuBarItems == [])
    }

    @Test func firstRunNoticeIsShownOnce() {
        let first = settings()
        first.endFirstRunNotice()           // nobody has seen it yet
        #expect(first.needsFirstRunNotice)
        first.firstRunNoticeAppeared()
        #expect(first.needsFirstRunNotice)  // it stays until the user is done with it
        #expect(!settings().needsFirstRunNotice)
        first.endFirstRunNotice()
        #expect(!first.needsFirstRunNotice)
    }

    @Test func licensesAreInTheApp() throws {
        let names = ["GRDB", "libimobiledevice", "libimobiledevice-glue", "libplist", "jsmn", "time64", "libusbmuxd", "OpenSSL"]
        #expect(License.all.map(\.name) == names)
        for license in License.all {
            let text = try #require(license.text, "\(license.name)")
            let parts =
                switch license.name {
                case "GRDB", "jsmn", "time64":
                    ["Copyright (", "Permission is hereby granted", "WITHOUT WARRANTY OF ANY KIND"]
                case "OpenSSL": ["Apache License", "Version 2.0", "END OF TERMS AND CONDITIONS"]
                default: ["GNU LESSER GENERAL PUBLIC LICENSE", "Version 2.1", "END OF TERMS AND CONDITIONS"]
                }
            for part in parts { #expect(text.contains(part), "\(license.name)") }
        }
    }
}
