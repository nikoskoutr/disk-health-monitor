// ============================================================================
// File: TelemetryHistoryStore.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Thread-safe historical telemetry ring buffer persisted to history.json
//          (0600) enabling rate-of-change automation rules and UI sparklines.
// Concurrency: Synchronized via NSLock (leaf lock).
// ============================================================================

import Foundation

/// Optional acquisition metadata captured alongside a `DiskHealthSnapshot`
/// so archive rows distinguish live, valid, and session-scoped telemetry from legacy or idle samples.
struct TelemetrySampleMetadata: Sendable, Equatable {
    var intervalDurationSeconds: TimeInterval? = nil
    var intervalReadOps: UInt64? = nil
    var intervalWriteOps: UInt64? = nil
    var readThroughputValid: Bool? = nil
    var writeThroughputValid: Bool? = nil
    var sessionId: String? = nil
    var wearSupported: Bool? = nil
    var probeFailed: Bool? = nil
    var hidTemperatureValid: Bool? = nil

    init(
        intervalDurationSeconds: TimeInterval? = nil,
        intervalReadOps: UInt64? = nil,
        intervalWriteOps: UInt64? = nil,
        readThroughputValid: Bool? = nil,
        writeThroughputValid: Bool? = nil,
        sessionId: String? = nil,
        wearSupported: Bool? = nil,
        probeFailed: Bool? = nil,
        hidTemperatureValid: Bool? = nil
    ) {
        self.intervalDurationSeconds = intervalDurationSeconds
        self.intervalReadOps = intervalReadOps
        self.intervalWriteOps = intervalWriteOps
        self.readThroughputValid = readThroughputValid
        self.writeThroughputValid = writeThroughputValid
        self.sessionId = sessionId
        self.wearSupported = wearSupported
        self.probeFailed = probeFailed
        self.hidTemperatureValid = hidTemperatureValid
    }
}

/// Single time-series telemetry rollup point for a monitored physical drive.
struct TelemetryHistoryPoint: Codable, Sendable, Equatable, Identifiable {
    static let minLatencyOps: UInt64 = 50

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

    // v3.8 optional comparable telemetry fields (decoded via decodeIfPresent; nil on legacy Build 19/20 rows)
    var smartFreshness: SmartFreshness? = nil
    var temperatureValid: Bool? = nil
    var temperatureFromHid: Bool? = nil
    var readThroughputMBps: Double? = nil
    var writeThroughputMBps: Double? = nil
    var intervalDurationSeconds: TimeInterval? = nil
    var intervalReadOps: UInt64? = nil
    var intervalWriteOps: UInt64? = nil
    var percentageUsed: UInt8? = nil
    var sessionId: String? = nil
    var probeFailed: Bool? = nil
    // Per-metric ops/sec rates preserved across same-hour merges when older/newer intervals differ in duration
    var readLatencyOpsPerSec: Double? = nil
    var writeLatencyOpsPerSec: Double? = nil
    var readThroughputOpsPerSec: Double? = nil
    var writeThroughputOpsPerSec: Double? = nil

    // A merged bucket may carry a valid reading from an earlier sample in the same hour.
    var temperatureSampleTime: TimeInterval? = nil

    private enum CodingKeys: String, CodingKey {
        case timestamp, overallSeverity, healthScore, temperatureCelsius
        case freeBytes, usedPercent, totalTerabytesWritten
        case avgReadLatencyMs, avgWriteLatencyMs
        case smartFreshness, temperatureValid, temperatureFromHid, temperatureSampleTime
        case readThroughputMBps, writeThroughputMBps
        case intervalDurationSeconds, intervalReadOps, intervalWriteOps
        case percentageUsed, sessionId, probeFailed
        case readLatencyOpsPerSec, writeLatencyOpsPerSec
        case readThroughputOpsPerSec, writeThroughputOpsPerSec
    }
}

