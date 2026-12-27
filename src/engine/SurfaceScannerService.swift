// ============================================================================
// File: SurfaceScannerService.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Non-destructive direct I/O media surface scanning and benchmark engine
//          using fcntl(F_NOCACHE) with cancellation tokens and live ETA tracking.
// Concurrency: Executes on background utility queue; cancellation token thread-safe.
// ============================================================================

import Foundation
import Darwin

// Darwin VFS and APFS Dataless Stub Policy Constants
private let kIOPolTypeVfsMaterializeDataless: Int32 = 3 // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
private let kIOPolScopeThread: Int32 = 1                // IOPOL_SCOPE_THREAD
private let kIOPolMaterializeOff: Int32 = 1             // IOPOL_MATERIALIZE_DATALESS_FILES_OFF
private let kSFDatalessFlag: UInt32 = 0x4000_0000       // SF_DATALESS (st_flags on dataless APFS stubs)

/// Explicit coverage classification for non-destructive surface read scans.
enum ScanCoverage: String, Codable, CaseIterable, Sendable {
    case sampled = "sampled"
    case complete = "complete"
    case partial = "partial"
    case cancelled = "cancelled"
    case failed = "failed"

    var displayLabel: String {
        switch self {
        case .sampled: return "Sampled"
        case .complete: return "Complete"
        case .partial: return "Partial"
        case .cancelled: return "Cancelled"
        case .failed: return "Failed"
        }
    }
}

// MARK: - Surface Scanner Service

/// Service providing non-destructive direct media read benchmarking and bad-sector detection.
final class SurfaceScannerService: Sendable {
    /// Shared singleton instance.
    static let shared = SurfaceScannerService()

    struct ScanResult {
        let ok: Bool
        let summary: String
        var filesScanned = 0
        var bytesScanned: UInt64 = 0
        var readErrors = 0
        var elapsedMs: Double = 0
        var damagedExtents: [DamagedPhysicalExtent] = []
        var coverage: ScanCoverage = .failed
        var skippedPermissionFiles = 0
        var skippedDatalessFiles = 0
        var skippedFiles = 0
        var traversalErrors = 0
        var unexpectedEOFCount = 0
        var wasCancelled = false
        var wasCapped = false
        var identityChanged = false

        var totalSkippedFiles: Int {
            skippedPermissionFiles + skippedDatalessFiles + skippedFiles
        }
    }

    static func classifyCoverage(
        mode: SurfaceScanMode,
        filesScanned: Int,
        bytesScanned: UInt64,
        readErrors: Int,
        wasCancelled: Bool,
        wasCapped: Bool,
        traversalErrors: Int,
        skippedPermissionFiles: Int,
        skippedDatalessFiles: Int,
        skippedFiles: Int,
        unexpectedEOFCount: Int,
        identityChanged: Bool
    ) -> ScanCoverage {
        if wasCancelled { return .cancelled }
        if readErrors > 0 || filesScanned == 0 || bytesScanned == 0 { return .failed }
        if mode == .full {
            let isComplete = !wasCapped
                && !identityChanged
                && traversalErrors == 0
                && skippedPermissionFiles == 0
                && skippedDatalessFiles == 0
                && skippedFiles == 0
                && unexpectedEOFCount == 0
            return isComplete ? .complete : .partial
        }
        return identityChanged ? .partial : .sampled
    }

    private static func formatCoverageNote(
        skippedPermissionFiles: Int,
        skippedDatalessFiles: Int,
        skippedFiles: Int,
        traversalErrors: Int,
        unexpectedEOFCount: Int,
        wasCapped: Bool,
        includeZeroSkipped: Bool
    ) -> String {
        var parts: [String] = []
        if skippedPermissionFiles > 0 { parts.append("\(skippedPermissionFiles) permission-restricted skipped") }
        if skippedDatalessFiles > 0 { parts.append("\(skippedDatalessFiles) dataless skipped") }
        if skippedFiles > 0 { parts.append("\(skippedFiles) unreadable/other skipped") }
        if traversalErrors > 0 { parts.append("\(traversalErrors) traversal \(traversalErrors == 1 ? "error" : "errors")") }
        if unexpectedEOFCount > 0 { parts.append("\(unexpectedEOFCount) unexpected EOF") }
        if wasCapped { parts.append("capped by limit") }
        if parts.isEmpty {
            return includeZeroSkipped ? ", 0 skipped" : ""
        }
        return ", " + parts.joined(separator: ", ")
    }

