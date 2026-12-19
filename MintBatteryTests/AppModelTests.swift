import Foundation
import History
import Measurement
import os
import Testing
@testable import MintBattery

struct NoBattery: MacBatteryReading { func read() -> MacBatteryResult { .noBattery } }
struct OneBattery: MacBatteryReading {
    let reading: BatteryReading
    func read() -> MacBatteryResult { .reading(reading) }
}

struct NoHealth: OSHealthReading { func readHealth() async -> OSHealthValues { OSHealthValues() } }

struct NoStorage: StorageReadingSource { func read() -> StorageReading? { nil } }

/// Holds up the SSD reading until the test ends it.
private struct HeldStorage: StorageReadingSource {
    let reads = OSAllocatedUnfairLock(initialState: 0)
    let started = AsyncStream<Void>.makeStream()
    let finish = DispatchSemaphore(value: 0)

    func read() -> StorageReading? {
        reads.withLock { $0 += 1 }
        started.continuation.yield()
        finish.wait()
        return nil
    }
}

@MainActor struct AppModelTests {
    /// The tests run inside the app, which must leave the user's history alone meanwhile.
    @Test func theAppNoticesItsTests() {
        #expect(Main.isTestOrPreview())
        #expect(Main.isTestOrPreview(["XCODE_RUNNING_FOR_PREVIEWS": "1"]))
        #expect(!Main.isTestOrPreview(["HOME": "/"]))
    }

    /// Whatever the language of the tests, so it reads the Korean values themselves.
    @Test func nameIsKorean() throws {
        let path = try #require(Bundle.main.path(forResource: "ko", ofType: "lproj"))
        let korean = try #require(Bundle(path: path))
        #expect(korean.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist") == "민트배터리")
        #expect(Bundle.main.infoDictionary?["LSHasLocalizedDisplayName"] as? Bool == true)
        // Finder ignores the localized name unless this is the name of the file.
        #expect(Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String == "MintBattery")
    }

    /// Every record names the app that made it.
    @Test func theAppKnowsItsVersion() {
        #expect(AppVersion.running.version.contains(".") && Int(AppVersion.running.build) != nil)
    }

    /// Of two copies exactly one must quit, whatever is known about them.
    @Test func onlyTheLaterCopyQuits() {
        func copy(_ seconds: TimeInterval?, _ processID: pid_t) -> OnlyCopy.Copy {
            OnlyCopy.Copy(
                launchDate: seconds.map { Date(timeIntervalSince1970: 1_800_000_000 + $0) }, processID: processID)
        }
        let pairs = [
            (copy(0, 20), copy(1, 10)),         // the dates decide
            (copy(0, 10), copy(0, 20)),         // equal
            (copy(nil, 10), copy(nil, 20)),     // missing
            (copy(nil, 10), copy(0, 20)), (copy(0, 10), copy(nil, 20)),
        ]
        for (earlier, later) in pairs {
            #expect(OnlyCopy.isEarlier(earlier, than: later))
            #expect(!OnlyCopy.isEarlier(later, than: earlier))
        }
    }

    @Test func monitorFollowsTheWindow() {
        let model = AppModel { try .inMemory(appVersion: "1.0.0") }
        #expect(!model.mac.isVisible)
        model.isWindowVisible = true
        #expect(model.mac.isVisible)
        model.isWindowVisible = false
        #expect(!model.mac.isVisible)
    }

    @Test func monitorFollowsThePopup() {
        let model = AppModel { try .inMemory(appVersion: "1.0.0") }
        model.isPopupOpen = true
        #expect(model.mac.isVisible)
        #expect(model.revisionToShow == nil)    // the popup shows nothing of the history
        model.isWindowVisible = true
        model.isPopupOpen = false
        #expect(model.mac.isVisible)
        model.isWindowVisible = false
        #expect(!model.mac.isVisible)
    }