extension TelemetryHistoryPoint {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try c.decode(TimeInterval.self, forKey: .timestamp)
        overallSeverity = try c.decode(HealthSeverity.self, forKey: .overallSeverity)
        healthScore = try c.decode(Int.self, forKey: .healthScore)
        temperatureCelsius = try c.decode(Int.self, forKey: .temperatureCelsius)
        freeBytes = try c.decode(UInt64.self, forKey: .freeBytes)
        usedPercent = try c.decode(Double.self, forKey: .usedPercent)
        totalTerabytesWritten = try c.decode(Double.self, forKey: .totalTerabytesWritten)
        avgReadLatencyMs = try c.decode(Double.self, forKey: .avgReadLatencyMs)
        avgWriteLatencyMs = try c.decode(Double.self, forKey: .avgWriteLatencyMs)
        smartFreshness = try c.decodeIfPresent(SmartFreshness.self, forKey: .smartFreshness)
        temperatureValid = try c.decodeIfPresent(Bool.self, forKey: .temperatureValid)
        temperatureSampleTime = try c.decodeIfPresent(TimeInterval.self, forKey: .temperatureSampleTime)
        temperatureFromHid = try c.decodeIfPresent(Bool.self, forKey: .temperatureFromHid)
        readThroughputMBps = try c.decodeIfPresent(Double.self, forKey: .readThroughputMBps)
        writeThroughputMBps = try c.decodeIfPresent(Double.self, forKey: .writeThroughputMBps)
        intervalDurationSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .intervalDurationSeconds)
        intervalReadOps = try c.decodeIfPresent(UInt64.self, forKey: .intervalReadOps)
        intervalWriteOps = try c.decodeIfPresent(UInt64.self, forKey: .intervalWriteOps)
        percentageUsed = try c.decodeIfPresent(UInt8.self, forKey: .percentageUsed)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        probeFailed = try c.decodeIfPresent(Bool.self, forKey: .probeFailed)
        readLatencyOpsPerSec = try c.decodeIfPresent(Double.self, forKey: .readLatencyOpsPerSec)
        writeLatencyOpsPerSec = try c.decodeIfPresent(Double.self, forKey: .writeLatencyOpsPerSec)
        readThroughputOpsPerSec = try c.decodeIfPresent(Double.self, forKey: .readThroughputOpsPerSec)
        writeThroughputOpsPerSec = try c.decodeIfPresent(Double.self, forKey: .writeThroughputOpsPerSec)
    }

    private static func computeOpsPerSec(ops: UInt64?, duration: TimeInterval?) -> Double? {
        guard let ops, let dt = duration, dt.isFinite, dt > 0 else { return nil }
        let rate = Double(ops) / dt
        return (rate.isFinite && rate >= 0) ? rate : nil
    }

    var effectiveReadLatencyOpsPerSec: Double? {
        guard isReadLatencyEligible else { return nil }
        if let rate = readLatencyOpsPerSec {
            return (rate.isFinite && rate >= 0) ? rate : nil
        }
        return Self.computeOpsPerSec(ops: intervalReadOps, duration: intervalDurationSeconds)
    }

    var effectiveWriteLatencyOpsPerSec: Double? {
        guard isWriteLatencyEligible else { return nil }
        if let rate = writeLatencyOpsPerSec {
            return (rate.isFinite && rate >= 0) ? rate : nil
        }
        return Self.computeOpsPerSec(ops: intervalWriteOps, duration: intervalDurationSeconds)
    }

    var effectiveReadThroughputOpsPerSec: Double? {
        if let rate = readThroughputOpsPerSec {
            return (rate.isFinite && rate >= 0) ? rate : nil
        }
        return Self.computeOpsPerSec(ops: intervalReadOps, duration: intervalDurationSeconds)
    }

    var effectiveWriteThroughputOpsPerSec: Double? {
        if let rate = writeThroughputOpsPerSec {
            return (rate.isFinite && rate >= 0) ? rate : nil
        }
        return Self.computeOpsPerSec(ops: intervalWriteOps, duration: intervalDurationSeconds)
    }

    static func utcHourBucket(for timestamp: TimeInterval) -> Int64 {
        guard timestamp.isFinite else { return 0 }
        let scaled = floor(timestamp / 3600.0)
        guard scaled.isFinite,
              scaled >= Double(Int64.min),
              scaled <= Double(Int64.max - 1024) else { return 0 }
        return Int64(scaled)
    }

    static func utcDayBucket(for timestamp: TimeInterval) -> Int64 {
        guard timestamp.isFinite else { return 0 }
        let scaled = floor(timestamp / 86_400.0)
        guard scaled.isFinite,
              scaled >= Double(Int64.min),
              scaled <= Double(Int64.max - 1024) else { return 0 }
        return Int64(scaled)
    }

    var isProbeFailed: Bool {
        probeFailed == true
    }

    var hasValidIntervalDuration: Bool {
        guard let dt = intervalDurationSeconds else { return false }
        return dt.isFinite && dt > 0
    }

    var isTemperatureEligible: Bool {
        !isProbeFailed && temperatureValid == true && (smartFreshness != .cached || temperatureFromHid == true)
    }

    var eligibleTemperatureTime: TimeInterval? {
        let time = temperatureSampleTime ?? timestamp
        guard isTemperatureEligible, time.isFinite, time <= timestamp,
              Self.utcHourBucket(for: time) == Self.utcHourBucket(for: timestamp),
              (-40...150).contains(temperatureCelsius) else { return nil }
        return time
    }

    var isSmartEligible: Bool {
        !isProbeFailed && smartFreshness == .live
    }

    var isReadThroughputEligible: Bool {
        guard !isProbeFailed, hasValidIntervalDuration, let mbps = readThroughputMBps else { return false }
        return mbps.isFinite && mbps >= 0
    }

    var isWriteThroughputEligible: Bool {
        guard !isProbeFailed, hasValidIntervalDuration, let mbps = writeThroughputMBps else { return false }
        return mbps.isFinite && mbps >= 0
    }

    var isReadLatencyEligible: Bool {
        !isProbeFailed && hasValidIntervalDuration && (intervalReadOps ?? 0) >= Self.minLatencyOps && avgReadLatencyMs.isFinite && avgReadLatencyMs >= 0
    }

    var isWriteLatencyEligible: Bool {
        !isProbeFailed && hasValidIntervalDuration && (intervalWriteOps ?? 0) >= Self.minLatencyOps && avgWriteLatencyMs.isFinite && avgWriteLatencyMs >= 0
    }

    var isComparable: Bool {
        isTemperatureEligible ||
        isSmartEligible ||
        isReadThroughputEligible ||
        isWriteThroughputEligible ||
        isReadLatencyEligible ||
        isWriteLatencyEligible
    }

    /// Constructs a history point from a snapshot and optional interval/acquisition metadata.
    static func from(snapshot: DiskHealthSnapshot, metadata: TelemetrySampleMetadata? = nil) -> TelemetryHistoryPoint {
        let failed = snapshot.isControllerUnresponsive || (metadata?.probeFailed == true)
        let hidTempValid = !failed && (metadata?.hidTemperatureValid == true)
        let tempValid: Bool = {
            if failed { return false }
            if hidTempValid { return true }
            if snapshot.smartFreshness == .cached { return false }
            return snapshot.temperatureValid
        }()
        let validDt: TimeInterval? = {
            if failed { return nil }
            guard let dt = metadata?.intervalDurationSeconds, dt.isFinite, dt > 0 else { return nil }
            return dt
        }()
        let readOps: UInt64? = (!failed && validDt != nil) ? metadata?.intervalReadOps : nil
        let writeOps: UInt64? = (!failed && validDt != nil) ? metadata?.intervalWriteOps : nil
        let readMBps: Double? = {
            guard !failed, validDt != nil, metadata?.readThroughputValid == true,
                  snapshot.readThroughputMBps.isFinite, snapshot.readThroughputMBps >= 0 else { return nil }
            return snapshot.readThroughputMBps
        }()
        let writeMBps: Double? = {
            guard !failed, validDt != nil, metadata?.writeThroughputValid == true,
                  snapshot.writeThroughputMBps.isFinite, snapshot.writeThroughputMBps >= 0 else { return nil }
            return snapshot.writeThroughputMBps
        }()
        let wearSupported = !failed && snapshot.smartValid && snapshot.smartFreshness == .live && snapshot.smartSourceType == 1 && (metadata?.wearSupported ?? true)
        let pctUsed: UInt8? = wearSupported ? snapshot.percentageUsed : nil
        let smartFresh: SmartFreshness? = failed ? .unavailable : snapshot.smartFreshness

        let readOpsPerSec = Self.computeOpsPerSec(ops: readOps, duration: validDt)
        let writeOpsPerSec = Self.computeOpsPerSec(ops: writeOps, duration: validDt)
        let readLatValid = snapshot.avgReadLatencyMs.isFinite && snapshot.avgReadLatencyMs >= 0
        let writeLatValid = snapshot.avgWriteLatencyMs.isFinite && snapshot.avgWriteLatencyMs >= 0
        let readLatEligible = !failed && validDt != nil && (readOps ?? 0) >= Self.minLatencyOps && readLatValid
        let writeLatEligible = !failed && validDt != nil && (writeOps ?? 0) >= Self.minLatencyOps && writeLatValid

        return TelemetryHistoryPoint(
            timestamp: snapshot.timestamp,
            overallSeverity: snapshot.overallSeverity,
            healthScore: snapshot.healthScore,
            temperatureCelsius: snapshot.temperatureCelsius,
            freeBytes: snapshot.freeBytes,
            usedPercent: snapshot.usedPercent,
            totalTerabytesWritten: snapshot.totalTerabytesWritten,
            avgReadLatencyMs: readLatValid ? snapshot.avgReadLatencyMs : -1.0,
            avgWriteLatencyMs: writeLatValid ? snapshot.avgWriteLatencyMs : -1.0,
            smartFreshness: smartFresh,
            temperatureValid: tempValid,
            temperatureFromHid: hidTempValid ? true : nil,
            readThroughputMBps: readMBps,
            writeThroughputMBps: writeMBps,
            intervalDurationSeconds: validDt,
            intervalReadOps: readOps,
            intervalWriteOps: writeOps,
            percentageUsed: pctUsed,
            sessionId: metadata?.sessionId,
            probeFailed: failed ? true : nil,
            readLatencyOpsPerSec: readLatEligible ? readOpsPerSec : nil,
            writeLatencyOpsPerSec: writeLatEligible ? writeOpsPerSec : nil,
            readThroughputOpsPerSec: readMBps != nil ? readOpsPerSec : nil,
            writeThroughputOpsPerSec: writeMBps != nil ? writeOpsPerSec : nil
        )
    }

    /// Merges two samples within the same UTC hour bucket using the latest eligible sample per metric.
    /// Session-relative I/O metrics are never carried across distinct non-nil `sessionId` values.
    static func mergeHourlyBucket(existing: TelemetryHistoryPoint, incoming: TelemetryHistoryPoint) -> TelemetryHistoryPoint {
        let (older, newer) = incoming.timestamp >= existing.timestamp ? (existing, incoming) : (incoming, existing)
        if older.isProbeFailed && !newer.isProbeFailed { return newer }
        if !older.isProbeFailed && newer.isProbeFailed { return older }
        if older.isProbeFailed && newer.isProbeFailed { return newer }

        let sessionChanged = (older.sessionId != nil && newer.sessionId != nil && older.sessionId != newer.sessionId)

        let smartFresh: SmartFreshness?
        let totalTBW: Double
        let pctUsed: UInt8?
        if newer.isSmartEligible {
            smartFresh = newer.smartFreshness
            totalTBW = newer.totalTerabytesWritten
            pctUsed = newer.percentageUsed
        } else if older.isSmartEligible {
            smartFresh = older.smartFreshness
            totalTBW = older.totalTerabytesWritten
            pctUsed = older.percentageUsed
        } else {
            smartFresh = (!newer.isTemperatureEligible && older.isTemperatureEligible)
                ? older.smartFreshness
                : newer.smartFreshness
            totalTBW = newer.totalTerabytesWritten
            pctUsed = newer.percentageUsed
        }

        let tempValid: Bool?
        let tempC: Int
        let tempFromHid: Bool?
        if newer.isTemperatureEligible {
            tempValid = true
            tempC = newer.temperatureCelsius
            tempFromHid = newer.temperatureFromHid
        } else if older.isTemperatureEligible {
            tempValid = true
            tempC = older.temperatureCelsius
            tempFromHid = older.temperatureFromHid
        } else {
            tempValid = newer.temperatureValid
            tempC = newer.temperatureCelsius
            tempFromHid = newer.temperatureFromHid
        }

        let mergedSessionId: String?
        let readLat: Double
        let readOps: UInt64?
        let writeLat: Double
        let writeOps: UInt64?
        let readMBps: Double?
        let writeMBps: Double?
        let intervalDt: TimeInterval?
        let readLatOpsPerSec: Double?
        let writeLatOpsPerSec: Double?
        let readThrOpsPerSec: Double?
        let writeThrOpsPerSec: Double?

        if sessionChanged {
            mergedSessionId = newer.sessionId
            readLat = newer.avgReadLatencyMs
            readOps = newer.intervalReadOps
            writeLat = newer.avgWriteLatencyMs
            writeOps = newer.intervalWriteOps
            readMBps = newer.readThroughputMBps
            writeMBps = newer.writeThroughputMBps
            intervalDt = newer.intervalDurationSeconds
            readLatOpsPerSec = newer.isReadLatencyEligible ? newer.effectiveReadLatencyOpsPerSec : nil
            writeLatOpsPerSec = newer.isWriteLatencyEligible ? newer.effectiveWriteLatencyOpsPerSec : nil
            readThrOpsPerSec = newer.isReadThroughputEligible ? newer.effectiveReadThroughputOpsPerSec : nil
            writeThrOpsPerSec = newer.isWriteThroughputEligible ? newer.effectiveWriteThroughputOpsPerSec : nil
        } else {
            var keptOlderIo = false
            let readOpsFromNewer: Bool
            let writeOpsFromNewer: Bool
            let readThrFromOlder: Bool
            let writeThrFromOlder: Bool

            if newer.isReadLatencyEligible {
                readLat = newer.avgReadLatencyMs
                readOps = newer.intervalReadOps
                readLatOpsPerSec = newer.effectiveReadLatencyOpsPerSec
                readOpsFromNewer = true
            } else if older.isReadLatencyEligible {
                readLat = older.avgReadLatencyMs
                readOps = older.intervalReadOps
                readLatOpsPerSec = older.effectiveReadLatencyOpsPerSec
                readOpsFromNewer = false
                keptOlderIo = true
            } else {
                readLat = newer.avgReadLatencyMs
                readOps = newer.intervalReadOps
                readLatOpsPerSec = nil
                readOpsFromNewer = true
            }

            if newer.isWriteLatencyEligible {
                writeLat = newer.avgWriteLatencyMs
                writeOps = newer.intervalWriteOps
                writeLatOpsPerSec = newer.effectiveWriteLatencyOpsPerSec
                writeOpsFromNewer = true
            } else if older.isWriteLatencyEligible {
                writeLat = older.avgWriteLatencyMs
                writeOps = older.intervalWriteOps
                writeLatOpsPerSec = older.effectiveWriteLatencyOpsPerSec
                writeOpsFromNewer = false
                keptOlderIo = true
            } else {
                writeLat = newer.avgWriteLatencyMs
                writeOps = newer.intervalWriteOps
                writeLatOpsPerSec = nil
                writeOpsFromNewer = true
            }

            if newer.isReadThroughputEligible {
                let newerRate = newer.effectiveReadThroughputOpsPerSec
                if newerRate == nil && !readOpsFromNewer {
                    readMBps = nil
                    readThrOpsPerSec = nil
                    readThrFromOlder = false
                } else {
                    readMBps = newer.readThroughputMBps
                    readThrOpsPerSec = newerRate
                    readThrFromOlder = false
                }
            } else if older.isReadThroughputEligible {
                let olderRate = older.effectiveReadThroughputOpsPerSec
                if olderRate == nil && readOpsFromNewer && (newer.intervalReadOps != nil || newer.intervalDurationSeconds != older.intervalDurationSeconds) {
                    readMBps = nil
                    readThrOpsPerSec = nil
                    readThrFromOlder = false
                } else {
                    readMBps = older.readThroughputMBps
                    readThrOpsPerSec = olderRate
                    readThrFromOlder = true
                    keptOlderIo = true
                }
            } else {
                readMBps = newer.readThroughputMBps
                readThrOpsPerSec = nil
                readThrFromOlder = false
            }

            if newer.isWriteThroughputEligible {
                let newerRate = newer.effectiveWriteThroughputOpsPerSec
                if newerRate == nil && !writeOpsFromNewer {
                    writeMBps = nil
                    writeThrOpsPerSec = nil
                    writeThrFromOlder = false
                } else {
                    writeMBps = newer.writeThroughputMBps
                    writeThrOpsPerSec = newerRate
                    writeThrFromOlder = false
                }
            } else if older.isWriteThroughputEligible {
                let olderRate = older.effectiveWriteThroughputOpsPerSec
                if olderRate == nil && writeOpsFromNewer && (newer.intervalWriteOps != nil || newer.intervalDurationSeconds != older.intervalDurationSeconds) {
                    writeMBps = nil
                    writeThrOpsPerSec = nil
                    writeThrFromOlder = false
                } else {
                    writeMBps = older.writeThroughputMBps
                    writeThrOpsPerSec = olderRate
                    writeThrFromOlder = true
                    keptOlderIo = true
                }
            } else {
                writeMBps = newer.writeThroughputMBps
                writeThrOpsPerSec = nil
                writeThrFromOlder = false
            }

            if newer.hasValidIntervalDuration {
                intervalDt = newer.intervalDurationSeconds
            } else if keptOlderIo && older.hasValidIntervalDuration {
                intervalDt = older.intervalDurationSeconds
            } else {
                intervalDt = newer.intervalDurationSeconds
            }

            _ = (readThrFromOlder, writeThrFromOlder)
            mergedSessionId = newer.sessionId ?? (keptOlderIo ? older.sessionId : nil)
        }

        return TelemetryHistoryPoint(
            timestamp: newer.timestamp,
            overallSeverity: newer.overallSeverity,
            healthScore: newer.healthScore,
            temperatureCelsius: tempC,
            freeBytes: newer.freeBytes,
            usedPercent: newer.usedPercent,
            totalTerabytesWritten: totalTBW,
            avgReadLatencyMs: readLat,
            avgWriteLatencyMs: writeLat,
            smartFreshness: smartFresh,
            temperatureValid: tempValid,
            temperatureFromHid: tempFromHid,
            readThroughputMBps: readMBps,
            writeThroughputMBps: writeMBps,
            intervalDurationSeconds: intervalDt,
            intervalReadOps: readOps,
            intervalWriteOps: writeOps,
            percentageUsed: pctUsed,
            sessionId: mergedSessionId,
            probeFailed: nil,
            readLatencyOpsPerSec: readLatOpsPerSec,
            writeLatencyOpsPerSec: writeLatOpsPerSec,
            readThroughputOpsPerSec: readThrOpsPerSec,
            writeThroughputOpsPerSec: writeThrOpsPerSec,
            temperatureSampleTime: newer.isTemperatureEligible ? newer.temperatureSampleTime :
                (older.isTemperatureEligible ? (older.temperatureSampleTime ?? older.timestamp) : nil)
        )
    }
}

