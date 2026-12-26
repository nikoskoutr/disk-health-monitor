// ============================================================================
// File: TelemetryHistoryStore.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Thread-safe historical telemetry ring buffer persisted to history.json
//          (0600) enabling rate-of-change automation rules and UI sparklines.
// Concurrency: Synchronized via NSLock (leaf lock).
// ============================================================================

import Foundation

/// Single time-series telemetry rollup point for a monitored physical drive.
struct TelemetryHistoryPoint: Codable, Sendable, Equatable, Identifiable {
    var id: TimeInterval { timestamp }
    let timestamp: TimeInterval
    let overallSeverity: HealthSeverity
    let healthScore: Int
    let temperatureCelsius: Int
    let freeBytes: UInt64
    let usedPercent: Double
    let totalTerabytesWritten: Double
    let avgReadLatencyMs: Double
    let avgWriteLatencyMs: Double
}

/// Computed rate-of-change metrics derived from a drive's historical ring buffer.
struct HistoryRateMetrics: Sendable, Equatable {
    let freeSpaceDropGBPerHour: Double
    let terabytesWrittenLast24h: Double

    static let zero = HistoryRateMetrics(freeSpaceDropGBPerHour: 0.0, terabytesWrittenLast24h: 0.0)
}

/// Rolling statistical telemetry forecasts and percentiles (HIST-01).
struct RollingForecastMetrics: Sendable, Equatable {
    let rolling7dTBPerDay: Double
    let rolling30dTBPerDay: Double
    let p95WriteLatencyMs: Double
    let p95TempCelsius: Int

    static let zero = RollingForecastMetrics(
        rolling7dTBPerDay: 0.0,
        rolling30dTBPerDay: 0.0,
        p95WriteLatencyMs: 0.0,
        p95TempCelsius: 0
    )
}

/// Supported time ranges for history queries and UI sparklines (v3.5.0+).
enum HistoryTimeRange: String, CaseIterable, Sendable, Codable {
    case oneHour = "1h"
    case twentyFourHours = "24h"
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case ninetyDays = "90d"

    var windowSeconds: TimeInterval {
        switch self {
        case .oneHour: return 3600.0
        case .twentyFourHours: return 86_400.0
        case .sevenDays: return 7.0 * 86_400.0
        case .thirtyDays: return 30.0 * 86_400.0
        case .ninetyDays: return 90.0 * 86_400.0
        }
    }

    var displayLabel: String { rawValue }
}

/// Top-level JSON container stored in `~/.config/disk-health-monitor/history.json`.
struct TelemetryHistoryContainer: Codable, Sendable, Equatable {
    var pointsByDriveKey: [String: [TelemetryHistoryPoint]] = [:]
}

/// Manages bounded time-series history per drive for rate-of-change rules and UI sparklines.
final class TelemetryHistoryStore: @unchecked Sendable {
    static let shared = TelemetryHistoryStore()

    static let maxPointsPerDrive: Int = 180
    static let defaultMinSampleIntervalSeconds: TimeInterval = 300.0 // 5 minutes

    private let lock = NSLock()
    private let archivePruneQueue = DispatchQueue(label: "io.github.disk-health.history.prune", qos: .utility)
    private var container: TelemetryHistoryContainer
    private var archiveHourlyByDriveKey: [String: [TelemetryHistoryPoint]] = [:]
    private var forecastCacheByDriveKey: [String: (lastPointTs: TimeInterval, metrics: RollingForecastMetrics)] = [:]
    private var lastPruneAttemptByKey: [String: TimeInterval] = [:]
    private var customFilePath: String?

    var historyFilePath: String {
        customFilePath ?? ConfigManager.shared.historyFilePath
    }

    private var archiveDirectoryPath: String {
        if let customFilePath {
            return "\(customFilePath).archive"
        }
        return "\(ConfigManager.shared.configDir)/history"
    }

