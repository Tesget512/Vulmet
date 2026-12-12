import Darwin
import Foundation

/// Spawns a child process into its own POSIX process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`)
/// so cancellation can cleanly terminate the entire process tree via `kill(-pgid, SIGTERM/SIGKILL)`
/// without leaving orphan `wine`, `winetricks`, or `curl` descendants behind.
public final class ProcessGroupHandle: @unchecked Sendable {
    public let pid: pid_t
    private let lock = NSLock()
    private var exited = false
    private var cachedExitCode: Int32 = -1
    private let signalSender: @Sendable (pid_t, Int32) -> Int32

    public init(pid: pid_t) {
        self.pid = pid
        self.signalSender = { target, sig in Darwin.kill(target, sig) }
    }

    internal init(pid: pid_t, signalSender: @escaping @Sendable (pid_t, Int32) -> Int32) {
        self.pid = pid
        self.signalSender = signalSender
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        if exited { return false }
        return Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    public func markExited(status: Int32) {
        lock.lock()
        exited = true
        cachedExitCode = status
        lock.unlock()
    }

    public var exitCode: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return cachedExitCode
    }

    /// Terminates the entire process group (`-pid`) with `SIGTERM`, escalating to `SIGKILL`
    /// after `graceSeconds` if any member of the process group is still alive.
    public func terminateProcessGroup(graceSeconds: TimeInterval = 0.35) {
        guard pid > 0 else { return }
        lock.lock()
        let alreadyExited = exited
        lock.unlock()
        guard !alreadyExited else { return }

        // Signal the process group (-pid) rather than an unverified single PID so reaping
        // and PID reuse cannot signal an unrelated process.
        _ = signalSender(-pid, SIGTERM)

        let pgid = pid
        let grace = max(0.05, graceSeconds)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grace) {
            self.lock.lock()
            let hasExited = self.exited
            self.lock.unlock()
            guard !hasExited else { return }

            // Check if any process remains in the process group.
            if self.signalSender(-pgid, 0) == 0 || errno == EPERM {
                _ = self.signalSender(-pgid, SIGKILL)
            }
        }
    }

    /// Synchronous variant useful for cleanup or tests.
    public func terminateProcessGroupSync(graceSeconds: TimeInterval = 0.25) {
        guard pid > 0 else { return }
        lock.lock()
        let alreadyExited = exited
        lock.unlock()
        guard !alreadyExited else { return }

        _ = signalSender(-pid, SIGTERM)
        let deadline = Date().addingTimeInterval(max(0.05, graceSeconds))
        while Date() < deadline {
            lock.lock()
            let hasExited = exited
            lock.unlock()
            if hasExited { return }
            if signalSender(-pid, 0) != 0 && errno == ESRCH {
                return
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        lock.lock()
        let hasExitedAtDeadline = exited
        lock.unlock()
        guard !hasExitedAtDeadline else { return }
        if signalSender(-pid, 0) == 0 || errno == EPERM {
            _ = signalSender(-pid, SIGKILL)
        }
    }
}

public struct SpawnedProcessGroup: Sendable {
    public let handle: ProcessGroupHandle
    public let stdoutHandle: FileHandle
    public let stderrHandle: FileHandle
}

public enum ProcessGroupLauncher {
    public static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String? = nil
    ) throws -> SpawnedProcessGroup {
        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&outFDs) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard Darwin.pipe(&errFDs) == 0 else {
            Darwin.close(outFDs[0])
            Darwin.close(outFDs[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let devNull = Darwin.open("/dev/null", O_RDONLY)
        guard devNull >= 0 else {
            Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
            Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // Ensure read ends are not inherited by child processes.
        _ = Darwin.fcntl(outFDs[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(errFDs[0], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, devNull, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, outFDs[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, errFDs[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, devNull)
        posix_spawn_file_actions_addclose(&fileActions, outFDs[0])
        posix_spawn_file_actions_addclose(&fileActions, outFDs[1])
        posix_spawn_file_actions_addclose(&fileActions, errFDs[0])
        posix_spawn_file_actions_addclose(&fileActions, errFDs[1])

        if let currentDirectory, !currentDirectory.isEmpty {
            currentDirectory.withCString { cdir in
                _ = posix_spawn_file_actions_addchdir_np(&fileActions, cdir)
            }
        }

        var spawnAttr: posix_spawnattr_t?
        posix_spawnattr_init(&spawnAttr)
        defer { posix_spawnattr_destroy(&spawnAttr) }

        // Put child in its own process group (pgroup = 0 => pgid == child pid).
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&spawnAttr, flags)
        posix_spawnattr_setpgroup(&spawnAttr, 0)

        let argvStrings = [executable] + arguments
        let cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        let cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        var childPID: pid_t = 0
        let rc = executable.withCString { cExec in
            posix_spawn(&childPID, cExec, &fileActions, &spawnAttr, cArgv, cEnvp)
        }

        // Close parent copies of write ends and /dev/null.
        Darwin.close(devNull)
        Darwin.close(outFDs[1])
        Darwin.close(errFDs[1])

        if rc != 0 {
            Darwin.close(outFDs[0])
            Darwin.close(errFDs[0])
            throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO)
        }

        return SpawnedProcessGroup(
            handle: ProcessGroupHandle(pid: childPID),
            stdoutHandle: FileHandle(fileDescriptor: outFDs[0], closeOnDealloc: true),
            stderrHandle: FileHandle(fileDescriptor: errFDs[0], closeOnDealloc: true)
        )
    }

    /// Waits for `pid` to exit and returns a normalized POSIX exit code.
    public static func waitForExit(pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while true {
            let waited = Darwin.waitpid(pid, &status, 0)
            if waited == -1 {
                if errno == EINTR { continue }
                return -1
            }
            break
        }
        let low7 = status & 0x7F
        if low7 == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + low7
    }
}