    /// No Dock icon may appear before it is known whether the app was started at login.
    @Test func startsWithoutADockIcon() {
        #expect(Bundle.main.infoDictionary?["LSUIElement"] as? Bool == true)
    }

    @Test func analysisNeedsABattery() async {
        let model = AppModel(battery: NoBattery(), osHealth: NoHealth(), storage: NoStorage()) {
            try .inMemory(appVersion: "1.0.0")
        }
        // Not known yet, which is no reason to hide anything.
        #expect(model.tabs == [.status, .history, .analysis])
        model.tab = .analysis
        #expect(model.tab == .analysis)

        await model.measureNow()
        #expect(model.mac.hasBattery == false)
        #expect(model.tabs == [.status, .history])
        #expect(model.tab == .status)
        model.tab = .history
        #expect(model.tab == .history)
    }

    /// The analysis of 30 days is not read once a minute for nobody.
    @Test func historyIsReadOnlyForAVisibleWindow() async throws {
        let battery = OneBattery(reading: try #require(BatteryReading(macProperties: ["CycleCount": 109])))
        let model = AppModel(battery: battery, osHealth: NoHealth(), storage: NoStorage()) {
            try .inMemory(appVersion: "1.0.0")
        }
        #expect(model.revisionToShow == nil)
        model.isWindowVisible = true
        let before = try #require(model.revisionToShow)
        model.isWindowVisible = false
        await model.measureNow()
        #expect(model.revisionToShow == nil)
        model.isWindowVisible = true
        #expect(try #require(model.revisionToShow) > before)
    }

    #if DEBUG
    @Test func historyFileCanBeMoved() {
        let usual = AppModel.historyFile([:])
        #expect(usual.path.hasSuffix("/com.mintreborn.battery/History.sqlite"))
        #expect(AppModel.historyFile(["MB_DB_PATH": ""]) == usual)
        #expect(AppModel.historyFile(["MB_DB_PATH": "/example/test.sqlite"]).path == "/example/test.sqlite")
    }
    #endif

    @Test func storeErrorsAreTold() {
        func state(_ error: any Error) -> AppModel.StoreState { AppModel { throw error }.storeState }
        #expect(state(HistoryError.newerVersion) == .newerVersion)
        #expect(state(HistoryError.cannotOpen) == .unavailable)
        #expect(state(CocoaError(.fileWriteNoPermission)) == .unavailable)
        #expect(AppModel { try .inMemory(appVersion: "1.0.0") }.storeState == .ready)
    }

    /// The popup shows it as well, since the window can stay closed for weeks.
    @Test func missingRecordsAreTold() async throws {
        #expect(AppModel { throw HistoryError.newerVersion }.recordingProblem != nil)
        #expect(AppModel { throw HistoryError.cannotOpen }.recordingProblem != nil)

        let battery = OneBattery(reading: try #require(BatteryReading(macProperties: ["CycleCount": 109])))
        let model = AppModel(battery: battery, osHealth: NoHealth(), storage: NoStorage()) {
            try .inMemory(appVersion: "1.0.0")
        }
        await model.measureNow()
        #expect(model.recordingProblem == nil)
        try model.store?.close()
        for _ in 0..<3 { await model.measureNow() }     // one failure can pass
        #expect(model.recordingProblem != nil)
    }

    @Test(.timeLimit(.minutes(1))) func measuringLastsUntilTheResultIsThere() async {
        let storage = HeldStorage()
        let model = AppModel(battery: NoBattery(), osHealth: NoHealth(), storage: storage) {
            try .inMemory(appVersion: "1.0.0")
        }
        #expect(!model.isMeasuring)
        let measuring = Task { await model.measureNow() }
        for await _ in storage.started.stream { break }
        #expect(model.isMeasuring)
        await model.measureNow()                        // returns at once
        #expect(model.isMeasuring)
        storage.finish.signal()
        await measuring.value
        #expect(!model.isMeasuring)
        #expect(storage.reads.withLock { $0 } == 1)
    }
}
