import Foundation
import History
import Measurement
import os
import Testing
@testable import MintBattery

private struct NoBattery: MacBatteryReading { func read() -> BatteryReading? { nil } }
private struct NoHealth: OSHealthReading { func readHealth() async -> OSHealthValues { OSHealthValues() } }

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
        #expect(AppModel.isRunningTests)
    }

    @Test func storeErrorsAreTold() {
        func state(_ error: any Error) -> AppModel.StoreState { AppModel { throw error }.storeState }
        #expect(state(HistoryError.newerVersion) == .newerVersion)
        #expect(state(HistoryError.cannotOpen) == .unavailable)
        #expect(state(CocoaError(.fileWriteNoPermission)) == .unavailable)
        #expect(AppModel { try .inMemory(appVersion: "1.0.0") }.storeState == .ready)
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
