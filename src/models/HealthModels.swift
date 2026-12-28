// ============================================================================
// File: HealthModels.swift
// Module: Layer 2 (Infrastructure & Models)
// Purpose: Core domain data structures, health snapshots, fleet aggregations,
//          severity classifications, and thread-safe POSIX formatters.
// Concurrency: Pure Sendable value types and synchronized formatters.
// ============================================================================

import Foundation

// MARK: - Application Version & Architecture Information

#if arch(arm64)
public let kAppArchitecture = "arm64 (Apple Silicon)"
public let kAppArchShort = "arm64"
#elseif arch(x86_64)
public let kAppArchitecture = "x86_64 (Intel)"
public let kAppArchShort = "x86_64"
#else
public let kAppArchitecture = "unknown"
public let kAppArchShort = "unknown"
#endif

public let kAppVersion = "4.0.0"
public let kAppBuildNumber = "22"

// MARK: - Data Models

enum HealthSeverity: String, Codable, Sendable, Equatable {
    case healthy = "HEALTHY"
    case warning = "WARNING"
    case critical = "CRITICAL"

    var emoji: String {
        switch self {
        case .healthy: return "🟢"
        case .warning: return "🟡"
        case .critical: return "🔴"
        }
    }

    var rank: Int {
        switch self {
        case .healthy: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }
}

enum SmartFreshness: String, Codable, Sendable, Equatable {
    case live
    case cached
    case unavailable

    var displayLabel: String {
        switch self {
        case .live: return "Live"
        case .cached: return "Cached"
        case .unavailable: return "Unavailable"
        }
    }
}

enum CanaryStatus: String, Codable, Sendable, Equatable {
    case disabled = "DISABLED"
    case skippedRotational = "SKIPPED_ROTATIONAL"
    case skippedReadOnly = "SKIPPED_READ_ONLY"
    case skippedSleep = "SKIPPED_SLEEP"
    case skippedBusy = "SKIPPED_BUSY"
    case ok = "OK"
    case fallbackReadDir = "FALLBACK_READDIR"
    case failed = "FAILED"

    var hasResult: Bool {
        switch self {
        case .ok, .fallbackReadDir, .failed: return true
        case .disabled, .skippedRotational, .skippedReadOnly, .skippedSleep, .skippedBusy: return false
        }
    }

    var displayLabel: String {
        switch self {
        case .disabled: return "Disabled"
        case .skippedRotational: return "Skipped (Rotational HDD)"
        case .skippedReadOnly: return "Skipped (Read-Only Mount)"
        case .skippedBusy: return "Deferred (Probe Busy or Timed Out)"
        case .skippedSleep: return "Deferred (Sleep / Dark Wake)"
        case .ok: return "Passed"
        case .fallbackReadDir: return "Read-Only Fallback (readdir)"
        case .failed: return "Failed"
        }
    }
}

struct HealthIssue: Codable, Identifiable, Sendable, Equatable {
    var id: String { "\(code):\(detail)" }
    let code: String
    let severity: HealthSeverity
    let title: String
    let detail: String
}

// MARK: - Incident Grouping & Lifecycle Models (v3.8)

enum IncidentCategory: String, Codable, Sendable, Equatable, CaseIterable {
    case connection
    case media
    case surface
    case thermal
    case capacity
    case latency
    case other

    var displayLabel: String {
        switch self {
        case .connection: return "Connection / Transport"
        case .media: return "Media / Flash Integrity"
        case .surface: return "Surface / Filesystem"
        case .thermal: return "Thermal"
        case .capacity: return "Capacity / Space"
        case .latency: return "I/O Latency"
        case .other: return "General Health"
        }
    }

    static func classify(code: String) -> IncidentCategory {
        switch code {
        case "BUS_PHY_ERRORS",
             "USB_LINK_DEGRADED",
             "IO_DRIVER_RETRIES",
             "IO_DRIVER_ERRORS",
             "IO_CONTROLLER_UNRESPONSIVE",
             "NEW_UNSAFE_SHUTDOWN",
             "HW_DISCONNECTED":
            return .connection
        case "MEDIA_ERRORS",
             "SMART_CRITICAL_WARNING",
             "SPARE_CRITICAL",
             "SPARE_WARNING",
             "WEAR_CRITICAL",
             "WEAR_WARNING",
             "ERROR_LOG_INCREASED",
             "ATA_SMART_FAILED",
             "ATA_PENDING_UNCORRECTABLE",
             "ATA_REALLOCATED_SECTORS":
            return .media
        case "SURFACE_READ_ERRORS",
             "CANARY_IO_FAILED",
             "CANARY_HIGH_LATENCY",
             "VOLUME_UNMOUNTED",
             "VOLUME_READONLY",
             "REQUIRED_PATH_MISSING",
             "VOLUME_VERIFY_FAILED":
            return .surface
        case "TEMP_CRITICAL",
             "TEMP_WARNING",
             "TEMP_RAPID_RISE",
             "HOST_THERMAL_CRITICAL":
            return .thermal
        case "DISK_SPACE_CRITICAL",
             "DISK_SPACE_WARNING",
             "APFS_SWAP_PRESSURE":
            return .capacity
        case "IO_LATENCY_CRITICAL",
             "IO_LATENCY_WARNING":
            return .latency
        default:
            return .other
        }
    }
}

struct IncidentContext: Codable, Sendable, Equatable {
    var usbCurrentAvailableMa: UInt32 = 0
    var usbCurrentRequiredMa: UInt32 = 0
    var linkSpeedBps: UInt64 = 0
    var interconnectType: String = ""
    var busErrorCount: UInt32 = 0
    var busResetCount: UInt32 = 0

    var hasPowerBudgetWarning: Bool {
        usbCurrentAvailableMa > 0 && usbCurrentRequiredMa > 0 && usbCurrentRequiredMa > usbCurrentAvailableMa
    }

    static func from(snapshot: DiskHealthSnapshot) -> IncidentContext {
        IncidentContext(
            usbCurrentAvailableMa: snapshot.usbCurrentAvailableMa,
            usbCurrentRequiredMa: snapshot.usbCurrentRequiredMa,
            linkSpeedBps: snapshot.linkSpeedBps,
            interconnectType: snapshot.interconnectType,
            busErrorCount: snapshot.busErrorCount,
            busResetCount: snapshot.busResetCount
        )
    }
}

struct DriveIncident: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let driveKey: String
    let category: IncidentCategory
    let severity: HealthSeverity
    let codes: [String]
    let title: String
    let summary: String
    let suggestions: [String]
}

// MARK: - Actionable Drive Advice & Backup Coverage Models (v3.8)

enum AdvicePriority: Int, Codable, Sendable, Equatable, Comparable {
    case info = 0
    case advisory = 1
    case high = 2
    case urgent = 3

    static func < (lhs: AdvicePriority, rhs: AdvicePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var displayLabel: String {
        switch self {
        case .info: return "Info"
        case .advisory: return "Advisory"
        case .high: return "High"
        case .urgent: return "Urgent"
        }
    }
}

enum AdviceAction: String, Codable, Sendable, Equatable {
    case verifyBackup
    case reviewReplacement
    case checkTransport
    case verifyFilesystem
    case checkThermal
    case checkCapacity
    case checkLatency
    case checkTelemetry
    case monitor

    var displayLabel: String {
        switch self {
        case .verifyBackup: return "Verify backup coverage"
        case .reviewReplacement: return "Review replacement plan"
        case .checkTransport: return "Check cable, port, and power"
        case .verifyFilesystem: return "Inspect volume / filesystem"
        case .checkThermal: return "Monitor temperature and airflow"
        case .checkCapacity: return "Review capacity and free space"
        case .checkLatency: return "Review I/O workload and latency"
        case .checkTelemetry: return "Review telemetry availability"
        case .monitor: return "Continue routine monitoring"
        }
    }

    var sortOrder: Int {
        switch self {
        case .verifyBackup: return 0
        case .reviewReplacement: return 1
        case .checkTransport: return 2
        case .verifyFilesystem: return 3
        case .checkThermal: return 4
        case .checkCapacity: return 5
        case .checkLatency: return 6
        case .checkTelemetry: return 7
        case .monitor: return 8
        }
    }
}

enum BackupCoverageStatus: String, Codable, Sendable, Equatable {
    case unknown
    case unconfigured
    case stale

    var displayLabel: String {
        switch self {
        case .unknown: return "Coverage unknown"
        case .unconfigured: return "Backup unconfigured"
        case .stale: return "Backup stale"
        }
    }
}

enum HostBackupState: String, Codable, Sendable, Equatable {
    case disabled
    case unknown
    case unconfigured
    case stale
    case recent

    var displayLabel: String {
        switch self {
        case .disabled: return "Inspection disabled"
        case .unknown: return "Unknown"
        case .unconfigured: return "Unconfigured"
        case .stale: return "Stale"
        case .recent: return "Recent host backup"
        }
    }
}

struct BackupEvidence: Codable, Sendable, Equatable {
    let hostState: HostBackupState
    let coverage: BackupCoverageStatus
    let latestBackupTimestamp: TimeInterval?
    let ageHours: Double?
    let isExternalTarget: Bool
    let summary: String
}

enum AdviceConfidence: String, Codable, Sendable, Equatable {
    case unavailable
    case limited
    case high

    var displayLabel: String {
        switch self {
        case .unavailable: return "Unavailable"
        case .limited: return "Limited"
        case .high: return "High"
        }
    }
}

struct DriveAdvice: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let priority: AdvicePriority
    let action: AdviceAction
    let title: String
    let reason: String
    let evidence: String
    let uncertainty: String
    let sourceCodes: [String]
    let confidence: AdviceConfidence
    let coverage: BackupCoverageStatus
    let backupEvidence: BackupEvidence?
    let showsMissingSMART: Bool
}

