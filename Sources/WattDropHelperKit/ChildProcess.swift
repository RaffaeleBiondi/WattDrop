import Darwin
import Foundation

/// A program this process started, whose output is read as it comes.
///
/// It cannot outlive the helper. A helper that ends in good order stops it. One
/// that is killed closes the only reading end of the pipe, so the child's next
/// write ends it; and the child stays in the helper's process group, which
/// launchd clears away with the helper. That is why this is not `Process`,
/// which decides both signals and group by itself.
///
/// Everything but `init` has to be called on the queue given to it.
final class ChildProcess {
    struct CannotStart: Error { let code: Int32 }

    /// How long a polite request to end may take before it is no longer one.
    private static let patience: TimeInterval = 1

    let pid: pid_t
    private let source: DispatchSourceRead
    private var isRunning = true

    /// - Parameters:
    ///   - onOutput: called on `queue` with each piece of standard output.
    ///   - onEnd: called on `queue` if the child ends by itself, not after `stop`.
    init(
        _ path: String, _ arguments: [String], queue: DispatchQueue,
        onOutput: @escaping (Data) -> Void, onEnd: @escaping () -> Void
    ) throws {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw CannotStart(code: errno) }
        let (reading, writing) = (ends[0], ends[1])
        // Another program started meanwhile must not hold the pipe open.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(reading, F_SETFL, O_NONBLOCK)

        do {
            pid = try Self.spawn(path, arguments, output: writing)
        } catch {
            close(reading)
            close(writing)
            throw error
        }
        close(writing)

        source = DispatchSource.makeReadSource(fileDescriptor: reading, queue: queue)
        source.setCancelHandler { close(reading) }
        source.setEventHandler { [weak self] in
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let count = read(reading, &bytes, bytes.count)
            if count > 0 {
                onOutput(Data(bytes[..<count]))
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                guard let self, self.isRunning else { return }
                self.stop()
                onEnd()
            }
        }
        source.resume()
    }

    deinit { stop() }

    /// Returns once the child is gone.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        source.cancel()
        kill(pid, SIGTERM)
        let deadline = DispatchTime.now() + Self.patience
        while DispatchTime.now() < deadline {
            if hasEnded(WNOHANG) { return }
            usleep(5_000)
        }
        kill(pid, SIGKILL)
        _ = hasEnded(0)
    }

    /// Collects the child, so that its pid cannot be anyone else's before this.
    private func hasEnded(_ options: Int32) -> Bool {
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, options) } while result == -1 && errno == EINTR
        return result != 0
    }

    private static func spawn(_ path: String, _ arguments: [String], output: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        // Whatever signals the helper ignores or blocks, the child must not:
        // one that ignored SIGPIPE could go on without anyone to read it.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        var environment: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), nil]
        defer { (argv + environment).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, path, &actions, &attributes, &argv, &environment)
        guard code == 0 else { throw CannotStart(code: code) }
        return pid
    }
}
