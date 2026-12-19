import Darwin
import Foundation

/// Runs an executable and returns its stdout, or nil on launch failure, non-zero
/// exit, timeout or cancellation. The caller gets its answer at the deadline even
/// if the child or a descendant still holds the pipe, and the child is killed at once.
///
/// All state lives on one private serial queue, so launch, reads, exit, the deadline
/// and cancellation never overlap. The pipe's read end is a raw descriptor owned by a
/// dispatch read source and closed only in that source's cancel handler.
enum ProcessRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: Duration) async -> Data? {
        let job = Job(executable: executable, arguments: arguments)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { job.start($0, timeout: timeout) }
        } onCancel: {
            job.cancel()
        }
    }

    private final class Job: @unchecked Sendable {
        private let queue = DispatchQueue(label: "ProcessRunner", qos: .utility)
        private let process = Process()
        private var continuation: CheckedContinuation<Data?, Never>?
        private var finished = false
        private var source: DispatchSourceRead?
        private var deadline: DispatchWorkItem?
        private var output = Data()
        private var exited = false
        private var reachedEOF = false
        private var succeeded = false

        init(executable: String, arguments: [String]) {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
        }

        func start(_ continuation: CheckedContinuation<Data?, Never>, timeout: Duration) {
            queue.async { [self] in
                // A cancel that arrived first has already marked the job finished.
                guard !finished else { continuation.resume(returning: nil); return }
                self.continuation = continuation
                guard launch() else { finish(nil); return }
                let item = DispatchWorkItem { [self] in finish(nil) }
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
            process.terminationHandler = { [self] process in
                queue.async { [self] in
                    exited = true
                    succeeded = process.terminationReason == .exit && process.terminationStatus == 0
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
            if exited && reachedEOF { finish(succeeded ? output : nil) }
        }

        /// The first call decides the outcome; later calls do nothing.
        private func finish(_ result: Data?) {
            guard !finished else { return }
            finished = true
            deadline?.cancel()
            continuation?.resume(returning: result)
            continuation = nil
            if process.isRunning { terminateTree() }   // Foundation reaps the child afterwards
            source?.cancel()
            source = nil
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
