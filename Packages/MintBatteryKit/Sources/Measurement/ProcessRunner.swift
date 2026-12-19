import Darwin
import Foundation

/// Runs an executable and returns its stdout, or nil on launch failure, non-zero
/// exit, timeout or cancellation. The caller gets its answer at the deadline even
/// if the child or a descendant still holds the pipe; cleanup then finishes in the
/// background. No thread blocks: output is read through a readability handler.
enum ProcessRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: Duration) async -> Data? {
        let job = Job(executable: executable, arguments: arguments)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                job.start(continuation, timeout: timeout)
            }
        } onCancel: {
            job.finish(nil)
        }
    }

    private final class Job: @unchecked Sendable {
        private enum State { case idle, running(CheckedContinuation<Data?, Never>), finished }

        private let process = Process()
        private let pipe = Pipe()
        private let lock = NSLock()
        private var state = State.idle
        private var deadline: DispatchWorkItem?
        private var output = Data()
        private var exited = false
        private var reachedEOF = false
        private var succeeded = false

        init(executable: String, arguments: [String]) {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
        }

        func start(_ continuation: CheckedContinuation<Data?, Never>, timeout: Duration) {
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            let item = DispatchWorkItem { [self] in finish(nil) }
            lock.lock()
            if case .finished = state { lock.unlock(); continuation.resume(returning: nil); return }  // cancelled early
            state = .running(continuation)
            deadline = item
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)

            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil }
                lock.lock()
                if chunk.isEmpty { reachedEOF = true } else { output.append(chunk) }
                lock.unlock()
                if chunk.isEmpty { completeIfDone() }
            }
            process.terminationHandler = { [self] process in
                lock.lock()
                exited = true
                succeeded = process.terminationReason == .exit && process.terminationStatus == 0
                lock.unlock()
                completeIfDone()
            }
            do { try process.run() } catch { finish(nil); return }
            // The parent's copy of the write end must close or the read never sees EOF.
            try? pipe.fileHandleForWriting.close()
            lock.lock()
            let cancelledMeanwhile: Bool
            if case .finished = state { cancelledMeanwhile = true } else { cancelledMeanwhile = false }
            lock.unlock()
            if cancelledMeanwhile { cleanUp() }   // `finish` ran before the child existed
        }

        private func completeIfDone() {
            lock.lock()
            let ready = exited && reachedEOF
            let result = succeeded ? output : nil
            lock.unlock()
            if ready { finish(result) }
        }

        /// The first caller decides the outcome, under the lock; later calls do nothing.
        func finish(_ result: Data?) {
            lock.lock()
            let previous = state
            state = .finished
            lock.unlock()
            guard case .running(let continuation) = previous else { return }
            deadline?.cancel()
            continuation.resume(returning: result)
            cleanUp()
        }

        private func cleanUp() {
            pipe.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { terminateTree() }   // Foundation reaps the child afterwards
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }

        /// SIGKILLs the child's direct children (system_profiler's helper has its own
        /// process group) and then the child. Nothing here is worth a graceful stop, and
        /// an immediate kill leaves nothing pending if the app exits right afterwards.
        private func terminateTree() {
            let parent = process.processIdentifier
            // Stopped first so it cannot fork while its children are collected. They are
            // collected before the parent dies, then only signalled while still its child.
            kill(parent, SIGSTOP)
            for child in Self.children(of: parent) where Self.parent(of: child) == parent {
                kill(child, SIGKILL)
            }
            kill(parent, SIGKILL)
        }

        private static func children(of pid: pid_t) -> [pid_t] {
            let capacity = 64
            var pids = [pid_t](repeating: 0, count: capacity)
            // Returns the number of pids (not bytes, despite the buffer size argument).
            let count = proc_listchildpids(pid, &pids, Int32(capacity * MemoryLayout<pid_t>.size))
            return count > 0 ? Array(pids.prefix(Int(count))) : []
        }

        private static func parent(of pid: pid_t) -> pid_t? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return pid_t(info.pbi_ppid)
        }
    }
}
