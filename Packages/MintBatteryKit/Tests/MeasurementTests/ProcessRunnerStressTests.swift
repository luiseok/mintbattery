import Foundation
import Testing
@testable import Measurement

/// Cancels or times out a finite child at many moments, including before launch.
/// Round 1's runner crashed with an Objective-C exception on this pattern.
@Suite(.serialized) struct ProcessRunnerStressTests {
    private static let rounds = 100
    private static let bytes = "3000017"   // unique, so only this suite's children match

    private static func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    // Each child writes 3 MB and exits, so a leak ends by itself.
    private static func run(timeout: Duration) async -> Data? {
        await ProcessRunner.run("/usr/bin/head", ["-c", Self.bytes, "/dev/zero"], timeout: timeout)
    }

    @Test func cancellationAtAnyMomentNeitherCrashesNorLeaks() async throws {
        defer { TestProcesses.kill("head -c \(Self.bytes)") }
        let before = Self.openDescriptors()
        for round in 0..<Self.rounds {
            let delay = (round * 37) % 6000   // microseconds, includes 0
            let task = Task.detached { await Self.run(timeout: .seconds(5)) }
            if delay > 0 { try await Task.sleep(for: .microseconds(delay)) }
            task.cancel()
            _ = await task.value
        }
        try await Task.sleep(for: .milliseconds(200))
        // Other suites run in parallel and open a few descriptors; a leak would add hundreds.
        #expect(Self.openDescriptors() - before < 30)
        #expect(try !TestProcesses.exists("head -c \(Self.bytes)"))
    }

    @Test func deadlineAtAnyMomentNeitherCrashesNorLeaks() async throws {
        defer { TestProcesses.kill("head -c \(Self.bytes)") }
        let before = Self.openDescriptors()
        for round in 0..<Self.rounds {
            _ = await Self.run(timeout: .microseconds((round * 37) % 6000))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.openDescriptors() - before < 30)
        #expect(try !TestProcesses.exists("head -c \(Self.bytes)"))
    }

    @Test func aFinishedRunKeepsItsOutput() async {
        let data = await ProcessRunner.run("/bin/echo", ["hello"], timeout: .seconds(5))
        #expect(data == Data("hello\n".utf8))
    }

    @Test func noChildSurvivesADeadlineAtAnyMoment() async throws {
        let marker = "sleep 3.07"
        defer { TestProcesses.kill(marker) }
        for round in 0..<Self.rounds {
            _ = await ProcessRunner.run(
                "/bin/sh", ["-c", "\(marker) & \(marker) & wait"], timeout: .milliseconds(round % 10))
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(try !TestProcesses.exists(marker), "a child outlived its deadline")
    }

    // A job must be deallocated once it has finished, however it finished.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func waitUntilSet() async throws -> Bool {
            for _ in 0..<40 where !isSet { try await Task.sleep(for: .milliseconds(50)) }
            return isSet
        }
    }

    @Test func aJobIsReleasedAfterSuccess() async throws {
        let flag = Flag()
        _ = await ProcessRunner.run("/bin/echo", ["x"], timeout: .seconds(5), released: { flag.set() })
        #expect(try await flag.waitUntilSet())
    }

    @Test func aJobIsReleasedAfterLaunchFailure() async throws {
        let flag = Flag()
        #expect(await ProcessRunner.run("/nonexistent/tool", [], timeout: .seconds(5), released: { flag.set() }) == nil)
        #expect(try await flag.waitUntilSet())
    }

    @Test func aJobIsReleasedAfterTimeout() async throws {
        let marker = "sleep 5.11"
        defer { TestProcesses.kill(marker) }
        let flag = Flag()
        _ = await ProcessRunner.run(
            "/bin/sh", ["-c", marker], timeout: .milliseconds(100), released: { flag.set() })
        #expect(try await flag.waitUntilSet())
    }

    @Test func aJobIsReleasedAfterCancellationMidRun() async throws {
        let marker = "sleep 5.12"
        defer { TestProcesses.kill(marker) }
        let flag = Flag()
        let task = Task { await ProcessRunner.run(
            "/bin/sh", ["-c", marker], timeout: .seconds(20), released: { flag.set() }) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        _ = await task.value
        #expect(try await flag.waitUntilSet())
    }

    @Test func aJobIsReleasedAfterCancellationBeforeStart() async throws {
        let flag = Flag()
        let task = Task {
            try? await Task.sleep(for: .seconds(5))   // returns at once when cancelled
            return await ProcessRunner.run("/bin/sleep", ["5.13"], timeout: .seconds(20), released: { flag.set() })
        }
        task.cancel()
        #expect(await task.value == nil)
        #expect(try await flag.waitUntilSet())
        TestProcesses.kill("sleep 5.13")
    }
}
