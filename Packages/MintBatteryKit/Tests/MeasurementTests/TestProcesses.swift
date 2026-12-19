import Foundation

/// Finds and kills processes by command-line text. Tests only use markers that
/// no other process has (a unique `sleep` duration or byte count).
enum TestProcesses {
    static func exists(_ marker: String) throws -> Bool { try run("/usr/bin/pgrep", marker) }

    /// SIGKILL: a child that ignores SIGTERM must not survive a failed test.
    static func kill(_ marker: String) { _ = try? run("/usr/bin/pkill", "-KILL", "-f", marker, pgrepStyle: false) }

    private static func run(_ tool: String, _ marker: String) throws -> Bool {
        try run(tool, "-f", marker, pgrepStyle: true)
    }

    private static func run(_ tool: String, _ args: String..., pgrepStyle: Bool) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
