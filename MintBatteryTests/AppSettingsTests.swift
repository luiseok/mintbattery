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
        #expect(License.all.map(\.name) == ["GRDB"])
        for license in License.all {
            let text = try #require(license.text)
            #expect(text.contains("Copyright (C)"))
            #expect(text.contains("Permission is hereby granted"))
            #expect(text.contains("WITHOUT WARRANTY OF ANY KIND"))
        }
    }
}