enum IncidentTransitionKind: String, Codable, Sendable, Equatable {
    case opened
    case severityChanged
    case resolved
}

struct ActiveIncidentState: Codable, Sendable, Equatable {
    var category: IncidentCategory
    var codes: [String]
    var severity: HealthSeverity
    var openedAt: TimeInterval
    var lastChangedAt: TimeInterval
}

struct IncidentEvent: Codable, Sendable, Equatable, Identifiable {
    static let retentionSeconds: TimeInterval = 90.0 * 86_400.0
    static let maxEventsPerDrive = 256

    let id: String
    let timestamp: TimeInterval
    let category: IncidentCategory
    let codes: [String]
    let transition: IncidentTransitionKind
    let severity: HealthSeverity

    init(
        timestamp: TimeInterval,
        category: IncidentCategory,
        codes: [String],
        transition: IncidentTransitionKind,
        severity: HealthSeverity
    ) {
        let sortedCodes = Array(Set(codes)).sorted()
        let safeTs = timestamp.isFinite ? timestamp : 0.0
        let tsMs = Int64((safeTs * 1000.0).rounded())
        self.id = "\(category.rawValue)|\(transition.rawValue)|\(severity.rawValue)|\(sortedCodes.joined(separator: ","))|\(tsMs)"
        self.timestamp = safeTs
        self.category = category
        self.codes = sortedCodes
        self.transition = transition
        self.severity = severity
    }

    static func pruneAndCap(_ events: [IncidentEvent], nowTs: TimeInterval? = nil) -> [IncidentEvent] {
        guard !events.isEmpty else { return [] }
        let refNow = nowTs ?? events.map(\.timestamp).max() ?? 0.0
        let cutoff = refNow - retentionSeconds
        var byId: [String: IncidentEvent] = [:]
        byId.reserveCapacity(events.count)
        for ev in events where ev.timestamp.isFinite && ev.timestamp >= cutoff {
            if byId[ev.id] == nil {
                byId[ev.id] = ev
            }
        }
        let sorted = byId.values.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.id < rhs.id
        }
        if sorted.count <= maxEventsPerDrive {
            return sorted
        }
        return Array(sorted.suffix(maxEventsPerDrive))
    }
}

// MARK: - Sustained Change Trend Models (v3.8)

enum TrendState: String, Codable, Sendable, Equatable {
    case calibrating
    case stable
    case degrading

    var displayLabel: String {
        switch self {
        case .calibrating: return "Calibrating"
        case .stable: return "Stable"
        case .degrading: return "Degrading"
        }
    }
}

enum TrendConfidence: String, Codable, Sendable, Equatable {
    case calibrating
    case limited
    case high

    var displayLabel: String {
        switch self {
        case .calibrating: return "Calibrating"
        case .limited: return "Limited"
        case .high: return "High"
        }
    }
}

enum TrendMetric: String, Codable, Sendable, Equatable, CaseIterable {
    case temperature
    case readLatency
    case writeLatency
    case readThroughput
    case writeThroughput

    var displayLabel: String {
        switch self {
        case .temperature: return "Temperature"
        case .readLatency: return "Read Latency"
        case .writeLatency: return "Write Latency"
        case .readThroughput: return "Read Throughput"
        case .writeThroughput: return "Write Throughput"
        }
    }
}

struct MetricTrendResult: Codable, Sendable, Equatable, Identifiable {
    var id: TrendMetric { metric }
    let metric: TrendMetric
    let status: TrendState
    let confidence: TrendConfidence
    let baselineSampleCount: Int
    let baselineDayCount: Int
    let workloadBand: String?
    let median: Double?
    let mad: Double?
    let threshold: Double?
    let recentValues: [Double]
    let detail: String
}

struct TrendAssessment: Codable, Sendable, Equatable {
    let temperature: MetricTrendResult
    let readLatency: MetricTrendResult
    let writeLatency: MetricTrendResult
    let readThroughput: MetricTrendResult
    let writeThroughput: MetricTrendResult

    var allMetrics: [MetricTrendResult] {
        [temperature, readLatency, writeLatency, readThroughput, writeThroughput]
    }

    var degradingMetrics: [MetricTrendResult] {
        allMetrics.filter { $0.status == .degrading }
    }

    var overallStatus: TrendState {
        if allMetrics.contains(where: { $0.status == .degrading }) { return .degrading }
        if allMetrics.contains(where: { $0.status == .stable }) { return .stable }
        return .calibrating
    }

    var overallConfidence: TrendConfidence {
        let assessed = allMetrics.filter { $0.status != .calibrating }
        guard !assessed.isEmpty else { return .calibrating }
        if assessed.contains(where: { $0.confidence == .limited }) { return .limited }
        return .high
    }
}

// MARK: - Qualified Endurance Forecast Models (v3.8)

enum WearForecastStatus: String, Codable, Sendable, Equatable {
    case unavailable
    case calibrating
    case estimated
    case depleted

    var displayLabel: String {
        switch self {
        case .unavailable: return "Unavailable"
        case .calibrating: return "Calibrating"
        case .estimated: return "Estimated"
        case .depleted: return "Depleted"
        }
    }
}

enum WearForecastConfidence: String, Codable, Sendable, Equatable {
    case none
    case limited
    case high

    var displayLabel: String {
        switch self {
        case .none: return "None"
        case .limited: return "Limited"
        case .high: return "High"
        }
    }
}

struct WearForecast: Codable, Sendable, Equatable {
    let status: WearForecastStatus
    let daysRemaining: Double?
    let evidenceDays: Int
    let percentagePointDelta: Double
    let dailyWearSlopePercent: Double?
    let confidence: WearForecastConfidence

    static let unavailable = WearForecast(
        status: .unavailable,
        daysRemaining: nil,
        evidenceDays: 0,
        percentagePointDelta: 0.0,
        dailyWearSlopePercent: nil,
        confidence: .none
    )

    static let calibrating = WearForecast(
        status: .calibrating,
        daysRemaining: nil,
        evidenceDays: 0,
        percentagePointDelta: 0.0,
        dailyWearSlopePercent: nil,
        confidence: .none
    )

    private enum CodingKeys: String, CodingKey {
        case status, daysRemaining, evidenceDays, percentagePointDelta, dailyWearSlopePercent, confidence
    }

    init(
        status: WearForecastStatus,
        daysRemaining: Double?,
        evidenceDays: Int,
        percentagePointDelta: Double,
        dailyWearSlopePercent: Double?,
        confidence: WearForecastConfidence
    ) {
        self.status = status
        if let days = daysRemaining, days.isFinite, days >= 0 {
            self.daysRemaining = days
        } else {
            self.daysRemaining = nil
        }
        self.evidenceDays = max(0, evidenceDays)
        self.percentagePointDelta = (percentagePointDelta.isFinite && percentagePointDelta >= 0) ? percentagePointDelta : 0.0
        if let slope = dailyWearSlopePercent, slope.isFinite, slope > 0 {
            self.dailyWearSlopePercent = slope
        } else {
            self.dailyWearSlopePercent = nil
        }
        self.confidence = confidence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStatus = try c.decodeIfPresent(WearForecastStatus.self, forKey: .status) ?? .unavailable
        let decodedDays = try c.decodeIfPresent(Double.self, forKey: .daysRemaining)
        let decodedEvidence = try c.decodeIfPresent(Int.self, forKey: .evidenceDays) ?? 0
        let decodedDelta = try c.decodeIfPresent(Double.self, forKey: .percentagePointDelta) ?? 0.0
        let decodedSlope = try c.decodeIfPresent(Double.self, forKey: .dailyWearSlopePercent)
        let decodedConfidence = try c.decodeIfPresent(WearForecastConfidence.self, forKey: .confidence) ?? .none
        self.init(
            status: decodedStatus,
            daysRemaining: decodedDays,
            evidenceDays: decodedEvidence,
            percentagePointDelta: decodedDelta,
            dailyWearSlopePercent: decodedSlope,
            confidence: decodedConfidence
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        if let days = daysRemaining, days.isFinite, days >= 0 {
            try c.encode(days, forKey: .daysRemaining)
        } else {
            try c.encodeNil(forKey: .daysRemaining)
        }
        try c.encode(max(0, evidenceDays), forKey: .evidenceDays)
        try c.encode((percentagePointDelta.isFinite && percentagePointDelta >= 0) ? percentagePointDelta : 0.0, forKey: .percentagePointDelta)
        if let slope = dailyWearSlopePercent, slope.isFinite, slope > 0 {
            try c.encode(slope, forKey: .dailyWearSlopePercent)
        } else {
            try c.encodeNil(forKey: .dailyWearSlopePercent)
        }
        try c.encode(confidence, forKey: .confidence)
    }

    var formattedEstimate: String {
        switch status {
        case .unavailable:
            return "Unavailable"
        case .calibrating:
            return "Calibrating"
        case .depleted:
            return "Depleted (< 1% left)"
        case .estimated:
            guard let days = daysRemaining, days.isFinite, days >= 0 else {
                return "Calibrating"
            }
            if days <= 0 {
                return "Depleted (< 1% left)"
            }
            if days >= 3650.0 {
                return "> 10 Years"
            }
            let roundedMonths = Int((days / 30.4375).rounded())
            if roundedMonths >= 12 {
                let years = max(1, Int((days / 365.25).rounded()))
                if years >= 10 {
                    return "~10 Years"
                }
                return years == 1 ? "~1 Year" : "~\(years) Years"
            }
            if roundedMonths < 1 {
                return "< 1 Month"
            }
            return roundedMonths == 1 ? "~1 Month" : "~\(roundedMonths) Months"
        }
    }

    var evidenceLabel: String {
        "\(evidenceDays) day\(evidenceDays == 1 ? "" : "s")"
    }

    var evidenceSummary: String {
        switch status {
        case .unavailable:
            return "Unsupported bus"
        case .calibrating:
            return "\(evidenceLabel) evidence"
        case .depleted:
            return evidenceDays > 0 ? "\(evidenceLabel) evidence" : "Wear limit reached"
        case .estimated:
            return "\(confidence.displayLabel) • \(evidenceLabel)"
        }
    }

    var qualifiedDisplaySummary: String {
        switch status {
        case .unavailable:
            return "Unavailable"
        case .calibrating:
            return "Calibrating (\(evidenceLabel) evidence)"
        case .depleted:
            return evidenceDays > 0
                ? "Depleted (< 1% left) • \(evidenceLabel)"
                : "Depleted (< 1% left)"
        case .estimated:
            return "\(formattedEstimate) (\(confidence.displayLabel) confidence, \(evidenceLabel))"
        }
    }
}

public struct DamagedPhysicalExtent: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(filePath):\(logicalOffset)" }
    public let filePath: String
    public let logicalOffset: UInt64
    public let physicalLbaOffset: UInt64
    public let contiguousBytes: UInt64
    public let errorCode: Int32