struct HealthComparison: Equatable, Sendable {
    static let windows = [1, 7, 30, 90]
    let startTime: TimeInterval
    let endTime: TimeInterval
    let startTemperature: Int
    let endTemperature: Int
    var delta: Int { endTemperature - startTemperature }

    static func make(points: [TelemetryHistoryPoint], now: TimeInterval, days: Int) -> Self? {
        guard now.isFinite, windows.contains(days) else { return nil }
        let start = now - Double(days) * 86400
        var first: (time: TimeInterval, value: Int)?
        var last: (time: TimeInterval, value: Int)?
        let firstWindowEnd = min(start + 86400, now - 3600)
        for point in points where point.timestamp >= start && point.timestamp <= now {
            guard let time = point.eligibleTemperatureTime, time >= start else { continue }
            if time < firstWindowEnd, time < (first?.time ?? .infinity) {
                first = (time, point.temperatureCelsius)
            }
            if time >= now - 3600, time > (last?.time ?? -.infinity) {
                last = (time, point.temperatureCelsius)
            }
        }
        guard let first, let last, first.time < last.time else { return nil }
        return Self(startTime: first.time, endTime: last.time,
                    startTemperature: first.value, endTemperature: last.value)
    }
}

/// Hourly evidence used by History, independent of the sparkline range.
struct HealthArchiveSummary: Sendable, Equatable {
    let comparisons: [Int: HealthComparison]
    let p95Temperature: Int?
    let p95WriteLatency: Double?

