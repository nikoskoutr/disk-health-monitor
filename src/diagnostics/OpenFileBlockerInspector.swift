// ============================================================================
// File: OpenFileBlockerInspector.swift
// Module: Layer 3 (Diagnostics & Telemetry)
// Purpose: Inspects open file handles and active processes preventing volume
//          unmount or safe eject (DA-01). Bridges Darwin libproc file descriptor
//          vnode path queries to provide exact blocking PID diagnostics.
// Concurrency: Thread-safe; queries executed under private leaf lock.
// ============================================================================

import Foundation

public struct OpenFileBlocker: Identifiable, Sendable {
    public var id: String { "\(pid):\(fd):\(filePath)" }
    public let pid: Int32
    public let processName: String
    public let filePath: String
    public let fd: Int32
    public let startTimeSec: UInt64
    public let startTimeUsec: UInt32
    public let isCwd: Bool
    public let isTerminatable: Bool

    public init(
        pid: Int32,
        processName: String,
        filePath: String,
        fd: Int32,
        startTimeSec: UInt64 = 0,
        startTimeUsec: UInt32 = 0,
        isCwd: Bool = false,
        isTerminatable: Bool = false
    ) {
        self.pid = pid
        self.processName = processName
        self.filePath = filePath
        self.fd = fd
        self.startTimeSec = startTimeSec
        self.startTimeUsec = startTimeUsec
        self.isCwd = isCwd
        self.isTerminatable = isTerminatable
    }
}

public struct OpenFileBlockerScanResult: Sendable {
    public let blockers: [OpenFileBlocker]
    public let totalFound: Int
    public let wasTruncated: Bool
    public let isUnprivileged: Bool
}

public final class OpenFileBlockerInspector {
    public static let shared = OpenFileBlockerInspector()

    private init() {}

    /// Lists active processes holding open file descriptors or CWD on the targeted volume mount,
    /// returning truncation metadata and privilege context.
    public func inspectBlockersDetailed(mountPath: String, maxCount: Int = 64) -> OpenFileBlockerScanResult {
        let unpriv = (geteuid() != 0)
        guard !mountPath.isEmpty else {
            return OpenFileBlockerScanResult(blockers: [], totalFound: 0, wasTruncated: false, isUnprivileged: unpriv)
        }
        let safeMax = max(1, min(maxCount, 512))
        let normMount = PathSafety.canonicalMountKey(mountPath)
        let isExternalVolume = PathSafety.isExternalSafeVolumePath(mountPath)

        var cList = [DiskFileBlocker](repeating: DiskFileBlocker(), count: safeMax)
        var totalFound: Int32 = 0
        let found = normMount.withCString { cPath in
            DiskListOpenFileBlockersEx(cPath, &cList, Int32(safeMax), &totalFound)
        }

        guard found > 0 else {
            return OpenFileBlockerScanResult(blockers: [], totalFound: Int(totalFound), wasTruncated: false, isUnprivileged: unpriv)
        }
        let safeFound = min(Int(found), safeMax)

        var results: [OpenFileBlocker] = []
        results.reserveCapacity(safeFound)
        var verifiedByPid: [Int32: Bool] = [:]

        for i in 0..<safeFound {
            let item = cList[i]
            let pName = cStringToSwift(item.processName)
            let resolvedName = pName.isEmpty ? "pid-\(item.pid)" : pName
            let fPath = cStringToSwift(item.filePath)

            let canTerm: Bool
            if !isExternalVolume || item.startTimeSec == 0 || Self.protectedProcessNames.contains(resolvedName) {
                canTerm = false
            } else if let cached = verifiedByPid[item.pid] {
                canTerm = cached
            } else {
                var isZombie = false
                let ok = DiskVerifyBlockerForTerminationEx(item.pid, item.startTimeSec, item.startTimeUsec, resolvedName, normMount, &isZombie)
                verifiedByPid[item.pid] = ok
                canTerm = ok
            }

            results.append(
                OpenFileBlocker(
                    pid: item.pid,
                    processName: resolvedName,
                    filePath: fPath,
                    fd: item.fd,
                    startTimeSec: item.startTimeSec,
                    startTimeUsec: item.startTimeUsec,
                    isCwd: item.isCwd,
                    isTerminatable: canTerm
                )
            )
        }
        return OpenFileBlockerScanResult(
            blockers: results,
            totalFound: max(Int(totalFound), results.count),
            wasTruncated: Int(totalFound) > results.count,
            isUnprivileged: unpriv
        )
    }

    /// Lists active processes holding open file descriptors on the targeted volume mount.
    public func inspectBlockers(mountPath: String, maxCount: Int = 64) -> [OpenFileBlocker] {
        return inspectBlockersDetailed(mountPath: mountPath, maxCount: maxCount).blockers
    }