    public init(filePath: String, logicalOffset: UInt64, physicalLbaOffset: UInt64, contiguousBytes: UInt64, errorCode: Int32) {
        self.filePath = filePath
        self.logicalOffset = logicalOffset
        self.physicalLbaOffset = physicalLbaOffset
        self.contiguousBytes = contiguousBytes
        self.errorCode = errorCode
    }
}

public struct ApfsVolumeRoleMetrics: Codable, Sendable, Equatable, Identifiable {
    public var id: String { bsdName }
    public let bsdName: String
    public let name: String
    public let role: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let freeBytes: UInt64
    public let isEncrypted: Bool

    public init(bsdName: String, name: String, role: String, totalBytes: UInt64, usedBytes: UInt64, freeBytes: UInt64, isEncrypted: Bool) {
        self.bsdName = bsdName
        self.name = name
        self.role = role
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.freeBytes = freeBytes
        self.isEncrypted = isEncrypted
    }

    public func percentOfContainer(total: UInt64) -> Double {
        total > 0 ? (Double(usedBytes) / Double(total) * 100.0) : 0.0
    }
}

public struct ApfsContainerFleetMetrics: Codable, Sendable, Equatable {
    public let containerBsd: String
    public let totalCapacityBytes: UInt64
    public let freeSpaceBytes: UInt64
    public let volumes: [ApfsVolumeRoleMetrics]

    public var freePercent: Double {
        totalCapacityBytes > 0 ? (Double(freeSpaceBytes) / Double(totalCapacityBytes) * 100.0) : 0.0
    }

    public init(containerBsd: String, totalCapacityBytes: UInt64, freeSpaceBytes: UInt64, volumes: [ApfsVolumeRoleMetrics]) {
        self.containerBsd = containerBsd
        self.totalCapacityBytes = totalCapacityBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.volumes = volumes
    }
}

struct DriveBaselineState: Codable, Sendable, Equatable {
    var bsdName: String = ""
    var serialNumber: String = ""
    var baselineUnsafeShutdowns: UInt64? = nil
    var baselineMediaErrors: UInt64? = nil
    var baselineErrorLogEntries: UInt64? = nil
    var baselineIoReadErrors: UInt64? = nil
    var baselineIoWriteErrors: UInt64? = nil
    var baselineIoReadRetries: UInt64? = nil
    var baselineIoWriteRetries: UInt64? = nil
    var baselineBusErrors: UInt32? = nil
    var baselineBusResets: UInt32? = nil
    var peakTemperatureCelsius: Int = 0
    var lastVerifyTimestamp: TimeInterval = 0
    var lastVerifyResult: String = "Not run yet"
    var lastVerifyOk: Bool = true
    var lastOverallSeverity: String = HealthSeverity.healthy.rawValue
    var consecutiveUnhealthyPolls: Int = 0
    var consecutiveHealthyPolls: Int = 0
    var lastNotifiedSeverity: String = HealthSeverity.healthy.rawValue
    var lastRecoveryTimestamp: TimeInterval = 0
    var wasWritable: Bool? = nil
    var lastAlertedMediaErrors: UInt64? = nil
    var damagedExtents: [DamagedPhysicalExtent] = []
    var baselineAtaReallocatedSectors: UInt64? = nil
    var activeIssueCodes: Set<String> = []
    var firstSeenTimestamp: TimeInterval = 0
    var firstSeenPercentageUsed: UInt8 = 0
    var firstSeenDataUnitsWritten: UInt64 = 0

    init(bsdName: String = "", serialNumber: String = "") {
        self.bsdName = bsdName
        self.serialNumber = serialNumber
    }

    private enum CodingKeys: String, CodingKey {
        case bsdName, serialNumber
        case baselineUnsafeShutdowns, baselineMediaErrors, baselineErrorLogEntries
        case baselineIoReadErrors, baselineIoWriteErrors
        case baselineIoReadRetries, baselineIoWriteRetries
        case baselineBusErrors, baselineBusResets
        case peakTemperatureCelsius, lastVerifyTimestamp, lastVerifyResult, lastVerifyOk
        case lastOverallSeverity
        case consecutiveUnhealthyPolls, consecutiveHealthyPolls, lastNotifiedSeverity
        case lastRecoveryTimestamp, wasWritable
        case lastAlertedMediaErrors, damagedExtents
        case baselineAtaReallocatedSectors, activeIssueCodes
        case firstSeenTimestamp, firstSeenPercentageUsed, firstSeenDataUnitsWritten
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = DriveBaselineState()
        bsdName = try c.decodeIfPresent(String.self, forKey: .bsdName) ?? def.bsdName
        serialNumber = try c.decodeIfPresent(String.self, forKey: .serialNumber) ?? def.serialNumber
        baselineUnsafeShutdowns = try c.decodeIfPresent(UInt64.self, forKey: .baselineUnsafeShutdowns)
        baselineMediaErrors = try c.decodeIfPresent(UInt64.self, forKey: .baselineMediaErrors)
        baselineErrorLogEntries = try c.decodeIfPresent(UInt64.self, forKey: .baselineErrorLogEntries)
        baselineIoReadErrors = try c.decodeIfPresent(UInt64.self, forKey: .baselineIoReadErrors)
        baselineIoWriteErrors = try c.decodeIfPresent(UInt64.self, forKey: .baselineIoWriteErrors)
        baselineIoReadRetries = try c.decodeIfPresent(UInt64.self, forKey: .baselineIoReadRetries)
        baselineIoWriteRetries = try c.decodeIfPresent(UInt64.self, forKey: .baselineIoWriteRetries)
        baselineBusErrors = try c.decodeIfPresent(UInt32.self, forKey: .baselineBusErrors)
        baselineBusResets = try c.decodeIfPresent(UInt32.self, forKey: .baselineBusResets)
        peakTemperatureCelsius = try c.decodeIfPresent(Int.self, forKey: .peakTemperatureCelsius) ?? def.peakTemperatureCelsius
        lastVerifyTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .lastVerifyTimestamp) ?? def.lastVerifyTimestamp
        lastVerifyResult = try c.decodeIfPresent(String.self, forKey: .lastVerifyResult) ?? def.lastVerifyResult
        lastVerifyOk = try c.decodeIfPresent(Bool.self, forKey: .lastVerifyOk) ?? def.lastVerifyOk
        lastOverallSeverity = try c.decodeIfPresent(String.self, forKey: .lastOverallSeverity) ?? def.lastOverallSeverity
        consecutiveUnhealthyPolls = try c.decodeIfPresent(Int.self, forKey: .consecutiveUnhealthyPolls) ?? def.consecutiveUnhealthyPolls
        consecutiveHealthyPolls = try c.decodeIfPresent(Int.self, forKey: .consecutiveHealthyPolls) ?? def.consecutiveHealthyPolls
        lastNotifiedSeverity = try c.decodeIfPresent(String.self, forKey: .lastNotifiedSeverity) ?? def.lastNotifiedSeverity
        lastRecoveryTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .lastRecoveryTimestamp) ?? def.lastRecoveryTimestamp
        wasWritable = try c.decodeIfPresent(Bool.self, forKey: .wasWritable) ?? def.wasWritable
        lastAlertedMediaErrors = try c.decodeIfPresent(UInt64.self, forKey: .lastAlertedMediaErrors)
        damagedExtents = try c.decodeIfPresent([DamagedPhysicalExtent].self, forKey: .damagedExtents) ?? def.damagedExtents
        baselineAtaReallocatedSectors = try c.decodeIfPresent(UInt64.self, forKey: .baselineAtaReallocatedSectors)
        activeIssueCodes = try c.decodeIfPresent(Set<String>.self, forKey: .activeIssueCodes) ?? def.activeIssueCodes
        firstSeenTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .firstSeenTimestamp) ?? def.firstSeenTimestamp
        firstSeenPercentageUsed = try c.decodeIfPresent(UInt8.self, forKey: .firstSeenPercentageUsed) ?? def.firstSeenPercentageUsed
        firstSeenDataUnitsWritten = try c.decodeIfPresent(UInt64.self, forKey: .firstSeenDataUnitsWritten) ?? def.firstSeenDataUnitsWritten
    }
}

