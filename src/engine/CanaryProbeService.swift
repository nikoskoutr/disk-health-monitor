// ============================================================================
// File: CanaryProbeService.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Non-destructive active I/O verification executing sector-aligned (512B)
//          in-place pwrite, fsync, and pread probes with F_NOCACHE.
// Concurrency: Thread-safe via NSLock; memoizes results in a 300s cache per mount.
// ============================================================================

import Foundation
import Darwin

// MARK: - Canary Models

/// Outcome of an active write/read canary probe on a storage volume.
struct CanaryProbeResult: Sendable, Equatable {
    /// True if the write-fsync-readback cycle completed successfully.
    let ok: Bool

    /// End-to-end I/O latency in milliseconds.
    let latencyMs: Double

    /// Descriptive error string if probe failed, or empty string on success.
    let error: String
}

// MARK: - Canary Probe Service

/// Service managing non-destructive active media health verification.
final class CanaryProbeService: @unchecked Sendable {
    /// Shared singleton instance.
    static let shared = CanaryProbeService()

    private let lock = NSLock()
    private let lifetime: TimeInterval = 300
    private var cacheByMount: [String: (timestamp: TimeInterval, result: CanaryProbeResult)] = [:]
    private var mountExecutionLocks: [String: NSLock] = [:]

    init() {}

    private func lockForMount(_ mount: String) -> NSLock {
        lock.lock()
        defer { lock.unlock() }
        if let existing = mountExecutionLocks[mount] {
            return existing
        }
        let newLock = NSLock()
        mountExecutionLocks[mount] = newLock
        return newLock
    }

    /// Only active probes have a deadline. Deferred or disabled mounts must not trigger a retry loop.
    func nextDeadline(for disks: [DiskHealthSnapshot], now: TimeInterval) -> TimeInterval {
        lock.withLock {
            var due = TimeInterval.infinity
            for disk in disks where disk.canaryStatus == .ok || disk.canaryStatus == .fallbackReadDir {
                guard let entry = cacheByMount[disk.mountPoint] else { continue }
                due = min(due, entry.timestamp + lifetime - now)
            }
            return due
        }
    }

    /// Clears the 300-second per-mount canary result cache and prunes idle lock entries.
    func resetCache() {
        lock.lock()
        cacheByMount.removeAll()
        if mountExecutionLocks.count > 32 {
            // Only evict locks that are currently unheld to preserve per-mount serialization.
            for (mountKey, mountLock) in Array(mountExecutionLocks) where mountLock.try() {
                mountLock.unlock()
                mountExecutionLocks.removeValue(forKey: mountKey)
            }
        }
        lock.unlock()
    }

    /// Executes an active canary probe on target volume, using 300s cache unless forced.
    func runCanaryCheck(targetMount: String, force: Bool, nowTs: TimeInterval = Date().timeIntervalSince1970) -> CanaryProbeResult {
        let key = targetMount.isEmpty ? "/" : targetMount
        lock.lock()
        if !force, let entry = cacheByMount[key], entry.timestamp > 0 {
            let age = nowTs - entry.timestamp
            if age >= 0 && age < lifetime {
                let res = entry.result
                lock.unlock()
                return res
            }
        }
        lock.unlock()

        let mountLock = lockForMount(key)
        mountLock.lock()
        defer { mountLock.unlock() }

        // Re-check cache under mountLock in case another thread just completed the pass
        if !force {
            lock.lock()
            if let entry = cacheByMount[key], entry.timestamp > 0 {
                let age = nowTs - entry.timestamp
                if age >= 0 && age < lifetime {
                    let res = entry.result
                    lock.unlock()
                    return res
                }
            }
            lock.unlock()
        }

        var result = performSingleCanaryPass(targetMount: key)
        if !result.ok || result.latencyMs > 300.0 {
            usleep(50_000) // 50ms settle before retry pass to filter transient scheduler spikes
            let secondPass = performSingleCanaryPass(targetMount: key)
            // Always propagate a real failure on pass 2 or a healthier/lower-latency pass 2
            if !secondPass.ok || !result.ok || secondPass.latencyMs < result.latencyMs {
                result = secondPass
            }
        }

        lock.lock()
        cacheByMount[key] = (timestamp: nowTs, result: result)
        lock.unlock()

        return result
    }

    // MARK: - Internal I/O Execution

