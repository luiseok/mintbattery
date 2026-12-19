import Darwin
import Foundation

/// Runs an executable and returns its stdout, or nil on launch failure, non-zero
/// exit, timeout or cancellation. The caller gets its answer at the deadline even
/// if the child or a descendant still holds the pipe, and the child is killed first.
///
/// All state lives on one private serial queue, so launch, reads, exit, the deadline
/// and cancellation never overlap. The pipe's read end is a raw descriptor owned by a
/// dispatch read source and closed only in that source's cancel handler.
enum ProcessRunner {
    /// `released` is a test hook, called when the job is deallocated.
    static func run(
        _ executable: String, _ arguments: [String], timeout: Duration,
        released: (@Sendable () -> Void)? = nil
    ) async -> Data? {
        let job = Job(executable: executable, arguments: arguments, released: released)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { job.start($0, timeout: timeout) }
        } onCancel: {
            job.cancel()
        }
    }

    private final class Job: @unchecked Sendable {
        private let queue = DispatchQueue(label: "ProcessRunner", qos: .utility)
        private let process = Process()
        private let released: (@Sendable () -> Void)?
        private var continuation: CheckedContinuation<Data?, Never>?
        private var finished = false
        private var source: DispatchSourceRead?
        private var deadline: DispatchWorkItem?
        private var output = Data()
        private var exited = false
        private var reachedEOF = false

        init(executable: String, arguments: [String], released: (@Sendable () -> Void)?) {
            self.released = released
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
        }

        deinit { released?() }

        func start(_ continuation: CheckedContinuation<Data?, Never>, timeout: Duration) {
            queue.async { [self] in
                // A cancel that arrived first has already marked the job finished.
                guard !finished else { continuation.resume(returning: nil); return }
                self.continuation = continuation
                guard launch() else { finish(nil); return }
                // Weak: the queue keeps a cancelled item until its time, and must not keep the job.
                let item = DispatchWorkItem { [weak self] in self?.finish(nil) }
                deadline = item
                let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                queue.asyncAfter(deadline: .now() + seconds, execute: item)
            }
        }

        func cancel() { queue.async { [self] in finish(nil) } }

        /// Starts the child with stdout on a pipe whose read end this job owns.
        private func launch() -> Bool {
            var fds: [Int32] = [0, 0]
            guard pipe(&fds) == 0 else { return false }
            let (readFD, writeFD) = (fds[0], fds[1])
            _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
            _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
            _ = fcntl(readFD, F_SETFL, O_NONBLOCK)

            process.standardOutput = FileHandle(fileDescriptor: writeFD, closeOnDealloc: false)
            // Weak: the job owns the process, and the handler may never run.
            process.terminationHandler = { [weak self] _ in
                guard let self else { return }
                queue.async { [self] in
                    exited = true
                    completeIfDone()
                }
            }
            let launched: Bool
            do { try process.run(); launched = true } catch { launched = false }
            // The parent's copy of the write end must close or the read never sees EOF.
            close(writeFD)
            guard launched else { close(readFD); return false }

            let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
            source.setEventHandler { [self] in readAvailable(readFD) }
            source.setCancelHandler { close(readFD) }
            self.source = source
            source.resume()
            return true
        }

        private func readAvailable(_ fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(count))
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                reachedEOF = true
                source?.cancel()   // closes the descriptor
                completeIfDone()
            }
        }

        private func completeIfDone() {
            guard exited && reachedEOF else { return }
            let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
            finish(succeeded ? output : nil)
        }

        /// The first call decides the outcome; later calls do nothing. The child is killed
        /// before the caller is resumed, so a caller that quits on the result leaves nothing running.
        private func finish(_ result: Data?) {
            guard !finished else { return }
            finished = true
            if process.isRunning { killTree() }   // Foundation reaps the child afterwards
            deadline?.cancel()
            source?.cancel()   // closes the descriptor and releases the handlers, which hold this job
            continuation?.resume(returning: result)
            continuation = nil
        }

        /// SIGKILLs the child's direct children (system_profiler's helper has its own
        /// process group) and then the child. Each pid is signalled only while its parent
        /// is the expected one, in case it has been reused.
        private func killTree() {
            let child = process.processIdentifier
            guard Self.parent(of: child) == getpid() else { return }
            kill(child, SIGSTOP)   // narrows the window in which it can fork unseen
            for grandchild in Self.children(of: child) where Self.parent(of: grandchild) == child {
                kill(grandchild, SIGKILL)
            }
            kill(child, SIGKILL)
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