struct KnownDriveRecord: Codable, Sendable, Equatable {
    var driveKey: String
    var productName: String
    var serialNumber: String
    var lastMountPoint: String
    var lastBsdName: String
    var lastSeenTimestamp: TimeInterval
    var cleanlyUnmountedAt: TimeInterval? = nil
    var mediaUUID: String? = nil

    init(
        driveKey: String,
        productName: String,
        serialNumber: String,
        lastMountPoint: String,
        lastBsdName: String,
        lastSeenTimestamp: TimeInterval,
        cleanlyUnmountedAt: TimeInterval? = nil,
        mediaUUID: String? = nil
    ) {
        self.driveKey = driveKey
        self.productName = productName
        self.serialNumber = serialNumber
        self.lastMountPoint = lastMountPoint
        self.lastBsdName = lastBsdName
        self.lastSeenTimestamp = lastSeenTimestamp
        self.cleanlyUnmountedAt = cleanlyUnmountedAt
        self.mediaUUID = mediaUUID
    }

    private enum CodingKeys: String, CodingKey {
        case driveKey, productName, serialNumber, lastMountPoint, lastBsdName, lastSeenTimestamp, cleanlyUnmountedAt, mediaUUID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        driveKey = try c.decode(String.self, forKey: .driveKey)
        productName = try c.decode(String.self, forKey: .productName)
        serialNumber = try c.decode(String.self, forKey: .serialNumber)
        lastMountPoint = try c.decode(String.self, forKey: .lastMountPoint)
        lastBsdName = try c.decode(String.self, forKey: .lastBsdName)
        lastSeenTimestamp = try c.decode(TimeInterval.self, forKey: .lastSeenTimestamp)
        cleanlyUnmountedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .cleanlyUnmountedAt)
        mediaUUID = try c.decodeIfPresent(String.self, forKey: .mediaUUID)
    }
}

struct DiskPersistentState: Codable, Sendable, Equatable {
    var schemaVersion: Int = 2
    var monitoredTarget: String = ""
    var drives: [String: DriveBaselineState] = [:]
    var knownDrives: [String: KnownDriveRecord] = [:]
    var lastAlertTimestampByCode: [String: TimeInterval] = [:]
    var lastOverallSeverity: String = HealthSeverity.healthy.rawValue
    var dailySummaryEnabled: Bool = true
    var lastDailySummaryDate: String = ""
    var lastRuleFiredTimestampById: [String: TimeInterval] = [:]
    var consecutiveRuleMatchPollsById: [String: Int] = [:]
    var recentActionExecutions: [ActionExecutionRecord] = []
    var acknowledgedFaults: [String: UInt64] = [:]
    var snoozedAlerts: [String: TimeInterval] = [:]
    var activeIncidentsByDrive: [String: [String: ActiveIncidentState]] = [:]
    var incidentEventsByDrive: [String: [IncidentEvent]] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, monitoredTarget, drives, knownDrives, lastAlertTimestampByCode
        case lastOverallSeverity, dailySummaryEnabled, lastDailySummaryDate
        case lastRuleFiredTimestampById, consecutiveRuleMatchPollsById, recentActionExecutions
        case acknowledgedFaults, snoozedAlerts
        case activeIncidentsByDrive, incidentEventsByDrive
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = DiskPersistentState()
        schemaVersion = max(2, try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1)
        monitoredTarget = try c.decodeIfPresent(String.self, forKey: .monitoredTarget) ?? def.monitoredTarget
        drives = try c.decodeIfPresent([String: DriveBaselineState].self, forKey: .drives) ?? def.drives
        knownDrives = try c.decodeIfPresent([String: KnownDriveRecord].self, forKey: .knownDrives) ?? def.knownDrives
        lastAlertTimestampByCode = try c.decodeIfPresent([String: TimeInterval].self, forKey: .lastAlertTimestampByCode) ?? def.lastAlertTimestampByCode
        lastOverallSeverity = try c.decodeIfPresent(String.self, forKey: .lastOverallSeverity) ?? def.lastOverallSeverity
        dailySummaryEnabled = try c.decodeIfPresent(Bool.self, forKey: .dailySummaryEnabled) ?? def.dailySummaryEnabled
        lastDailySummaryDate = try c.decodeIfPresent(String.self, forKey: .lastDailySummaryDate) ?? def.lastDailySummaryDate
        lastRuleFiredTimestampById = try c.decodeIfPresent([String: TimeInterval].self, forKey: .lastRuleFiredTimestampById) ?? def.lastRuleFiredTimestampById
        consecutiveRuleMatchPollsById = try c.decodeIfPresent([String: Int].self, forKey: .consecutiveRuleMatchPollsById) ?? def.consecutiveRuleMatchPollsById
        recentActionExecutions = try c.decodeIfPresent([ActionExecutionRecord].self, forKey: .recentActionExecutions) ?? def.recentActionExecutions
        acknowledgedFaults = try c.decodeIfPresent([String: UInt64].self, forKey: .acknowledgedFaults) ?? def.acknowledgedFaults
        snoozedAlerts = try c.decodeIfPresent([String: TimeInterval].self, forKey: .snoozedAlerts) ?? def.snoozedAlerts
        activeIncidentsByDrive = try c.decodeIfPresent([String: [String: ActiveIncidentState]].self, forKey: .activeIncidentsByDrive) ?? def.activeIncidentsByDrive
        incidentEventsByDrive = try c.decodeIfPresent([String: [IncidentEvent]].self, forKey: .incidentEventsByDrive) ?? def.incidentEventsByDrive
    }

    func getDriveState(key: String, bsdName: String = "", serial: String = "") -> DriveBaselineState {
        drives[key] ?? DriveBaselineState(bsdName: bsdName, serialNumber: serial)
    }

    mutating func updateDriveState(key: String, _ updater: (inout DriveBaselineState) -> Void) {
        var d = drives[key] ?? DriveBaselineState()
        updater(&d)
        drives[key] = d
    }
}

struct DiskHealthSnapshot: Codable, Sendable, Equatable {
    let timestamp: TimeInterval
    let formattedTime: String
    let formattedShortTime: String
    let overallSeverity: HealthSeverity
    let healthScore: Int
    var issues: [HealthIssue]

    // Hardware & Bus
    let hardwareFound: Bool
    let vendorName: String
    let productName: String
    let productRevision: String
    let bsdName: String
    let serialNumber: String
    let usbSerialNumber: String
    let interconnectType: String
    let protocolType: String
    let isInternal: Bool
    let isRemovable: Bool
    let linkSpeedBps: UInt64
    let linkSpeedFormatted: String

    // Mount & Capacity
    let isMounted: Bool
    let mountPoint: String
    let filesystemType: String
    let isReadOnly: Bool
    let totalBytes: UInt64
    let freeBytes: UInt64
    var purgeableBytes: UInt64 = 0
    let usedBytes: UInt64
    let usedPercent: Double
    let subpathsStatus: [String: Bool]

    // Active Canary
    let canaryOk: Bool
    let canaryLatencyMs: Double
    let canaryError: String

    // NVMe SMART
    let smartValid: Bool
    let criticalWarning: UInt8
    let temperatureCelsius: Int
    var temperatureKelvin: Int = 0
    let peakTemperatureCelsius: Int
    let availableSpare: UInt8
    let availableSpareThreshold: UInt8
    let percentageUsed: UInt8
    let lifeRemainingPercent: Int
    var dataUnitsRead: UInt64 = 0
    var dataUnitsWritten: UInt64 = 0
    let totalTerabytesRead: Double
    let totalTerabytesWritten: Double
    var hostReadCommands: UInt64 = 0
    var hostWriteCommands: UInt64 = 0
    var controllerBusyTime: UInt64 = 0
    let powerCycles: UInt64
    let powerOnHours: UInt64
    let unsafeShutdowns: UInt64
    let mediaErrors: UInt64
    let errorInfoLogEntries: UInt64

    // Block Driver Stats
    let statsValid: Bool
    let sessionBytesRead: UInt64
    let sessionBytesWritten: UInt64
    let operationsRead: UInt64
    let operationsWritten: UInt64
    let errorsRead: UInt64
    let errorsWritten: UInt64
    let retriesRead: UInt64
    let retriesWritten: UInt64
    let avgReadLatencyMs: Double
    let avgWriteLatencyMs: Double
    let readThroughputMBps: Double
    let writeThroughputMBps: Double

    // Volume Verification
    let lastVerifyResult: String
    let lastVerifyOk: Bool

    // Disambiguated Identity
    var customDriveKey: String? = nil
    var mediaUUID: String? = nil
    var identityUnresolved: Bool = false

    // USB Bus Power & Interconnect Topology (v2.8.0+)
    var usbCurrentAvailableMa: UInt32 = 0
    var usbCurrentRequiredMa: UInt32 = 0
    var linkWidthLanes: UInt32 = 0

    // S.M.A.R.T. Telemetry Source, Freshness & Controller State (v2.9.0+)
    var smartSourceType: UInt8 = 0
    var smartFreshness: SmartFreshness? = nil
    var smartAgeSeconds: Double? = nil
    var isControllerUnresponsive: Bool = false

    // Hardware PHY & Bus Link Errors (v3.0.0+)
    var busErrorCount: UInt32 = 0
    var busResetCount: UInt32 = 0

    // Bad-Sector Physical Extents & APFS Container Insights (v3.0.0+)
    var damagedExtents: [DamagedPhysicalExtent] = []
    var apfsContainer: ApfsContainerFleetMetrics? = nil