    init(buckets: [TelemetryHistoryPoint], now: TimeInterval) {
        var results: [Int: HealthComparison] = [:]
        for days in HealthComparison.windows {
            results[days] = HealthComparison.make(points: buckets, now: now, days: days)
        }
        comparisons = results
        let cutoff = now - HistoryTimeRange.ninetyDays.windowSeconds
        var temperatures: [Int] = []
        var latencies: [Double] = []
        for point in buckets where point.timestamp >= cutoff && point.timestamp <= now {
            if let sample = point.eligibleTemperatureTime, sample >= cutoff {
                temperatures.append(point.temperatureCelsius)
            }
            if point.isWriteLatencyEligible { latencies.append(point.avgWriteLatencyMs) }
        }
        p95Temperature = Self.percentile95(temperatures)
        p95WriteLatency = Self.percentile95(latencies)
    }

    private static func percentile95<T: Comparable>(_ values: [T]) -> T? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[Int(Double(values.count - 1) * 0.95)]
    }
}

/// Computed rate-of-change metrics derived from a drive's historical ring buffer.
struct HistoryRateMetrics: Sendable, Equatable {
    let freeSpaceDropGBPerHour: Double
    let terabytesWrittenLast24h: Double

    var hasSpaceBaseline = false
    var hasWriteBaseline = false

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
    static let didClear = Notification.Name("DiskHealthMonitor.historyCleared")
    private var container: TelemetryHistoryContainer
    private var revisions: [String: UInt64] = [:]