    /// Executes a single in-place 4096B page-aligned write/sync/readback pass.
    ///
    /// Invariants:
    /// 1. Sealed Root Redirection: If targetMount == "/", probes via `ConfigManager.shared.configDir`
    ///    on the Data volume to avoid EROFS on macOS sealed system snapshot volumes.
    /// 2. Page & Sector Alignment (UAT2-01 / CANARY-02): Uses a 4096-byte page-aligned buffer so
    ///    `fcntl(F_NOCACHE)` performs direct DMA without EINVAL on 4K-sector drivers.
    /// 3. Physical Media Flush: Attempts `fcntl(fd, F_FULLFSYNC)` to flush drive volatile cache to
    ///    non-volatile NAND, falling back to `fsync(fd)` on filesystems that do not support `F_FULLFSYNC`.
    /// 4. In-Place I/O: Uses `O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC` to mutate the same
    ///    hidden `.disk_health_canary_<uid>` file, eliminating APFS B-tree directory node churn.
    /// 5. Orphan Self-Healing (UAT2-04): If an orphaned canary file with 0400 permissions was left
    ///    behind from an interrupted pass, attempts `unlink()` and retries `open()`.
    /// 6. Read-Only Fallback: On write-restricted or read-only mounts (EROFS/EACCES), falls back
    ///    to active `opendir()` + `readdir()` directory traversal.
    private func performSingleCanaryPass(targetMount: String) -> CanaryProbeResult {
        let effectiveDir: String
        if targetMount == "/" {
            // Probe inside per-user Caches directory on the macOS Data volume (not configDir which may be relocated)
            let userCacheDir = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Caches/DiskHealthMonitor"
            if (try? FileManager.default.createDirectory(atPath: userCacheDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
               access(userCacheDir, W_OK) == 0 {
                effectiveDir = userCacheDir
            } else {
                effectiveDir = ConfigManager.shared.configDir
            }
        } else {
            effectiveDir = targetMount
        }

        let canaryPath = (effectiveDir as NSString).appendingPathComponent(".disk_health_canary_\(getuid())")
        let header = "DISK_HEALTH_CANARY_\(UUID().uuidString)\n"
        guard var data = header.data(using: .utf8) else {
            return CanaryProbeResult(ok: false, latencyMs: 0, error: "Encoding error")
        }
        let blockSize = 4096
        // Pad to 4096-byte page boundary so F_NOCACHE pwrite/pread succeeds on 4K sectors without driver EINVAL
        if data.count < blockSize {
            data.append(Data(repeating: 0x20, count: blockSize - data.count - 1))
            data.append(0x0A)
        } else if data.count > blockSize {
            data = data.prefix(blockSize)
        }

        let alignedWriteBuf = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 4096)
        let alignedReadBuf = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 4096)
        defer {
            alignedWriteBuf.deallocate()
            alignedReadBuf.deallocate()
        }
        data.copyBytes(to: alignedWriteBuf.assumingMemoryBound(to: UInt8.self), count: blockSize)
        memset(alignedReadBuf, 0, blockSize)

        let start = DispatchTime.now()
        var fd = open(canaryPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        var openErrno = (fd < 0) ? errno : 0
        if fd < 0 && (openErrno == EACCES || openErrno == EPERM) {
            // Self-heal if an orphaned canary file with 0400 permissions was left behind on a writable mount
            if unlink(canaryPath) == 0 {
                fd = open(canaryPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
                openErrno = (fd < 0) ? errno : 0
            }
        }
        if fd < 0 {
            if openErrno == EPERM || openErrno == EACCES || openErrno == EROFS {
                // Fallback to active read/directory probe on the mount directory itself
                let readStart = DispatchTime.now()
                guard let dir = opendir(targetMount) else {
                    let dirErr = String(cString: strerror(errno))
                    return CanaryProbeResult(ok: false, latencyMs: 0, error: "opendir failed: \(dirErr)")
                }
                var entryCount = 0
                var dirReadErr: Int32 = 0
                while true {
                    errno = 0
                    guard let entry = readdir(dir) else {
                        dirReadErr = errno
                        break
                    }
                    entryCount += 1
                    _ = entry.pointee.d_ino
                }
                closedir(dir)
                if dirReadErr != 0 {
                    let errStr = String(cString: strerror(dirReadErr))
                    return CanaryProbeResult(ok: false, latencyMs: 0, error: "readdir failed: \(errStr)")
                }
                if entryCount == 0 {
                    return CanaryProbeResult(ok: false, latencyMs: 0, error: "readdir returned 0 entries")
                }
                let elapsedNs = DispatchTime.now().uptimeNanoseconds - readStart.uptimeNanoseconds
                let elapsedMs = Double(elapsedNs) / 1_000_000.0
                return CanaryProbeResult(ok: true, latencyMs: elapsedMs, error: "FALLBACK_READDIR")
            }
            let errStr = String(cString: strerror(openErrno))
            return CanaryProbeResult(ok: false, latencyMs: 0, error: "open write failed: \(errStr)")
        }

        _ = fcntl(fd, F_NOCACHE, 1)

        var written: Int = -1
        while true {
            written = pwrite(fd, alignedWriteBuf, blockSize, 0)
            if written < 0 && errno == EINTR { continue }
            break
        }
        if written < 0 && errno == EINVAL {
            // Filesystem driver rejected F_NOCACHE; disable F_NOCACHE and retry pwrite
            _ = fcntl(fd, F_NOCACHE, 0)
            while true {
                written = pwrite(fd, alignedWriteBuf, blockSize, 0)
                if written < 0 && errno == EINTR { continue }
                break
            }
        }
        if written != blockSize {
            let errMsg = written < 0
                ? String(cString: strerror(errno))
                : "short write (\(written)/\(blockSize) bytes)"
            close(fd)
            unlink(canaryPath)
            return CanaryProbeResult(ok: false, latencyMs: 0, error: "write failed: \(errMsg)")
        }

        if fcntl(fd, F_FULLFSYNC) != 0 {
            if fsync(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                close(fd)
                unlink(canaryPath)
                return CanaryProbeResult(ok: false, latencyMs: 0, error: "fsync failed: \(errStr)")
            }
        }

        var bytesRead: Int = -1
        while true {
            bytesRead = pread(fd, alignedReadBuf, blockSize, 0)
            if bytesRead < 0 && errno == EINTR { continue }
            break
        }
        close(fd)

        guard bytesRead == blockSize, memcmp(alignedWriteBuf, alignedReadBuf, blockSize) == 0 else {
            unlink(canaryPath)
            return CanaryProbeResult(ok: false, latencyMs: 0, error: "readback verification mismatch")
        }

        if targetMount.hasPrefix("/Volumes/") {
            unlink(canaryPath)
        }

        let elapsedNs = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        let elapsedMs = Double(elapsedNs) / 1_000_000.0
        return CanaryProbeResult(ok: true, latencyMs: elapsedMs, error: "")
    }
}