    // Rolling Telemetry Forecasts & Percentiles (v3.0.0+)
    var rolling7dTerabytesWrittenPerDay: Double = 0.0
    var rolling30dTerabytesWrittenPerDay: Double = 0.0
    var p95WriteLatencyMs: Double = 0.0
    var p95TemperatureCelsius: Int = 0

    // Media Type, Thermal Thresholds & Native ATA SMART Fields (v3.4.0+)
    var temperatureValid: Bool = false
    var warningTempThresholdC: Int = 0
    var criticalTempThresholdC: Int = 0
    var isRotational: Bool = false
    var rotationRateRpm: UInt32 = 0
    var ataReallocatedSectors: UInt64 = 0
    var ataPendingSectors: UInt64 = 0
    var ataUncorrectableSectors: UInt64 = 0
    var ataThresholdExceeded: Bool = false
    var canaryStatus: CanaryStatus = .ok
    var firstSeenTimestamp: TimeInterval = 0

    // Advisory Sustained-Change Trend Assessment (v3.8)
    var trendAssessment: TrendAssessment? = nil

    // Qualified Endurance Forecast from Measured Wear History (v3.8)
    var wearForecast: WearForecast? = nil

    // Grouped Per-Drive Health Incidents (v3.8)
    var incidents: [DriveIncident]? = nil

    // Actionable, Uncertainty-Aware Drive Advice (v3.8)
    var advice: [DriveAdvice]? = nil

