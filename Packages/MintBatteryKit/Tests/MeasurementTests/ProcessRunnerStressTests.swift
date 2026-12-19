import Foundation
import Testing
@testable import Measurement

/// Cancels or times out a finite child at many moments, including before launch.
/// Round 1's runner crashed with an Objective-C exception on this pattern.
@Suite(.serialized) struct ProcessRunnerStressTests {
    private static let rounds = 100

    private static func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    // Each child writes 3 MB and exits, so a leak ends by itself.
    private static func run(timeout: Duration) async -> Data? {
        await ProcessRunner.run("/usr/bin/head", ["-c", "3000000", "/dev/zero"], timeout: timeout)
    }

    @Test func cancellationAtAnyMomentNeitherCrashesNorLeaks() async throws {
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
    }

    @Test func deadlineAtAnyMomentNeitherCrashesNorLeaks() async throws {
        let before = Self.openDescriptors()
        for round in 0..<Self.rounds {
            _ = await Self.run(timeout: .microseconds((round * 37) % 6000))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.openDescriptors() - before < 30)
    }

    @Test func aFinishedRunKeepsItsOutput() async {
        let data = await ProcessRunner.run("/bin/echo", ["hello"], timeout: .seconds(5))
        #expect(data == Data("hello\n".utf8))
    }
}
