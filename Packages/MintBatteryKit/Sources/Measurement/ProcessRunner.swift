import Foundation

/// Runs an executable and returns its stdout, or nil on launch failure, non-zero
/// exit, timeout or cancellation. The blocking work runs on a dispatch thread, not
/// on the cooperative pool, and the child is always reaped before returning.
enum ProcessRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: Duration) async -> Data? {
        let job = Job(executable: executable, arguments: arguments, timeout: timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: job.run()) }
            }
        } onCancel: {
            job.stop()
        }
    }

    private final class Job: @unchecked Sendable {
        private let process = Process()
        private let outPipe = Pipe()
        private let timeout: Duration
        private let lock = NSLock()
        private var stopRequested = false
        private var launched = false
        private var timedOut = false

        init(executable: String, arguments: [String], timeout: Duration) {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            self.timeout = timeout
        }

        func run() -> Data? {
            lock.lock()
            if stopRequested { lock.unlock(); return nil }
            do { try process.run() } catch {
                lock.unlock()
                try? outPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                return nil
            }
            launched = true
            lock.unlock()
            // The parent's copy of the write end must close or the read never sees EOF.
            try? outPipe.fileHandleForWriting.close()

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            timer.schedule(deadline: .now() + seconds)
            timer.setEventHandler { [self] in
                lock.lock(); timedOut = true; lock.unlock()
                stop()
            }
            timer.resume()

            // Drain while the child runs so a full pipe cannot block it.
            let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            timer.cancel()
            try? outPipe.fileHandleForReading.close()

            lock.lock(); defer { lock.unlock() }
            guard !timedOut, !stopRequested, process.terminationReason == .exit,
                  process.terminationStatus == 0 else { return nil }
            return data
        }

        /// Terminates the child, and kills it if it ignores that.
        func stop() {
            lock.lock()
            stopRequested = true
            let running = launched && process.isRunning
            let pid = process.processIdentifier
            lock.unlock()
            guard running else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(500)) { [self] in
                lock.lock(); defer { lock.unlock() }
                // `isRunning` turns false only after the child is reaped, so the pid is still ours.
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}