    init(
        timestamp: TimeInterval,
        formattedTime: String,
        formattedShortTime: String,
        overallSeverity: HealthSeverity,
        healthScore: Int,
        issues: [HealthIssue],
        hardwareFound: Bool,
        vendorName: String,
        productName: String,
        productRevision: String,
        bsdName: String,
        serialNumber: String,
        usbSerialNumber: String,
        interconnectType: String,
        protocolType: String,
        isInternal: Bool,
        isRemovable: Bool,
        linkSpeedBps: UInt64,
        linkSpeedFormatted: String,
        isMounted: Bool,
        mountPoint: String,
        filesystemType: String,
        isReadOnly: Bool,
        totalBytes: UInt64,
        freeBytes: UInt64,
        purgeableBytes: UInt64 = 0,
        usedBytes: UInt64,
        usedPercent: Double,
        subpathsStatus: [String: Bool],
        canaryOk: Bool,
        canaryLatencyMs: Double,
        canaryError: String,
        smartValid: Bool,
        criticalWarning: UInt8,
        temperatureCelsius: Int,
        temperatureKelvin: Int = 0,
        peakTemperatureCelsius: Int,
        availableSpare: UInt8,
        availableSpareThreshold: UInt8,
        percentageUsed: UInt8,
        lifeRemainingPercent: Int,
        dataUnitsRead: UInt64 = 0,
        dataUnitsWritten: UInt64 = 0,
        totalTerabytesRead: Double,
        totalTerabytesWritten: Double,
        hostReadCommands: UInt64 = 0,
        hostWriteCommands: UInt64 = 0,
        controllerBusyTime: UInt64 = 0,
        powerCycles: UInt64,
        powerOnHours: UInt64,
        unsafeShutdowns: UInt64,
        mediaErrors: UInt64,
        errorInfoLogEntries: UInt64,
        statsValid: Bool,
        sessionBytesRead: UInt64,
        sessionBytesWritten: UInt64,
        operationsRead: UInt64,
        operationsWritten: UInt64,
        errorsRead: UInt64,
        errorsWritten: UInt64,
        retriesRead: UInt64,
        retriesWritten: UInt64,
        avgReadLatencyMs: Double,
        avgWriteLatencyMs: Double,
        readThroughputMBps: Double,
        writeThroughputMBps: Double,
        lastVerifyResult: String,
        lastVerifyOk: Bool,
        customDriveKey: String? = nil,
        usbCurrentAvailableMa: UInt32 = 0,
        usbCurrentRequiredMa: UInt32 = 0,
        linkWidthLanes: UInt32 = 0,
        smartSourceType: UInt8 = 0,
        smartFreshness: SmartFreshness? = nil,
        smartAgeSeconds: Double? = nil,
        isControllerUnresponsive: Bool = false,
        busErrorCount: UInt32 = 0,
        busResetCount: UInt32 = 0,
        damagedExtents: [DamagedPhysicalExtent] = [],
        apfsContainer: ApfsContainerFleetMetrics? = nil,
        rolling7dTerabytesWrittenPerDay: Double = 0.0,
        rolling30dTerabytesWrittenPerDay: Double = 0.0,
        p95WriteLatencyMs: Double = 0.0,
        p95TemperatureCelsius: Int = 0,
        trendAssessment: TrendAssessment? = nil,
        wearForecast: WearForecast? = nil,
        incidents: [DriveIncident]? = nil,
        advice: [DriveAdvice]? = nil
    ) {
        self.timestamp = timestamp
        self.formattedTime = formattedTime
        self.formattedShortTime = formattedShortTime
        self.overallSeverity = overallSeverity
        self.healthScore = healthScore
        self.issues = issues
        self.hardwareFound = hardwareFound
        self.vendorName = vendorName
        self.productName = productName
        self.productRevision = productRevision
        self.bsdName = bsdName
        self.serialNumber = serialNumber
        self.usbSerialNumber = usbSerialNumber
        self.interconnectType = interconnectType
        self.protocolType = protocolType
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.linkSpeedBps = linkSpeedBps
        self.linkSpeedFormatted = linkSpeedFormatted
        self.isMounted = isMounted
        self.mountPoint = mountPoint
        self.filesystemType = filesystemType
        self.isReadOnly = isReadOnly
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.purgeableBytes = purgeableBytes
        self.usedBytes = usedBytes
        self.usedPercent = usedPercent
        self.subpathsStatus = subpathsStatus
        self.canaryOk = canaryOk
        self.canaryLatencyMs = canaryLatencyMs
        self.canaryError = canaryError
        self.smartValid = smartValid
        self.criticalWarning = criticalWarning
        self.temperatureCelsius = temperatureCelsius
        self.temperatureKelvin = temperatureKelvin
        self.peakTemperatureCelsius = peakTemperatureCelsius
        self.availableSpare = availableSpare
        self.availableSpareThreshold = availableSpareThreshold
        self.percentageUsed = percentageUsed
        self.lifeRemainingPercent = lifeRemainingPercent
        self.dataUnitsRead = dataUnitsRead
        self.dataUnitsWritten = dataUnitsWritten
        self.totalTerabytesRead = totalTerabytesRead
        self.totalTerabytesWritten = totalTerabytesWritten
        self.hostReadCommands = hostReadCommands
        self.hostWriteCommands = hostWriteCommands
        self.controllerBusyTime = controllerBusyTime
        self.powerCycles = powerCycles
        self.powerOnHours = powerOnHours
        self.unsafeShutdowns = unsafeShutdowns
        self.mediaErrors = mediaErrors
        self.errorInfoLogEntries = errorInfoLogEntries
        self.statsValid = statsValid
        self.sessionBytesRead = sessionBytesRead
        self.sessionBytesWritten = sessionBytesWritten
        self.operationsRead = operationsRead
        self.operationsWritten = operationsWritten
        self.errorsRead = errorsRead
        self.errorsWritten = errorsWritten
        self.retriesRead = retriesRead
        self.retriesWritten = retriesWritten
        self.avgReadLatencyMs = avgReadLatencyMs
        self.avgWriteLatencyMs = avgWriteLatencyMs
        self.readThroughputMBps = readThroughputMBps
        self.writeThroughputMBps = writeThroughputMBps
        self.lastVerifyResult = lastVerifyResult
        self.lastVerifyOk = lastVerifyOk
        self.customDriveKey = customDriveKey
        self.usbCurrentAvailableMa = usbCurrentAvailableMa
        self.usbCurrentRequiredMa = usbCurrentRequiredMa
        self.linkWidthLanes = linkWidthLanes
        self.smartSourceType = smartSourceType
        self.smartFreshness = smartFreshness
        self.smartAgeSeconds = smartAgeSeconds
        self.isControllerUnresponsive = isControllerUnresponsive
        self.busErrorCount = busErrorCount
        self.busResetCount = busResetCount
        self.damagedExtents = damagedExtents
        self.apfsContainer = apfsContainer
        self.rolling7dTerabytesWrittenPerDay = rolling7dTerabytesWrittenPerDay
        self.rolling30dTerabytesWrittenPerDay = rolling30dTerabytesWrittenPerDay
        self.p95WriteLatencyMs = p95WriteLatencyMs
        self.p95TemperatureCelsius = p95TemperatureCelsius
        self.trendAssessment = trendAssessment
        self.wearForecast = wearForecast
        self.incidents = incidents
        self.advice = advice
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .timestamp) ?? 0
        formattedTime = try c.decodeIfPresent(String.self, forKey: .formattedTime) ?? ""
        formattedShortTime = try c.decodeIfPresent(String.self, forKey: .formattedShortTime) ?? ""
        overallSeverity = try c.decodeIfPresent(HealthSeverity.self, forKey: .overallSeverity) ?? .healthy
        healthScore = try c.decodeIfPresent(Int.self, forKey: .healthScore) ?? 100
        issues = try c.decodeIfPresent([HealthIssue].self, forKey: .issues) ?? []
        hardwareFound = try c.decodeIfPresent(Bool.self, forKey: .hardwareFound) ?? false
        vendorName = try c.decodeIfPresent(String.self, forKey: .vendorName) ?? ""
        productName = try c.decodeIfPresent(String.self, forKey: .productName) ?? ""
        productRevision = try c.decodeIfPresent(String.self, forKey: .productRevision) ?? ""
        bsdName = try c.decodeIfPresent(String.self, forKey: .bsdName) ?? ""
        serialNumber = try c.decodeIfPresent(String.self, forKey: .serialNumber) ?? ""
        usbSerialNumber = try c.decodeIfPresent(String.self, forKey: .usbSerialNumber) ?? serialNumber
        interconnectType = try c.decodeIfPresent(String.self, forKey: .interconnectType) ?? ""
        protocolType = try c.decodeIfPresent(String.self, forKey: .protocolType) ?? ""
        isInternal = try c.decodeIfPresent(Bool.self, forKey: .isInternal) ?? false
        isRemovable = try c.decodeIfPresent(Bool.self, forKey: .isRemovable) ?? false
        linkSpeedBps = try c.decodeIfPresent(UInt64.self, forKey: .linkSpeedBps) ?? 0
        linkSpeedFormatted = try c.decodeIfPresent(String.self, forKey: .linkSpeedFormatted) ?? ""
        isMounted = try c.decodeIfPresent(Bool.self, forKey: .isMounted) ?? false
        mountPoint = try c.decodeIfPresent(String.self, forKey: .mountPoint) ?? ""
        filesystemType = try c.decodeIfPresent(String.self, forKey: .filesystemType) ?? ""
        isReadOnly = try c.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        totalBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalBytes) ?? 0
        freeBytes = try c.decodeIfPresent(UInt64.self, forKey: .freeBytes) ?? 0
        purgeableBytes = try c.decodeIfPresent(UInt64.self, forKey: .purgeableBytes) ?? 0
        usedBytes = try c.decodeIfPresent(UInt64.self, forKey: .usedBytes) ?? 0
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent) ?? 0.0
        subpathsStatus = try c.decodeIfPresent([String: Bool].self, forKey: .subpathsStatus) ?? [:]
        canaryOk = try c.decodeIfPresent(Bool.self, forKey: .canaryOk) ?? true
        canaryLatencyMs = try c.decodeIfPresent(Double.self, forKey: .canaryLatencyMs) ?? 0.0
        canaryError = try c.decodeIfPresent(String.self, forKey: .canaryError) ?? ""
        smartValid = try c.decodeIfPresent(Bool.self, forKey: .smartValid) ?? false
        criticalWarning = try c.decodeIfPresent(UInt8.self, forKey: .criticalWarning) ?? 0
        temperatureCelsius = try c.decodeIfPresent(Int.self, forKey: .temperatureCelsius) ?? 0
        temperatureKelvin = try c.decodeIfPresent(Int.self, forKey: .temperatureKelvin) ?? 0
        peakTemperatureCelsius = try c.decodeIfPresent(Int.self, forKey: .peakTemperatureCelsius) ?? 0
        availableSpare = try c.decodeIfPresent(UInt8.self, forKey: .availableSpare) ?? 0
        availableSpareThreshold = try c.decodeIfPresent(UInt8.self, forKey: .availableSpareThreshold) ?? 0
        percentageUsed = try c.decodeIfPresent(UInt8.self, forKey: .percentageUsed) ?? 0
        lifeRemainingPercent = try c.decodeIfPresent(Int.self, forKey: .lifeRemainingPercent) ?? 100
        dataUnitsRead = try c.decodeIfPresent(UInt64.self, forKey: .dataUnitsRead) ?? 0
        dataUnitsWritten = try c.decodeIfPresent(UInt64.self, forKey: .dataUnitsWritten) ?? 0
        totalTerabytesRead = try c.decodeIfPresent(Double.self, forKey: .totalTerabytesRead) ?? 0.0
        totalTerabytesWritten = try c.decodeIfPresent(Double.self, forKey: .totalTerabytesWritten) ?? 0.0
        hostReadCommands = try c.decodeIfPresent(UInt64.self, forKey: .hostReadCommands) ?? 0
        hostWriteCommands = try c.decodeIfPresent(UInt64.self, forKey: .hostWriteCommands) ?? 0
        controllerBusyTime = try c.decodeIfPresent(UInt64.self, forKey: .controllerBusyTime) ?? 0
        powerCycles = try c.decodeIfPresent(UInt64.self, forKey: .powerCycles) ?? 0
        powerOnHours = try c.decodeIfPresent(UInt64.self, forKey: .powerOnHours) ?? 0
        unsafeShutdowns = try c.decodeIfPresent(UInt64.self, forKey: .unsafeShutdowns) ?? 0
        mediaErrors = try c.decodeIfPresent(UInt64.self, forKey: .mediaErrors) ?? 0
        errorInfoLogEntries = try c.decodeIfPresent(UInt64.self, forKey: .errorInfoLogEntries) ?? 0
        statsValid = try c.decodeIfPresent(Bool.self, forKey: .statsValid) ?? false
        sessionBytesRead = try c.decodeIfPresent(UInt64.self, forKey: .sessionBytesRead) ?? 0
        sessionBytesWritten = try c.decodeIfPresent(UInt64.self, forKey: .sessionBytesWritten) ?? 0
        operationsRead = try c.decodeIfPresent(UInt64.self, forKey: .operationsRead) ?? 0
        operationsWritten = try c.decodeIfPresent(UInt64.self, forKey: .operationsWritten) ?? 0
        errorsRead = try c.decodeIfPresent(UInt64.self, forKey: .errorsRead) ?? 0
        errorsWritten = try c.decodeIfPresent(UInt64.self, forKey: .errorsWritten) ?? 0
        retriesRead = try c.decodeIfPresent(UInt64.self, forKey: .retriesRead) ?? 0
        retriesWritten = try c.decodeIfPresent(UInt64.self, forKey: .retriesWritten) ?? 0
        avgReadLatencyMs = try c.decodeIfPresent(Double.self, forKey: .avgReadLatencyMs) ?? 0.0
        avgWriteLatencyMs = try c.decodeIfPresent(Double.self, forKey: .avgWriteLatencyMs) ?? 0.0
        readThroughputMBps = try c.decodeIfPresent(Double.self, forKey: .readThroughputMBps) ?? 0.0
        writeThroughputMBps = try c.decodeIfPresent(Double.self, forKey: .writeThroughputMBps) ?? 0
        lastVerifyResult = try c.decodeIfPresent(String.self, forKey: .lastVerifyResult) ?? ""
        lastVerifyOk = try c.decodeIfPresent(Bool.self, forKey: .lastVerifyOk) ?? true
        customDriveKey = try c.decodeIfPresent(String.self, forKey: .customDriveKey)
        mediaUUID = try c.decodeIfPresent(String.self, forKey: .mediaUUID)
        identityUnresolved = try c.decodeIfPresent(Bool.self, forKey: .identityUnresolved) ?? false
        usbCurrentAvailableMa = try c.decodeIfPresent(UInt32.self, forKey: .usbCurrentAvailableMa) ?? 0
        usbCurrentRequiredMa = try c.decodeIfPresent(UInt32.self, forKey: .usbCurrentRequiredMa) ?? 0
        linkWidthLanes = try c.decodeIfPresent(UInt32.self, forKey: .linkWidthLanes) ?? 0
        smartSourceType = try c.decodeIfPresent(UInt8.self, forKey: .smartSourceType) ?? 0
        smartFreshness = try c.decodeIfPresent(SmartFreshness.self, forKey: .smartFreshness)
        smartAgeSeconds = try c.decodeIfPresent(Double.self, forKey: .smartAgeSeconds)
        isControllerUnresponsive = try c.decodeIfPresent(Bool.self, forKey: .isControllerUnresponsive) ?? false
        busErrorCount = try c.decodeIfPresent(UInt32.self, forKey: .busErrorCount) ?? 0
        busResetCount = try c.decodeIfPresent(UInt32.self, forKey: .busResetCount) ?? 0
        damagedExtents = try c.decodeIfPresent([DamagedPhysicalExtent].self, forKey: .damagedExtents) ?? []
        apfsContainer = try c.decodeIfPresent(ApfsContainerFleetMetrics.self, forKey: .apfsContainer)
        rolling7dTerabytesWrittenPerDay = try c.decodeIfPresent(Double.self, forKey: .rolling7dTerabytesWrittenPerDay) ?? 0.0
        rolling30dTerabytesWrittenPerDay = try c.decodeIfPresent(Double.self, forKey: .rolling30dTerabytesWrittenPerDay) ?? 0.0
        p95WriteLatencyMs = try c.decodeIfPresent(Double.self, forKey: .p95WriteLatencyMs) ?? 0.0
        p95TemperatureCelsius = try c.decodeIfPresent(Int.self, forKey: .p95TemperatureCelsius) ?? 0
        temperatureValid = try c.decodeIfPresent(Bool.self, forKey: .temperatureValid) ?? (temperatureCelsius > 0)
        warningTempThresholdC = try c.decodeIfPresent(Int.self, forKey: .warningTempThresholdC) ?? 0
        criticalTempThresholdC = try c.decodeIfPresent(Int.self, forKey: .criticalTempThresholdC) ?? 0
        isRotational = try c.decodeIfPresent(Bool.self, forKey: .isRotational) ?? false
        rotationRateRpm = try c.decodeIfPresent(UInt32.self, forKey: .rotationRateRpm) ?? 0
        ataReallocatedSectors = try c.decodeIfPresent(UInt64.self, forKey: .ataReallocatedSectors) ?? 0
        ataPendingSectors = try c.decodeIfPresent(UInt64.self, forKey: .ataPendingSectors) ?? 0
        ataUncorrectableSectors = try c.decodeIfPresent(UInt64.self, forKey: .ataUncorrectableSectors) ?? 0
        ataThresholdExceeded = try c.decodeIfPresent(Bool.self, forKey: .ataThresholdExceeded) ?? false
        if let decodedCanaryStatus = try c.decodeIfPresent(CanaryStatus.self, forKey: .canaryStatus) {
            canaryStatus = decodedCanaryStatus
        } else if canaryOk {
            canaryStatus = .ok
        } else if canaryError.localizedCaseInsensitiveContains("disabled") {
            canaryStatus = .disabled
        } else {
            canaryStatus = .failed
        }
        firstSeenTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .firstSeenTimestamp) ?? 0
        trendAssessment = try c.decodeIfPresent(TrendAssessment.self, forKey: .trendAssessment)
        wearForecast = try c.decodeIfPresent(WearForecast.self, forKey: .wearForecast)
        incidents = try c.decodeIfPresent([DriveIncident].self, forKey: .incidents)
        advice = try c.decodeIfPresent([DriveAdvice].self, forKey: .advice)
    }

    var smartAvailabilityLabel: String {
        if !smartValid || smartFreshness == .unavailable {
            return "SMART unavailable"
        }
        switch smartFreshness {
        case .live:
            return "SMART live"
        case .cached:
            return "SMART cached"
        case .unavailable:
            return "SMART unavailable"
        case .none:
            return "SMART available (freshness unknown)"
        }
    }

    var isWearForecastSupported: Bool {
        smartValid && smartSourceType == 1 && !isControllerUnresponsive
    }

    var effectiveWearForecast: WearForecast {
        if let wearForecast {
            return wearForecast
        }
        guard isWearForecastSupported else {
            return .unavailable
        }
        if smartFreshness == .live && percentageUsed >= 100 {
            return WearForecast(
                status: .depleted,
                daysRemaining: 0.0,
                evidenceDays: 1,
                percentagePointDelta: 0.0,
                dailyWearSlopePercent: nil,
                confidence: .none
            )
        }
        return .calibrating
    }

    var hasTemperature: Bool {
        temperatureValid || temperatureCelsius > 0
    }

    var smartSourceTypeFormatted: String {
        switch smartSourceType {
        case 1: return "Native NVMe"
        case 2: return "Native SATA/ATA"
        default: return smartValid ? "Native NVMe" : "Unavailable (Bridge Blocked)"
        }
    }

    // Computed SSD Endurance & Wear-Rate Projections
    var dailyTerabytesWritten: Double {
        guard smartValid, powerOnHours > 0, totalTerabytesWritten > 0 else { return 0.0 }
        let activeDays = max(1.0, Double(powerOnHours) / 24.0)
        return totalTerabytesWritten / activeDays
    }

    var estimatedRemainingLifeFormatted: String {
        guard smartValid else { return "N/A" }
        if percentageUsed >= 100 {
            return "Depleted (< 1% left)"
        }
        let formatDays: (Double) -> String = { remainingDays in
            if remainingDays >= 3650 {
                return "> 10 Years"
            } else if remainingDays >= 365 {
                return String(format: "~%.1f Years", remainingDays / 365.25)
            } else if remainingDays >= 30 {
                return String(format: "~%.0f Months", remainingDays / 30.44)
            } else {
                return String(format: "~%.0f Days", max(1.0, remainingDays))
            }
        }
        let calendarAgeDays = firstSeenTimestamp > 0 ? max(0.0, (timestamp - firstSeenTimestamp) / 86400.0) : 0.0
        if calendarAgeDays >= 7.0 && rolling30dTerabytesWrittenPerDay > 0.0001 && percentageUsed > 0 && totalTerabytesWritten > 0 {
            let tbwPerPercent = totalTerabytesWritten / Double(percentageUsed)
            let remainingTBW = tbwPerPercent * Double(max(0, 100 - Int(percentageUsed)))
            let remainingCalendarDays = remainingTBW / rolling30dTerabytesWrittenPerDay
            return formatDays(remainingCalendarDays)
        }
        guard powerOnHours >= 24 else {
            return "Calibrating (< 24h POH)"
        }
        let activeDays = Double(powerOnHours) / 24.0
        if percentageUsed == 0 {
            return "> 10 Years (0% Wear)"
        }
        let daysPerPercent = activeDays / Double(percentageUsed)
        let remainingDays = daysPerPercent * Double(max(0, 100 - Int(percentageUsed)))
        let base = formatDays(remainingDays)
        return calendarAgeDays < 7.0 ? "\(base) (per powered-on day)" : base
    }
}

