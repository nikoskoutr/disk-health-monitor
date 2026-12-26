// ============================================================================
// File: SubprocessRunner.swift
// Module: Layer 2 (Security & Process Management)
// Purpose: POSIX process group isolated subprocess executor (PROC-02).
//          Eliminates PID-recycling races and ensures complete grandchild process
//          termination via POSIX_SPAWN_SETPGROUP and kill(-pgid, SIGKILL).
// Concurrency: Thread-safe; stdout/stderr drained concurrently via background queues.
// ============================================================================

import Foundation
import Darwin

public struct SubprocessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public var isSuccess: Bool {
        return exitCode == 0 && !timedOut
    }

    public var combinedOutput: String {
        if stdout.isEmpty { return stderr }
        if stderr.isEmpty { return stdout }
        return stdout + "\n" + stderr
    }
}

public enum SubprocessRunner {
    /// Executes a binary with isolated process group semantics and a hard watchdog timeout.
    ///
    /// - Parameters:
    ///   - executable: Absolute path to the binary (e.g. "/usr/sbin/diskutil", "/usr/bin/tmutil").
    ///   - arguments: Command line arguments array.
    ///   - environment: Optional environment dictionary; defaults to clean scrubbed environment if nil.
    ///   - timeoutSeconds: Maximum execution duration before entire process group is killed.
    /// - Returns: SubprocessResult containing exit code, stdout, stderr, and timeout flag.
    public static func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) -> SubprocessResult {
        let safeTimeout: TimeInterval = timeoutSeconds.isFinite
            ? max(0.05, min(timeoutSeconds, 86_400.0))
            : 30.0

        var outPipe: [Int32] = [0, 0]
        var errPipe: [Int32] = [0, 0]

        guard pipe(&outPipe) == 0 else {
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to create stdout pipe: errno \(errno)", timedOut: false)
        }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to create stderr pipe: errno \(errno)", timedOut: false)
        }
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(errPipe[1], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        let faInitRc = posix_spawn_file_actions_init(&fileActions)
        guard faInitRc == 0 else {
            close(outPipe[0]); close(outPipe[1])
            close(errPipe[0]); close(errPipe[1])
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to init spawn file actions: errno \(faInitRc)", timedOut: false)
        }
        // Keep STDIN_FILENO validly open on /dev/null under POSIX_SPAWN_CLOEXEC_DEFAULT
        let faRcs = [
            posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_adddup2(&fileActions, outPipe[1], STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&fileActions, errPipe[1], STDERR_FILENO),
            posix_spawn_file_actions_addclose(&fileActions, outPipe[0]),
            posix_spawn_file_actions_addclose(&fileActions, outPipe[1]),
            posix_spawn_file_actions_addclose(&fileActions, errPipe[0]),
            posix_spawn_file_actions_addclose(&fileActions, errPipe[1])
        ]
        if let firstErr = faRcs.first(where: { $0 != 0 }) {
            posix_spawn_file_actions_destroy(&fileActions)
            close(outPipe[0]); close(outPipe[1])
            close(errPipe[0]); close(errPipe[1])
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to configure spawn file actions: errno \(firstErr)", timedOut: false)
        }

        var attr: posix_spawnattr_t?
        let attrInitRc = posix_spawnattr_init(&attr)
        guard attrInitRc == 0 else {
            posix_spawn_file_actions_destroy(&fileActions)
            close(outPipe[0]); close(outPipe[1])
            close(errPipe[0]); close(errPipe[1])
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to init spawn attributes: errno \(attrInitRc)", timedOut: false)
        }
        // Isolate child into its own process group (pgid == childPid) and close all inherited file descriptors
        let flagsRc = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let pgrpRc = posix_spawnattr_setpgroup(&attr, 0)
        guard flagsRc == 0 && pgrpRc == 0 else {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attr)
            close(outPipe[0]); close(outPipe[1])
            close(errPipe[0]); close(errPipe[1])
            return SubprocessResult(exitCode: -1, stdout: "", stderr: "Failed to configure spawn pgroup/flags: errno \(flagsRc != 0 ? flagsRc : pgrpRc)", timedOut: false)
        }

        let argvStrings = [executable] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = []
        cArgs.reserveCapacity(argvStrings.count + 1)
        for s in argvStrings {
            guard let dup = strdup(s) else {
                cArgs.forEach { if let p = $0 { free(p) } }
                posix_spawn_file_actions_destroy(&fileActions)
                posix_spawnattr_destroy(&attr)
                close(outPipe[0]); close(outPipe[1])
                close(errPipe[0]); close(errPipe[1])
                return SubprocessResult(exitCode: -1, stdout: "", stderr: "Out of memory duplicating argv", timedOut: false)
            }
            cArgs.append(dup)
        }
        cArgs.append(nil)

        let defaultCleanEnv = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8"
        ]
        let envStrings = (environment ?? defaultCleanEnv).map { "\($0.key)=\($0.value)" }
        var cEnv: [UnsafeMutablePointer<CChar>?] = []
        cEnv.reserveCapacity(envStrings.count + 1)
        for s in envStrings {
            guard let dup = strdup(s) else {
                cArgs.forEach { if let p = $0 { free(p) } }
                cEnv.forEach { if let p = $0 { free(p) } }
                posix_spawn_file_actions_destroy(&fileActions)
                posix_spawnattr_destroy(&attr)
                close(outPipe[0]); close(outPipe[1])
                close(errPipe[0]); close(errPipe[1])
                return SubprocessResult(exitCode: -1, stdout: "", stderr: "Out of memory duplicating envp", timedOut: false)
            }
            cEnv.append(dup)
        }
        cEnv.append(nil)

        defer {
            cArgs.forEach { if let p = $0 { free(p) } }
            cEnv.forEach { if let p = $0 { free(p) } }
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attr)
        }

        var pid: pid_t = 0
        let spawnErr = posix_spawn(&pid, executable, &fileActions, &attr, cArgs, cEnv)
        close(outPipe[1])
        close(errPipe[1])

        guard spawnErr == 0, pid > 0 else {
            close(outPipe[0])
            close(errPipe[0])
            return SubprocessResult(
                exitCode: -1,
                stdout: "",
                stderr: "posix_spawn failed for \(executable): errno \(spawnErr)",
                timedOut: false
            )
        }

        // Drain stdout/stderr concurrently BEFORE waitpid to prevent 64KB pipe buffer deadlock.
        let outBuffer = LockedPipeOutput()
        let errBuffer = LockedPipeOutput()
        let drainCutoff = LockedDrainCutoff()
        let drainGroup = DispatchGroup()

        let outFd = outPipe[0]
        let errFd = errPipe[0]

        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let (d, trunc) = Self.drainFd(outFd, cutoffProvider: { drainCutoff.get() })
            outBuffer.set(data: d, truncated: trunc)
            close(outFd)
            drainGroup.leave()
        }

        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let (d, trunc) = Self.drainFd(errFd, cutoffProvider: { drainCutoff.get() })
            errBuffer.set(data: d, truncated: trunc)
            close(errFd)
            drainGroup.leave()
        }

        let exitSemaphore = DispatchSemaphore(value: 0)
        let exitedFlag = LockedExitFlag()
        var timedOut = false

        // Monitor child exit without reaping it yet (keeps zombie so PID/PGID cannot be recycled)
        let procSource = DispatchSource.makeProcessSource(
            identifier: pid,
            eventMask: .exit,
            queue: DispatchQueue.global(qos: .utility)
        )
        procSource.setEventHandler {
            exitedFlag.markExited()
            exitSemaphore.signal()
        }
        procSource.resume()

        let waitResult = exitSemaphore.wait(timeout: .now() + safeTimeout)

        if waitResult == .timedOut && !exitedFlag.didExit() {
            timedOut = true
            kill(-pid, SIGTERM)
            _ = exitSemaphore.wait(timeout: .now() + 0.2)
            // Unconditionally SIGKILL entire process group BEFORE waitpid while zombie `pid` pins PGID `-pid`
            kill(-pid, SIGKILL)
        }
        procSource.cancel()

        // Reap group leader after all PGID signals have been sent
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}

        // If child actually exited cleanly right as timeout expired (before SIGTERM/SIGKILL took effect), honor clean exit
        if timedOut && (status & 0x7f) == 0 {
            timedOut = false
        }

        // Bound remaining pipe drain to 0.25s post-exit in case a detached grandchild held stdout/stderr open
        drainCutoff.set(ProcessInfo.processInfo.systemUptime + 0.25)
        drainGroup.wait()

        let exitCode: Int32
        if timedOut {
            exitCode = -9
        } else if (status & 0x7f) == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            let sig = status & 0x7f
            exitCode = 128 + sig
        }

        let (outData, outTruncated) = outBuffer.get()
        let (errData, errTruncated) = errBuffer.get()
        var outString = String(decoding: outData, as: UTF8.self)
        if outTruncated {
            outString += "\n... [output truncated at 1 MiB]"
        }
        var errString = String(decoding: errData, as: UTF8.self)
        if errTruncated {
            errString += "\n... [output truncated at 1 MiB]"
        }

        return SubprocessResult(
            exitCode: exitCode,
            stdout: outString,
            stderr: errString,
            timedOut: timedOut
        )
    }

    private final class LockedPipeOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var truncated = false
        func set(data: Data, truncated: Bool) {
            lock.lock(); self.data = data; self.truncated = truncated; lock.unlock()
        }
        func get() -> (Data, Bool) {
            lock.lock(); defer { lock.unlock() }; return (data, truncated)
        }
    }

    private final class LockedDrainCutoff: @unchecked Sendable {
        private let lock = NSLock()
        private var cutoff: TimeInterval? = nil
        func set(_ val: TimeInterval) {
            lock.lock(); cutoff = val; lock.unlock()
        }
        func get() -> TimeInterval? {
            lock.lock(); defer { lock.unlock() }; return cutoff
        }
    }

    private final class LockedExitFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var exited = false
        func markExited() {
            lock.lock(); exited = true; lock.unlock()
        }
        func didExit() -> Bool {
            lock.lock(); defer { lock.unlock() }; return exited
        }
    }

    public static let maxOutputBytes: Int = 1_048_576 // 1 MiB cap per stream

    private static func drainFd(
        _ fd: Int32,
        maxBytes: Int = maxOutputBytes,
        cutoffProvider: () -> TimeInterval?
    ) -> (data: Data, truncated: Bool) {
        let existingFlags = fcntl(fd, F_GETFL)
        if existingFlags >= 0 {
            _ = fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK)
        }

        var data = Data()
        var truncated = false
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            if let cutoff = cutoffProvider(), ProcessInfo.processInfo.systemUptime >= cutoff {
                break
            }
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                let remaining = maxBytes - data.count
                if remaining > 0 {
                    let toCopy = min(n, remaining)
                    data.append(buffer, count: toCopy)
                    if toCopy < n {
                        truncated = true
                    }
                } else {
                    truncated = true // Discard surplus bytes so child doesn't hang on pipe buffer
                }
                continue
            }
            if n == 0 {
                break // EOF
            }
            if errno == EINTR {
                continue
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                let pollMs: Int32
                if let cutoff = cutoffProvider() {
                    let remainingSec = cutoff - ProcessInfo.processInfo.systemUptime
                    if remainingSec <= 0 {
                        break
                    }
                    pollMs = max(1, min(Int32(remainingSec * 1000.0), 100))
                } else {
                    pollMs = 100
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let rc = poll(&pfd, 1, pollMs)
                if rc < 0 && errno != EINTR {
                    break
                }
                continue
            }
            break
        }
        return (data, truncated)
    }
}
