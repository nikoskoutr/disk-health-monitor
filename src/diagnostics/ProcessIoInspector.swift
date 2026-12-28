// ============================================================================
// File: ProcessIoInspector.swift
// Module: Layer 3 (Diagnostics & Process I/O Telemetry)
// Purpose: Ranks active Darwin processes by disk read/write byte deltas using
//          libproc (DiskSampleProcessIoMetrics) with zero external dependencies.
// Concurrency: Thread-safe via NSLock (leaf lock).
// ============================================================================

import Foundation
import Darwin

/// Ranked process disk I/O entry showing interval or lifetime bytes and throughput.
struct ProcessIoCulprit: Codable, Sendable, Equatable, Identifiable {
    var id: Int32 { pid }
    let pid: Int32
    let processName: String
    let deltaBytesRead: UInt64
    let deltaBytesWritten: UInt64
    let totalBytesRead: UInt64
    let totalBytesWritten: UInt64
    let readMBps: Double
    let writeMBps: Double

    var combinedDeltaBytes: UInt64 {
        deltaBytesRead &+ deltaBytesWritten
    }

    var combinedMBps: Double {
        readMBps + writeMBps
    }

    var formattedSummary: String {
        if combinedMBps >= 0.05 {
            return String(
                format: "%@ (PID %d): R %.2f MB/s, W %.2f MB/s (Total W: %@)",
                processName,
                pid,
                readMBps,
                writeMBps,
                formatBytes(totalBytesWritten)
            )
        }
        return String(
            format: "%@ (PID %d): Cumulative R %@, W %@",
            processName,
            pid,
            formatBytes(totalBytesRead),
            formatBytes(totalBytesWritten)
        )
    }
}

/// Samples and ranks top disk I/O processes via Darwin `<libproc.h>`.
final class ProcessIoInspector: @unchecked Sendable {
    static let shared = ProcessIoInspector()

    struct RawSample: Sendable, Equatable {
        let pid: Int32
        let processName: String
        let bytesRead: UInt64
        let bytesWritten: UInt64
    }