// MARK: - Helpers & Formatting

func formatBytes(_ bytes: UInt64) -> String {
    let tb = Double(bytes) / 1_000_000_000_000.0
    if tb >= 1.0 {
        return String(format: "%.2f TB", tb)
    }
    let gb = Double(bytes) / 1_000_000_000.0
    if gb >= 1.0 {
        return String(format: "%.1f GB", gb)
    }
    let mb = Double(bytes) / 1_000_000.0
    if mb >= 1.0 {
        return String(format: "%.1f MB", mb)
    }
    let kb = Double(bytes) / 1_000.0
    if kb >= 1.0 {
        return String(format: "%.1f KB", kb)
    }
    return "\(bytes) B"
}

func formatLinkSpeed(_ bps: UInt64, interconnect: String) -> String {
    if bps >= 40_000_000_000 {
        let label = interconnect.localizedCaseInsensitiveContains("USB")
            ? "USB4 / Thunderbolt"
            : (interconnect.localizedCaseInsensitiveContains("PCI") ? "PCI-Express" : "Thunderbolt 3/4")
        return String(format: "%.0f Gbps (\(label))", Double(bps) / 1_000_000_000.0)
    } else if bps >= 20_000_000_000 {
        return String(format: "%.0f Gbps (USB4 / SuperSpeed+ 20G)", Double(bps) / 1_000_000_000.0)
    } else if bps >= 10_000_000_000 {
        return String(format: "%.0f Gbps (SuperSpeed+ 10G)", Double(bps) / 1_000_000_000.0)
    } else if bps >= 5_000_000_000 {
        return String(format: "%.0f Gbps (SuperSpeed 5G)", Double(bps) / 1_000_000_000.0)
    } else if bps >= 480_000_000 {
        return String(format: "%.0f Mbps (High-Speed USB 2.0)", Double(bps) / 1_000_000.0)
    } else if bps >= 1_000_000 {
        return String(format: "%.0f Mbps (Full-Speed USB 1.1)", Double(bps) / 1_000_000.0)
    } else if bps > 0 {
        return "\(bps) bps"
    }
    return interconnect.isEmpty ? "Direct / Internal" : interconnect
}

func cStringToSwift<T>(_ tuple: T) -> String {
    var copy = tuple
    return withUnsafeBytes(of: &copy) { rawBuffer in
        let endIdx = rawBuffer.firstIndex(of: 0) ?? rawBuffer.endIndex
        var start = rawBuffer.startIndex
        var end = endIdx
        while start < end {
            let b = rawBuffer[start]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { start += 1 } else { break }
        }
        while end > start {
            let b = rawBuffer[end - 1]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { end -= 1 } else { break }
        }
        guard start < end else { return "" }
        return String(decoding: rawBuffer[start..<end], as: UTF8.self)
    }
}

// POSIX locale formatters ensuring consistent, thread-safe formatting across any macOS system language/time setting
final class SynchronizedDateFormatter: DateFormatter, @unchecked Sendable {
    private let lock = NSLock()

    override func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return super.string(from: date)
    }

    override func date(from string: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return super.date(from: string)
    }
}

let isoTimestampFormatter: SynchronizedDateFormatter = {
    let df = SynchronizedDateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return df
}()

let shortTimeFormatter: SynchronizedDateFormatter = {
    let df = SynchronizedDateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "HH:mm:ss"
    return df
}()

let shortMonthDateFormatter: SynchronizedDateFormatter = {
    let df = SynchronizedDateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "MMM d, HH:mm"
    return df
}()

// Enable DiskHardwareMetrics C struct to cross Swift concurrency boundaries safely
extension DiskHardwareMetrics: @unchecked Sendable {}

// MARK: - Conservative Drive Identity Resolution (v3.7)

enum DriveIdentity {
    static func normalizeUUID(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.allSatisfy({ $0 == "0" || $0 == "-" }) { return nil }
        if DiskHealthSnapshot.isPlaceholderSerial(upper) { return nil }
        return upper
    }

    static func sessionOnlyIdentifier(bsd: String, mountPoint: String = "", fallback: String = "unknown") -> String {
        let cleanBsd = bsd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanBsd.isEmpty { return "session:\(cleanBsd)" }
        let cleanMount = mountPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMount.isEmpty { return "session:\(cleanMount)" }
        let cleanFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return "session:\(cleanFallback.isEmpty ? "unknown" : cleanFallback)"
    }

    static func physicalSerialCounts(in devices: [DiskHardwareMetrics]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for dev in devices where dev.found && !DiskHealthMonitor.isVirtualDiskMetrics(dev) {
            let ser = cStringToSwift(dev.serialNumber).trimmingCharacters(in: .whitespacesAndNewlines)
            if !DiskHealthSnapshot.isPlaceholderSerial(ser) {
                counts[ser, default: 0] += 1
            }
        }
        return counts
    }