    private static let safeArchiveChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))

    private func sanitizeArchiveKey(_ key: String) -> String {
        let base = key.components(separatedBy: Self.safeArchiveChars.inverted).joined(separator: "_")
        // Preserve clean keys verbatim; append deterministic FNV-1a hash only when sanitization altered characters
        // so distinct keys (e.g. "SN#disk4" vs "SN_disk4") never collide on disk.
        if base == key && !base.isEmpty {
            return base
        }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for b in key.utf8 {
            hash ^= UInt64(b)
            hash &*= 1_099_511_628_211
        }
        let prefix = base.isEmpty ? "drive" : base
        return String(format: "%@_%08x", prefix, UInt32(truncatingIfNeeded: hash))
    }

    init(customFilePath: String? = nil) {
        self.customFilePath = customFilePath
        let path = customFilePath ?? ConfigManager.shared.historyFilePath
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let decoded = try? JSONDecoder().decode(TelemetryHistoryContainer.self, from: data) {
            self.container = decoded
        } else {
            self.container = TelemetryHistoryContainer()
        }
    }

    /// Appends a snapshot point if `minIntervalSeconds` has elapsed since the last sample,
    /// or if the drive's `overallSeverity` transitioned, or if `force == true`.
    @discardableResult
    func recordSnapshot(
        _ snapshot: DiskHealthSnapshot,
        minIntervalSeconds: TimeInterval = TelemetryHistoryStore.defaultMinSampleIntervalSeconds,
        force: Bool = false,
        persistToDisk: Bool = true
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let key = snapshot.driveKey
        var series = container.pointsByDriveKey[key] ?? []

        if !force, let last = series.last {
            let elapsed = snapshot.timestamp - last.timestamp
            // Reject out-of-order timestamps (e.g. backward NTP step) to preserve chronological invariants
            if elapsed < 0 {
                return false
            }
            let severityChanged = (last.overallSeverity != snapshot.overallSeverity)
            if elapsed < minIntervalSeconds && !severityChanged {
                return false
            }
        }

        let point = TelemetryHistoryPoint(
            timestamp: snapshot.timestamp,
            overallSeverity: snapshot.overallSeverity,
            healthScore: snapshot.healthScore,
            temperatureCelsius: snapshot.temperatureCelsius,
            freeBytes: snapshot.freeBytes,
            usedPercent: snapshot.usedPercent,
            totalTerabytesWritten: snapshot.totalTerabytesWritten,
            avgReadLatencyMs: snapshot.avgReadLatencyMs,
            avgWriteLatencyMs: snapshot.avgWriteLatencyMs
        )
        if let last = series.last, point.timestamp < last.timestamp {
            series.append(point)
            series.sort { $0.timestamp < $1.timestamp }
        } else {
            series.append(point)
        }
        if series.count > Self.maxPointsPerDrive {
            series.removeFirst(series.count - Self.maxPointsPerDrive)
        }
        container.pointsByDriveKey[key] = series
        updateArchiveBucketLocked(forKey: key, point: point, nowTs: snapshot.timestamp)
        forecastCacheByDriveKey.removeValue(forKey: key)

        if persistToDisk {
            saveLocked(replaceAll: false)
            appendArchiveRecordLocked(snapshot: snapshot, point: point)
        }
        return true
    }

    /// Persists in-memory history.json and appends archive records for a batch of recorded snapshots.
    func flushBatch(snapshots: [DiskHealthSnapshot]) {
        lock.lock()
        defer { lock.unlock() }
        saveLocked()
        for snap in snapshots {
            let point = TelemetryHistoryPoint(
                timestamp: snap.timestamp,
                overallSeverity: snap.overallSeverity,
                healthScore: snap.healthScore,
                temperatureCelsius: snap.temperatureCelsius,
                freeBytes: snap.freeBytes,
                usedPercent: snap.usedPercent,
                totalTerabytesWritten: snap.totalTerabytesWritten,
                avgReadLatencyMs: snap.avgReadLatencyMs,
                avgWriteLatencyMs: snap.avgWriteLatencyMs
            )
            appendArchiveRecordLocked(snapshot: snap, point: point)
        }
    }

    /// Preloads 90-day hourly archive buckets on a background queue at startup so hot polling loops never do cold disk I/O under locks.
    func preloadArchivesAsync(driveKeys: [String]? = nil) {
        let nowTs = Date().timeIntervalSince1970
        archivePruneQueue.async { [weak self] in
            guard let self = self else { return }
            let keys: [String]
            if let explicit = driveKeys {
                keys = explicit
            } else {
                self.lock.lock()
                keys = Array(self.container.pointsByDriveKey.keys)
                self.lock.unlock()
            }
            for key in keys {
                self.lock.lock()
                let alreadyLoaded = (self.archiveHourlyByDriveKey[key] != nil)
                self.lock.unlock()
                if !alreadyLoaded {
                    let sanitizedKey = self.sanitizeArchiveKey(key)
                    let filePath = "\(self.archiveDirectoryPath)/\(sanitizedKey).jsonl"
                    let buckets = self.parseArchiveBucketsFromDisk(filePath: filePath, nowTs: nowTs)
                    self.lock.lock()
                    if self.archiveHourlyByDriveKey[key] == nil {
                        self.archiveHourlyByDriveKey[key] = buckets
                    }
                    self.lock.unlock()
                }
            }
        }
    }

    /// Returns a chronological array of historical telemetry points for a specific drive within `range`,
    /// seamlessly merging 90-day hourly archive buckets with high-resolution ring-buffer samples.
    func series(forDriveKey key: String, range: HistoryTimeRange, nowTs: TimeInterval = Date().timeIntervalSince1970) -> [TelemetryHistoryPoint] {
        let cutoff = nowTs - range.windowSeconds
        lock.lock()
        let inMem = container.pointsByDriveKey[key] ?? []
        let archive = loadArchiveHistoryLocked(for: key, nowTs: nowTs)
        lock.unlock()

        if range == .oneHour {
            return inMem.filter { $0.timestamp >= cutoff && $0.timestamp <= nowTs + 60.0 }
        }
        let earliestInMem = inMem.first?.timestamp ?? Double.greatestFiniteMagnitude
        let older = archive.filter { $0.timestamp >= cutoff && $0.timestamp < earliestInMem }
        let recent = inMem.filter { $0.timestamp >= cutoff && $0.timestamp <= nowTs + 60.0 }
        return older + recent
    }

    /// Returns a chronological array of historical telemetry points for a specific drive.
    func points(forDriveKey key: String) -> [TelemetryHistoryPoint] {
        lock.lock()
        defer { lock.unlock() }
        return container.pointsByDriveKey[key] ?? []
    }

    /// Computes rate-of-change metrics (GB/hour free space drop over last 60m and 24h TBW burn) for a drive.
    func computeRateMetrics(for snapshot: DiskHealthSnapshot) -> HistoryRateMetrics {
        let nowTs = snapshot.timestamp
        lock.lock()
        let inMem = container.pointsByDriveKey[snapshot.driveKey] ?? []
        let archive = loadArchiveHistoryLocked(for: snapshot.driveKey, nowTs: nowTs)
        lock.unlock()

        // 1. Free Space Drop Rate (GB / hour) over the most recent 1m..60m window (never diluted across 6h)
        var freeSpaceDropGBPerHour = 0.0
        if snapshot.isMounted {
            let sixtyMinCandidates = inMem.filter { (nowTs - $0.timestamp) <= 3600.0 && (nowTs - $0.timestamp) >= 60.0 }
            if let baselinePoint = sixtyMinCandidates.first {
                let dtHours = (nowTs - baselinePoint.timestamp) / 3600.0
                if dtHours >= (1.0 / 60.0) && baselinePoint.freeBytes > snapshot.freeBytes {
                    let droppedBytes = Double(baselinePoint.freeBytes - snapshot.freeBytes)
                    let droppedGB = droppedBytes / 1_000_000_000.0
                    freeSpaceDropGBPerHour = droppedGB / dtHours
                }
            }
        }

        // 2. Terabytes Written in Last 24h — merge archive hourly buckets when ring buffer covers < 24h
        var tbw24h = 0.0
        if snapshot.smartValid {
            let earliestInMem = inMem.first?.timestamp ?? Double.greatestFiniteMagnitude
            let merged24h = archive.filter { (nowTs - $0.timestamp) <= 24 * 3600 && $0.timestamp < earliestInMem }
                + inMem.filter { (nowTs - $0.timestamp) <= 24 * 3600 }
            if let oldestIn24h = merged24h.first(where: { (nowTs - $0.timestamp) <= 24 * 3600 && (nowTs - $0.timestamp) >= 3600 && $0.totalTerabytesWritten > 0 }) {
                let dtDays = (nowTs - oldestIn24h.timestamp) / 86400.0
                if dtDays > 0 && snapshot.totalTerabytesWritten >= oldestIn24h.totalTerabytesWritten {
                    let deltaTB = snapshot.totalTerabytesWritten - oldestIn24h.totalTerabytesWritten
                    tbw24h = deltaTB / dtDays
                }
            }
        }

        return HistoryRateMetrics(
            freeSpaceDropGBPerHour: max(0.0, freeSpaceDropGBPerHour),
            terabytesWrittenLast24h: max(0.0, tbw24h)
        )
    }

    /// Computes rolling OLS linear regressions and p95 latency/temperature percentiles (HIST-01).
    /// Memoized per driveKey until new telemetry points arrive, eliminating redundant O(M log M) sorts on every poll.
    func computeRollingForecasts(for snapshot: DiskHealthSnapshot) -> RollingForecastMetrics {
        let nowTs = snapshot.timestamp
        let driveKey = snapshot.driveKey
        let cutoff90d = nowTs - (90.0 * 86400.0)

        lock.lock()
        let inMemorySeries = container.pointsByDriveKey[driveKey] ?? []
        let latestTs = inMemorySeries.last?.timestamp ?? 0
        if let cached = forecastCacheByDriveKey[driveKey],
           cached.lastPointTs == latestTs,
           !inMemorySeries.isEmpty {
            lock.unlock()
            return cached.metrics
        }
        let archiveBuckets = loadArchiveHistoryLocked(for: driveKey, nowTs: nowTs)
        lock.unlock()

        let earliestInMemoryTs = inMemorySeries.first?.timestamp ?? Double.greatestFiniteMagnitude
        let olderArchive = archiveBuckets.filter { $0.timestamp >= cutoff90d && $0.timestamp < earliestInMemoryTs }
        let recentInMemory = inMemorySeries.filter { $0.timestamp >= cutoff90d }
        let series = olderArchive + recentInMemory

        guard !series.isEmpty else { return .zero }

        // OLS regression helper over window: (timestamp, TBW), skipping !smartValid zero-TBW gaps
        func computeOlsSlope(windowSeconds: TimeInterval) -> Double {
            let windowPoints = series.filter { (nowTs - $0.timestamp) <= windowSeconds && $0.totalTerabytesWritten > 0 }
            guard windowPoints.count >= 2,
                  let first = windowPoints.first,
                  let last = windowPoints.last,
                  (last.timestamp - first.timestamp) >= 3600.0 else {
                return snapshot.dailyTerabytesWritten
            }

            var sumX: Double = 0.0
            var sumY: Double = 0.0
            let t0 = first.timestamp

            for p in windowPoints {
                sumX += (p.timestamp - t0) / 86400.0
                sumY += p.totalTerabytesWritten
            }

            let n = Double(windowPoints.count)
            let meanX = sumX / n
            let meanY = sumY / n

            var numerator: Double = 0.0
            var denominator: Double = 0.0

            for p in windowPoints {
                let dx = ((p.timestamp - t0) / 86400.0) - meanX
                let dy = p.totalTerabytesWritten - meanY
                numerator += dx * dy
                denominator += dx * dx
            }

            if denominator > 0.000001 {
                let slope = numerator / denominator
                return max(0.0, slope)
            }

            let dtDays = (last.timestamp - first.timestamp) / 86400.0
            return max(0.0, (last.totalTerabytesWritten - first.totalTerabytesWritten) / dtDays)
        }

        let rolling7d = computeOlsSlope(windowSeconds: 7 * 86400)
        let rolling30d = computeOlsSlope(windowSeconds: 30 * 86400)

        // Percentiles: p95 of write latency and positive operating temperature
        let writeLatencies = series.map(\.avgWriteLatencyMs).sorted()
        let p95Lat: Double = {
            guard !writeLatencies.isEmpty else { return snapshot.avgWriteLatencyMs }
            let idx = min(writeLatencies.count - 1, Int(Double(writeLatencies.count - 1) * 0.95))
            return writeLatencies[idx]
        }()

        let temps = series.map(\.temperatureCelsius).filter { $0 > 0 }.sorted()
        let p95Tmp: Int = {
            guard !temps.isEmpty else { return snapshot.temperatureCelsius }
            let idx = min(temps.count - 1, Int(Double(temps.count - 1) * 0.95))
            return temps[idx]
        }()

        let metrics = RollingForecastMetrics(
            rolling7dTBPerDay: rolling7d,
            rolling30dTBPerDay: rolling30d,
            p95WriteLatencyMs: p95Lat,
            p95TempCelsius: p95Tmp
        )
        lock.lock()
        forecastCacheByDriveKey[driveKey] = (latestTs, metrics)
        lock.unlock()
        return metrics
    }

    private func updateArchiveBucketLocked(forKey key: String, point: TelemetryHistoryPoint, nowTs: TimeInterval) {
        guard var buckets = archiveHourlyByDriveKey[key] else { return }
        let cutoffTs = nowTs - (90.0 * 86400.0)
        if let first = buckets.first, first.timestamp < cutoffTs {
            buckets.removeAll { $0.timestamp < cutoffTs }
        }
        let bucketHour = Int64(point.timestamp / 3600.0)
        if let last = buckets.last, Int64(last.timestamp / 3600.0) == bucketHour {
            buckets[buckets.count - 1] = point
        } else {
            buckets.append(point)
        }
        archiveHourlyByDriveKey[key] = buckets
    }

    /// Reads a JSONL file as raw bytes and decodes line-by-line so one corrupt/non-UTF-8 byte never breaks the archive.
    private static func readArchiveLinesLossy(atPath filePath: String) -> [Data] {
        guard let rawData = try? Data(contentsOf: URL(fileURLWithPath: filePath)), !rawData.isEmpty else {
            return []
        }
        var lines: [Data] = []
        rawData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            var lineStart = 0
            for i in 0..<count {
                if base[i] == 0x0A { // '\n'
                    if i > lineStart {
                        lines.append(Data(bytes: base.advanced(by: lineStart), count: i - lineStart))
                    }
                    lineStart = i + 1
                }
            }
            if lineStart < count {
                lines.append(Data(bytes: base.advanced(by: lineStart), count: count - lineStart))
            }
        }
        return lines
    }

    private func parseArchiveBucketsFromDisk(filePath: String, nowTs: TimeInterval) -> [TelemetryHistoryPoint] {
        let cutoffTs = nowTs - (90.0 * 86400.0)
        let rawLines = Self.readArchiveLinesLossy(atPath: filePath)
        guard !rawLines.isEmpty else { return [] }

        let decoder = JSONDecoder()
        var byHour: [Int64: TelemetryHistoryPoint] = [:]
        for lineData in rawLines {
            guard let point = try? decoder.decode(TelemetryHistoryPoint.self, from: lineData),
                  point.timestamp >= cutoffTs else { continue }
            let bucket = Int64(point.timestamp / 3600.0)
            byHour[bucket] = point
        }
        return byHour.values.sorted { $0.timestamp < $1.timestamp }
    }

    private func loadArchiveHistoryLocked(for driveKey: String, nowTs: TimeInterval) -> [TelemetryHistoryPoint] {
        let cutoffTs = nowTs - (90.0 * 86400.0)
        if var cached = archiveHourlyByDriveKey[driveKey] {
            if let first = cached.first, first.timestamp < cutoffTs {
                cached.removeAll { $0.timestamp < cutoffTs }
                archiveHourlyByDriveKey[driveKey] = cached
            }
            return cached
        }
        let sanitizedKey = sanitizeArchiveKey(driveKey)
        let filePath = "\(archiveDirectoryPath)/\(sanitizedKey).jsonl"
        let sorted = parseArchiveBucketsFromDisk(filePath: filePath, nowTs: nowTs)
        archiveHourlyByDriveKey[driveKey] = sorted
        return sorted
    }

    /// Appends a compact JSON record to the 90-day archive file `<historyDir>/<driveKey>.jsonl`.
    func appendArchiveRecord(snapshot: DiskHealthSnapshot) {
        let point = TelemetryHistoryPoint(
            timestamp: snapshot.timestamp,
            overallSeverity: snapshot.overallSeverity,
            healthScore: snapshot.healthScore,
            temperatureCelsius: snapshot.temperatureCelsius,
            freeBytes: snapshot.freeBytes,
            usedPercent: snapshot.usedPercent,
            totalTerabytesWritten: snapshot.totalTerabytesWritten,
            avgReadLatencyMs: snapshot.avgReadLatencyMs,
            avgWriteLatencyMs: snapshot.avgWriteLatencyMs
        )
        lock.lock()
        defer { lock.unlock() }
        updateArchiveBucketLocked(forKey: snapshot.driveKey, point: point, nowTs: snapshot.timestamp)
        forecastCacheByDriveKey.removeValue(forKey: snapshot.driveKey)
        appendArchiveRecordLocked(snapshot: snapshot, point: point)
    }

    private static func withArchiveFileLock<T>(forArchivePath filePath: String, _ body: () -> T) -> T {
        let lockPath = "\(filePath).lock"
        let lockFd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if lockFd >= 0 {
            _ = flock(lockFd, LOCK_EX)
        }
        defer {
            if lockFd >= 0 {
                _ = flock(lockFd, LOCK_UN)
                close(lockFd)
            }
        }
        return body()
    }

    private func appendArchiveRecordLocked(snapshot: DiskHealthSnapshot, point: TelemetryHistoryPoint) {
        let sanitizedKey = sanitizeArchiveKey(snapshot.driveKey)
        let dir = archiveDirectoryPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        let filePath = "\(dir)/\(sanitizedKey).jsonl"

        let encoder = JSONEncoder()
        guard var lineData = try? encoder.encode(point) else { return }
        lineData.append(0x0A) // '\n'

        Self.withArchiveFileLock(forArchivePath: filePath) {
            let fd = open(filePath, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 {
                _ = fchmod(fd, 0o600)
                let startOffset = lseek(fd, 0, SEEK_END)
                var wroteAll = true
                lineData.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    var written = 0
                    while written < rawBuf.count {
                        let rc = write(fd, base.advanced(by: written), rawBuf.count - written)
                        if rc > 0 {
                            written += rc
                        } else if rc < 0 && errno == EINTR {
                            continue
                        } else {
                            wroteAll = false
                            break
                        }
                    }
                }
                if !wroteAll && startOffset >= 0 {
                    // Roll back partial JSON fragment so archive never corrupts adjacent records
                    _ = ftruncate(fd, startOffset)
                }
                close(fd)
            }
        }

        let lastPrune = lastPruneAttemptByKey[snapshot.driveKey] ?? 0
        if (snapshot.timestamp - lastPrune) >= 86400.0,
           let attrs = try? FileManager.default.attributesOfItem(atPath: filePath),
           let size = attrs[.size] as? UInt64,
           size > 512 * 1024 {
            lastPruneAttemptByKey[snapshot.driveKey] = snapshot.timestamp
            let targetFile = filePath
            let ts = snapshot.timestamp
            // Offload heavy archive rewrite onto serial prune queue off TelemetryHistoryStore.lock and engineLock
            archivePruneQueue.async { [weak self] in
                self?.pruneArchiveFileIfNeeded(filePath: targetFile, nowTs: ts, minSizeBytes: 128 * 1024)
            }
        }
    }

    /// Prunes JSONL archive entries older than 90 days and writes back atomically with 0600 permissions.
    func pruneArchiveFileIfNeeded(filePath: String, nowTs: TimeInterval, minSizeBytes: UInt64 = 128 * 1024) {
        Self.withArchiveFileLock(forArchivePath: filePath) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: filePath),
                  let size = attrs[.size] as? UInt64, size > minSizeBytes else { return }

            let rawLines = Self.readArchiveLinesLossy(atPath: filePath)
            guard !rawLines.isEmpty else { return }

            let cutoffTs = nowTs - (90.0 * 86400.0)
            var keptData = Data()
            keptData.reserveCapacity(Int(min(size, 2 * 1024 * 1024)))
            var keptCount = 0
            let decoder = JSONDecoder()

            for lineData in rawLines {
                if let point = try? decoder.decode(TelemetryHistoryPoint.self, from: lineData),
                   point.timestamp >= cutoffTs {
                    keptData.append(lineData)
                    keptData.append(0x0A)
                    keptCount += 1
                }
            }

            // Skip disk rewrite when zero entries expired and no malformed lines were dropped
            guard keptCount < rawLines.count else { return }
            _ = AtomicFileWriter.writeRestricted(data: keptData, toPath: filePath, permissions: 0o600)
        }
    }

    /// Clears stored history for testing or user reset.
    func clearAll(persistToDisk: Bool = true) {
        if persistToDisk {
            // Drain any in-flight background archive prunes so deleted JSONL files are never resurrected
            archivePruneQueue.sync {}
        }
        lock.lock()
        defer { lock.unlock() }
        container = TelemetryHistoryContainer()
        archiveHourlyByDriveKey.removeAll()
        forecastCacheByDriveKey.removeAll()
        lastPruneAttemptByKey.removeAll()
        if persistToDisk {
            saveLocked(replaceAll: true)
            let dir = archiveDirectoryPath
            if let files = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for file in files where file.hasSuffix(".jsonl") {
                    let fullPath = "\(dir)/\(file)"
                    Self.withArchiveFileLock(forArchivePath: fullPath) {
                        try? FileManager.default.removeItem(atPath: fullPath)
                    }
                }
            }
        }
    }

    private func saveLocked(replaceAll: Bool = false) {
        let path = historyFilePath
        let lockPath = "\(path).lock"
        let parentDir = (lockPath as NSString).deletingLastPathComponent
        if !parentDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let lockFd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if lockFd >= 0 { _ = flock(lockFd, LOCK_EX) }
        defer {
            if lockFd >= 0 {
                _ = flock(lockFd, LOCK_UN)
                close(lockFd)
            }
        }

        if !replaceAll,
           let diskData = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let onDisk = try? JSONDecoder().decode(TelemetryHistoryContainer.self, from: diskData) {
            for (driveKey, diskPoints) in onDisk.pointsByDriveKey {
                var merged = container.pointsByDriveKey[driveKey] ?? []
                if merged.isEmpty {
                    merged = diskPoints
                } else {
                    var byTs: [Int64: TelemetryHistoryPoint] = [:]
                    for p in diskPoints { byTs[Int64(p.timestamp.rounded())] = p }
                    for p in merged { byTs[Int64(p.timestamp.rounded())] = p }
                    merged = byTs.values.sorted { $0.timestamp < $1.timestamp }
                    if merged.count > Self.maxPointsPerDrive {
                        merged = Array(merged.suffix(Self.maxPointsPerDrive))
                    }
                }
                container.pointsByDriveKey[driveKey] = merged
            }
        }

        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(container) else { return }
        _ = AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600)
    }
}
