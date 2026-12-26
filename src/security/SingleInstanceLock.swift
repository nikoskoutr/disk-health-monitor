// ============================================================================
// File: SingleInstanceLock.swift
// Module: Layer 2 (Infrastructure & Security)
// Purpose: Single-instance menu bar coordinator utilizing non-blocking POSIX flock
//          with O_NOFOLLOW symlink attack protection and process PID recording.
// Concurrency: Thread-safe via NSLock (stateLock).
// ============================================================================

import Foundation
import Darwin

// MARK: - Single-Instance Menu Bar Lock (POSIX flock)

/// Enforces exclusive single-instance menu bar execution while allowing concurrent CLI operations.
final class SingleInstanceLock: @unchecked Sendable {
    static let shared = SingleInstanceLock()
    private var lockFd: Int32 = -1
    private let stateLock = NSLock()

    var lockFilePath: String {
        "\(ConfigManager.shared.configDir)/menubar.lock"
    }

    deinit {
        release()
    }

    @discardableResult
    func tryAcquire(customPath: String? = nil) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }

        if lockFd >= 0 {
            return true
        }

        let path = customPath ?? lockFilePath
        let parentDir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir)

        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            return false
        }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, (st.st_uid == getuid() || st.st_uid == 0) else {
            close(fd)
            return false
        }
        _ = fchmod(fd, 0o600)

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }

        _ = ftruncate(fd, 0)
        _ = lseek(fd, 0, SEEK_SET)
        let pidStr = "\(getpid())\n"
        _ = pidStr.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        _ = fsync(fd)

        lockFd = fd
        return true
    }

    /// Probes whether another process currently holds the exclusive menu bar lock without acquiring it permanently.
    static func isHeldByAnotherProcess(customPath: String? = nil) -> Bool {
        let path = customPath ?? shared.lockFilePath
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            return errno == EWOULDBLOCK || errno == EAGAIN
        }
        _ = flock(fd, LOCK_UN)
        return false
    }

    func release() {
        stateLock.lock()
        defer { stateLock.unlock() }

        if lockFd >= 0 {
            _ = ftruncate(lockFd, 0)
            _ = flock(lockFd, LOCK_UN)
            close(lockFd)
            lockFd = -1
        }
    }
}