    /// Attempts a clean unmount, falling back to a forced unmount if requested.
    /// Restricts targets strictly to mounted external volumes under `/Volumes/<name>`.
    public func unmountVolume(mountPath: String, force: Bool = false, timeoutSeconds: TimeInterval = 15.0) -> SubprocessResult {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PathSafety.isExternalSafeVolumePath(trimmed) else {
            return SubprocessResult(exitCode: 1, stdout: "", stderr: "Refused by safety guard: unmount is restricted to verified external /Volumes/* mounts ('\(mountPath)').", timedOut: false)
        }
        let normMount = PathSafety.canonicalMountKey(trimmed)

        var args = ["unmount"]
        if force {
            args.append("force")
        }
        args.append(normMount)

        return SubprocessRunner.run(
            executable: "/usr/sbin/diskutil",
            arguments: args,
            timeoutSeconds: timeoutSeconds
        )
    }

    private static let protectedProcessNames: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "Finder",
        "mds", "mds_stores", "fseventsd", "diskarbitrationd", "storagekitd",
        "fsck_apfs", "fsck_hfs", "CoreServicesUIAgent",
        "DiskHealthMonitor", "backupd", "tmutil", "Spotlight", "Dock"
    ]

    private static func verifyBlockerLive(_ blocker: OpenFileBlocker, mountPath: String, isZombie: inout Bool) -> Bool {
        guard blocker.startTimeSec > 0 else { return false }
        return DiskVerifyBlockerForTerminationEx(blocker.pid, blocker.startTimeSec, blocker.startTimeUsec, blocker.processName, mountPath, &isZombie)
    }

    private static func isProcessStillRunning(_ blocker: OpenFileBlocker) -> Bool {
        var isZombie = false
        return DiskVerifyBlockerForTerminationEx(blocker.pid, blocker.startTimeSec, blocker.startTimeUsec, blocker.processName, nil, &isZombie)
    }

    /// Evaluates whether a process blocking unmount can be safely terminated.
    public static func canSafelyTerminate(blocker: OpenFileBlocker, mountPath: String) -> Bool {
        guard PathSafety.isExternalSafeVolumePath(mountPath) else { return false }
        let normMount = PathSafety.canonicalMountKey(mountPath)
        guard !protectedProcessNames.contains(blocker.processName) else { return false }
        var isZombie = false
        return verifyBlockerLive(blocker, mountPath: normMount, isZombie: &isZombie)
    }

    /// Terminates a process blocking volume unmount (SIGTERM with 200ms grace, escalating to SIGKILL with 500ms wait).
    public func terminateBlocker(_ blocker: OpenFileBlocker, mountPath: String) -> (ok: Bool, message: String) {
        let normMount = PathSafety.canonicalMountKey(mountPath)
        guard Self.canSafelyTerminate(blocker: blocker, mountPath: normMount) else {
            return (false, "Refused by safety guard: '\(blocker.processName)' (PID \(blocker.pid)) is protected, owned by another user, or not on /Volumes/.")
        }
        if kill(blocker.pid, SIGTERM) != 0 && errno != ESRCH {
            return (false, "Failed to send SIGTERM to PID \(blocker.pid) (errno \(errno)).")
        }
        for _ in 0..<8 {
            usleep(25_000)
            var isZombie = false
            if !Self.verifyBlockerLive(blocker, mountPath: normMount, isZombie: &isZombie) {
                let running = Self.isProcessStillRunning(blocker)
                let msg = running
                    ? "Released volume handle for \(blocker.processName) (PID \(blocker.pid))."
                    : "Terminated \(blocker.processName) (PID \(blocker.pid))."
                ConfigManager.shared.log(msg)
                return (true, msg)
            }
        }
        var isZombie = false
        guard Self.verifyBlockerLive(blocker, mountPath: normMount, isZombie: &isZombie) else {
            return (true, "Terminated \(blocker.processName) (PID \(blocker.pid)).")
        }
        _ = kill(blocker.pid, SIGKILL)
        for _ in 0..<20 {
            usleep(25_000)
            if !Self.isProcessStillRunning(blocker) {
                ConfigManager.shared.log("Escalated SIGKILL to file blocker \(blocker.processName) (PID \(blocker.pid)): exited.")
                return (true, "Force-killed \(blocker.processName) (PID \(blocker.pid)).")
            }
        }
        let stillBlocking = Self.verifyBlockerLive(blocker, mountPath: normMount, isZombie: &isZombie)
        ConfigManager.shared.log("Escalated SIGKILL to file blocker \(blocker.processName) (PID \(blocker.pid)): stillBlocking=\(stillBlocking).")
        return (!stillBlocking, stillBlocking ? "Process \(blocker.pid) did not exit (possibly stuck in uninterruptible disk I/O)." : "Released volume handle for \(blocker.processName) (PID \(blocker.pid)).")
    }
}