    func latestTimestamp(forDriveKey key: String) -> TimeInterval? {
        lock.withLock { container.pointsByDriveKey[key]?.last?.timestamp }
    }

    // Forced backfills and same-timestamp severity transitions can leave the latest timestamp unchanged.
    func revision(forDriveKey key: String) -> UInt64 {
        lock.withLock { revisions[key] ?? 0 }
    }

    private var archiveHourlyByDriveKey: [String: [TelemetryHistoryPoint]] = [:]
    private var archiveClearGeneration: UInt64 = 0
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
        metadata: TelemetrySampleMetadata? = nil,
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

        let point = TelemetryHistoryPoint.from(snapshot: snapshot, metadata: metadata)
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
        revisions[key, default: 0] &+= 1
        let bucketPoint = updateArchiveBucketLocked(forKey: key, point: point, nowTs: snapshot.timestamp) ?? point
        forecastCacheByDriveKey.removeValue(forKey: key)

        if persistToDisk {
            saveLocked(replaceAll: false)
            appendArchiveRecordLocked(snapshot: snapshot, point: bucketPoint)
        }
        return true
    }

    /// Persists in-memory history.json and appends archive records for a batch of recorded snapshots.
    func flushBatch(snapshots: [DiskHealthSnapshot], metadataByDriveKey: [String: TelemetrySampleMetadata] = [:]) {
        guard !snapshots.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        saveLocked()
        for snap in snapshots {
            let bucketHour = TelemetryHistoryPoint.utcHourBucket(for: snap.timestamp)
            let point: TelemetryHistoryPoint
            if let cachedBucket = archiveHourlyByDriveKey[snap.driveKey]?.last(where: { TelemetryHistoryPoint.utcHourBucket(for: $0.timestamp) == bucketHour }) {
                point = cachedBucket
            } else {
                point = TelemetryHistoryPoint.from(snapshot: snap, metadata: metadataByDriveKey[snap.driveKey])
            }
            appendArchiveRecordLocked(snapshot: snap, point: point)
        }
    }

    /// Preloads 90-day hourly archive buckets on a background queue at startup so hot polling loops never do cold disk I/O under locks.
    func preloadArchivesAsync(driveKeys: [String]? = nil, completion: (() -> Void)? = nil) {
        let nowTs = Date().timeIntervalSince1970
        archivePruneQueue.async { [weak self] in
            guard let self = self else {
                completion?()
                return
            }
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
                let startGen = self.archiveClearGeneration
                self.lock.unlock()
                if !alreadyLoaded {
                    let sanitizedKey = self.sanitizeArchiveKey(key)
                    let filePath = "\(self.archiveDirectoryPath)/\(sanitizedKey).jsonl"
                    let buckets = self.parseArchiveBucketsFromDisk(filePath: filePath, nowTs: nowTs)
                    self.lock.lock()
                    if self.archiveHourlyByDriveKey[key] == nil && self.archiveClearGeneration == startGen {
                        self.archiveHourlyByDriveKey[key] = buckets
                        self.forecastCacheByDriveKey.removeValue(forKey: key)
                    }
                    self.lock.unlock()
                }
            }
            completion?()
        }
    }

    /// Returns comparable hourly baseline points in the prior 30 days strictly before the UTC hour containing `before`.
    /// Returns `[]` (calibrating) when the archive cache for `key` is still cold; never performs synchronous disk I/O.
    func baselinePoints(for key: String, before: TimeInterval) -> [TelemetryHistoryPoint] {
        guard before.isFinite else { return [] }
        let currentHourStart = TimeInterval(TelemetryHistoryPoint.utcHourBucket(for: before)) * 3600.0
        let windowStart = currentHourStart - (30.0 * 86_400.0)

        lock.lock()
        guard let cached = archiveHourlyByDriveKey[key] else {
            lock.unlock()
            return []
        }
        let copied = cached.filter { $0.timestamp.isFinite && $0.timestamp >= windowStart && $0.timestamp < currentHourStart }
        lock.unlock()

        var byHour: [Int64: TelemetryHistoryPoint] = [:]
        for point in copied.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard point.isComparable else { continue }
            let hour = TelemetryHistoryPoint.utcHourBucket(for: point.timestamp)
            if let existing = byHour[hour] {
                byHour[hour] = TelemetryHistoryPoint.mergeHourlyBucket(existing: existing, incoming: point)
            } else {
                byHour[hour] = point
            }
        }
        return byHour.keys.sorted().compactMap { byHour[$0] }.filter(\.isComparable)
    }

    /// Returns cached archive + in-memory telemetry points (up to 90 days) for wear forecasting
    /// without performing synchronous cold archive disk I/O on hot paths.
    func wearHistoryPoints(for key: String, upTo nowTs: TimeInterval) -> [TelemetryHistoryPoint] {
        let cutoff = nowTs - (90.0 * 86_400.0)
        lock.lock()
        let inMem = container.pointsByDriveKey[key] ?? []
        let archive = archiveHourlyByDriveKey[key] ?? []
        lock.unlock()

        let earliestInMem = inMem.first?.timestamp ?? Double.greatestFiniteMagnitude
        let older = archive.filter { $0.timestamp >= cutoff && $0.timestamp < earliestInMem && $0.timestamp <= nowTs }
        let recent = inMem.filter { $0.timestamp >= cutoff && $0.timestamp <= nowTs }
        return older + recent
    }

    /// Returns a chronological array of historical telemetry points for a specific drive within `range`,
    /// seamlessly merging 90-day hourly archive buckets with high-resolution ring-buffer samples.
    func series(forDriveKey key: String, range: HistoryTimeRange, nowTs: TimeInterval = Date().timeIntervalSince1970) -> [TelemetryHistoryPoint] {
        let cutoff = nowTs - range.windowSeconds
        lock.lock()
        let inMem = container.pointsByDriveKey[key] ?? []
        let archive = range == .oneHour ? [] : loadArchiveHistoryLocked(for: key, nowTs: nowTs)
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

    func healthArchive(for key: String, now: TimeInterval) -> HealthArchiveSummary {
        lock.lock()
        let buckets = loadArchiveHistoryLocked(for: key, nowTs: now)
        lock.unlock()
        return HealthArchiveSummary(buckets: buckets, now: now)
    }

    /// Computes rate-of-change metrics (GB/hour free space drop over last 60m and 24h TBW burn) for a drive.
    func computeRateMetrics(for snapshot: DiskHealthSnapshot) -> HistoryRateMetrics {
        let nowTs = snapshot.timestamp
        lock.lock()
        let inMem = container.pointsByDriveKey[snapshot.driveKey] ?? []
        let archive = loadArchiveHistoryLocked(for: snapshot.driveKey, nowTs: nowTs)
        lock.unlock()

        // 1. Free Space Drop Rate (GB / hour) over the most recent 1m..60m window (never diluted across 6h)
        var hasSpaceBaseline = false
        var hasWriteBaseline = false
        var freeSpaceDropGBPerHour = 0.0
        if snapshot.isMounted {
            if let baselinePoint = inMem.first(where: { (60...3600).contains(nowTs - $0.timestamp) }) {
                hasSpaceBaseline = !baselinePoint.isProbeFailed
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
            func eligible(_ point: TelemetryHistoryPoint) -> Bool {
                (3600...86400).contains(nowTs - point.timestamp) && point.totalTerabytesWritten > 0
            }
            let archived = archive.first { $0.timestamp < earliestInMem && eligible($0) }
            if let oldestIn24h = archived ?? inMem.first(where: eligible) {
                let dtDays = (nowTs - oldestIn24h.timestamp) / 86400.0
                if dtDays > 0 && snapshot.totalTerabytesWritten >= oldestIn24h.totalTerabytesWritten {
                    hasWriteBaseline = oldestIn24h.isSmartEligible && snapshot.smartFreshness == .live
                    let deltaTB = snapshot.totalTerabytesWritten - oldestIn24h.totalTerabytesWritten
                    tbw24h = deltaTB / dtDays
                }
            }
        }

        return HistoryRateMetrics(
            freeSpaceDropGBPerHour: max(0.0, freeSpaceDropGBPerHour),
            terabytesWrittenLast24h: max(0.0, tbw24h),
            hasSpaceBaseline: hasSpaceBaseline,
            hasWriteBaseline: hasWriteBaseline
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

        // Percentiles: p95 of valid non-negative write latency and positive operating temperature
        let writeLatencies = series.filter { $0.isWriteLatencyEligible }.map(\.avgWriteLatencyMs).sorted()
        let p95Lat: Double = {
            guard !writeLatencies.isEmpty else {
                return (snapshot.avgWriteLatencyMs.isFinite && snapshot.avgWriteLatencyMs >= 0) ? snapshot.avgWriteLatencyMs : 0.0
            }
            let idx = min(writeLatencies.count - 1, Int(Double(writeLatencies.count - 1) * 0.95))
            return writeLatencies[idx]
        }()

        let temps = series.filter { $0.isTemperatureEligible }.map(\.temperatureCelsius).sorted()
        let p95Tmp: Int = {
            guard !temps.isEmpty else { return snapshot.temperatureValid ? snapshot.temperatureCelsius : 0 }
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

    @discardableResult
    private func updateArchiveBucketLocked(forKey key: String, point: TelemetryHistoryPoint, nowTs: TimeInterval) -> TelemetryHistoryPoint? {
        guard var buckets = archiveHourlyByDriveKey[key] else { return nil }
        let cutoffTs = nowTs - (90.0 * 86400.0)
        if let first = buckets.first, first.timestamp < cutoffTs {
            buckets.removeAll { $0.timestamp < cutoffTs }
        }
        let bucketHour = TelemetryHistoryPoint.utcHourBucket(for: point.timestamp)
        let storedPoint: TelemetryHistoryPoint
        if let idx = buckets.lastIndex(where: { TelemetryHistoryPoint.utcHourBucket(for: $0.timestamp) == bucketHour }) {
            storedPoint = TelemetryHistoryPoint.mergeHourlyBucket(existing: buckets[idx], incoming: point)
            buckets[idx] = storedPoint
        } else if let insertIdx = buckets.firstIndex(where: { $0.timestamp > point.timestamp }) {
            buckets.insert(point, at: insertIdx)
            storedPoint = point
        } else {
            buckets.append(point)
            storedPoint = point
        }
        archiveHourlyByDriveKey[key] = buckets
        return storedPoint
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
                  point.timestamp.isFinite,
                  point.timestamp >= cutoffTs else { continue }
            let bucket = TelemetryHistoryPoint.utcHourBucket(for: point.timestamp)
            if let existing = byHour[bucket] {
                byHour[bucket] = TelemetryHistoryPoint.mergeHourlyBucket(existing: existing, incoming: point)
            } else {
                byHour[bucket] = point
            }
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
    func appendArchiveRecord(snapshot: DiskHealthSnapshot, metadata: TelemetrySampleMetadata? = nil) {
        let point = TelemetryHistoryPoint.from(snapshot: snapshot, metadata: metadata)
        lock.lock()
        defer { lock.unlock() }
        let bucketPoint = updateArchiveBucketLocked(forKey: snapshot.driveKey, point: point, nowTs: snapshot.timestamp) ?? point
        revisions[snapshot.driveKey, default: 0] &+= 1
        forecastCacheByDriveKey.removeValue(forKey: snapshot.driveKey)
        appendArchiveRecordLocked(snapshot: snapshot, point: bucketPoint)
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

    /// Prunes JSONL archive entries older than 90 days, compacts same-hour entries to one merged comparable point,
    /// and writes back atomically with 0600 permissions.
    func pruneArchiveFileIfNeeded(filePath: String, nowTs: TimeInterval, minSizeBytes: UInt64 = 128 * 1024) {
        Self.withArchiveFileLock(forArchivePath: filePath) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: filePath),
                  let size = attrs[.size] as? UInt64, size > minSizeBytes else { return }

            let rawLines = Self.readArchiveLinesLossy(atPath: filePath)
            guard !rawLines.isEmpty else { return }

            let cutoffTs = nowTs - (90.0 * 86400.0)
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            var byHour: [Int64: TelemetryHistoryPoint] = [:]

            for lineData in rawLines {
                guard let point = try? decoder.decode(TelemetryHistoryPoint.self, from: lineData),
                      point.timestamp.isFinite,
                      point.timestamp >= cutoffTs else { continue }
                let bucket = TelemetryHistoryPoint.utcHourBucket(for: point.timestamp)
                if let existing = byHour[bucket] {
                    byHour[bucket] = TelemetryHistoryPoint.mergeHourlyBucket(existing: existing, incoming: point)
                } else {
                    byHour[bucket] = point
                }
            }

            // Skip disk rewrite when zero entries expired, no malformed lines were dropped, and no hours merged
            guard byHour.count < rawLines.count else { return }
            var keptData = Data()
            keptData.reserveCapacity(Int(min(size, 2 * 1024 * 1024)))
            for point in byHour.values.sorted(by: { $0.timestamp < $1.timestamp }) {
                if let encoded = try? encoder.encode(point) {
                    keptData.append(encoded)
                    keptData.append(0x0A)
                }
            }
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
        defer {
            lock.unlock()
            NotificationCenter.default.post(name: Self.didClear, object: self)
        }
        revisions.removeAll()
        archiveClearGeneration &+= 1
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
                    struct PointDedupKey: Hashable {
                        let tsSec: Int64
                        let severity: HealthSeverity
                        let sessionId: String?
                    }
                    var byKey: [PointDedupKey: (order: Int, point: TelemetryHistoryPoint)] = [:]
                    var nextOrder = 0
                    for p in diskPoints {
                        let k = PointDedupKey(tsSec: Int64(p.timestamp.rounded()), severity: p.overallSeverity, sessionId: p.sessionId)
                        if let existing = byKey[k] {
                            byKey[k] = (existing.order, p)
                        } else {
                            byKey[k] = (nextOrder, p)
                            nextOrder += 1
                        }
                    }
                    for p in merged {
                        let k = PointDedupKey(tsSec: Int64(p.timestamp.rounded()), severity: p.overallSeverity, sessionId: p.sessionId)
                        if let existing = byKey[k] {
                            byKey[k] = (existing.order, p)
                        } else {
                            byKey[k] = (nextOrder, p)
                            nextOrder += 1
                        }
                    }
                    merged = byKey.values.sorted {
                        if $0.point.timestamp != $1.point.timestamp {
                            return $0.point.timestamp < $1.point.timestamp
                        }
                        return $0.order < $1.order
                    }.map(\.point)
                    if merged.count > Self.maxPointsPerDrive {
                        merged = Array(merged.suffix(Self.maxPointsPerDrive))
                    }
                }
                if container.pointsByDriveKey[driveKey] != merged {
                    revisions[driveKey, default: 0] &+= 1
                    container.pointsByDriveKey[driveKey] = merged
                }
            }
        }

        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(container) else { return }
        _ = AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600)
    }
}

extension WearForecast {
    /// Estimates remaining SSD life from live Native NVMe wear percentage history only.
    /// Collapses to the last valid reading per UTC day, restricts to the monotonic segment
    /// after the latest counter reset, and requires >=7 distinct days and >=2 points change.
    static func estimate(points: [TelemetryHistoryPoint]) -> WearForecast {
        let eligible = points.enumerated()
            .filter { _, p in
                p.timestamp.isFinite &&
                !p.isProbeFailed &&
                p.isSmartEligible &&
                p.percentageUsed != nil
            }
            .sorted { lhs, rhs in
                if lhs.element.timestamp != rhs.element.timestamp {
                    return lhs.element.timestamp < rhs.element.timestamp
                }
                return lhs.offset < rhs.offset
            }

        var byDay: [Int64: (timestamp: TimeInterval, wear: UInt8)] = [:]
        for (_, point) in eligible {
            guard let wear = point.percentageUsed else { continue }
            let day = TelemetryHistoryPoint.utcDayBucket(for: point.timestamp)
            byDay[day] = (timestamp: point.timestamp, wear: wear)
        }

        let dailyPoints = byDay.keys.sorted().compactMap { day in
            byDay[day].map { (day: day, timestamp: $0.timestamp, wear: $0.wear) }
        }
        guard !dailyPoints.isEmpty else {
            return .calibrating
        }

        // Restrict to the monotonic non-decreasing segment starting after the latest reset.
        var segmentStart = 0
        for i in 1..<dailyPoints.count {
            if dailyPoints[i].wear < dailyPoints[i - 1].wear {
                segmentStart = i
            }
        }
        let segment = Array(dailyPoints[segmentStart...])
        guard let first = segment.first, let last = segment.last else {
            return .calibrating
        }

        let evidenceDays = segment.count
        let delta = Double(last.wear) - Double(first.wear)
        let confidence: WearForecastConfidence = {
            guard evidenceDays >= 7 && delta >= 2.0 else { return .none }
            return (evidenceDays >= 21 && delta >= 3.0) ? .high : .limited
        }()

        if last.wear >= 100 {
            return WearForecast(
                status: .depleted,
                daysRemaining: 0.0,
                evidenceDays: evidenceDays,
                percentagePointDelta: max(0.0, delta),
                dailyWearSlopePercent: nil,
                confidence: confidence
            )
        }

        guard evidenceDays >= 7, delta >= 2.0 else {
            return WearForecast(
                status: .calibrating,
                daysRemaining: nil,
                evidenceDays: evidenceDays,
                percentagePointDelta: max(0.0, delta),
                dailyWearSlopePercent: nil,
                confidence: .none
            )
        }

        let t0 = first.timestamp
        let n = Double(segment.count)
        var sumX = 0.0
        var sumY = 0.0
        for pt in segment {
            sumX += (pt.timestamp - t0) / 86_400.0
            sumY += Double(pt.wear)
        }
        let meanX = sumX / n
        let meanY = sumY / n

        var numerator = 0.0
        var denominator = 0.0
        for pt in segment {
            let dx = ((pt.timestamp - t0) / 86_400.0) - meanX
            let dy = Double(pt.wear) - meanY
            numerator += dx * dy
            denominator += dx * dx
        }

        guard denominator > 1e-9, numerator > 0.0 else {
            return WearForecast(
                status: .calibrating,
                daysRemaining: nil,
                evidenceDays: evidenceDays,
                percentagePointDelta: max(0.0, delta),
                dailyWearSlopePercent: nil,
                confidence: .none
            )
        }

        let slope = numerator / denominator
        let remainingPercent = Double(max(0, 100 - Int(last.wear)))
        let daysRemaining = remainingPercent / slope
        guard slope.isFinite, slope > 0.0, daysRemaining.isFinite, daysRemaining >= 0.0 else {
            return WearForecast(
                status: .calibrating,
                daysRemaining: nil,
                evidenceDays: evidenceDays,
                percentagePointDelta: max(0.0, delta),
                dailyWearSlopePercent: nil,
                confidence: .none
            )
        }

        return WearForecast(
            status: .estimated,
            daysRemaining: daysRemaining,
            evidenceDays: evidenceDays,
            percentagePointDelta: delta,
            dailyWearSlopePercent: slope,
            confidence: confidence
        )
    }
}