    private static let exemptThrottleProcessNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Finder", "backupd", "fsck_apfs",
        "DiskHealthMonitor", "diskutil", "syslogd", "opendirectoryd",
        "mds", "mds_stores", "fseventsd", "diskarbitrationd", "storagekitd", "tmutil"
    ]

    private let throttleLock = NSLock()
    private var throttledProcesses: [Int32: (name: String, startTimeSec: UInt64)] = [:]

    private static func currentStartTimeSec(for pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return nil }
        return info.pbi_start_tvsec
    }

    /// Captures a raw snapshot of all accessible processes with disk I/O via C11 bridge (up to 2048 PIDs).
    func captureRawSamples(maxCount: Int = 2048) -> [Int32: RawSample] {
        let cap = max(16, min(maxCount, 2048))
        var rawArray = [DiskProcessIoMetric](repeating: DiskProcessIoMetric(), count: cap)
        let count = DiskSampleProcessIoMetrics(&rawArray, Int32(cap))
        guard count > 0 else { return [:] }

        var dict: [Int32: RawSample] = [:]
        dict.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let item = rawArray[i]
            let name = cStringToSwift(item.processName)
            dict[item.pid] = RawSample(
                pid: item.pid,
                processName: name.isEmpty ? "pid-\(item.pid)" : name,
                bytesRead: item.diskBytesRead,
                bytesWritten: item.diskBytesWritten
            )
        }
        return dict
    }

    /// Pure deterministic calculator comparing two process I/O snapshots over `elapsedSeconds`.
    static func computeCulprits(
        previous: [Int32: RawSample],
        current: [Int32: RawSample],
        elapsedSeconds: TimeInterval,
        topN: Int = 5
    ) -> [ProcessIoCulprit] {
        let safeDt = max(0.05, elapsedSeconds)
        var results: [ProcessIoCulprit] = []
        results.reserveCapacity(current.count)

        for (pid, cur) in current {
            var dRead: UInt64 = 0
            var dWrite: UInt64 = 0
            if let prev = previous[pid], prev.processName == cur.processName {
                if cur.bytesRead >= prev.bytesRead {
                    dRead = cur.bytesRead - prev.bytesRead
                }
                if cur.bytesWritten >= prev.bytesWritten {
                    dWrite = cur.bytesWritten - prev.bytesWritten
                }
            }
            let rMBps = Double(dRead) / (1_000_000.0 * safeDt)
            let wMBps = Double(dWrite) / (1_000_000.0 * safeDt)
            results.append(ProcessIoCulprit(
                pid: pid,
                processName: cur.processName,
                deltaBytesRead: dRead,
                deltaBytesWritten: dWrite,
                totalBytesRead: cur.bytesRead,
                totalBytesWritten: cur.bytesWritten,
                readMBps: rMBps,
                writeMBps: wMBps
            ))
        }

        // Sort primarily by active interval delta I/O, falling back to cumulative lifetime I/O
        results.sort { a, b in
            if a.combinedDeltaBytes != b.combinedDeltaBytes {
                return a.combinedDeltaBytes > b.combinedDeltaBytes
            }
            let aTotal = a.totalBytesRead &+ a.totalBytesWritten
            let bTotal = b.totalBytesRead &+ b.totalBytesWritten
            if aTotal != bTotal {
                return aTotal > bTotal
            }
            return a.pid < b.pid
        }

        return Array(results.prefix(max(1, topN)))
    }

    /// Performs an on-demand two-point window sample (e.g. 350ms) to identify live I/O culprits immediately.
    /// Uses monotonic `systemUptime` so NTP clock steps never skew throughput rates.
    func sampleActiveCulpritsWindow(durationSec: TimeInterval = 0.35, topN: Int = 5) -> [ProcessIoCulprit] {
        let first = captureRawSamples()
        let start = ProcessInfo.processInfo.systemUptime
        let clampedSleep = max(0.05, min(durationSec, 2.0))
        Thread.sleep(forTimeInterval: clampedSleep)
        let second = captureRawSamples()
        let end = ProcessInfo.processInfo.systemUptime

        return Self.computeCulprits(
            previous: first,
            current: second,
            elapsedSeconds: max(0.05, end - start),
            topN: topN
        )
    }

    /// Pinpoints and throttles the highest eligible disk I/O process actively writing to `mountPath` (PROC-03).
    func throttleRunawayProcess(forMount mountPath: String) -> (throttled: Bool, culprit: ProcessIoCulprit?, message: String) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = PathSafety.canonicalMountKey(trimmed)
        let isExternalVolume = PathSafety.isExternalSafeVolumePath(trimmed)
        let isDataFirmlinkRoot = !isExternalVolume && (normalized == "/" || normalized == "/System/Volumes/Data")
        guard !trimmed.isEmpty, (isDataFirmlinkRoot || isExternalVolume) else {
            return (false, nil, "Throttling runaway processes on system volume '\(mountPath)' is prohibited for safety")
        }

        // Sample active I/O processes first so we only query FDs for high-throughput culprits (PROC-03)
        let culprits = sampleActiveCulpritsWindow(durationSec: 0.35, topN: 16).filter { $0.combinedDeltaBytes > 0 }
        guard !culprits.isEmpty else {
            return (false, nil, "No active disk I/O processes detected for '\(mountPath)'")
        }

        let selfPid = getpid()
        var firstSkippedReason: (culprit: ProcessIoCulprit, reason: String)? = nil

        for culprit in culprits {
            var cList = [DiskFileBlocker](repeating: DiskFileBlocker(), count: 32)
            let found = normalized.withCString { cPath in
                DiskListProcessOpenFilesOnMount(culprit.pid, cPath, &cList, 32)
            }
            guard found > 0 else { continue }
            let blockers = Array(cList.prefix(min(Int(found), cList.count)))

            guard culprit.pid > 100 && culprit.pid != selfPid else {
                if firstSkippedReason == nil {
                    firstSkippedReason = (culprit, "Process \(culprit.processName) (PID \(culprit.pid)) is a protected system or self process")
                }
                continue
            }
            if Self.exemptThrottleProcessNames.contains(culprit.processName) {
                if firstSkippedReason == nil {
                    firstSkippedReason = (culprit, "Process \(culprit.processName) is exempted from throttling")
                }
                continue
            }
            guard DiskIsSafeUserSpaceProcess(culprit.pid) else {
                if firstSkippedReason == nil {
                    firstSkippedReason = (culprit, "Throttling '\(culprit.processName)' (PID \(culprit.pid)) is prohibited (system UID or system binary)")
                }
                continue
            }

            if isDataFirmlinkRoot {
                let hasUserWritePath = blockers.contains { b in
                    let fPath = cStringToSwift(b.filePath)
                    return fPath.hasPrefix("/Users/") ||
                        fPath.hasPrefix("/System/Volumes/Data/Users/") ||
                        fPath.hasPrefix("/Volumes/") ||
                        fPath.hasPrefix("/private/var/folders/") ||
                        fPath.hasPrefix("/System/Volumes/Data/private/var/folders/")
                }
                guard hasUserWritePath else {
                    if firstSkippedReason == nil {
                        firstSkippedReason = (culprit, "Throttling '\(culprit.processName)' on '/' refused: no active user-space handles")
                    }
                    continue
                }
            }

            // Re-verify process identity and ownership right before throttling (PID-reuse guard)
            var isZombie = false
            let blockerStartSec = blockers.first?.startTimeSec ?? 0
            let capturedStartSec = blockerStartSec > 0 ? blockerStartSec : (Self.currentStartTimeSec(for: culprit.pid) ?? 0)
            guard DiskVerifyProcessForSignal(culprit.pid, culprit.processName, true, &isZombie) else {
                continue
            }

            var mode: Int32 = 0
            let res = DiskThrottleProcess(culprit.pid, true, &mode)
            if res == 0 {
                throttleLock.lock()
                throttledProcesses[culprit.pid] = (culprit.processName, capturedStartSec)
                throttleLock.unlock()
                let rateText = String(format: "R %.2f / W %.2f MB/s", culprit.readMBps, culprit.writeMBps)
                let modeText = (mode == 2)
                    ? "Darwin background I/O tier (PRIO_DARWIN_BG)"
                    : "lowest CPU priority (nice +20; kernel disk I/O throttling requires sudo)"
                return (true, culprit, "Throttled \(culprit.processName) (PID \(culprit.pid)) to \(modeText) [\(rateText)]")
            } else {
                return (false, culprit, "Failed to throttle \(culprit.processName) (PID \(culprit.pid)): errno \(-res)")
            }
        }

        if let skipped = firstSkippedReason {
            return (false, skipped.culprit, skipped.reason)
        }
        return (false, nil, "No high-throughput process found among open file handles on '\(mountPath)'")
    }

    /// Manually throttles a specific user-space process (used by UI / CLI) with PID-reuse & system guards.
    func throttleProcess(pid: Int32, processName: String) -> (ok: Bool, message: String) {
        guard pid > 100 && pid != getpid(),
              !Self.exemptThrottleProcessNames.contains(processName),
              DiskIsSafeUserSpaceProcess(pid) else {
            return (false, "Refused by safety guard: '\(processName)' (PID \(pid)) is protected or not owned by current user.")
        }
        var isZombie = false
        guard DiskVerifyProcessForSignal(pid, processName, true, &isZombie) else {
            return (false, "Process '\(processName)' (PID \(pid)) is no longer active or changed identity.")
        }
        let capturedStartSec = Self.currentStartTimeSec(for: pid) ?? 0
        var mode: Int32 = 0
        let res = DiskThrottleProcess(pid, true, &mode)
        if res == 0 {
            throttleLock.lock()
            throttledProcesses[pid] = (processName, capturedStartSec)
            throttleLock.unlock()
            let modeText = (mode == 2) ? "background I/O tier (PRIO_DARWIN_BG)" : "low CPU priority (nice +20; disk I/O tier requires sudo)"
            return (true, "Throttled \(processName) (PID \(pid)) to \(modeText).")
        }
        return (false, "Failed to throttle PID \(pid) (errno \(-res)).")
    }

    /// Restores normal scheduling priority for a previously throttled process.
    func unthrottleProcess(pid: Int32) -> (ok: Bool, message: String) {
        throttleLock.lock()
        let entry = throttledProcesses[pid]
        throttleLock.unlock()
        if let e = entry {
            var isZombie = false
            guard DiskVerifyProcessForSignal(pid, e.name, true, &isZombie) else {
                throttleLock.lock()
                throttledProcesses.removeValue(forKey: pid)
                throttleLock.unlock()
                return (false, "Process \(e.name) (PID \(pid)) exited.")
            }
            if e.startTimeSec > 0 {
                guard let liveStartSec = Self.currentStartTimeSec(for: pid), liveStartSec == e.startTimeSec else {
                    throttleLock.lock()
                    throttledProcesses.removeValue(forKey: pid)
                    throttleLock.unlock()
                    return (false, "Process \(e.name) (PID \(pid)) changed identity (PID reused).")
                }
            }
        } else {
            guard pid > 100 && pid != getpid() && DiskIsSafeUserSpaceProcess(pid) else {
                return (false, "Refused by safety guard: PID \(pid) is protected or not owned by current user.")
            }
        }
        var mode: Int32 = 0
        let res = DiskThrottleProcess(pid, false, &mode)
        if res == 0 {
            throttleLock.lock()
            throttledProcesses.removeValue(forKey: pid)
            throttleLock.unlock()
            return (true, "Restored normal priority for PID \(pid).")
        }
        return (false, "Failed to restore priority for PID \(pid) (errno \(-res)).")
    }

    func activeThrottledPids() -> Set<Int32> {
        throttleLock.lock()
        defer { throttleLock.unlock() }
        return Set(throttledProcesses.keys)
    }
}