    /// Operational tiers for non-destructive surface scanning.
    enum SurfaceScanMode: String, CaseIterable, Identifiable, Hashable, Sendable {
        case quick = "quick"
        case standard = "standard"
        case full = "full"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .quick: return "Quick File Read Check (64 MB)"
            case .standard: return "Standard File Read Verification (2 GB)"
            case .full: return "Full Volume File Read Verification"
            }
        }

        var shortLabel: String {
            switch self {
            case .quick: return "Quick (64 MB)"
            case .standard: return "Standard (2 GB)"
            case .full: return "Full Volume"
            }
        }

        var modeDescription: String {
            switch self {
            case .quick:
                return "Samples up to 120 files (256 KB/file, 64 MB cap) using F_NOCACHE direct reads (~0.2s)."
            case .standard:
                return "Scans up to 2,000 files (2 MB/file, 2 GB cap) across the volume using uncached reads (~3–5s)."
            case .full:
                return "Streams all readable allocated files across the volume in 1 MB uncached blocks with live throughput & ETA."
            }
        }

        var maxBytes: UInt64 {
            switch self {
            case .quick: return 64 * 1024 * 1024
            case .standard: return 2 * 1024 * 1024 * 1024
            case .full: return UInt64.max
            }
        }

        var maxFiles: Int {
            switch self {
            case .quick: return 120
            case .standard: return 2_000
            case .full: return Int.max
            }
        }

        var maxBytesPerFile: Int {
            switch self {
            case .quick: return 256 * 1024
            case .standard: return 2 * 1024 * 1024
            case .full: return Int.max
            }
        }

        var chunkSize: Int {
            switch self {
            case .quick: return 256 * 1024
            case .standard, .full: return 1024 * 1024
            }
        }
    }

    struct SurfaceScanProgress: Sendable {
        let mode: SurfaceScanMode
        let filesScanned: Int
        let bytesScanned: UInt64
        let targetBytes: UInt64
        let readErrors: Int
        let throughputMBps: Double
        let fractionCompleted: Double
        let estimatedRemainingSec: Double?
        let currentFile: String
        var skippedPermissionFiles: Int = 0
        var skippedDatalessFiles: Int = 0
        var skippedFiles: Int = 0
        var traversalErrors: Int = 0
        var unexpectedEOFCount: Int = 0

        var formattedBytesScanned: String {
            ByteCountFormatter.string(fromByteCount: Int64(min(bytesScanned, UInt64(Int64.max))), countStyle: .file)
        }

        var formattedTargetBytes: String {
            ByteCountFormatter.string(fromByteCount: Int64(min(targetBytes, UInt64(Int64.max))), countStyle: .file)
        }

        var formattedThroughput: String {
            String(format: "%.1f MB/s", throughputMBps)
        }

        var formattedPercent: String {
            String(format: "%.1f%%", min(100.0, max(0.0, fractionCompleted * 100.0)))
        }

        var formattedETA: String? {
            guard let sec = estimatedRemainingSec, sec > 0 else { return nil }
            if sec < 60 {
                return String(format: "%.0fs", sec)
            } else if sec < 3600 {
                let m = Int(sec) / 60
                let s = Int(sec) % 60
                return "\(m)m \(s)s"
            } else {
                let h = Int(sec) / 3600
                let m = (Int(sec) % 3600) / 60
                return "\(h)h \(m)m"
            }
        }
    }

    final class SurfaceScanCancellationToken: @unchecked Sendable {
        private let lock = NSLock()
        private var _isCancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _isCancelled
        }

        func cancel() {
            lock.lock()
            _isCancelled = true
            lock.unlock()
        }
    }

    /// Resolves the physical scan roots for a mount point. On macOS boot volume `/`,
    /// standard/full scans include `/System/Volumes/Data` so user/application data is actually verified
    /// rather than stopping at the ~10 GB read-only Signed System Volume.
    static func resolveScanRoots(mountPoint: String, mode: SurfaceScanMode) -> [String] {
        let norm = PathSafety.canonicalMountKey(mountPoint)
        if norm == "/" {
            switch mode {
            case .quick:
                return ["/System/Library/CoreServices"]
            case .standard, .full:
                if FileManager.default.fileExists(atPath: "/System/Volumes/Data") {
                    return ["/System/Volumes/Data", "/"]
                }
                return ["/"]
            }
        }
        return [mountPoint]
    }

    /// Collects regular, same-filesystem candidate files without triggering dataless downloads or firmlink loops.
    private static func collectSafeScanCandidates(
        rootPaths: [String],
        mode: SurfaceScanMode,
        maxBytesBudget: UInt64,
        maxFilesBudget: Int,
        isCancelled: () -> Bool
    ) -> (candidates: [(path: String, size: UInt64)], skippedPermissions: Int, skippedDataless: Int, traversalErrors: Int, wasCapped: Bool) {
        let previousIoPolicy = getiopolicy_np(kIOPolTypeVfsMaterializeDataless, kIOPolScopeThread)
        _ = setiopolicy_np(kIOPolTypeVfsMaterializeDataless, kIOPolScopeThread, kIOPolMaterializeOff)
        defer {
            if previousIoPolicy >= 0 {
                _ = setiopolicy_np(kIOPolTypeVfsMaterializeDataless, kIOPolScopeThread, previousIoPolicy)
            }
        }

        var candidates: [(path: String, size: UInt64)] = []
        var accumulatedBytes: UInt64 = 0
        var skippedPermissions = 0
        var skippedDataless = 0
        var traversalErrors = 0
        var wasCapped = false
        // Collect a wider pool in quick/standard mode for stratified sampling across directory subtrees
        let poolMultiplier = (mode == .full) ? 1 : 3
        let poolFileCap = (mode == .full) ? maxFilesBudget : min(maxFilesBudget * poolMultiplier, 12_000)

        for rootPath in rootPaths {
            if isCancelled() { break }
            var rootStat = stat()
            if lstat(rootPath, &rootStat) != 0 {
                traversalErrors += 1
                if errno == EACCES || errno == EPERM {
                    skippedPermissions += 1
                }
                continue
            }
            let rootDev = rootStat.st_dev

            guard let cPath = rootPath.cString(using: .utf8) else {
                traversalErrors += 1
                continue
            }
            var paths: [UnsafeMutablePointer<CChar>?] = [strdup(cPath), nil]
            defer { if let p = paths[0] { free(p) } }

            guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
                traversalErrors += 1
                if errno == EACCES || errno == EPERM {
                    skippedPermissions += 1
                }
                continue
            }
            defer { fts_close(fts) }

            var stoppedEarly = false
            while true {
                errno = 0
                guard let ent = fts_read(fts) else {
                    if !stoppedEarly && !isCancelled() && errno != 0 {
                        traversalErrors += 1
                        if errno == EACCES || errno == EPERM {
                            skippedPermissions += 1
                        }
                    }
                    break
                }
                if isCancelled() {
                    stoppedEarly = true
                    break
                }
                let info = Int32(ent.pointee.fts_info)

                if info == FTS_DNR || info == FTS_ERR || info == FTS_NS {
                    traversalErrors += 1
                    if ent.pointee.fts_errno == EACCES || ent.pointee.fts_errno == EPERM {
                        skippedPermissions += 1
                    }
                    continue
                }

                if info == FTS_D {
                    let pathStr = String(cString: ent.pointee.fts_path)
                    if pathStr == "/dev" || pathStr == "/net" || pathStr == "/home" || pathStr == "/System/Volumes" {
                        fts_set(fts, ent, FTS_SKIP)
                        continue
                    }
                }

                guard info == FTS_F, let stPtr = ent.pointee.fts_statp else { continue }
                let st = stPtr.pointee
                guard st.st_dev == rootDev else { continue }
                guard (st.st_mode & S_IFMT) == S_IFREG else { continue }
                if (st.st_flags & kSFDatalessFlag) != 0 {
                    skippedDataless += 1
                    continue
                }
                guard st.st_size > 0 else { continue }

                let fileSize = UInt64(st.st_size)
                candidates.append((String(cString: ent.pointee.fts_path), fileSize))
                accumulatedBytes &+= min(fileSize, UInt64(mode.maxBytesPerFile))

                if candidates.count >= poolFileCap || (mode == .full && accumulatedBytes >= maxBytesBudget) {
                    wasCapped = true
                    stoppedEarly = true
                    break
                }
            }
        }

        // Deterministic stride sampling in quick/standard modes so we don't always hit the same alphabetical prefix
        if mode != .full && candidates.count > maxFilesBudget {
            wasCapped = true
            var sampled: [(path: String, size: UInt64)] = []
            sampled.reserveCapacity(maxFilesBudget)
            let step = Double(candidates.count) / Double(maxFilesBudget)
            for i in 0..<maxFilesBudget {
                let idx = min(candidates.count - 1, Int(Double(i) * step))
                sampled.append(candidates[idx])
            }
            candidates = sampled
        }

        return (candidates, skippedPermissions, skippedDataless, traversalErrors, wasCapped)
    }

    func runSurfaceReadScan(
        mountPoint: String,
        totalBytes: UInt64,
        freeBytes: UInt64,
        mode: SurfaceScanMode = .quick,
        maxBytesToScan: UInt64? = nil,
        cancellationToken: SurfaceScanCancellationToken? = nil,
        progressHandler: ((SurfaceScanProgress) -> Void)? = nil
    ) -> ScanResult {
        guard !mountPoint.isEmpty else {
            return ScanResult(ok: false, summary: "File read verification aborted: Target volume is not mounted.")
        }

        let scanRoots = Self.resolveScanRoots(mountPoint: mountPoint, mode: mode)
        let scanRootLabel = scanRoots.joined(separator: ", ")

        if ParallelDriveProber.shared.isMountQuarantined(mountPoint) {
            return ScanResult(ok: false, summary: "File read verification aborted: Storage controller on '\(mountPoint)' is unresponsive (quarantined).")
        }

        return PowerManagementService.shared.withPreventIdleSleepAssertion(reason: "DiskHealthMonitor \(mode.displayName)") {
            let effectiveMaxBytes = maxBytesToScan ?? mode.maxBytes
            let effectiveMaxFiles = mode.maxFiles
            let maxPerFile = mode.maxBytesPerFile
            let bufSize = mode.chunkSize

            let allocatedVolumeBytes: UInt64 = {
                if totalBytes > freeBytes {
                    return max(1, totalBytes - freeBytes)
                }
                return max(1, totalBytes)
            }()

            let estimatedTargetBytes: UInt64 = {
                switch mode {
                case .quick, .standard:
                    return min(effectiveMaxBytes, allocatedVolumeBytes)
                case .full:
                    return allocatedVolumeBytes
                }
            }()

            let isCancelledClosure = { cancellationToken?.isCancelled == true }

            let start = DispatchTime.now()
            var lastProgressReportNs = start.uptimeNanoseconds

            let collected = Self.collectSafeScanCandidates(
                rootPaths: scanRoots,
                mode: mode,
                maxBytesBudget: effectiveMaxBytes,
                maxFilesBudget: effectiveMaxFiles,
                isCancelled: isCancelledClosure
            )
            let candidates = collected.candidates
            var skippedPermissionFiles = collected.skippedPermissions
            var skippedDatalessFiles = collected.skippedDataless
            var skippedFiles = 0
            let traversalErrors = collected.traversalErrors
            var unexpectedEOFCount = 0
            var wasCapped = (maxBytesToScan != nil) || collected.wasCapped

            if isCancelledClosure() {
                let note = Self.formatCoverageNote(
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCapped: wasCapped,
                    includeZeroSkipped: true
                )
                let summary = String(
                    format: "CANCELLED [%@ • %@] after 0 files (0 B read, 0 I/O errors%@)",
                    mode.shortLabel, ScanCoverage.cancelled.displayLabel, note
                )
                ConfigManager.shared.log("File read verification on '\(scanRootLabel)': \(summary)")
                return ScanResult(
                    ok: false,
                    summary: summary,
                    coverage: .cancelled,
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCancelled: true,
                    wasCapped: wasCapped
                )
            }

            if candidates.isEmpty {
                let note = Self.formatCoverageNote(
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCapped: wasCapped,
                    includeZeroSkipped: false
                )
                let summary = "FAILED [\(mode.shortLabel) • \(ScanCoverage.failed.displayLabel)] (0 readable files verified on '\(scanRootLabel)'\(note))"
                ConfigManager.shared.log("File read verification on '\(scanRootLabel)': \(summary)")
                return ScanResult(
                    ok: false,
                    summary: summary,
                    coverage: .failed,
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCancelled: false,
                    wasCapped: wasCapped
                )
            }

            var filesScanned = 0
            var bytesScanned: UInt64 = 0
            var readErrors = 0
            var wasCancelled = false
            var currentDamagedExtents: [DamagedPhysicalExtent] = []

            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 4096)
            defer { buffer.deallocate() }

            let emitProgress: (String, Bool) -> Void = { currentPath, force in
                guard let handler = progressHandler else { return }
                let nowNs = DispatchTime.now().uptimeNanoseconds
                if !force && (nowNs - lastProgressReportNs) < 100_000_000 { return }
                lastProgressReportNs = nowNs

                let elapsedSec = max(0.001, Double(nowNs - start.uptimeNanoseconds) / 1_000_000_000.0)
                let mbps = (Double(bytesScanned) / (1024.0 * 1024.0)) / elapsedSec

                let fraction: Double
                if mode == .full {
                    fraction = min(0.99, Double(bytesScanned) / Double(max(1, estimatedTargetBytes)))
                } else {
                    let byteFrac = Double(bytesScanned) / Double(max(1, effectiveMaxBytes))
                    let fileFrac = Double(filesScanned) / Double(max(1, effectiveMaxFiles))
                    fraction = min(0.99, max(byteFrac, fileFrac))
                }

                let eta: Double?
                if fraction > 0.01 && mbps > 0.1 {
                    let remainingBytes = estimatedTargetBytes > bytesScanned ? (estimatedTargetBytes - bytesScanned) : 0
                    eta = Double(remainingBytes) / (mbps * 1024.0 * 1024.0)
                } else {
                    eta = nil
                }

                handler(SurfaceScanProgress(
                    mode: mode,
                    filesScanned: filesScanned,
                    bytesScanned: bytesScanned,
                    targetBytes: estimatedTargetBytes,
                    readErrors: readErrors,
                    throughputMBps: mbps,
                    fractionCompleted: fraction,
                    estimatedRemainingSec: eta,
                    currentFile: (currentPath as NSString).lastPathComponent,
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount
                ))
            }

            outerLoop: for candidate in candidates {
                if isCancelledClosure() {
                    wasCancelled = true
                    break
                }
                if bytesScanned >= effectiveMaxBytes || filesScanned >= effectiveMaxFiles {
                    wasCapped = true
                    break
                }

                let path = candidate.path
                let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                if fd < 0 {
                    let err = errno
                    if err == EACCES || err == EPERM {
                        skippedPermissionFiles += 1
                    } else if err == EIO || err == ENXIO || err == ETIMEDOUT {
                        readErrors += 1
                        skippedFiles += 1
                        if err == ENXIO { break outerLoop }
                    } else {
                        skippedFiles += 1
                    }
                    continue
                }
                var usedNoCache = (fcntl(fd, F_NOCACHE, 1) == 0)

                var st = stat()
                guard fstat(fd, &st) == 0 else {
                    skippedFiles += 1
                    close(fd)
                    continue
                }
                if (st.st_mode & S_IFMT) != S_IFREG {
                    skippedFiles += 1
                    close(fd)
                    continue
                }
                if (st.st_flags & kSFDatalessFlag) != 0 {
                    skippedDatalessFiles += 1
                    close(fd)
                    continue
                }
                guard st.st_size > 0 else {
                    // Candidate had st_size > 0 during traversal and shrunk before fstat.
                    skippedFiles += 1
                    close(fd)
                    continue
                }

                let fileSize = off_t(st.st_size)
                let chunkOff = off_t(bufSize)
                let step: off_t = {
                    switch mode {
                    case .quick:    return max(chunkOff, fileSize / 4)
                    case .standard: return max(chunkOff, fileSize / 32)
                    case .full:     return chunkOff
                    }
                }()

                let fileTargetBytes = min(UInt64(fileSize), UInt64(maxPerFile))
                var fileBytesRead: UInt64 = 0
                var countedFile = false
                var offset: off_t = 0

                while offset < fileSize && fileBytesRead < fileTargetBytes && bytesScanned < effectiveMaxBytes {
                    if isCancelledClosure() {
                        wasCancelled = true
                        close(fd)
                        break outerLoop
                    }

                    let remainingForFile = fileTargetBytes - fileBytesRead
                    let remainingGlobal = effectiveMaxBytes - bytesScanned
                    // Compute min in UInt64 first to avoid fatal off_t overflow when effectiveMaxBytes == UInt64.max (.full mode)
                    let toReadU64 = min(UInt64(bufSize), min(remainingForFile, remainingGlobal))
                    let toRead = Int(toReadU64)
                    if toRead <= 0 {
                        wasCapped = true
                        break
                    }

                    var n = pread(fd, buffer, toRead, offset)
                    if n < 0 && errno == EINVAL && usedNoCache {
                        _ = fcntl(fd, F_NOCACHE, 0)
                        usedNoCache = false
                        n = pread(fd, buffer, toRead, offset)
                    }
                    if n > 0 {
                        let readU64 = UInt64(n)
                        fileBytesRead &+= readU64
                        bytesScanned &+= readU64
                        if !countedFile {
                            filesScanned += 1
                            countedFile = true
                        }
                        emitProgress(path, false)
                        offset += (mode == .full) ? off_t(n) : step
                    } else if n == 0 {
                        // Unexpected EOF/truncation before st_size; record and break without spinning.
                        unexpectedEOFCount += 1
                        break
                    } else {
                        let err = errno
                        if err == EINTR { continue }
                        if err == EIO || err == ENXIO || err == ETIMEDOUT {
                            readErrors += 1
                            var physOff: UInt64 = 0
                            var contig: UInt64 = 0
                            let l2pRc = DiskResolvePhysicalExtent(fd, offset, off_t(toRead), &physOff, &contig)
                            if currentDamagedExtents.count < 256 {
                                let damaged = DamagedPhysicalExtent(
                                    filePath: path,
                                    logicalOffset: UInt64(offset),
                                    physicalLbaOffset: (l2pRc == 0) ? physOff : 0,
                                    contiguousBytes: (l2pRc == 0 && contig > 0) ? contig : UInt64(toRead),
                                    errorCode: err
                                )
                                currentDamagedExtents.append(damaged)
                            }
                            if l2pRc == 0 {
                                ConfigManager.shared.log("DAMAGED EXTENT (SCAN-02): '\(path)' @ logical offset \(offset) -> physical offset \(physOff) (\(contig) bytes, errno: \(err))")
                            } else {
                                ConfigManager.shared.log("DAMAGED EXTENT (SCAN-02): '\(path)' @ logical offset \(offset) (F_LOG2PHYS unavailable, errno: \(err))")
                            }
                            if err == ENXIO {
                                // Device disconnected mid-scan; stop scanning remaining candidates
                                close(fd)
                                break outerLoop
                            }
                            offset += step
                        } else if err == EACCES || err == EPERM {
                            skippedPermissionFiles += 1
                            break
                        } else {
                            skippedFiles += 1
                            break
                        }
                    }
                }
                if offset < fileSize && (fileBytesRead >= fileTargetBytes || bytesScanned >= effectiveMaxBytes) {
                    wasCapped = true
                }
                close(fd)
            }

            emitProgress("", true)

            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
            let elapsedSec = max(0.001, elapsedMs / 1000.0)
            let avgMBps = (Double(bytesScanned) / (1024.0 * 1024.0)) / elapsedSec

            let coverage = Self.classifyCoverage(
                mode: mode,
                filesScanned: filesScanned,
                bytesScanned: bytesScanned,
                readErrors: readErrors,
                wasCancelled: wasCancelled,
                wasCapped: wasCapped,
                traversalErrors: traversalErrors,
                skippedPermissionFiles: skippedPermissionFiles,
                skippedDatalessFiles: skippedDatalessFiles,
                skippedFiles: skippedFiles,
                unexpectedEOFCount: unexpectedEOFCount,
                identityChanged: false
            )
            let coverageNote = Self.formatCoverageNote(
                skippedPermissionFiles: skippedPermissionFiles,
                skippedDatalessFiles: skippedDatalessFiles,
                skippedFiles: skippedFiles,
                traversalErrors: traversalErrors,
                unexpectedEOFCount: unexpectedEOFCount,
                wasCapped: wasCapped,
                includeZeroSkipped: true
            )

            if coverage == .cancelled {
                let summary = String(
                    format: "CANCELLED [%@ • %@] after %d files (%@ read at %.1f MB/s in %.2f s, %d I/O errors%@)",
                    mode.shortLabel, coverage.displayLabel, filesScanned, formatBytes(bytesScanned), avgMBps, elapsedSec, readErrors, coverageNote
                )
                ConfigManager.shared.log("File read verification on '\(scanRootLabel)': \(summary)")
                return ScanResult(
                    ok: false,
                    summary: summary,
                    filesScanned: filesScanned,
                    bytesScanned: bytesScanned,
                    readErrors: readErrors,
                    elapsedMs: elapsedMs,
                    damagedExtents: currentDamagedExtents,
                    coverage: .cancelled,
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCancelled: true,
                    wasCapped: wasCapped
                )
            }

            if filesScanned == 0 && readErrors == 0 {
                let summary = "FAILED [\(mode.shortLabel) • \(ScanCoverage.failed.displayLabel)] (0 readable files verified on '\(scanRootLabel)'\(coverageNote))"
                ConfigManager.shared.log("File read verification on '\(scanRootLabel)': \(summary)")
                return ScanResult(
                    ok: false,
                    summary: summary,
                    elapsedMs: elapsedMs,
                    coverage: .failed,
                    skippedPermissionFiles: skippedPermissionFiles,
                    skippedDatalessFiles: skippedDatalessFiles,
                    skippedFiles: skippedFiles,
                    traversalErrors: traversalErrors,
                    unexpectedEOFCount: unexpectedEOFCount,
                    wasCancelled: false,
                    wasCapped: wasCapped
                )
            }

            let ok = (coverage == .complete || coverage == .sampled)
            let timeStr = elapsedMs >= 1000.0 ? String(format: "%.2f s", elapsedSec) : String(format: "%.1f ms", elapsedMs)
            let summary: String
            switch coverage {
            case .complete, .sampled:
                summary = String(
                    format: "PASSED [%@ • %@] (%d files, %@ verified at %.1f MB/s in %@, 0 I/O errors%@)",
                    mode.shortLabel, coverage.displayLabel, filesScanned, formatBytes(bytesScanned), avgMBps, timeStr, coverageNote
                )
            case .partial:
                summary = String(
                    format: "PARTIAL [%@ • %@] (%d files, %@ verified at %.1f MB/s in %@, 0 I/O errors%@)",
                    mode.shortLabel, coverage.displayLabel, filesScanned, formatBytes(bytesScanned), avgMBps, timeStr, coverageNote
                )
            case .failed, .cancelled:
                summary = String(
                    format: "FAILED [%@ • %@] (%d read errors across %d files, %@ verified%@)",
                    mode.shortLabel, coverage.displayLabel, readErrors, filesScanned, formatBytes(bytesScanned), coverageNote
                )
            }
            ConfigManager.shared.log("File read verification on '\(scanRootLabel)': \(summary)")
            return ScanResult(
                ok: ok,
                summary: summary,
                filesScanned: filesScanned,
                bytesScanned: bytesScanned,
                readErrors: readErrors,
                elapsedMs: elapsedMs,
                damagedExtents: currentDamagedExtents,
                coverage: coverage,
                skippedPermissionFiles: skippedPermissionFiles,
                skippedDatalessFiles: skippedDatalessFiles,
                skippedFiles: skippedFiles,
                traversalErrors: traversalErrors,
                unexpectedEOFCount: unexpectedEOFCount,
                wasCancelled: false,
                wasCapped: wasCapped
            )
        }
    }

    static func mergeDamagedExtents(existing: [DamagedPhysicalExtent], incoming: [DamagedPhysicalExtent]) -> [DamagedPhysicalExtent] {
        var seen = Set<String>()
        var merged: [DamagedPhysicalExtent] = []
        for item in existing + incoming {
            if seen.insert(item.id).inserted {
                merged.append(item)
                if merged.count >= 256 { break }
            }
        }
        return merged
    }
}

typealias SurfaceScanMode = SurfaceScannerService.SurfaceScanMode
typealias SurfaceScanProgress = SurfaceScannerService.SurfaceScanProgress
typealias SurfaceScanCancellationToken = SurfaceScannerService.SurfaceScanCancellationToken