    static func effectiveSerialCount(
        for hardware: DiskHardwareMetrics,
        in inventory: [DiskHardwareMetrics],
        serialCounts: [String: Int]
    ) -> Int {
        let ser = cStringToSwift(hardware.serialNumber).trimmingCharacters(in: .whitespacesAndNewlines)
        guard hardware.found, !DiskHealthSnapshot.isPlaceholderSerial(ser) else { return 0 }
        let baseCount = serialCounts[ser] ?? 0
        let bsd = cStringToSwift(hardware.bsdName).trimmingCharacters(in: .whitespacesAndNewlines)
        let uuid = normalizeUUID(cStringToSwift(hardware.mediaUUID))
        let representedInInventory = inventory.contains { dev in
            guard dev.found && !DiskHealthMonitor.isVirtualDiskMetrics(dev) else { return false }
            let devSer = cStringToSwift(dev.serialNumber).trimmingCharacters(in: .whitespacesAndNewlines)
            let devBsd = cStringToSwift(dev.bsdName).trimmingCharacters(in: .whitespacesAndNewlines)
            let devUuid = normalizeUUID(cStringToSwift(dev.mediaUUID))
            return devSer == ser && devBsd == bsd && devUuid == uuid
        }
        return representedInInventory ? baseCount : (baseCount + 1)
    }

    static func resolve(
        serial: String,
        bsd: String,
        mediaUUID: String?,
        known: [KnownDriveRecord],
        serialCount: Int
    ) -> String? {
        let cleanSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBsd = bsd.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasRealSerial = !DiskHealthSnapshot.isPlaceholderSerial(cleanSerial)
        let cleanUUID = normalizeUUID(mediaUUID)

        // 1. Prefer an unambiguous existing identity matching both media UUID and serial consistency.
        if let uuid = cleanUUID {
            let uuidMatches = known.filter { normalizeUUID($0.mediaUUID) == uuid }
            let uniqueUuidKeys = Set(uuidMatches.map(\.driveKey))
            if uniqueUuidKeys.count > 1 {
                return nil
            }
            if let matched = uuidMatches.first {
                let recSerial = matched.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
                let recHasRealSerial = !DiskHealthSnapshot.isPlaceholderSerial(recSerial)
                if hasRealSerial != recHasRealSerial {
                    return nil
                }
                if hasRealSerial && recSerial != cleanSerial {
                    return nil
                }
                return matched.driveKey
            }
        }

        // 2. Placeholder or empty serial without a matched known media UUID.
        guard hasRealSerial else {
            if let uuid = cleanUUID {
                return cleanSerial.isEmpty ? "uuid:\(uuid)" : "\(cleanSerial)#\(uuid)"
            }
            return nil
        }

        let serialMatches = known.filter {
            let recSerial = $0.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            return !DiskHealthSnapshot.isPlaceholderSerial(recSerial) && recSerial == cleanSerial
        }
        let uniqueSerialKeys = Set(serialMatches.map(\.driveKey))

        // 3. Multiple connected drives share this serial.
        if serialCount > 1 {
            if let uuid = cleanUUID {
                let hasLegacyUuidlessRecord = serialMatches.contains { normalizeUUID($0.mediaUUID) == nil }
                if hasLegacyUuidlessRecord {
                    return nil
                }
                return "\(cleanSerial)#\(uuid)"
            }
            return nil
        }

        guard serialCount == 1 else {
            return nil
        }

        // Reject ambiguity if multiple known records share this serial without a matching UUID.
        if uniqueSerialKeys.count > 1 {
            return nil
        }

        // 4. Single known record with matching unique serial: verify no UUID conflict.
        if let existing = serialMatches.first {
            let existingUUID = normalizeUUID(existing.mediaUUID)
            if let curUUID = cleanUUID, let exUUID = existingUUID, curUUID != exUUID {
                return nil
            }
            if cleanUUID == nil && existingUUID != nil {
                return nil
            }
            // Legacy composite keys (e.g. "CLONE123#disk10") indicate prior disambiguation;
            // never bind or inherit a UUID-less composite key by serial alone.
            if existingUUID == nil && existing.driveKey != cleanSerial {
                return nil
            }
            return existing.driveKey
        }

        // 5. Unseen unique valid serial: preserve canonical serial key.
        return DiskHealthSnapshot.canonicalDriveKey(
            serialNumber: cleanSerial,
            bsdName: cleanBsd,
            mountPoint: "",
            fallback: cleanBsd
        )
    }
}

// MARK: - Multi-Disk Fleet Models & Snapshot Extensions

extension DiskHealthSnapshot: Identifiable {
    private static let placeholderSerials: Set<String> = [
        "00000000",
        "000000000000",
        "0000000000000000",
        "0123456789abcdef",
        "1234567890",
        "none",
        "n/a",
        "na",
        "unknown",
        "generic",
        "default",
        "0"
    ]

    static func isPlaceholderSerial(_ serial: String) -> Bool {
        let s = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return true }
        let lower = s.lowercased()
        if placeholderSerials.contains(lower) { return true }
        if lower.count >= 4, let firstChar = lower.first, lower.allSatisfy({ $0 == firstChar }) {
            return true
        }
        return false
    }

    static func canonicalDriveKey(
        serialNumber: String,
        bsdName: String,
        mountPoint: String,
        fallback: String = "default"
    ) -> String {
        if !serialNumber.isEmpty && !isPlaceholderSerial(serialNumber) {
            return serialNumber
        }
        if !serialNumber.isEmpty && !bsdName.isEmpty {
            return "\(serialNumber)#\(bsdName)"
        }
        if !bsdName.isEmpty { return bsdName }
        if !mountPoint.isEmpty { return mountPoint }
        return fallback.isEmpty ? "default" : fallback
    }

    var driveKey: String {
        if let custom = customDriveKey, !custom.isEmpty {
            return custom
        }
        return DiskHealthSnapshot.canonicalDriveKey(
            serialNumber: serialNumber,
            bsdName: bsdName,
            mountPoint: mountPoint,
            fallback: "\(vendorName)-\(productName)"
        )
    }

    var id: String { driveKey }

    var displayLabel: String {
        let model = "\(vendorName) \(productName)".trimmingCharacters(in: .whitespaces)
        if !bsdName.isEmpty {
            return "\(model) (\(bsdName))"
        }
        return model
    }
}

struct TimeMachineStatus: Codable, Sendable, Equatable {
    var isConfigured: Bool
    var destinationNames: [String]
    var latestBackupTimestamp: TimeInterval?
    var ageHours: Double?
    var lastCheckedTimestamp: TimeInterval
    var errorMessage: String? = nil

    init(
        isConfigured: Bool = false,
        destinationNames: [String] = [],
        latestBackupTimestamp: TimeInterval? = nil,
        ageHours: Double? = nil,
        lastCheckedTimestamp: TimeInterval = 0,
        errorMessage: String? = nil
    ) {
        self.isConfigured = isConfigured
        self.destinationNames = destinationNames
        self.latestBackupTimestamp = latestBackupTimestamp
        self.ageHours = ageHours
        self.lastCheckedTimestamp = lastCheckedTimestamp
        self.errorMessage = errorMessage
    }
}

struct MultiDiskHealthSnapshot: Codable, Sendable, Equatable {
    let timestamp: TimeInterval
    let formattedTime: String
    let formattedShortTime: String
    let overallSeverity: HealthSeverity
    let worstHealthScore: Int
    let averageHealthScore: Int
    let totalIssuesCount: Int
    let disks: [DiskHealthSnapshot]
    var fleetIssues: [HealthIssue] = []
    var timeMachineStatus: TimeMachineStatus? = nil

    enum CodingKeys: String, CodingKey {
        case timestamp, formattedTime, formattedShortTime
        case overallSeverity, worstHealthScore, averageHealthScore, totalIssuesCount
        case disks, fleetIssues, timeMachineStatus
    }

    init(
        timestamp: TimeInterval,
        formattedTime: String,
        formattedShortTime: String,
        overallSeverity: HealthSeverity,
        worstHealthScore: Int,
        averageHealthScore: Int,
        totalIssuesCount: Int,
        disks: [DiskHealthSnapshot],
        fleetIssues: [HealthIssue] = [],
        timeMachineStatus: TimeMachineStatus? = nil
    ) {
        self.timestamp = timestamp
        self.formattedTime = formattedTime
        self.formattedShortTime = formattedShortTime
        self.overallSeverity = overallSeverity
        self.worstHealthScore = worstHealthScore
        self.averageHealthScore = averageHealthScore
        self.totalIssuesCount = totalIssuesCount
        self.disks = disks
        self.fleetIssues = fleetIssues
        self.timeMachineStatus = timeMachineStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try c.decode(TimeInterval.self, forKey: .timestamp)
        formattedTime = try c.decode(String.self, forKey: .formattedTime)
        formattedShortTime = try c.decode(String.self, forKey: .formattedShortTime)
        overallSeverity = try c.decode(HealthSeverity.self, forKey: .overallSeverity)
        worstHealthScore = try c.decode(Int.self, forKey: .worstHealthScore)
        averageHealthScore = try c.decode(Int.self, forKey: .averageHealthScore)
        totalIssuesCount = try c.decode(Int.self, forKey: .totalIssuesCount)
        disks = try c.decode([DiskHealthSnapshot].self, forKey: .disks)
        fleetIssues = try c.decodeIfPresent([HealthIssue].self, forKey: .fleetIssues) ?? []
        timeMachineStatus = try c.decodeIfPresent(TimeMachineStatus.self, forKey: .timeMachineStatus)
    }

    var primarySnapshot: DiskHealthSnapshot? {
        disks.max(by: { a, b in
            if a.overallSeverity.rank != b.overallSeverity.rank {
                return a.overallSeverity.rank < b.overallSeverity.rank
            }
            if a.healthScore != b.healthScore {
                return a.healthScore > b.healthScore // Lower score is considered more degraded/worse
            }
            return a.driveKey > b.driveKey // Deterministic alphabetical tie-breaker (disk0 preferred over disk9)
        })
    }
}
