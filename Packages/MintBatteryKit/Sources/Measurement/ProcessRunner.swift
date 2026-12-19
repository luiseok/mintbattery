import Darwin
import Foundation

/// Runs an executable and returns its stdout, or nil on launch failure, non-zero
/// exit, timeout or cancellation. The caller gets its answer at the deadline even
/// if the child or a descendant still holds the pipe, and the child is killed first.
///
/// All state lives on one private serial queue, so launch, reads, exit, the deadline
/// and cancellation never overlap. The child runs in its own process group so one
/// `killpg` reaches everything it started, without racing against its forks. The
/// pipe's read end is a raw descriptor owned by a dispatch read source and closed
/// only in that source's cancel handler.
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
        private let executable: String
        private let arguments: [String]
        private let released: (@Sendable () -> Void)?
        private var continuation: CheckedContinuation<Data?, Never>?
        private var finished = false
        private var pid: pid_t = 0
        private var reaped = false              // once true the pid may be reused: never signal it
        private var readSource: DispatchSourceRead?
        private var exitSource: DispatchSourceProcess?
        private var deadline: DispatchWorkItem?
        private var output = Data()
        private var reachedEOF = false
        private var succeeded: Bool?            // nil until the child has exited

        init(executable: String, arguments: [String], released: (@Sendable () -> Void)?) {
            self.executable = executable
            self.arguments = arguments
            self.released = released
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

        /// Starts the child in its own process group with stdout on a pipe whose
        /// read end this job owns.
        private func launch() -> Bool {
            var fds: [Int32] = [0, 0]
            guard pipe(&fds) == 0 else { return false }
            let (readFD, writeFD) = (fds[0], fds[1])
            defer { close(writeFD) }   // the child has its own copy; the read must see EOF
            _ = fcntl(readFD, F_SETFL, O_NONBLOCK)
            guard spawn(stdout: writeFD) else { close(readFD); return false }

            let read = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
            read.setEventHandler { [self] in readAvailable(readFD) }
            read.setCancelHandler { close(readFD) }
            readSource = read
            read.resume()

            let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            exit.setEventHandler { [self] in reap() }
            exitSource = exit
            exit.resume()
            return true
        }

        private func spawn(stdout writeFD: Int32) -> Bool {
            var attributes: posix_spawnattr_t?
            var actions: posix_spawn_file_actions_t?
            posix_spawnattr_init(&attributes)
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&actions) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
            posix_spawnattr_setpgroup(&attributes, 0)
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, writeFD, 1)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

            let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
            let envp: [UnsafeMutablePointer<CChar>?] =
                ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
            return posix_spawn(&pid, executable, &actions, &attributes, argv, envp) == 0
        }

        private func readAvailable(_ fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(count))
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                reachedEOF = true
                readSource?.cancel()   // closes the descriptor
                completeIfDone()
            }
        }

        /// Collects the exit status. Runs on every exit, including after a kill, where it
        /// waits until the last sweep in `killTree` is done.
        private func reap() {
            exitSource?.cancel()
            exitSource = nil
            if finished {
                queue.asyncAfter(deadline: .now() + .milliseconds(15)) { [self] in collectStatus() }
            } else {
                collectStatus()
            }
        }

        private func collectStatus() {
            var status: Int32 = 0
            guard waitpid(pid, &status, 0) == pid else { return }
            reaped = true
            succeeded = (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0   // exited with status 0
            completeIfDone()
        }

        private func completeIfDone() {
            if reachedEOF, let succeeded { finish(succeeded ? output : nil) }
        }

        /// The first call decides the outcome; later calls do nothing. The child is
        /// killed before the caller is resumed, so a caller that quits on the result
        /// leaves nothing running. Dropping every reference breaks the cycles that
        /// would otherwise keep this job alive.
        private func finish(_ result: Data?) {
            guard !finished else { return }
            finished = true
            if pid != 0 && !reaped { killTree() }
            deadline?.cancel()
            deadline = nil
            readSource?.cancel()   // closes the descriptor, then releases its handlers
            readSource = nil
            let continuation = continuation
            self.continuation = nil
            continuation?.resume(returning: result)
        }

        /// SIGKILLs the child's direct children first (system_profiler's helper runs in
        /// its own process group), then the whole group, which includes the child. Nothing
        /// here is worth a graceful stop, and an immediate kill leaves nothing pending if
        /// the app exits right afterwards.
        private func killTree() {
            // Stopped first so it stops forking while its children are collected.
            kill(pid, SIGSTOP)
            waitUntilStopped()
            for child in Self.children(of: pid) where Self.parent(of: child) == pid {
                kill(child, SIGKILL)
            }
            killpg(pid, SIGKILL)
            kill(pid, SIGKILL)   // in case it left the group
            // A fork that was already in the kernel joins the group late, so sweep once
            // more. The group id stays ours until `reap` runs, and that runs on this queue,
            // so the check below is enough to rule out pid reuse. `reap` is held back long enough for both sweeps.
            for delay in [2, 8] {
                queue.asyncAfter(deadline: .now() + .milliseconds(delay)) { [self] in
                    if !reaped { killpg(pid, SIGKILL) }
                }
            }
            // The exit source reaps the child, so no zombie remains.
        }

        /// The stop signal is delivered asynchronously; normally well under a millisecond, longer on a busy machine.
        private func waitUntilStopped() {
            for _ in 0..<500 {
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                      info.pbi_status != UInt32(SSTOP) else { return }
                usleep(100)
            }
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
