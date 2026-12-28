// ============================================================================
// File: DiskHealthMonitor.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Central coordinator for single-disk and fleet-wide storage evaluations,
//          throughput delta tracking, health rule evaluation, and scan/verify dispatch.
// Concurrency: Unlocked Phase A (IOKit + ParallelDriveProber I/O) followed by
//              Phase B under NSRecursiveLock (`engineLock`). UI state published on main.
// ============================================================================

import Foundation
import Darwin
import Combine
import AppKit

/// Primary telemetry coordinator orchestrating multi-disk evaluations,
/// active canary write/read probes, volume verification, and alert delivery.
final class DiskHealthMonitor: ObservableObject, @unchecked Sendable {
    /// Shared singleton instance.
    static let shared = DiskHealthMonitor()

    typealias SurfaceScanMode = SurfaceScannerService.SurfaceScanMode
    typealias SurfaceScanProgress = SurfaceScannerService.SurfaceScanProgress
    typealias SurfaceScanCancellationToken = SurfaceScannerService.SurfaceScanCancellationToken

    @Published private(set) var publishedSnapshot: DiskHealthSnapshot?
    private var latestSnapshotInternal: DiskHealthSnapshot?

    @Published private(set) var publishedMultiSnapshot: MultiDiskHealthSnapshot?
    private var latestMultiSnapshotInternal: MultiDiskHealthSnapshot?
    @Published var selectedDashboardDriveKey: String = ""
    private var selectedDashboardDriveKeyInternal: String = ""

    private let snapshotLock = NSLock()

    var currentSnapshot: DiskHealthSnapshot? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return latestSnapshotInternal
    }

    var currentMultiSnapshot: MultiDiskHealthSnapshot? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return latestMultiSnapshotInternal
    }

    @Published private(set) var isVerifyingVolume: Bool = false
    private var isVerifyingInternal: Bool = false
    @Published private(set) var publishedActionLog: [ActionExecutionRecord] = []
    @Published private(set) var publishedDailySummaryEnabled: Bool = false

    private let engineLock = NSRecursiveLock()
    private let dailySummaryQueue = DispatchQueue(label: "io.github.disk-health.daily-summary", qos: .utility)
    private var state: DiskPersistentState
    private var lastSavedState: DiskPersistentState?
    private var lastWakeTime: TimeInterval = 0
    private var lastWakeUptimeNs: UInt64 = 0
    private var _isSystemSleeping: Bool = false
    var isSystemSleeping: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return _isSystemSleeping
    }
    private var recentTemperatureSamples: [String: [(timestamp: TimeInterval, tempC: Int)]] = [:]
    private let defaultTelemetryProvider: any DiskTelemetryProvider = IOKitTelemetryProvider.shared

    private static func writeCString<T>(_ value: String, into tuple: inout T) {
        withUnsafeMutableBytes(of: &tuple) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            let bytes = Array(value.utf8)
            let count = min(bytes.count, max(0, buf.count - 1))
            for i in 0..<count {
                buf[i] = bytes[i]
            }
        }
    }

    private struct CachedSmartSampleOrigin {
        let mediaUUID: String?
        let serialNumber: String
        let bsdName: String
        let acquiredAtTs: TimeInterval
        let acquiredUptimeNs: UInt64
        let smartSourceType: UInt8
        let protocolType: String
        let temperatureValid: Bool
        let temperatureCelsius: Int32
        let temperatureKelvin: Int32
        let warningTempThresholdC: Int32
        let criticalTempThresholdC: Int32
        let criticalWarning: UInt8
        let availableSpare: UInt8
        let availableSpareThreshold: UInt8
        let percentageUsed: UInt8
        let dataUnitsRead: UInt64
        let dataUnitsWritten: UInt64
        let powerCycles: UInt64
        let powerOnHours: UInt64
        let unsafeShutdowns: UInt64
        let mediaErrors: UInt64
        let errorInfoLogEntries: UInt64
        let ataReallocatedSectors: UInt64
        let ataPendingSectors: UInt64
        let ataUncorrectableSectors: UInt64
        let ataThresholdExceeded: Bool

        init(
            hw: DiskHardwareMetrics,
            mediaUUID: String?,
            serialNumber: String,
            bsdName: String,
            acquiredAtTs: TimeInterval,
            acquiredUptimeNs: UInt64
        ) {
            self.mediaUUID = mediaUUID
            self.serialNumber = serialNumber
            self.bsdName = bsdName
            self.acquiredAtTs = acquiredAtTs
            self.acquiredUptimeNs = acquiredUptimeNs
            self.smartSourceType = hw.smartSourceType
            self.protocolType = cStringToSwift(hw.protocolType)
            self.temperatureValid = hw.temperatureValid
            self.temperatureCelsius = hw.temperatureCelsius
            self.temperatureKelvin = hw.temperatureKelvin
            self.warningTempThresholdC = hw.warningTempThresholdC
            self.criticalTempThresholdC = hw.criticalTempThresholdC
            self.criticalWarning = hw.criticalWarning
            self.availableSpare = hw.availableSpare
            self.availableSpareThreshold = hw.availableSpareThreshold
            self.percentageUsed = hw.percentageUsed
            self.dataUnitsRead = hw.dataUnitsRead
            self.dataUnitsWritten = hw.dataUnitsWritten
            self.powerCycles = hw.powerCycles
            self.powerOnHours = hw.powerOnHours
            self.unsafeShutdowns = hw.unsafeShutdowns
            self.mediaErrors = hw.mediaErrors
            self.errorInfoLogEntries = hw.errorInfoLogEntries
            self.ataReallocatedSectors = hw.ataReallocatedSectors
            self.ataPendingSectors = hw.ataPendingSectors
            self.ataUncorrectableSectors = hw.ataUncorrectableSectors
            self.ataThresholdExceeded = hw.ataThresholdExceeded
        }
    }
    private var lastLiveSmartOrigins: [String: CachedSmartSampleOrigin] = [:]

    private struct DriveThroughputSample {
        var sessionId: String = ""
        var bsdName: String = ""
        var bytesRead: UInt64 = 0
        var bytesWritten: UInt64 = 0
        var operationsRead: UInt64 = 0
        var operationsWritten: UInt64 = 0
        var totalTimeReadNs: UInt64 = 0
        var totalTimeWriteNs: UInt64 = 0
        var timestamp: TimeInterval = 0
    }
    private var throughputSamplesByDrive: [String: DriveThroughputSample] = [:]

    private struct PreparedTargetInput {
        let targetQuery: String
        let driveKeyHint: String
        let disambiguatedDriveKey: String?
        let serialCount: Int
        let hardware: DiskHardwareMetrics
        let smartFreshness: SmartFreshness
        let smartAgeSeconds: Double?
        let mountToInspect: String
        let isAutoDiscovered: Bool
        let shouldCheckSubpaths: Bool
    }

    private struct PreparedTargetTelemetry {
        let targetQuery: String
        let disambiguatedDriveKey: String?
        let serialCount: Int
        let hardware: DiskHardwareMetrics
        let smartFreshness: SmartFreshness
        let smartAgeSeconds: Double?
        let mountToInspect: String
        let fsMetrics: FilesystemMountMetrics
        let subpathsStatus: [String: Bool]
        let apfsContainer: ApfsContainerFleetMetrics?
        let canaryOk: Bool
        let canaryLatencyMs: Double
        let canaryError: String
        let canaryStatus: CanaryStatus
        let isQuarantined: Bool
    }

    private init() {
        let loaded = PersistentStateStore.loadStateIfAvailable()
        self.state = loaded ?? DiskPersistentState()
        self.lastSavedState = loaded
        self.publishedActionLog = self.state.recentActionExecutions
        self.publishedDailySummaryEnabled = self.state.dailySummaryEnabled
        TelemetryHistoryStore.shared.preloadArchivesAsync()
    }

    /// Switches the currently inspected drive in the Menu Bar popover and Settings tabs.
    /// Synchronizes leaf `snapshotLock` inline to eliminate concurrent out-of-order click races.
    func selectDashboardDrive(key: String) {
        snapshotLock.lock()
        selectedDashboardDriveKeyInternal = key
        let matchingSnap = latestMultiSnapshotInternal?.disks.first(where: { $0.driveKey == key })
        if let matchingSnap {
            latestSnapshotInternal = matchingSnap
        }
        snapshotLock.unlock()

        let publishOnMain = { [weak self] in
            guard let self else { return }
            if self.selectedDashboardDriveKey != key {
                self.selectedDashboardDriveKey = key
            }
            if let snap = matchingSnap ?? self.publishedMultiSnapshot?.disks.first(where: { $0.driveKey == key }) {
                self.publishedSnapshot = snap
            }
        }
        if Thread.isMainThread {
            publishOnMain()
        } else {
            DispatchQueue.main.async(execute: publishOnMain)
        }
    }

    // MARK: - Static Forwarding Helpers (Backwards Compatibility)

    static func evaluateThermalSpike(samples: [(timestamp: TimeInterval, tempC: Int)], currentTempC: Int, nowTs: TimeInterval) -> (updatedSamples: [(timestamp: TimeInterval, tempC: Int)], issue: HealthIssue?, scorePenalty: Int) {
        ThermalAndSpikeRule.evaluateThermalSpike(samples: samples, currentTempC: currentTempC, nowTs: nowTs)
    }

    static func classifyVolumeVerificationOutput(terminationStatus: Int32, output: String, didTimeout: Bool, timeStr: String) -> (isHealthy: Bool, isSkipped: Bool, summary: String) {
        VolumeVerifierService.classifyVolumeVerificationOutput(terminationStatus: terminationStatus, output: output, didTimeout: didTimeout, timeStr: timeStr)
    }

    static func evaluateDriverLatency(statsValid: Bool, operationsRead: UInt64, operationsWritten: UInt64, avgReadLatMs: Double, avgWriteLatMs: Double) -> (issue: HealthIssue?, scorePenalty: Int) {
        DriverStatsAndLatencyRule.evaluateDriverLatency(statsValid: statsValid, operationsRead: operationsRead, operationsWritten: operationsWritten, avgReadLatMs: avgReadLatMs, avgWriteLatMs: avgWriteLatMs)
    }

    static func evaluateHostThermal(thermalState: ProcessInfo.ThermalState) -> (issue: HealthIssue?, scorePenalty: Int) {
        HostThermalAndVerifyRule.evaluateHostThermal(thermalState: thermalState)
    }

    // MARK: - State Persistence

    static func loadState() -> DiskPersistentState {
        PersistentStateStore.loadState()
    }

    private func saveStateLocked(force: Bool = false, replaceAll: Bool = false) {
        if let committed = PersistentStateStore.saveState(
            self.state,
            lastSavedState: &self.lastSavedState,
            force: force,
            replaceAll: replaceAll
        ) {
            self.state = committed
        }
    }

    func recordActionExecutions(_ records: [ActionExecutionRecord], persistState: Bool = true) {
        guard !records.isEmpty else { return }
        engineLock.lock()
        for rec in records {
            ActionRuleEngine.shared.appendAuditRecord(rec, to: &self.state)
        }
        if persistState {
            saveStateLocked()
        }
        let updatedLog = self.state.recentActionExecutions
        engineLock.unlock()

        if Thread.isMainThread {
            self.publishedActionLog = updatedLog
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.publishedActionLog = updatedLog
            }
        }
    }

    // MARK: - System Lifecycle & Sleep/Wake Management

    func noteSystemWillSleep(deadlineUptime: TimeInterval? = nil) {
        snapshotLock.lock()
        if _isSystemSleeping {
            snapshotLock.unlock()
            return
        }
        _isSystemSleeping = true
        let disksToNotify: [DiskHealthSnapshot]
        if let multi = self.latestMultiSnapshotInternal {
            disksToNotify = multi.disks
        } else if let single = self.latestSnapshotInternal {
            disksToNotify = [single]
        } else {
            disksToNotify = []
        }
        snapshotLock.unlock()

        let rulesDeadline = deadlineUptime ?? (ProcessInfo.processInfo.systemUptime + 8.0)
        ConfigManager.shared.log("System entering sleep; pausing telemetry deltas and running pre-sleep rules.")
        for disk in disksToNotify {
            if ProcessInfo.processInfo.systemUptime >= rulesDeadline { break }
            _ = ActionRuleEngine.shared.triggerSystemWillSleepRules(for: disk, deadlineUptime: rulesDeadline)
        }
    }

    func noteSystemDidWake(at timestamp: TimeInterval = Date().timeIntervalSince1970) {
        snapshotLock.lock()
        _isSystemSleeping = false
        snapshotLock.unlock()

        engineLock.lock()
        lastWakeTime = timestamp
        lastWakeUptimeNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        lastLiveSmartOrigins.removeAll()
        CanaryProbeService.shared.resetCache()
        engineLock.unlock()
        DiskInvalidateSmartCache()
        ConfigManager.shared.log("System woke from sleep; applying 8s hardware settle grace period.")
    }

    var dailySummaryEnabled: Bool {
        get {
            engineLock.lock()
            defer { engineLock.unlock() }
            return state.dailySummaryEnabled
        }
        set {
            engineLock.lock()
            state.dailySummaryEnabled = newValue
            saveStateLocked()
            engineLock.unlock()
            if Thread.isMainThread {
                self.publishedDailySummaryEnabled = newValue
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.publishedDailySummaryEnabled = newValue
                }
            }
        }
    }

    /// Asynchronously updates `dailySummaryEnabled` on a serial queue so UI toggles never race or block main thread.
    func setDailySummaryEnabledAsync(_ enabled: Bool) {
        if Thread.isMainThread {
            self.publishedDailySummaryEnabled = enabled
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.publishedDailySummaryEnabled = enabled
            }
        }
        dailySummaryQueue.async { [weak self] in
            self?.dailySummaryEnabled = enabled
        }
    }

    var persistentState: DiskPersistentState {
        engineLock.lock()
        defer { engineLock.unlock() }
        return state
    }

    func mutateStateForTesting(_ block: (inout DiskPersistentState) -> Void) {
        engineLock.lock()
        defer { engineLock.unlock() }
        block(&self.state)
        saveStateLocked()
    }

    func clearCurrentSnapshotForTesting() {
        snapshotLock.lock()
        self.latestSnapshotInternal = nil
        self.latestMultiSnapshotInternal = nil
        snapshotLock.unlock()
        engineLock.lock()
        self.throughputSamplesByDrive.removeAll()
        self.lastLiveSmartOrigins.removeAll()
        engineLock.unlock()
        if Thread.isMainThread {
            self.publishedSnapshot = nil
            self.publishedMultiSnapshot = nil
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.publishedSnapshot = nil
                self?.publishedMultiSnapshot = nil
            }
        }
    }

    func setMonitoredTarget(volumePath: String?, deviceQuery: String?) {
        ConfigManager.shared.updateTarget(volumePath: volumePath, deviceQuery: deviceQuery)
        engineLock.lock()
        let newTarget = volumePath ?? deviceQuery ?? "auto"
        let targetChanged = (state.monitoredTarget != newTarget)
        state.monitoredTarget = newTarget
        if targetChanged {
            state.lastOverallSeverity = HealthSeverity.healthy.rawValue
            CanaryProbeService.shared.resetCache()
        }
        saveStateLocked()
        engineLock.unlock()
    }

    func recordCleanUnmount(bsdName: String, mountPoint: String, timestamp: TimeInterval = Date().timeIntervalSince1970) {
        let normMount = PathSafety.canonicalMountKey(mountPoint)
        engineLock.lock()
        var mutated = false
        for (k, var rec) in state.knownDrives {
            let matchBsd = !bsdName.isEmpty && rec.lastBsdName == bsdName
            let matchMount = !normMount.isEmpty && PathSafety.canonicalMountKey(rec.lastMountPoint) == normMount
            if matchBsd || matchMount {
                rec.cleanlyUnmountedAt = timestamp
                state.knownDrives[k] = rec
                mutated = true
            }
        }
        if mutated {
            saveStateLocked()
        }
        engineLock.unlock()
    }

    func snoozeAlert(driveKey: String, issueCode: String, durationSeconds: TimeInterval) {
        guard !driveKey.isEmpty, durationSeconds > 0 else { return }
        let code = issueCode.isEmpty ? "*" : issueCode
        let until = Date().timeIntervalSince1970 + durationSeconds
        engineLock.lock()
        state = PersistentStateStore.updateState(currentState: state, lastSavedState: &lastSavedState) {
            $0.snoozedAlerts["\(driveKey):\(code)"] = until
        }
        engineLock.unlock()
        ConfigManager.shared.log("Snoozed alert \(driveKey):\(code) for \(Int(durationSeconds / 60)) min.")
    }

    func unsnoozeAlert(driveKey: String, issueCode: String) {
        let code = issueCode.isEmpty ? "*" : issueCode
        let key = "\(driveKey):\(code)"
        engineLock.lock()
        self.state = PersistentStateStore.updateState(currentState: self.state, lastSavedState: &self.lastSavedState) { st in
            st.snoozedAlerts.removeValue(forKey: key)
        }
        engineLock.unlock()
    }

    func acknowledgeFault(driveKey: String, issueCode: String, count: UInt64) {
        guard !driveKey.isEmpty, !issueCode.isEmpty else { return }
        let key = "\(driveKey):\(issueCode)"
        engineLock.lock()
        self.state = PersistentStateStore.updateState(currentState: self.state, lastSavedState: &self.lastSavedState) { st in
            st.acknowledgedFaults[key] = count
            // Clear cooldown for this fault so any subsequent count increment re-alerts immediately
            st.lastAlertTimestampByCode.removeValue(forKey: key)
        }
        engineLock.unlock()
        ConfigManager.shared.log("Acknowledged permanent fault \(key) at count \(count) (stays WARNING until count increases).")
    }

    /// Synthesizes a disconnected snapshot for a known expected/pinned drive missing from IOKit enumeration.
    /// Returns `nil` when cleanly unmounted within `profile.offlineGraceSeconds`.
    static func synthesizeMissingDriveSnapshot(
        record: KnownDriveRecord,
        profile: DriveProfile,
        nowTs: TimeInterval,
        observedCleanUnmount: Bool
    ) -> DiskHealthSnapshot? {
        let offlineAnchor = observedCleanUnmount ? (record.cleanlyUnmountedAt ?? record.lastSeenTimestamp) : record.lastSeenTimestamp
        let offlineSeconds = max(0.0, nowTs - offlineAnchor)
        let grace = max(0.0, profile.offlineGraceSeconds)

        if observedCleanUnmount {
            guard offlineSeconds >= grace else { return nil }
        } else {
            // Dirty disconnect past grace triggers CRITICAL; within grace still wait briefly for USB bus re-enumeration
            guard offlineSeconds >= min(grace, 30.0) else { return nil }
        }

        let severity: HealthSeverity = (!observedCleanUnmount || profile.criticalIfMissing) ? .critical : .warning
        let score = (severity == .critical) ? 40 : 75
        let formattedTime = isoTimestampFormatter.string(from: Date(timeIntervalSince1970: nowTs))
        let formattedShortTime = shortTimeFormatter.string(from: Date(timeIntervalSince1970: nowTs))
        let offlineMins = Int(offlineSeconds / 60.0)
        let detail: String
        if !observedCleanUnmount {
            detail = "Expected drive '\(record.productName)' (\(record.lastMountPoint.isEmpty ? record.lastBsdName : record.lastMountPoint)) disappeared without orderly unmount/eject (possible cable pull or enclosure power loss; offline \(offlineMins)m)."
        } else {
            detail = "Expected drive '\(record.productName)' has been offline for \(offlineMins)m (grace: \(Int(grace / 60.0))m)."
        }

        let issue = HealthIssue(
            code: "HW_DISCONNECTED",
            severity: severity,
            title: observedCleanUnmount ? "Expected Drive Offline" : "Unexpected Drive Disconnect",
            detail: detail
        )
        let incidents = DriveIncident.group(driveKey: record.driveKey, issues: [issue], context: nil)
        return DiskHealthSnapshot(
            timestamp: nowTs,
            formattedTime: formattedTime,
            formattedShortTime: formattedShortTime,
            overallSeverity: severity,
            healthScore: score,
            issues: [issue],
            hardwareFound: false,
            vendorName: "",
            productName: record.productName,
            productRevision: "",
            bsdName: record.lastBsdName,
            serialNumber: record.serialNumber,
            usbSerialNumber: record.serialNumber,
            interconnectType: "External",
            protocolType: "Offline",
            isInternal: false,
            isRemovable: true,
            linkSpeedBps: 0,
            linkSpeedFormatted: "Offline",
            isMounted: false,
            mountPoint: record.lastMountPoint,
            filesystemType: "",
            isReadOnly: false,
            totalBytes: 0,
            freeBytes: 0,
            usedBytes: 0,
            usedPercent: 0,
            subpathsStatus: [:],
            canaryOk: false,
            canaryLatencyMs: 0,
            canaryError: "Drive offline",
            smartValid: false,
            criticalWarning: 0,
            temperatureCelsius: 0,
            temperatureKelvin: 0,
            peakTemperatureCelsius: 0,
            availableSpare: 0,
            availableSpareThreshold: 0,
            percentageUsed: 0,
            lifeRemainingPercent: 0,
            dataUnitsRead: 0,
            dataUnitsWritten: 0,
            totalTerabytesRead: 0,
            totalTerabytesWritten: 0,
            powerCycles: 0,
            powerOnHours: 0,
            unsafeShutdowns: 0,
            mediaErrors: 0,
            errorInfoLogEntries: 0,
            statsValid: false,
            sessionBytesRead: 0,
            sessionBytesWritten: 0,
            operationsRead: 0,
            operationsWritten: 0,
            errorsRead: 0,
            errorsWritten: 0,
            retriesRead: 0,
            retriesWritten: 0,
            avgReadLatencyMs: 0,
            avgWriteLatencyMs: 0,
            readThroughputMBps: 0,
            writeThroughputMBps: 0,
            lastVerifyResult: "Drive offline",
            lastVerifyOk: true,
            customDriveKey: record.driveKey,
            smartFreshness: .unavailable,
            smartAgeSeconds: nil,
            incidents: incidents
        )
    }

    func resetBaselines() {
        engineLock.lock()
        defer { engineLock.unlock() }
        let activeSnapshots: [DiskHealthSnapshot] = {
            snapshotLock.lock()
            defer { snapshotLock.unlock() }
            if let multi = self.latestMultiSnapshotInternal, !multi.disks.isEmpty {
                return multi.disks
            }
            if let single = self.latestSnapshotInternal {
                return [single]
            }
            return []
        }()
        let eligibleSnapshots = activeSnapshots.filter { !$0.identityUnresolved }
        let result = PersistentStateStore.updateStateWithStatus(currentState: self.state, lastSavedState: &self.lastSavedState) { st in
            PersistentStateStore.resetBaselines(in: &st, activeSnapshots: eligibleSnapshots)
        }
        self.state = result.state
        if result.committed {
            self.recentTemperatureSamples.removeAll()
            ConfigManager.shared.log("Persistent baselines and health state reset for active fleet.")
        }
    }

    #if TESTING
    func seedTemperatureSamplesForTesting(driveKey: String, samples: [(timestamp: TimeInterval, tempC: Int)]) {
        engineLock.lock()
        recentTemperatureSamples[driveKey] = samples
        engineLock.unlock()
    }

    func temperatureSampleCountForTesting(driveKey: String) -> Int {
        engineLock.lock()
        defer { engineLock.unlock() }
        return recentTemperatureSamples[driveKey]?.count ?? 0
    }
    #endif

    // MARK: - Phase A Unlocked Telemetry Collection

    private static func clearSmartPayloadFields(_ hw: inout DiskHardwareMetrics) {
        hw.smartValid = false
        hw.smartSourceType = 0
        hw.smartFromCache = false
        hw.smartReadUptimeNs = 0
        hw.smartSampleAgeNs = 0
        hw.criticalWarning = 0
        hw.temperatureValid = false
        hw.temperatureCelsius = 0
        hw.temperatureKelvin = 0
        hw.warningTempThresholdC = 0
        hw.criticalTempThresholdC = 0
        hw.availableSpare = 0
        hw.availableSpareThreshold = 0
        hw.percentageUsed = 0
        hw.dataUnitsRead = 0
        hw.dataUnitsWritten = 0
        hw.hostReadCommands = 0
        hw.hostWriteCommands = 0
        hw.controllerBusyTime = 0
        hw.powerCycles = 0
        hw.powerOnHours = 0
        hw.unsafeShutdowns = 0
        hw.mediaErrors = 0
        hw.errorInfoLogEntries = 0
        hw.ataReallocatedSectors = 0
        hw.ataPendingSectors = 0
        hw.ataUncorrectableSectors = 0
        hw.ataThresholdExceeded = false
        _ = withUnsafeMutableBytes(of: &hw.protocolType) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
        }
    }

    private func applyTransientSmartRecovery(
        _ hw: inout DiskHardwareMetrics,
        serialCount: Int,
        prevMulti: MultiDiskHealthSnapshot?,
        prevSingle: DiskHealthSnapshot?,
        nowTs: TimeInterval,
        currentUptimeNs: UInt64,
        uptimeNsOverridden: Bool
    ) -> (freshness: SmartFreshness, ageSeconds: Double?) {
        let kSwiftRecoveryMaxAgeNs: UInt64 = 15_000_000_000
        let kBridgeFallbackMaxAgeNs: UInt64 = 60_000_000_000

        guard hw.found else { return (.unavailable, nil) }

        let serialNumber = cStringToSwift(hw.serialNumber)
        let bsdName = cStringToSwift(hw.bsdName)
        let hasRealSerial = !serialNumber.isEmpty && !DiskHealthSnapshot.isPlaceholderSerial(serialNumber)
        let mediaUUID = DriveIdentity.normalizeUUID(cStringToSwift(hw.mediaUUID))
        let originKey: String? = {
            if let uuid = mediaUUID { return "uuid:\(uuid)" }
            if hasRealSerial && serialCount == 1 { return "serial:\(serialNumber)" }
            return nil
        }()

        let originMatches: (CachedSmartSampleOrigin) -> Bool = { origin in
            if origin.bsdName != bsdName { return false }
            if let curUUID = mediaUUID, let prevUUID = origin.mediaUUID {
                guard curUUID == prevUUID else { return false }
                return hasRealSerial ? origin.serialNumber == serialNumber : DiskHealthSnapshot.isPlaceholderSerial(origin.serialNumber)
            }
            if mediaUUID != nil || origin.mediaUUID != nil {
                return false
            }
            return hasRealSerial && serialCount == 1 && origin.serialNumber == serialNumber
        }

        // Case 1: Fresh live SMART read from hardware.
        if hw.smartValid && !hw.smartFromCache {
            if hw.smartReadUptimeNs > 0 && !uptimeNsOverridden {
                engineLock.lock()
                let wakeInvalidated = lastWakeUptimeNs > 0 && hw.smartReadUptimeNs < lastWakeUptimeNs
                if wakeInvalidated {
                    Self.clearSmartPayloadFields(&hw)
                    if let originKey {
                        lastLiveSmartOrigins.removeValue(forKey: originKey)
                    }
                    engineLock.unlock()
                    return (.unavailable, nil)
                }
                engineLock.unlock()
            }
            let ageSeconds: Double?
            let acquiredUptimeNs: UInt64
            let acquiredAtTs: TimeInterval
            if hw.smartReadUptimeNs > 0 {
                if currentUptimeNs < hw.smartReadUptimeNs {
                    ageSeconds = nil
                    acquiredUptimeNs = 0
                    acquiredAtTs = nowTs
                } else {
                    let ageNs = uptimeNsOverridden
                        ? (currentUptimeNs - hw.smartReadUptimeNs)
                        : max(hw.smartSampleAgeNs, currentUptimeNs - hw.smartReadUptimeNs)
                    ageSeconds = Double(ageNs) / 1_000_000_000.0
                    acquiredUptimeNs = hw.smartReadUptimeNs
                    acquiredAtTs = nowTs - (ageSeconds ?? 0.0)
                }
            } else {
                ageSeconds = 0.0
                acquiredUptimeNs = currentUptimeNs
                acquiredAtTs = nowTs
            }

            if let originKey, acquiredUptimeNs > 0 {
                engineLock.lock()
                lastLiveSmartOrigins[originKey] = CachedSmartSampleOrigin(
                    hw: hw,
                    mediaUUID: mediaUUID,
                    serialNumber: serialNumber,
                    bsdName: bsdName,
                    acquiredAtTs: acquiredAtTs,
                    acquiredUptimeNs: acquiredUptimeNs
                )
                engineLock.unlock()
            }
            return (.live, ageSeconds)
        }

        // Case 2: Bridge-served cached/fallback SMART read (preserve original acquisition timestamp).
        if hw.smartValid && hw.smartFromCache {
            if hw.smartReadUptimeNs == 0 {
                return (.cached, nil)
            }
            if currentUptimeNs < hw.smartReadUptimeNs {
                Self.clearSmartPayloadFields(&hw)
                if let originKey {
                    engineLock.lock()
                    lastLiveSmartOrigins.removeValue(forKey: originKey)
                    engineLock.unlock()
                }
                return (.unavailable, nil)
            }
            let ageNs = uptimeNsOverridden
                ? (currentUptimeNs - hw.smartReadUptimeNs)
                : max(hw.smartSampleAgeNs, currentUptimeNs - hw.smartReadUptimeNs)
            if ageNs >= kBridgeFallbackMaxAgeNs {
                Self.clearSmartPayloadFields(&hw)
                if let originKey {
                    engineLock.lock()
                    lastLiveSmartOrigins.removeValue(forKey: originKey)
                    engineLock.unlock()
                }
                return (.unavailable, nil)
            }
            let ageSec = Double(ageNs) / 1_000_000_000.0
            let acquiredAtTs = nowTs - ageSec
            engineLock.lock()
            let wakeInvalidated = (lastWakeTime > 0 && acquiredAtTs < lastWakeTime)
                || (!uptimeNsOverridden && lastWakeUptimeNs > 0 && hw.smartReadUptimeNs < lastWakeUptimeNs)
            if wakeInvalidated {
                Self.clearSmartPayloadFields(&hw)
                if let originKey {
                    lastLiveSmartOrigins.removeValue(forKey: originKey)
                }
                engineLock.unlock()
                return (.unavailable, nil)
            }
            if let originKey {
                let existing = lastLiveSmartOrigins[originKey]
                let shouldUpdateOrigin = existing == nil
                    || !originMatches(existing!)
                    || hw.smartReadUptimeNs > existing!.acquiredUptimeNs
                if shouldUpdateOrigin {
                    lastLiveSmartOrigins[originKey] = CachedSmartSampleOrigin(
                        hw: hw,
                        mediaUUID: mediaUUID,
                        serialNumber: serialNumber,
                        bsdName: bsdName,
                        acquiredAtTs: acquiredAtTs,
                        acquiredUptimeNs: hw.smartReadUptimeNs
                    )
                }
            }
            engineLock.unlock()
            return (.cached, ageSec)
        }

        // Case 3: Preserve independent Apple Silicon HID die sensor temperature when SMART is unavailable.
        if hw.temperatureValid || hw.temperatureCelsius > 0 {
            return (.unavailable, nil)
        }

        // Case 4: Swift-only transient fallback strictly bounded to <15s from original acquisition.
        guard let originKey else { return (.unavailable, nil) }

        let matchesDrive: (DiskHealthSnapshot) -> Bool = { candidate in
            guard !candidate.identityUnresolved else { return false }
            if candidate.bsdName != bsdName { return false }
            let candUUID = DriveIdentity.normalizeUUID(candidate.mediaUUID)
            if let curUUID = mediaUUID, let prevUUID = candUUID {
                guard curUUID == prevUUID else { return false }
                return hasRealSerial ? candidate.serialNumber == serialNumber : DiskHealthSnapshot.isPlaceholderSerial(candidate.serialNumber)
            }
            if mediaUUID != nil || candUUID != nil {
                return false
            }
            return hasRealSerial && serialCount == 1 && candidate.serialNumber == serialNumber
        }

        let prevSnap: DiskHealthSnapshot?
        if let prevMulti {
            prevSnap = prevMulti.disks.first(where: matchesDrive)
        } else if let prevSingle, matchesDrive(prevSingle) {
            prevSnap = prevSingle
        } else {
            prevSnap = nil
        }

        engineLock.lock()
        guard let origin = lastLiveSmartOrigins[originKey] else {
            engineLock.unlock()
            return (.unavailable, nil)
        }
        // Invalidate on identity change, wake, reversed clock, or expiration from original acquisition.
        let wakeInvalidated = (lastWakeTime > 0 && origin.acquiredAtTs < lastWakeTime)
            || (!uptimeNsOverridden && lastWakeUptimeNs > 0 && origin.acquiredUptimeNs < lastWakeUptimeNs)
        let clockReversed = currentUptimeNs < origin.acquiredUptimeNs || nowTs < origin.acquiredAtTs
        if !originMatches(origin) || wakeInvalidated || clockReversed {
            lastLiveSmartOrigins.removeValue(forKey: originKey)
            engineLock.unlock()
            return (.unavailable, nil)
        }
        let elapsedNs = currentUptimeNs - origin.acquiredUptimeNs
        if elapsedNs >= kSwiftRecoveryMaxAgeNs {
            lastLiveSmartOrigins.removeValue(forKey: originKey)
            engineLock.unlock()
            return (.unavailable, nil)
        }
        engineLock.unlock()

        guard prevSnap != nil || origin.temperatureValid else {
            return (.unavailable, nil)
        }

        hw.smartValid = true
        hw.smartSourceType = origin.smartSourceType
        hw.smartFromCache = true
        hw.smartReadUptimeNs = origin.acquiredUptimeNs
        hw.smartSampleAgeNs = elapsedNs
        hw.temperatureValid = origin.temperatureValid
        hw.temperatureCelsius = origin.temperatureCelsius
        hw.temperatureKelvin = origin.temperatureKelvin
        hw.warningTempThresholdC = origin.warningTempThresholdC
        hw.criticalTempThresholdC = origin.criticalTempThresholdC
        hw.criticalWarning = origin.criticalWarning
        hw.availableSpare = origin.availableSpare
        hw.availableSpareThreshold = origin.availableSpareThreshold
        hw.percentageUsed = origin.percentageUsed
        if hw.dataUnitsRead == 0 { hw.dataUnitsRead = origin.dataUnitsRead }
        if hw.dataUnitsWritten == 0 { hw.dataUnitsWritten = origin.dataUnitsWritten }
        if hw.powerCycles == 0 { hw.powerCycles = origin.powerCycles }
        if hw.powerOnHours == 0 { hw.powerOnHours = origin.powerOnHours }
        if hw.unsafeShutdowns == 0 { hw.unsafeShutdowns = origin.unsafeShutdowns }
        if hw.mediaErrors == 0 { hw.mediaErrors = origin.mediaErrors }
        if hw.errorInfoLogEntries == 0 { hw.errorInfoLogEntries = origin.errorInfoLogEntries }
        if hw.ataReallocatedSectors == 0 { hw.ataReallocatedSectors = origin.ataReallocatedSectors }
        if hw.ataPendingSectors == 0 { hw.ataPendingSectors = origin.ataPendingSectors }
        if hw.ataUncorrectableSectors == 0 { hw.ataUncorrectableSectors = origin.ataUncorrectableSectors }
        if !hw.ataThresholdExceeded { hw.ataThresholdExceeded = origin.ataThresholdExceeded }
        if cStringToSwift(hw.protocolType).isEmpty && !origin.protocolType.isEmpty {
            Self.writeCString(origin.protocolType, into: &hw.protocolType)
        }
        return (.cached, Double(elapsedNs) / 1_000_000_000.0)
    }

    private func shouldCheckSubpaths(cfg: DiskHealthConfig, mountPoint: String) -> Bool {
        guard !mountPoint.isEmpty && !cfg.requiredSubpaths.isEmpty else { return false }
        if !cfg.monitorAllDisks && cfg.monitoredTargets.count <= 1 { return true }
        if let configuredVol = cfg.targetVolumePath, !configuredVol.isEmpty {
            return mountPoint == (configuredVol as NSString).standardizingPath
        }
        return false
    }

    private func prepareInput(
        targetMount: String,
        targetQuery: String,
        preloadedHardware: DiskHardwareMetrics?,
        inventory: [DiskHardwareMetrics],
        serialCounts: [String: Int],
        knownRecords: [KnownDriveRecord],
        isAutoDiscovered: Bool,
        cfg: DiskHealthConfig,
        provider: any DiskTelemetryProvider,
        prevMulti: MultiDiskHealthSnapshot?,
        prevSingle: DiskHealthSnapshot?,
        nowTs: TimeInterval,
        currentUptimeNs: UInt64,
        uptimeNsOverridden: Bool
    ) -> PreparedTargetInput {
        var hw: DiskHardwareMetrics
        if let preloaded = preloadedHardware, preloaded.found {
            hw = preloaded
        } else {
            let queryToPass = !targetMount.isEmpty ? targetMount : (!targetQuery.isEmpty ? targetQuery : "auto")
            hw = provider.readHardwareMetrics(query: queryToPass)
            // Single-target mode queries hardware after physicalDeviceInventory in the same poll cycle;
            // reuse live freshness when the 2s bridge throttle served the exact fresh read captured milliseconds earlier.
            if hw.found && hw.smartValid && hw.smartFromCache && hw.smartReadUptimeNs > 0 {
                let hwBsd = cStringToSwift(hw.bsdName)
                let hwSerial = cStringToSwift(hw.serialNumber)
                let hwUuid = DriveIdentity.normalizeUUID(cStringToSwift(hw.mediaUUID))
                let matchedFreshInCycle = inventory.contains { dev in
                    dev.found &&
                    dev.smartValid &&
                    !dev.smartFromCache &&
                    dev.smartReadUptimeNs == hw.smartReadUptimeNs &&
                    cStringToSwift(dev.bsdName) == hwBsd &&
                    cStringToSwift(dev.serialNumber) == hwSerial &&
                    DriveIdentity.normalizeUUID(cStringToSwift(dev.mediaUUID)) == hwUuid
                }
                if matchedFreshInCycle {
                    hw.smartFromCache = false
                }
            }
        }
        let effSerialCount = DriveIdentity.effectiveSerialCount(for: hw, in: inventory, serialCounts: serialCounts)
        // Sample CLOCK_UPTIME_RAW after hardware/cache acquisition so fresh reads never appear ahead of pre-read uptime.
        let sampleUptimeNs = uptimeNsOverridden ? currentUptimeNs : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let freshnessResult = applyTransientSmartRecovery(
            &hw,
            serialCount: effSerialCount,
            prevMulti: prevMulti,
            prevSingle: prevSingle,
            nowTs: nowTs,
            currentUptimeNs: sampleUptimeNs,
            uptimeNsOverridden: uptimeNsOverridden
        )

        let bsdName = hw.found ? cStringToSwift(hw.bsdName) : ""
        let serialNumber = hw.found ? cStringToSwift(hw.serialNumber) : ""
        let mediaUUID = hw.found ? DriveIdentity.normalizeUUID(cStringToSwift(hw.mediaUUID)) : nil
        var resolvedMount = targetMount
        if !isAutoDiscovered && resolvedMount.isEmpty && hw.found && !bsdName.isEmpty {
            if let m = provider.findMountPoint(forBsdName: bsdName) {
                resolvedMount = m
            }
        }
        var mountToInspect = !resolvedMount.isEmpty ? resolvedMount : (!targetQuery.isEmpty && targetQuery.starts(with: "/") ? targetQuery : "")
        if isAutoDiscovered && resolvedMount.isEmpty {
            mountToInspect = ""
        }
        let resolvedKey: String? = hw.found
            ? DriveIdentity.resolve(
                serial: serialNumber,
                bsd: bsdName,
                mediaUUID: mediaUUID,
                known: knownRecords,
                serialCount: effSerialCount
            )
            : nil
        let hint: String
        if let resolvedKey {
            hint = resolvedKey
        } else if hw.found {
            hint = DriveIdentity.sessionOnlyIdentifier(
                bsd: bsdName,
                mountPoint: mountToInspect,
                fallback: targetQuery.isEmpty ? "default" : targetQuery
            )
        } else {
            hint = bsdName.isEmpty ? (targetMount.isEmpty ? (targetQuery.isEmpty ? "default" : targetQuery) : targetMount) : bsdName
        }
        let checkSub = shouldCheckSubpaths(cfg: cfg, mountPoint: mountToInspect)

        return PreparedTargetInput(
            targetQuery: targetQuery,
            driveKeyHint: hint,
            disambiguatedDriveKey: resolvedKey,
            serialCount: effSerialCount,
            hardware: hw,
            smartFreshness: freshnessResult.freshness,
            smartAgeSeconds: freshnessResult.ageSeconds,
            mountToInspect: mountToInspect,
            isAutoDiscovered: isAutoDiscovered,
            shouldCheckSubpaths: checkSub
        )
    }

    private func collectPhaseATelemetry(
        liveInventory: [DiskHardwareMetrics]?,
        cfg: DiskHealthConfig,
        provider: any DiskTelemetryProvider,
        forceCanary: Bool,
        isSystemSleeping: Bool,
        nowTs: TimeInterval,
        currentUptimeNs: UInt64,
        uptimeNsOverridden: Bool
    ) -> [PreparedTargetTelemetry] {
        snapshotLock.lock()
        let prevMulti = self.latestMultiSnapshotInternal
        let prevSingle = self.latestSnapshotInternal
        snapshotLock.unlock()

        engineLock.lock()
        let knownRecords = Array(state.knownDrives.values)
        engineLock.unlock()

        let inventory = liveInventory ?? provider.physicalDeviceInventory(maxCount: 32)
        let serialCounts = DriveIdentity.physicalSerialCounts(in: inventory)

        var inputs: [PreparedTargetInput] = []

        let isAllMode = cfg.monitorAllDisks || cfg.targetMode == .all
        let effectiveSelectedTargets = !cfg.monitoredTargets.isEmpty ? cfg.monitoredTargets : cfg.selectedTargets

        if isAllMode {
            var seenKeys = Set<String>()
            var enumeratedDevices: [(dev: DiskHardwareMetrics, resolvedKey: String?, displayKey: String)] = []
            enumeratedDevices.reserveCapacity(inventory.count)
            for dev in inventory {
                let ser = cStringToSwift(dev.serialNumber).trimmingCharacters(in: .whitespacesAndNewlines)
                let bsd = cStringToSwift(dev.bsdName).trimmingCharacters(in: .whitespacesAndNewlines)
                let uuid = DriveIdentity.normalizeUUID(cStringToSwift(dev.mediaUUID))
                let effCount = DriveIdentity.effectiveSerialCount(for: dev, in: inventory, serialCounts: serialCounts)
                let resolvedKey = DriveIdentity.resolve(
                    serial: ser,
                    bsd: bsd,
                    mediaUUID: uuid,
                    known: knownRecords,
                    serialCount: effCount
                )
                let displayKey = resolvedKey ?? DriveIdentity.sessionOnlyIdentifier(bsd: bsd)
                if displayKey.isEmpty || !seenKeys.contains(displayKey) {
                    if !displayKey.isEmpty { seenKeys.insert(displayKey) }
                    enumeratedDevices.append((dev, resolvedKey, displayKey))
                }
            }

            if !enumeratedDevices.isEmpty {
                for (dev, resolvedKey, _) in enumeratedDevices {
                    let bsd = cStringToSwift(dev.bsdName)
                    let mnt = !bsd.isEmpty ? (provider.findMountPoint(forBsdName: bsd) ?? "") : ""
                    if cfg.isDriveExcluded(driveKey: resolvedKey ?? "", bsdName: bsd, mountPoint: mnt) {
                        continue
                    }
                    inputs.append(prepareInput(
                        targetMount: mnt,
                        targetQuery: bsd,
                        preloadedHardware: dev,
                        inventory: inventory,
                        serialCounts: serialCounts,
                        knownRecords: knownRecords,
                        isAutoDiscovered: true,
                        cfg: cfg,
                        provider: provider,
                        prevMulti: prevMulti,
                        prevSingle: prevSingle,
                        nowTs: nowTs,
                        currentUptimeNs: currentUptimeNs,
                        uptimeNsOverridden: uptimeNsOverridden
                    ))
                }
            } else {
                inputs.append(prepareInput(
                    targetMount: cfg.targetVolumePath ?? "",
                    targetQuery: cfg.targetDeviceQuery ?? "",
                    preloadedHardware: nil,
                    inventory: inventory,
                    serialCounts: serialCounts,
                    knownRecords: knownRecords,
                    isAutoDiscovered: false,
                    cfg: cfg,
                    provider: provider,
                    prevMulti: prevMulti,
                    prevSingle: prevSingle,
                    nowTs: nowTs,
                    currentUptimeNs: currentUptimeNs,
                    uptimeNsOverridden: uptimeNsOverridden
                ))
            }
        } else if !effectiveSelectedTargets.isEmpty {
            for target in effectiveSelectedTargets {
                let isMount = target.hasPrefix("/")
                inputs.append(prepareInput(
                    targetMount: isMount ? target : "",
                    targetQuery: isMount ? "" : target,
                    preloadedHardware: nil,
                    inventory: inventory,
                    serialCounts: serialCounts,
                    knownRecords: knownRecords,
                    isAutoDiscovered: false,
                    cfg: cfg,
                    provider: provider,
                    prevMulti: prevMulti,
                    prevSingle: prevSingle,
                    nowTs: nowTs,
                    currentUptimeNs: currentUptimeNs,
                    uptimeNsOverridden: uptimeNsOverridden
                ))
            }
        } else {
            inputs.append(prepareInput(
                targetMount: cfg.targetVolumePath ?? "",
                targetQuery: cfg.targetDeviceQuery ?? "",
                preloadedHardware: nil,
                inventory: inventory,
                serialCounts: serialCounts,
                knownRecords: knownRecords,
                isAutoDiscovered: false,
                cfg: cfg,
                provider: provider,
                prevMulti: prevMulti,
                prevSingle: prevSingle,
                nowTs: nowTs,
                currentUptimeNs: currentUptimeNs,
                uptimeNsOverridden: uptimeNsOverridden
            ))
        }

        let batchTargets: [DriveProbeTarget] = inputs.enumerated().compactMap { idx, inp in
            guard !inp.mountToInspect.isEmpty else { return nil }
            let effDriveCfg = cfg.effectiveThresholds(forDriveKey: inp.driveKeyHint, hardware: inp.hardware)
            return DriveProbeTarget(
                driveKey: "idx:\(idx):\(inp.driveKeyHint)",
                mountPath: inp.mountToInspect,
                isInternal: inp.hardware.isInternal,
                isRotational: inp.hardware.isRotational,
                isSleeping: inp.hardware.reportedPowerOff,
                runCanary: effDriveCfg.enableActiveCanary,
                requiredSubpaths: inp.shouldCheckSubpaths ? effDriveCfg.requiredSubpaths : [],
                inspectApfs: true
            )
        }

        let probeResults = ParallelDriveProber.shared.probeAll(
            targets: batchTargets,
            forceCanary: forceCanary,
            isSystemSleeping: isSystemSleeping,
            nowTs: nowTs,
            timeoutSeconds: 3.0,
            telemetry: provider
        )

        return inputs.enumerated().map { idx, inp in
            let probeKey = "idx:\(idx):\(inp.driveKeyHint)"
            let probe = probeResults[probeKey]
            let isQuarantined = probe?.isQuarantined ?? (!inp.mountToInspect.isEmpty && ParallelDriveProber.shared.isMountQuarantined(inp.mountToInspect))

            let fsMetrics: FilesystemMountMetrics
            if isQuarantined {
                let totalB = probe?.fsMetrics.totalBytes ?? 0
                fsMetrics = FilesystemMountMetrics(
                    isMounted: true,
                    mountPoint: inp.mountToInspect,
                    filesystemType: "quarantined",
                    isReadOnly: false,
                    totalBytes: totalB,
                    freeBytes: 0,
                    purgeableBytes: 0,
                    usedBytes: totalB,
                    usedPercent: 0.0
                )
            } else if let probedFs = probe?.fsMetrics {
                fsMetrics = probedFs
            } else if !inp.mountToInspect.isEmpty {
                fsMetrics = provider.inspectFilesystem(mountPath: inp.mountToInspect)
            } else {
                fsMetrics = FilesystemMountMetrics()
            }

            let effectiveMount = (inp.isAutoDiscovered && !fsMetrics.isMounted) ? "" : inp.mountToInspect
            let checkSub = shouldCheckSubpaths(cfg: cfg, mountPoint: effectiveMount)
            let subpathsStatus: [String: Bool]
            if !checkSub {
                subpathsStatus = [:]
            } else if let probe {
                subpathsStatus = probe.subpathsStatus
            } else {
                subpathsStatus = provider.checkSubpaths(
                    mountPoint: fsMetrics.mountPoint,
                    isMounted: fsMetrics.isMounted,
                    requiredSubpaths: cfg.requiredSubpaths
                )
            }

            let apfsContainer: ApfsContainerFleetMetrics?
            if let probe {
                // Trust prober outcome without running unprotected sync fallback outside circuit breaker
                apfsContainer = probe.apfsContainer
            } else if !isQuarantined && fsMetrics.isMounted && fsMetrics.filesystemType.lowercased() == "apfs" {
                apfsContainer = provider.inspectApfsContainer(mountPath: fsMetrics.mountPoint)
            } else {
                apfsContainer = nil
            }

            let effDriveCfg = cfg.effectiveThresholds(forDriveKey: inp.driveKeyHint, hardware: inp.hardware)
            var canaryOk = false
            var canaryLatencyMs = 0.0
            var canaryError = fsMetrics.isMounted ? "Canary disabled" : "Volume not mounted"
            var canaryStatus: CanaryStatus = effDriveCfg.enableActiveCanary ? .skippedReadOnly : .disabled
            if isQuarantined {
                canaryOk = false
                if effDriveCfg.enableActiveCanary {
                    canaryLatencyMs = 3000.0
                    canaryError = probe?.canaryResult?.error ?? "CONTROLLER_UNRESPONSIVE_CIRCUIT_OPEN"
                    canaryStatus = .failed
                } else {
                    canaryLatencyMs = 0.0
                    canaryError = "Canary disabled"
                    canaryStatus = .disabled
                }
            } else if fsMetrics.isMounted && effDriveCfg.enableActiveCanary {
                if isSystemSleeping {
                    canaryOk = true
                    canaryError = "Suppressed while system is sleeping"
                    canaryStatus = .skippedSleep
                } else if let probe {
                    canaryStatus = probe.canaryStatus
                    if let res = probe.canaryResult {
                        canaryOk = res.ok
                        canaryLatencyMs = res.latencyMs
                        canaryError = res.error == "FALLBACK_READDIR" ? "" : res.error
                        if !canaryOk && inp.isAutoDiscovered && !probe.timedOut {
                            let postCheck = provider.inspectFilesystem(mountPath: fsMetrics.mountPoint)
                            if !postCheck.isMounted {
                                canaryOk = true
                                canaryError = "Volume unmounted during probe"
                                canaryStatus = .skippedReadOnly
                            }
                        }
                    } else if !probe.canaryStatus.hasResult {
                        canaryOk = true
                        canaryError = probe.canaryStatus.displayLabel
                    }
                } else if inp.hardware.isRotational {
                    canaryOk = true
                    canaryError = CanaryStatus.skippedRotational.displayLabel
                    canaryStatus = .skippedRotational
                } else {
                    let res = provider.runCanaryProbe(targetMount: fsMetrics.mountPoint, force: forceCanary, nowTs: nowTs)
                    canaryOk = res.ok
                    canaryLatencyMs = res.latencyMs
                    canaryError = res.error == "FALLBACK_READDIR" ? "" : res.error
                    canaryStatus = !res.ok ? .failed : (res.error == "FALLBACK_READDIR" ? .fallbackReadDir : .ok)
                }
            }

            return PreparedTargetTelemetry(
                targetQuery: inp.targetQuery,
                disambiguatedDriveKey: inp.disambiguatedDriveKey,
                serialCount: inp.serialCount,
                hardware: inp.hardware,
                smartFreshness: inp.smartFreshness,
                smartAgeSeconds: inp.smartAgeSeconds,
                mountToInspect: effectiveMount,
                fsMetrics: fsMetrics,
                subpathsStatus: subpathsStatus,
                apfsContainer: apfsContainer,
                canaryOk: canaryOk,
                canaryLatencyMs: canaryLatencyMs,
                canaryError: canaryError,
                canaryStatus: canaryStatus,
                isQuarantined: isQuarantined
            )
        }
    }

    // MARK: - Phase B In-Memory Evaluation Under engineLock

    private func evaluatePreparedTargetLocked(
        prepared: PreparedTargetTelemetry,
        allowNotifications: Bool,
        persistState: Bool,
        nowTs: TimeInterval,
        formattedTime: String,
        formattedShortTime: String,
        cfg: DiskHealthConfig,
        hostThermalState: ProcessInfo.ThermalState,
        pendingActions: inout [PlannedActionExecution],
        pendingScheduledVerify: inout (mount: String, key: String)?,
        sampleMetadataByDriveKey: inout [String: TelemetrySampleMetadata]
    ) -> DiskHealthSnapshot {
        let hw = prepared.hardware
        let vendorName = hw.found ? cStringToSwift(hw.vendorName) : "Generic"
        let productName = hw.found ? cStringToSwift(hw.productName) : "Storage Device"
        let productRevision = hw.found ? cStringToSwift(hw.productRevision) : ""
        let bsdName = hw.found ? cStringToSwift(hw.bsdName) : ""
        let serialNumber = hw.found ? cStringToSwift(hw.serialNumber) : ""
        let mediaUUID = hw.found ? DriveIdentity.normalizeUUID(cStringToSwift(hw.mediaUUID)) : nil
        let interconnect = hw.found ? cStringToSwift(hw.interconnectType) : "Storage"
        let protocolType = hw.found ? cStringToSwift(hw.protocolType) : ""
        let linkSpeedFormatted = formatLinkSpeed(hw.linkSpeedBps, interconnect: interconnect)
        let fsMetrics = prepared.fsMetrics

        let resolvedKey: String?
        let identityUnresolved: Bool
        if hw.found {
            resolvedKey = DriveIdentity.resolve(
                serial: serialNumber,
                bsd: bsdName,
                mediaUUID: mediaUUID,
                known: Array(state.knownDrives.values),
                serialCount: prepared.serialCount
            )
            identityUnresolved = (resolvedKey == nil)
        } else {
            resolvedKey = DiskHealthSnapshot.canonicalDriveKey(
                serialNumber: serialNumber,
                bsdName: bsdName,
                mountPoint: prepared.mountToInspect,
                fallback: prepared.targetQuery.isEmpty ? "\(vendorName)-\(productName)" : prepared.targetQuery
            )
            identityUnresolved = false
        }
        let driveKey: String = resolvedKey ?? DriveIdentity.sessionOnlyIdentifier(
            bsd: bsdName,
            mountPoint: prepared.mountToInspect,
            fallback: prepared.targetQuery.isEmpty ? "\(vendorName)-\(productName)" : prepared.targetQuery
        )

        // Throughput & Latency Calculations (tracked independently per read/write channel)
        var readMBps = 0.0
        var writeMBps = 0.0
        var readThroughputValid = false
        var writeThroughputValid = false
        var intervalReadLatMs = 0.0
        var intervalWriteLatMs = 0.0
        var hasIntervalReadLatency = false
        var hasIntervalWriteLatency = false
        var intervalDurationSeconds: TimeInterval? = nil
        var intervalReadOps: UInt64? = nil
        var intervalWriteOps: UInt64? = nil
        var currentSessionId: String? = nil

        if prepared.isQuarantined || !hw.found || !hw.statsValid {
            throughputSamplesByDrive.removeValue(forKey: driveKey)
        } else {
            if let prev = throughputSamplesByDrive[driveKey], prev.timestamp > 0 {
                let bsdChanged = !prev.bsdName.isEmpty && !bsdName.isEmpty && prev.bsdName != bsdName
                let anyCounterReset =
                    hw.bytesRead < prev.bytesRead ||
                    hw.bytesWritten < prev.bytesWritten ||
                    hw.operationsRead < prev.operationsRead ||
                    hw.operationsWritten < prev.operationsWritten ||
                    hw.totalTimeReadNs < prev.totalTimeReadNs ||
                    hw.totalTimeWriteNs < prev.totalTimeWriteNs

                if bsdChanged || anyCounterReset || nowTs < prev.timestamp {
                    // Reconnect, counter reset, or backward clock step: start a new session with unknown interval deltas.
                    let newSession = UUID().uuidString
                    currentSessionId = newSession
                    throughputSamplesByDrive[driveKey] = DriveThroughputSample(
                        sessionId: newSession,
                        bsdName: bsdName,
                        bytesRead: hw.bytesRead,
                        bytesWritten: hw.bytesWritten,
                        operationsRead: hw.operationsRead,
                        operationsWritten: hw.operationsWritten,
                        totalTimeReadNs: hw.totalTimeReadNs,
                        totalTimeWriteNs: hw.totalTimeWriteNs,
                        timestamp: nowTs
                    )
                } else if nowTs == prev.timestamp {
                    // Zero elapsed time: preserve session baseline and treat interval deltas as unknown.
                    currentSessionId = prev.sessionId.isEmpty ? UUID().uuidString : prev.sessionId
                } else {
                    let dt = nowTs - prev.timestamp
                    let activeSession = prev.sessionId.isEmpty ? UUID().uuidString : prev.sessionId
                    currentSessionId = activeSession
                    intervalDurationSeconds = dt

                    readMBps = Double(hw.bytesRead - prev.bytesRead) / (1_000_000.0 * dt)
                    readThroughputValid = readMBps.isFinite && readMBps >= 0
                    writeMBps = Double(hw.bytesWritten - prev.bytesWritten) / (1_000_000.0 * dt)
                    writeThroughputValid = writeMBps.isFinite && writeMBps >= 0

                    let deltaOpsR = hw.operationsRead - prev.operationsRead
                    let deltaTimeNsR = hw.totalTimeReadNs - prev.totalTimeReadNs
                    intervalReadOps = deltaOpsR
                    if deltaOpsR >= TelemetryHistoryPoint.minLatencyOps {
                        intervalReadLatMs = Double(deltaTimeNsR) / Double(deltaOpsR) / 1_000_000.0
                        hasIntervalReadLatency = true
                    }

                    let deltaOpsW = hw.operationsWritten - prev.operationsWritten
                    let deltaTimeNsW = hw.totalTimeWriteNs - prev.totalTimeWriteNs
                    intervalWriteOps = deltaOpsW
                    if deltaOpsW >= TelemetryHistoryPoint.minLatencyOps {
                        intervalWriteLatMs = Double(deltaTimeNsW) / Double(deltaOpsW) / 1_000_000.0
                        hasIntervalWriteLatency = true
                    }

                    throughputSamplesByDrive[driveKey] = DriveThroughputSample(
                        sessionId: activeSession,
                        bsdName: bsdName,
                        bytesRead: hw.bytesRead,
                        bytesWritten: hw.bytesWritten,
                        operationsRead: hw.operationsRead,
                        operationsWritten: hw.operationsWritten,
                        totalTimeReadNs: hw.totalTimeReadNs,
                        totalTimeWriteNs: hw.totalTimeWriteNs,
                        timestamp: nowTs
                    )
                }
            } else {
                // First sample for this drive (or post-disconnect reconnect): start a new session with unknown interval deltas.
                let newSession = UUID().uuidString
                currentSessionId = newSession
                throughputSamplesByDrive[driveKey] = DriveThroughputSample(
                    sessionId: newSession,
                    bsdName: bsdName,
                    bytesRead: hw.bytesRead,
                    bytesWritten: hw.bytesWritten,
                    operationsRead: hw.operationsRead,
                    operationsWritten: hw.operationsWritten,
                    totalTimeReadNs: hw.totalTimeReadNs,
                    totalTimeWriteNs: hw.totalTimeWriteNs,
                    timestamp: nowTs
                )
            }
        }

        sampleMetadataByDriveKey[driveKey] = TelemetrySampleMetadata(
            intervalDurationSeconds: intervalDurationSeconds,
            intervalReadOps: intervalReadOps,
            intervalWriteOps: intervalWriteOps,
            readThroughputValid: readThroughputValid,
            writeThroughputValid: writeThroughputValid,
            sessionId: currentSessionId,
            wearSupported: hw.smartValid && prepared.smartFreshness == .live && hw.smartSourceType == 1,
            probeFailed: prepared.isQuarantined,
            hidTemperatureValid: !prepared.isQuarantined && prepared.smartFreshness == .unavailable && hw.temperatureValid
        )

        let avgReadLatMs = hasIntervalReadLatency ? intervalReadLatMs : ((hw.statsValid && hw.operationsRead > 0)
            ? (Double(hw.totalTimeReadNs) / Double(hw.operationsRead) / 1_000_000.0)
            : 0.0)
        let avgWriteLatMs = hasIntervalWriteLatency ? intervalWriteLatMs : ((hw.statsValid && hw.operationsWritten > 0)
            ? (Double(hw.totalTimeWriteNs) / Double(hw.operationsWritten) / 1_000_000.0)
            : 0.0)

        var driveState: DriveBaselineState
        if identityUnresolved {
            // Unresolved devices never read or write durable drive baselines.
            driveState = DriveBaselineState(bsdName: bsdName, serialNumber: serialNumber)
        } else {
            driveState = state.getDriveState(key: driveKey, bsdName: bsdName, serial: serialNumber)
            var baselineHw = hw
            // Exclude cached/recovered SMART samples from new baseline anchors and peak temperature trends.
            if prepared.smartFreshness == .cached {
                baselineHw.smartValid = false
                baselineHw.temperatureValid = false
                baselineHw.temperatureCelsius = 0
            }
            PersistentStateStore.synchronizeBaselines(driveState: &driveState, hardware: baselineHw, filesystem: fsMetrics)
            state.drives[driveKey] = driveState
        }

        let effectiveCfg = cfg.effectiveThresholds(forDriveKey: driveKey, hardware: hw)
        let sleepingNow = self.isSystemSleeping
        let inWakeGrace = sleepingNow || (lastWakeTime > 0 && (nowTs - lastWakeTime < 8.0))
        let evaluationContext = HealthEvaluationContext(
            nowTs: nowTs,
            config: effectiveCfg,
            hardware: hw,
            linkSpeedFormatted: linkSpeedFormatted,
            interconnect: interconnect,
            mountToInspect: prepared.mountToInspect,
            filesystem: fsMetrics,
            subpathsStatus: prepared.subpathsStatus,
            canaryOk: prepared.canaryOk,
            canaryLatencyMs: prepared.canaryLatencyMs,
            canaryError: prepared.canaryError,
            avgReadLatMs: avgReadLatMs,
            avgWriteLatMs: avgWriteLatMs,
            hasIntervalReadLatency: hasIntervalReadLatency,
            hasIntervalWriteLatency: hasIntervalWriteLatency,
            inWakeGrace: inWakeGrace,
            hostThermalState: hostThermalState,
            driveState: driveState,
            recentTemperatureSamples: recentTemperatureSamples[driveKey] ?? [],
            apfsContainer: prepared.apfsContainer,
            isControllerUnresponsive: prepared.isQuarantined,
            driveKey: driveKey,
            damagedExtents: driveState.damagedExtents,
            acknowledgedFaults: state.acknowledgedFaults
        )

        var issues: [HealthIssue] = []
        var score = 100

        for rule in StandardHealthRulePipeline.defaultRules {
            let outcome = rule.evaluate(context: evaluationContext)
            for msg in outcome.logMessages {
                ConfigManager.shared.log(msg)
            }
            issues.append(contentsOf: outcome.issues)
            score -= outcome.scorePenalty
            if let updatedTemps = outcome.updatedTemperatureSamples, prepared.smartFreshness != .cached {
                recentTemperatureSamples[driveKey] = updatedTemps
            }
            if outcome.healVerifyFailureToSkipped {
                let healedResult = driveState.lastVerifyResult.starts(with: "Skipped")
                    ? driveState.lastVerifyResult
                    : "Skipped: Requires administrator privileges (-69863)"
                if !identityUnresolved {
                    state.updateDriveState(key: driveKey) {
                        $0.lastVerifyOk = true
                        $0.lastVerifyResult = healedResult
                    }
                }
                driveState.lastVerifyOk = true
                driveState.lastVerifyResult = healedResult
            }
        }

        if identityUnresolved {
            issues.append(HealthIssue(
                code: "IDENTITY_UNRESOLVED",
                severity: .warning,
                title: "Drive Identity Unresolved (Session-Only)",
                detail: "Physical drive identity could not be uniquely verified (duplicate or placeholder serial, or missing/conflicting media UUID). Showing session-only identifier '\(driveKey)'; durable history, fault attribution, and automated actions are disabled for this device."
            ))
            ConfigManager.shared.log(
                "Unresolved drive identity for \(bsdName.isEmpty ? prepared.mountToInspect : bsdName); using session-only ID '\(driveKey)' and skipping durable association/automation.",
                deduplicateBurstWindow: 60.0
            )
        }

        score = max(0, min(100, score))

        if !identityUnresolved {
            // Persist exact per-rule active issue codes so hysteresis never leaks across unrelated rules
            state.updateDriveState(key: driveKey) {
                $0.activeIssueCodes = Set(issues.map(\.code))
            }
        }

        let overallSeverity: HealthSeverity = issues.reduce(.healthy) { current, issue in
            issue.severity.rank > current.rank ? issue.severity : current
        }

        let tbRead = Double(hw.dataUnitsRead) * 512_000.0 / 1_000_000_000_000.0
        let tbWritten = Double(hw.dataUnitsWritten) * 512_000.0 / 1_000_000_000_000.0
        let lifeRemaining = max(0, 100 - Int(hw.percentageUsed))
        let tempC = Int(hw.temperatureCelsius)
        let effectiveCustomKey: String? = (identityUnresolved || driveKey != DiskHealthSnapshot.canonicalDriveKey(
            serialNumber: serialNumber,
            bsdName: bsdName,
            mountPoint: fsMetrics.mountPoint,
            fallback: "\(vendorName)-\(productName)"
        )) ? driveKey : prepared.disambiguatedDriveKey

        var finalSnapshot = DiskHealthSnapshot(
            timestamp: nowTs,
            formattedTime: formattedTime,
            formattedShortTime: formattedShortTime,
            overallSeverity: overallSeverity,
            healthScore: score,
            issues: issues,
            hardwareFound: hw.found,
            vendorName: vendorName,
            productName: productName,
            productRevision: productRevision,
            bsdName: bsdName,
            serialNumber: serialNumber,
            usbSerialNumber: serialNumber,
            interconnectType: interconnect,
            protocolType: protocolType,
            isInternal: hw.isInternal,
            isRemovable: hw.isRemovable,
            linkSpeedBps: hw.linkSpeedBps,
            linkSpeedFormatted: linkSpeedFormatted,
            isMounted: fsMetrics.isMounted,
            mountPoint: fsMetrics.mountPoint,
            filesystemType: fsMetrics.filesystemType,
            isReadOnly: fsMetrics.isReadOnly,
            totalBytes: fsMetrics.totalBytes,
            freeBytes: fsMetrics.freeBytes,
            purgeableBytes: fsMetrics.purgeableBytes,
            usedBytes: fsMetrics.usedBytes,
            usedPercent: fsMetrics.usedPercent,
            subpathsStatus: prepared.subpathsStatus,
            canaryOk: prepared.canaryOk,
            canaryLatencyMs: prepared.canaryLatencyMs,
            canaryError: prepared.canaryError,
            smartValid: hw.smartValid,
            criticalWarning: hw.criticalWarning,
            temperatureCelsius: tempC,
            temperatureKelvin: Int(hw.temperatureKelvin),
            peakTemperatureCelsius: driveState.peakTemperatureCelsius,
            availableSpare: hw.availableSpare,
            availableSpareThreshold: hw.availableSpareThreshold,
            percentageUsed: hw.percentageUsed,
            lifeRemainingPercent: lifeRemaining,
            dataUnitsRead: hw.dataUnitsRead,
            dataUnitsWritten: hw.dataUnitsWritten,
            totalTerabytesRead: tbRead,
            totalTerabytesWritten: tbWritten,
            hostReadCommands: hw.hostReadCommands,
            hostWriteCommands: hw.hostWriteCommands,
            controllerBusyTime: hw.controllerBusyTime,
            powerCycles: hw.powerCycles,
            powerOnHours: hw.powerOnHours,
            unsafeShutdowns: hw.unsafeShutdowns,
            mediaErrors: hw.mediaErrors,
            errorInfoLogEntries: hw.errorInfoLogEntries,
            statsValid: hw.statsValid,
            sessionBytesRead: hw.bytesRead,
            sessionBytesWritten: hw.bytesWritten,
            operationsRead: hw.operationsRead,
            operationsWritten: hw.operationsWritten,
            errorsRead: hw.errorsRead,
            errorsWritten: hw.errorsWritten,
            retriesRead: hw.retriesRead,
            retriesWritten: hw.retriesWritten,
            avgReadLatencyMs: avgReadLatMs,
            avgWriteLatencyMs: avgWriteLatMs,
            readThroughputMBps: readMBps,
            writeThroughputMBps: writeMBps,
            lastVerifyResult: driveState.lastVerifyResult,
            lastVerifyOk: driveState.lastVerifyOk,
            customDriveKey: effectiveCustomKey,
            usbCurrentAvailableMa: hw.usbCurrentAvailableMa,
            usbCurrentRequiredMa: hw.usbCurrentRequiredMa,
            linkWidthLanes: hw.linkWidthLanes,
            smartSourceType: hw.smartSourceType,
            smartFreshness: prepared.smartFreshness,
            smartAgeSeconds: prepared.smartAgeSeconds,
            isControllerUnresponsive: prepared.isQuarantined,
            busErrorCount: hw.busErrorCount,
            busResetCount: hw.busResetCount,
            damagedExtents: driveState.damagedExtents,
            apfsContainer: prepared.apfsContainer
        )

        let rolling = TelemetryHistoryStore.shared.computeRollingForecasts(for: finalSnapshot)
        finalSnapshot.rolling7dTerabytesWrittenPerDay = rolling.rolling7dTBPerDay
        finalSnapshot.rolling30dTerabytesWrittenPerDay = rolling.rolling30dTBPerDay
        finalSnapshot.p95WriteLatencyMs = rolling.p95WriteLatencyMs
        finalSnapshot.p95TemperatureCelsius = rolling.p95TempCelsius
        let wearSupported = hw.smartValid && hw.smartSourceType == 1 && !prepared.isQuarantined
        if wearSupported {
            var wearPts = identityUnresolved ? [] : TelemetryHistoryStore.shared.wearHistoryPoints(for: driveKey, upTo: nowTs)
            let currentWearPt = TelemetryHistoryPoint.from(
                snapshot: finalSnapshot,
                metadata: TelemetrySampleMetadata(wearSupported: true, probeFailed: prepared.isQuarantined)
            )
            if currentWearPt.isSmartEligible && currentWearPt.percentageUsed != nil {
                wearPts.append(currentWearPt)
            }
            finalSnapshot.wearForecast = WearForecast.estimate(points: wearPts)
        } else {
            finalSnapshot.wearForecast = .unavailable
        }
        finalSnapshot.temperatureValid = hw.temperatureValid
        finalSnapshot.warningTempThresholdC = Int(hw.warningTempThresholdC)
        finalSnapshot.criticalTempThresholdC = Int(hw.criticalTempThresholdC)
        finalSnapshot.isRotational = hw.isRotational
        finalSnapshot.rotationRateRpm = hw.rotationRateRpm
        finalSnapshot.ataReallocatedSectors = hw.ataReallocatedSectors
        finalSnapshot.ataPendingSectors = hw.ataPendingSectors
        finalSnapshot.ataUncorrectableSectors = hw.ataUncorrectableSectors
        finalSnapshot.ataThresholdExceeded = hw.ataThresholdExceeded
        finalSnapshot.canaryStatus = prepared.canaryStatus
        finalSnapshot.firstSeenTimestamp = driveState.firstSeenTimestamp
        finalSnapshot.mediaUUID = mediaUUID
        finalSnapshot.identityUnresolved = identityUnresolved
        let incidentContext = IncidentContext.from(snapshot: finalSnapshot)
        let groupedIncidents = DriveIncident.group(driveKey: driveKey, issues: issues, context: incidentContext)
        finalSnapshot.incidents = groupedIncidents

        if persistState && !identityUnresolved {
            let resolutionEvidence = IncidentResolutionEvidence(
                hardwareFound: hw.found,
                smartFreshness: prepared.smartFreshness,
                smartValid: hw.smartValid,
                temperatureValid: hw.temperatureValid,
                statsValid: hw.statsValid,
                hasIntervalLatency: hasIntervalReadLatency || hasIntervalWriteLatency,
                isMounted: fsMetrics.isMounted,
                isControllerUnresponsive: prepared.isQuarantined,
                inWakeGrace: inWakeGrace,
                canaryStatus: prepared.canaryStatus,
                checkedRequiredPaths: !prepared.subpathsStatus.isEmpty,
                checkedApfs: prepared.apfsContainer != nil
            )
            _ = IncidentTransitionEngine.applyPoll(
                driveKey: driveKey,
                incidents: groupedIncidents,
                evidence: resolutionEvidence,
                nowTs: nowTs,
                state: &self.state
            )
        }

        if !identityUnresolved {
            let baselineHistory = TelemetryHistoryStore.shared.baselinePoints(for: driveKey, before: nowTs)
            let currentPoint = TelemetryHistoryPoint.from(snapshot: finalSnapshot, metadata: sampleMetadataByDriveKey[driveKey])
            finalSnapshot.trendAssessment = TrendAssessment.evaluate(history: baselineHistory, current: currentPoint)
        }

        // Update knownDrives registry only when physical identity resolved unambiguously
        if hw.found && !identityUnresolved && !driveKey.isEmpty {
            state.knownDrives[driveKey] = KnownDriveRecord(
                driveKey: driveKey,
                productName: productName,
                serialNumber: serialNumber,
                lastMountPoint: fsMetrics.mountPoint,
                lastBsdName: bsdName,
                lastSeenTimestamp: nowTs,
                cleanlyUnmountedAt: nil,
                mediaUUID: mediaUUID
            )
        }

        if allowNotifications && !identityUnresolved {
            let planned = AlertCoordinator.shared.processAlertsAndDigestLocked(
                snapshot: finalSnapshot,
                rawMetrics: hw,
                driveKey: driveKey,
                state: &self.state,
                config: cfg
            )
            if !planned.isEmpty {
                pendingActions.append(contentsOf: planned)
            }
        }

        if allowNotifications && !identityUnresolved && !sleepingNow && !isVerifyingInternal && pendingScheduledVerify == nil &&
           cfg.scheduledVerifyIntervalHours > 0 && fsMetrics.isMounted && !prepared.isQuarantined {
            let intervalSec = Double(cfg.scheduledVerifyIntervalHours) * 3600.0
            if (nowTs - driveState.lastVerifyTimestamp) >= intervalSec {
                pendingScheduledVerify = (fsMetrics.mountPoint, driveKey)
            }
        }

        return finalSnapshot
    }

    static func isValidUniqueSerial(_ s: String) -> Bool {
        return !DiskHealthSnapshot.isPlaceholderSerial(s)
    }

    static func isVirtualDiskMetrics(_ dev: DiskHardwareMetrics) -> Bool {
        let interconnect = cStringToSwift(dev.interconnectType).lowercased()
        let product = cStringToSwift(dev.productName).lowercased()
        let vendor = cStringToSwift(dev.vendorName).lowercased()
        if interconnect.contains("virtual") || interconnect.contains("file") {
            return true
        }
        if product.contains("disk image") || vendor.contains("disk image") {
            return true
        }
        return false
    }

    /// Evaluates health, performance, and SMART telemetry across all monitored physical storage devices.
    /// Phase A collects IOKit/VFS/canary telemetry without holding `engineLock`; Phase B evaluates
    /// pure rules and updates persistent state atomically under `engineLock`.
    @discardableResult
    func evaluateAllMonitoredDisks(
        forceCanary: Bool = false,
        allowNotifications: Bool = true,
        persistState: Bool = true,
        telemetryProvider: (any DiskTelemetryProvider)? = nil,
        liveInventory: [DiskHardwareMetrics]? = nil
    ) -> MultiDiskHealthSnapshot {
        return evaluateAllMonitoredDisksCore(
            forceCanary: forceCanary,
            allowNotifications: allowNotifications,
            persistState: persistState,
            telemetryProvider: telemetryProvider,
            nowTsOverride: nil,
            uptimeNsOverride: nil,
            liveInventory: liveInventory
        )
    }

    private func evaluateAllMonitoredDisksCore(
        forceCanary: Bool,
        allowNotifications: Bool,
        persistState: Bool,
        telemetryProvider: (any DiskTelemetryProvider)?,
        nowTsOverride: TimeInterval?,
        uptimeNsOverride: UInt64?,
        liveInventory: [DiskHardwareMetrics]? = nil
    ) -> MultiDiskHealthSnapshot {
        let provider = telemetryProvider ?? self.defaultTelemetryProvider
        let now = nowTsOverride.map(Date.init(timeIntervalSince1970:)) ?? Date()
        let nowTs = now.timeIntervalSince1970
        let currentUptimeNs = uptimeNsOverride ?? clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let formattedTime = isoTimestampFormatter.string(from: now)
        let formattedShortTime = shortTimeFormatter.string(from: now)
        let cfg = ConfigManager.shared.currentConfig

        let sleepingAtStart = self.isSystemSleeping

        // Phase A: Concurrent Unlocked Telemetry Acquisition
        let preparedTargets = collectPhaseATelemetry(
            liveInventory: liveInventory,
            cfg: cfg,
            provider: provider,
            forceCanary: forceCanary,
            isSystemSleeping: sleepingAtStart,
            nowTs: nowTs,
            currentUptimeNs: currentUptimeNs,
            uptimeNsOverridden: (uptimeNsOverride != nil)
        )
        let hostThermalState = provider.currentHostThermalState()
        let timeMachineStatus: TimeMachineStatus? = (cfg.timeMachineStaleWarningHours > 0 && !sleepingAtStart)
            ? provider.inspectTimeMachineStatus()
            : nil

        // Phase B: Synchronized Delta, Rule, State & Alert Planning (Zero Blocking Subprocesses Under Lock)
        var pendingActions: [PlannedActionExecution] = []
        var pendingScheduledVerify: (mount: String, key: String)? = nil
        var sampleMetadataByDriveKey: [String: TelemetrySampleMetadata] = [:]

        engineLock.lock()
        var snapshots = preparedTargets.map { prepared in
            evaluatePreparedTargetLocked(
                prepared: prepared,
                allowNotifications: allowNotifications,
                persistState: persistState,
                nowTs: nowTs,
                formattedTime: formattedTime,
                formattedShortTime: formattedShortTime,
                cfg: cfg,
                hostThermalState: hostThermalState,
                pendingActions: &pendingActions,
                pendingScheduledVerify: &pendingScheduledVerify,
                sampleMetadataByDriveKey: &sampleMetadataByDriveKey
            )
        }
        let isAllMode = cfg.monitorAllDisks || cfg.targetMode == .all
        if isAllMode && !ConfigManager.shared.hasExplicitSingleTargetOverride {
            let activeFoundKeys = Set(snapshots.filter(\.hardwareFound).map(\.driveKey))
            throughputSamplesByDrive = throughputSamplesByDrive.filter { activeFoundKeys.contains($0.key) }
        }

        // Synthesize offline alerts for missing expected/pinned drives in fleet mode (skip during explicit single-target CLI overrides)
        if !ConfigManager.shared.hasExplicitSingleTargetOverride &&
           (cfg.monitorAllDisks || cfg.targetMode == .all || !cfg.driveProfiles.isEmpty) {
            let activeKeys = Set(snapshots.map(\.driveKey))
            let sleepingNow = self.isSystemSleeping
            let inWakeGrace = sleepingNow || (lastWakeTime > 0 && (nowTs - lastWakeTime < 8.0))
            if !inWakeGrace {
                for (knownKey, record) in state.knownDrives where !activeKeys.contains(knownKey) {
                    guard let profile = cfg.driveProfiles[knownKey], profile.expectedConnected, !profile.excluded else { continue }
                    let daCleanAt = DiskArbitrationMonitor.shared.lastCleanUnmountTimestamp(bsdName: record.lastBsdName, mountPoint: record.lastMountPoint)
                    var effectiveRec = record
                    if let daTs = daCleanAt, (effectiveRec.cleanlyUnmountedAt ?? 0) < daTs {
                        effectiveRec.cleanlyUnmountedAt = daTs
                        state.knownDrives[knownKey] = effectiveRec
                    }
                    let observedClean = (effectiveRec.cleanlyUnmountedAt != nil && (effectiveRec.cleanlyUnmountedAt! >= effectiveRec.lastSeenTimestamp - 60.0))
                    if let missingSnap = Self.synthesizeMissingDriveSnapshot(
                        record: effectiveRec,
                        profile: profile,
                        nowTs: nowTs,
                        observedCleanUnmount: observedClean
                    ) {
                        snapshots.append(missingSnap)
                        if persistState {
                            let offlineEvidence = IncidentResolutionEvidence(
                                hardwareFound: false,
                                smartFreshness: .unavailable,
                                smartValid: false,
                                temperatureValid: false,
                                statsValid: false,
                                isMounted: false,
                                isControllerUnresponsive: false,
                                inWakeGrace: false,
                                canaryStatus: .disabled
                            )
                            _ = IncidentTransitionEngine.applyPoll(
                                driveKey: knownKey,
                                incidents: missingSnap.incidents ?? [],
                                evidence: offlineEvidence,
                                nowTs: nowTs,
                                state: &self.state
                            )
                        }
                        if allowNotifications {
                            let planned = AlertCoordinator.shared.processAlertsAndDigestLocked(
                                snapshot: missingSnap,
                                rawMetrics: DiskHardwareMetrics(),
                                driveKey: knownKey,
                                state: &self.state,
                                config: cfg
                            )
                            if !planned.isEmpty { pendingActions.append(contentsOf: planned) }
                        }
                    }
                }
            }
        }

        let fleetIssues = FleetHealthRulePipeline.evaluateFleetIssues(
            disks: snapshots,
            hostThermalState: hostThermalState,
            timeMachineStatus: timeMachineStatus,
            config: cfg
        )

        for idx in snapshots.indices {
            snapshots[idx].advice = DriveAdvice.make(
                snapshot: snapshots[idx],
                backup: timeMachineStatus,
                staleThresholdHours: cfg.timeMachineStaleWarningHours
            )
        }

        var worstSeverity: HealthSeverity = .healthy
        var worstScore: Int = snapshots.isEmpty ? 100 : Int.max
        var scoreSum: Int = 0
        var totalIssues: Int = 0
        for snap in snapshots {
            if snap.overallSeverity.rank > worstSeverity.rank {
                worstSeverity = snap.overallSeverity
            }
            if snap.healthScore < worstScore {
                worstScore = snap.healthScore
            }
            scoreSum += snap.healthScore
            totalIssues += snap.issues.count
        }
        for fIssue in fleetIssues {
            if fIssue.severity.rank > worstSeverity.rank {
                worstSeverity = fIssue.severity
            }
            let penalty = (fIssue.severity == .critical) ? 25 : 10
            worstScore = max(0, worstScore - penalty)
            totalIssues += 1
        }
        let avgScore = snapshots.isEmpty ? 100 : (scoreSum / snapshots.count)

        let multi = MultiDiskHealthSnapshot(
            timestamp: nowTs,
            formattedTime: formattedTime,
            formattedShortTime: formattedShortTime,
            overallSeverity: worstSeverity,
            worstHealthScore: worstScore,
            averageHealthScore: avgScore,
            totalIssuesCount: totalIssues,
            disks: snapshots,
            fleetIssues: fleetIssues,
            timeMachineStatus: timeMachineStatus
        )

        if allowNotifications {
            AlertCoordinator.shared.processFleetAlertsAndDigestLocked(
                multiSnapshot: multi,
                state: &self.state,
                config: cfg,
                nowTs: nowTs
            )
        }

        snapshotLock.lock()
        self.latestMultiSnapshotInternal = multi
        self.state.lastOverallSeverity = worstSeverity.rawValue

        if selectedDashboardDriveKeyInternal.isEmpty || !snapshots.contains(where: { $0.driveKey == selectedDashboardDriveKeyInternal }) {
            selectedDashboardDriveKeyInternal = multi.primarySnapshot?.driveKey ?? snapshots.first?.driveKey ?? ""
        }
        let resolvedSelectedKey = selectedDashboardDriveKeyInternal
        let primary = snapshots.first(where: { $0.driveKey == resolvedSelectedKey }) ?? multi.primarySnapshot ?? snapshots.first
        self.latestSnapshotInternal = primary
        snapshotLock.unlock()

        if persistState, let primary {
            var newlyRecorded: [DiskHealthSnapshot] = []
            for snap in snapshots where !snap.identityUnresolved && snap.smartFreshness != .cached {
                let meta = sampleMetadataByDriveKey[snap.driveKey]
                if TelemetryHistoryStore.shared.recordSnapshot(snap, metadata: meta, persistToDisk: false) {
                    newlyRecorded.append(snap)
                }
            }
            if !newlyRecorded.isEmpty {
                TelemetryHistoryStore.shared.flushBatch(snapshots: newlyRecorded, metadataByDriveKey: sampleMetadataByDriveKey)
            }
            PersistentStateStore.saveLatestStatus(multi: multi, primary: primary)
            saveStateLocked()
        }
        engineLock.unlock()

        // Publish fresh telemetry immediately after Phase B so UI updates never stall behind Phase C rule actions,
        // while preserving any newer user drive selection made concurrently via selectDashboardDrive(key:).
        let publishSnapshots: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.snapshotLock.lock()
            let currentKey = self.selectedDashboardDriveKeyInternal
            let effectiveKey: String
            if !currentKey.isEmpty, multi.disks.contains(where: { $0.driveKey == currentKey }) {
                effectiveKey = currentKey
            } else {
                effectiveKey = resolvedSelectedKey
                self.selectedDashboardDriveKeyInternal = effectiveKey
            }
            let effectivePrimary = multi.disks.first(where: { $0.driveKey == effectiveKey }) ?? primary
            self.latestSnapshotInternal = effectivePrimary
            self.snapshotLock.unlock()

            if self.selectedDashboardDriveKey != effectiveKey {
                self.selectedDashboardDriveKey = effectiveKey
            }
            self.publishedMultiSnapshot = multi
            self.publishedSnapshot = effectivePrimary
        }
        if Thread.isMainThread {
            publishSnapshots()
        } else {
            DispatchQueue.main.async(execute: publishSnapshots)
        }

        // Phase C (Unlocked): Execute Planned Automation Rules & Scheduled Verify Outside engineLock
        if !pendingActions.isEmpty {
            let executed = ActionRuleEngine.shared.executePlannedActions(pendingActions)
            if !executed.isEmpty {
                recordActionExecutions(executed, persistState: persistState)
            }
        }
        if let scheduled = pendingScheduledVerify {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.runVolumeVerification(targetMountOverride: scheduled.mount, driveKeyOverride: scheduled.key, sendTelegram: true)
            }
        }

        return multi
    }

    /// Backward-compatible single-drive evaluation returning the snapshot of the selected drive.
    @discardableResult
    func evaluateHealth(
        forceCanary: Bool = false,
        allowNotifications: Bool = true,
        persistState: Bool = true,
        telemetryProvider: (any DiskTelemetryProvider)? = nil
    ) -> DiskHealthSnapshot {
        let multi = evaluateAllMonitoredDisks(
            forceCanary: forceCanary,
            allowNotifications: allowNotifications,
            persistState: persistState,
            telemetryProvider: telemetryProvider
        )
        if let snap = self.currentSnapshot ?? multi.primarySnapshot ?? multi.disks.first {
            return snap
        }
        // Defensive fallback (evaluateAllMonitoredDisks always produces >= 1 disk)
        let now = Date()
        return DiskHealthSnapshot(
            timestamp: now.timeIntervalSince1970,
            formattedTime: isoTimestampFormatter.string(from: now),
            formattedShortTime: shortTimeFormatter.string(from: now),
            overallSeverity: .healthy,
            healthScore: 100,
            issues: [],
            hardwareFound: false,
            vendorName: "Generic",
            productName: "Storage Device",
            productRevision: "",
            bsdName: "",
            serialNumber: "",
            usbSerialNumber: "",
            interconnectType: "Storage",
            protocolType: "",
            isInternal: false,
            isRemovable: false,
            linkSpeedBps: 0,
            linkSpeedFormatted: "Storage",
            isMounted: false,
            mountPoint: "",
            filesystemType: "",
            isReadOnly: false,
            totalBytes: 0,
            freeBytes: 0,
            usedBytes: 0,
            usedPercent: 0,
            subpathsStatus: [:],
            canaryOk: false,
            canaryLatencyMs: 0,
            canaryError: "No devices",
            smartValid: false,
            criticalWarning: 0,
            temperatureCelsius: 0,
            peakTemperatureCelsius: 0,
            availableSpare: 0,
            availableSpareThreshold: 0,
            percentageUsed: 0,
            lifeRemainingPercent: 100,
            totalTerabytesRead: 0,
            totalTerabytesWritten: 0,
            powerCycles: 0,
            powerOnHours: 0,
            unsafeShutdowns: 0,
            mediaErrors: 0,
            errorInfoLogEntries: 0,
            statsValid: false,
            sessionBytesRead: 0,
            sessionBytesWritten: 0,
            operationsRead: 0,
            operationsWritten: 0,
            errorsRead: 0,
            errorsWritten: 0,
            retriesRead: 0,
            retriesWritten: 0,
            avgReadLatencyMs: 0,
            avgWriteLatencyMs: 0,
            readThroughputMBps: 0,
            writeThroughputMBps: 0,
            lastVerifyResult: "Not run yet",
            lastVerifyOk: true,
            smartFreshness: .unavailable,
            smartAgeSeconds: nil
        )
    }

    #if TESTING
    @discardableResult
    func evaluateHealthAt(
        nowTs: TimeInterval,
        uptimeNs: UInt64? = nil,
        forceCanary: Bool = false,
        allowNotifications: Bool = false,
        persistState: Bool = false,
        telemetryProvider: (any DiskTelemetryProvider)? = nil
    ) -> DiskHealthSnapshot {
        let multi = evaluateAllMonitoredDisksCore(
            forceCanary: forceCanary,
            allowNotifications: allowNotifications,
            persistState: persistState,
            telemetryProvider: telemetryProvider,
            nowTsOverride: nowTs,
            uptimeNsOverride: uptimeNs
        )
        return self.currentSnapshot ?? multi.primarySnapshot ?? multi.disks[0]
    }
    #endif

    // MARK: - Volume Verification Delegation

    func runVolumeVerification(
        targetMountOverride: String? = nil,
        driveKeyOverride: String? = nil,
        sendTelegram: Bool = true,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        // Resolve current snapshot OUTSIDE engineLock so Phase A never executes under engineLock
        let multi = self.currentMultiSnapshot
        let resolvedSnap: DiskHealthSnapshot
        if let overrideKey = driveKeyOverride, let found = multi?.disks.first(where: { $0.driveKey == overrideKey }) {
            resolvedSnap = found
        } else if let current = self.currentSnapshot {
            resolvedSnap = current
        } else {
            resolvedSnap = self.evaluateHealth(forceCanary: false, allowNotifications: false)
        }

        let snapMount = resolvedSnap.mountPoint
        let cfgVol = ConfigManager.shared.currentConfig.targetVolumePath ?? ""
        let target = targetMountOverride ?? [snapMount, cfgVol].first(where: { !$0.isEmpty })
            ?? (resolvedSnap.hardwareFound && !resolvedSnap.bsdName.isEmpty ? "/dev/\(resolvedSnap.bsdName)" : "")
        guard !target.isEmpty, !resolvedSnap.isControllerUnresponsive,
              resolvedSnap.hardwareFound || resolvedSnap.isMounted else {
            let queryHint = ConfigManager.shared.currentConfig.targetDeviceQuery.map { " '\($0)'" } ?? ""
            completion?(false, "Verification aborted: Selected drive\(queryHint) is unavailable.")
            return
        }

        engineLock.lock()
        if isVerifyingInternal {
            engineLock.unlock()
            completion?(false, "Verification already in progress")
            return
        }
        isVerifyingInternal = true
        engineLock.unlock()

        let capturedDriveKey = driveKeyOverride ?? resolvedSnap.driveKey

        if Thread.isMainThread {
            self.isVerifyingVolume = true
        } else {
            DispatchQueue.main.async { self.isVerifyingVolume = true }
        }

        ConfigManager.shared.log("Starting diskutil verifyVolume on '\(target)' (driveKey: \(capturedDriveKey))...")

        VolumeVerifierService.shared.runVolumeVerification(target: target) { [weak self] ok, summary in
            guard let self = self else { return }

            self.engineLock.lock()
            if !resolvedSnap.identityUnresolved {
                let wasSkipped = summary.starts(with: "Skipped")
                let verifyTs = Date().timeIntervalSince1970
                self.state = PersistentStateStore.updateState(currentState: self.state, lastSavedState: &self.lastSavedState) { st in
                    st.updateDriveState(key: capturedDriveKey) {
                        if !wasSkipped {
                            $0.lastVerifyTimestamp = verifyTs
                        }
                        $0.lastVerifyOk = ok
                        $0.lastVerifyResult = summary
                    }
                }
            }
            self.engineLock.unlock()

            ConfigManager.shared.log("Volume verification finished: ok=\(ok), result=\(summary)")

            let fleet = self.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: sendTelegram && !ok)
            let updatedSnap = fleet.disks.first(where: { $0.driveKey == capturedDriveKey })
                ?? fleet.primarySnapshot
                ?? self.currentSnapshot
                ?? resolvedSnap

            if sendTelegram && !summary.starts(with: "Skipped") {
                let title: String
                if summary.starts(with: "Verified OK") {
                    title = "\(updatedSnap.productName) File System Verification Passed"
                } else {
                    title = "\(updatedSnap.productName) File System Verification FAILED"
                }
                let html = TelegramNotifier.shared.formatReportHTML(snapshot: updatedSnap, title: title)
                AlertCoordinator.shared.dispatchTelegramAsync(htmlText: html, disableNotification: ok)
            }

            self.engineLock.lock()
            self.isVerifyingInternal = false
            self.engineLock.unlock()

            DispatchQueue.main.async {
                self.isVerifyingVolume = false
            }
            completion?(ok, summary)
        }
    }

    // MARK: - Alert Coordinator Forwarding & Automation Simulation

    func waitForPendingNotifications(timeout: TimeInterval = 16.0) {
        AlertCoordinator.shared.waitForPendingNotifications(timeout: timeout)
    }

    static func makeRuleScriptEnvironment(snapshot: DiskHealthSnapshot, rule: ActionRule, triggerReason: String) -> [String: String] {
        AlertCoordinator.makeRuleScriptEnvironment(snapshot: snapshot, rule: rule, triggerReason: triggerReason)
    }

    func lastRuleFiredTimestamp(forKey scopedRuleKey: String) -> TimeInterval? {
        engineLock.lock()
        defer { engineLock.unlock() }
        return state.lastRuleFiredTimestampById[scopedRuleKey]
    }

    func markRuleFired(key scopedRuleKey: String, timestamp: TimeInterval) {
        engineLock.lock()
        state.lastRuleFiredTimestampById[scopedRuleKey] = timestamp
        saveStateLocked()
        engineLock.unlock()
    }

    /// Simulates or live-executes an `ActionRule` against either a provided snapshot or a synthetic matching snapshot,
    /// recording the result in the persistent audit log.
    @discardableResult
    func simulateActionRule(
        _ rule: ActionRule,
        on snapshotOverride: DiskHealthSnapshot? = nil,
        executeLive: Bool = false,
        persistAuditRecord: Bool = true
    ) -> ActionExecutionRecord {
        let baseSnap = snapshotOverride ?? self.currentSnapshot
        let (simSnap, prevSev, simRates) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: rule, baseSnapshot: baseSnap)
        let targetSnap = snapshotOverride ?? simSnap
        let (matched, reason) = ActionRuleEngine.evaluateRuleCondition(
            rule: rule,
            snapshot: targetSnap,
            previousSeverity: prevSev,
            historyRates: simRates,
            isSleepNotificationEvent: (rule.triggerMetric == .systemWillSleep)
        )

        let record: ActionExecutionRecord
        if snapshotOverride != nil && !matched {
            let nowTs = Date().timeIntervalSince1970
            record = ActionExecutionRecord(
                id: UUID().uuidString,
                timestamp: nowTs,
                formattedTime: isoTimestampFormatter.string(from: Date(timeIntervalSince1970: nowTs)),
                ruleId: rule.id,
                ruleName: rule.name,
                driveKey: targetSnap.driveKey,
                driveDisplayName: targetSnap.productName,
                actionType: rule.actionType,
                status: .skipped,
                triggerReason: reason,
                outputDetail: "Rule condition did not match provided snapshot; action skipped."
            )
        } else {
            record = ActionRuleEngine.shared.executeRuleAction(
                rule: rule,
                snapshot: targetSnap,
                triggerReason: reason,
                nowTs: Date().timeIntervalSince1970,
                dryRun: !executeLive || rule.dryRunOnly
            )
        }

        if persistAuditRecord {
            engineLock.lock()
            ActionRuleEngine.shared.appendAuditRecord(record, to: &self.state)
            saveStateLocked()
            let updatedLog = self.state.recentActionExecutions
            engineLock.unlock()

            if Thread.isMainThread {
                self.publishedActionLog = updatedLog
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.publishedActionLog = updatedLog
                }
            }
        }
        return record
    }

    /// Clears the rule execution audit log in `state.json` transactionally so merge never resurrects cleared rows.
    func clearActionAuditLog() {
        engineLock.lock()
        self.state = PersistentStateStore.updateState(currentState: self.state, lastSavedState: &self.lastSavedState) { st in
            st.recentActionExecutions.removeAll()
        }
        let updatedLog = self.state.recentActionExecutions
        engineLock.unlock()
        if Thread.isMainThread {
            self.publishedActionLog = updatedLog
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.publishedActionLog = updatedLog
            }
        }
    }

    func testAlertScriptResult(timeoutSec: TimeInterval = 15.0) -> Result<String, DiskHealthError> {
        let snap = self.currentSnapshot ?? self.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false)
        return AlertCoordinator.shared.testAlertScriptResult(snapshot: snap, timeoutSec: timeoutSec)
    }

    func testAlertScript() -> (ok: Bool, summary: String) {
        switch testAlertScriptResult() {
        case .success(let msg):
            return (true, msg)
        case .failure(let err):
            switch err {
            case .configurationInvalid(let reason):
                return (false, reason)
            case .scriptNotExecutable(let path):
                return (false, "Alert script is not executable: \(path)")
            case .scriptExecutionFailed(_, let output):
                return (false, output)
            default:
                return (false, err.localizedDescription)
            }
        }
    }

    // MARK: - Surface Read Scan Delegation

    func resolveIdentityForScan(
        mountPoint: String,
        telemetryProvider: (any DiskTelemetryProvider)? = nil
    ) -> (resolvedKey: String?, sessionKey: String, identityUnresolved: Bool, mediaUUID: String?, serialNumber: String, bsdName: String) {
        let provider = telemetryProvider ?? self.defaultTelemetryProvider
        let hardware = provider.readHardwareMetrics(query: mountPoint)
        let inventory = provider.physicalDeviceInventory(maxCount: 32)
        let serialCounts = DriveIdentity.physicalSerialCounts(in: inventory)
        let effSerialCount = DriveIdentity.effectiveSerialCount(for: hardware, in: inventory, serialCounts: serialCounts)
        let bsdName = hardware.found ? cStringToSwift(hardware.bsdName) : ""
        let serialNumber = hardware.found ? cStringToSwift(hardware.serialNumber) : ""
        let mediaUUID = hardware.found ? DriveIdentity.normalizeUUID(cStringToSwift(hardware.mediaUUID)) : nil
        let knownRecords: [KnownDriveRecord] = {
            engineLock.lock()
            defer { engineLock.unlock() }
            return Array(state.knownDrives.values)
        }()
        let resolvedKey: String? = hardware.found
            ? DriveIdentity.resolve(
                serial: serialNumber,
                bsd: bsdName,
                mediaUUID: mediaUUID,
                known: knownRecords,
                serialCount: effSerialCount
            )
            : nil
        let sessionKey = DriveIdentity.sessionOnlyIdentifier(bsd: bsdName, mountPoint: mountPoint)
        return (resolvedKey, sessionKey, resolvedKey == nil, mediaUUID, serialNumber, bsdName)
    }

    func runSurfaceReadScan(
        targetMount: String? = nil,
        mode: SurfaceScanMode = .quick,
        maxBytesToScan: UInt64? = nil,
        cancellationToken: SurfaceScanCancellationToken? = nil,
        progressHandler: ((SurfaceScanProgress) -> Void)? = nil,
        telemetryProvider: (any DiskTelemetryProvider)? = nil
    ) -> SurfaceScannerService.ScanResult {
        let provider = telemetryProvider ?? self.defaultTelemetryProvider
        let cfg = ConfigManager.shared.currentConfig
        let targetPath: String
        if let mount = targetMount ?? cfg.targetVolumePath, !mount.isEmpty {
            targetPath = mount
        } else if let query = cfg.targetDeviceQuery, !query.isEmpty {
            let hardware = provider.readHardwareMetrics(query: query)
            let bsdName = cStringToSwift(hardware.bsdName)
            guard hardware.found, let mount = provider.findMountPoint(forBsdName: bsdName) else {
                return .init(ok: false, summary: "Surface scan aborted: No mounted volume for device '\(query)'.")
            }
            targetPath = mount
        } else if let snap = currentSnapshot {
            guard snap.isMounted, !snap.mountPoint.isEmpty, !snap.isControllerUnresponsive else {
                return .init(ok: false, summary: "Surface scan aborted: Selected drive is unavailable.")
            }
            targetPath = snap.mountPoint
        } else {
            targetPath = "/"
        }

        if ParallelDriveProber.shared.isMountQuarantined(targetPath) {
            return .init(ok: false, summary: "Surface scan aborted: Target volume '\(targetPath)' is quarantined due to unresponsive storage controller.")
        }

        let fsMetrics = provider.inspectFilesystem(mountPath: targetPath)
        guard fsMetrics.isMounted, !fsMetrics.mountPoint.isEmpty else {
            return .init(ok: false, summary: "Surface scan aborted: Target volume '\(targetPath)' is not mounted.")
        }

        // Capture physical identity before I/O via the shared conservative resolver.
        let mount = fsMetrics.mountPoint
        let beforeIdentity = resolveIdentityForScan(mountPoint: mount, telemetryProvider: provider)

        let res = SurfaceScannerService.shared.runSurfaceReadScan(
            mountPoint: fsMetrics.mountPoint,
            totalBytes: fsMetrics.totalBytes,
            freeBytes: fsMetrics.freeBytes,
            mode: mode,
            maxBytesToScan: maxBytesToScan,
            cancellationToken: cancellationToken,
            progressHandler: progressHandler
        )
        let rewriteDowngradedSummary: (String, ScanCoverage, ScanCoverage) -> String = { summary, original, downgraded in
            guard downgraded == .partial, original != .partial else { return summary }
            return summary
                .replacingOccurrences(of: "PASSED [", with: "PARTIAL [")
                .replacingOccurrences(of: "• \(original.displayLabel)]", with: "• Partial]")
        }
        guard let driveKey = beforeIdentity.resolvedKey, !beforeIdentity.identityUnresolved else {
            let note = " Identity unresolved: displayed under session-only ID '\(beforeIdentity.sessionKey)'; durable state was not updated."
            let downgradedCoverage: ScanCoverage = (res.coverage == .complete) ? .partial : res.coverage
            let downgradedOk = (res.coverage == .complete) ? false : res.ok
            return .init(
                ok: downgradedOk,
                summary: rewriteDowngradedSummary(res.summary, res.coverage, downgradedCoverage) + note,
                filesScanned: res.filesScanned,
                bytesScanned: res.bytesScanned,
                readErrors: res.readErrors,
                elapsedMs: res.elapsedMs,
                damagedExtents: res.damagedExtents,
                coverage: downgradedCoverage,
                skippedPermissionFiles: res.skippedPermissionFiles,
                skippedDatalessFiles: res.skippedDatalessFiles,
                skippedFiles: res.skippedFiles,
                traversalErrors: res.traversalErrors,
                unexpectedEOFCount: res.unexpectedEOFCount,
                wasCancelled: res.wasCancelled,
                wasCapped: res.wasCapped,
                identityChanged: res.identityChanged
            )
        }

        // Recheck physical identity after I/O before clearing damage or attributing new extents.
        let afterIdentity = resolveIdentityForScan(mountPoint: mount, telemetryProvider: provider)
        let identityUnchanged = !afterIdentity.identityUnresolved
            && afterIdentity.resolvedKey == driveKey
            && afterIdentity.mediaUUID == beforeIdentity.mediaUUID
            && afterIdentity.serialNumber == beforeIdentity.serialNumber
            && afterIdentity.bsdName == beforeIdentity.bsdName

        guard identityUnchanged else {
            let note = " Drive identity changed or became uncertain during scan; durable state was not updated."
            let downgradedCoverage: ScanCoverage = (res.coverage == .cancelled || res.coverage == .failed) ? res.coverage : .partial
            return .init(
                ok: false,
                summary: rewriteDowngradedSummary(res.summary, res.coverage, downgradedCoverage) + note,
                filesScanned: res.filesScanned,
                bytesScanned: res.bytesScanned,
                readErrors: res.readErrors,
                elapsedMs: res.elapsedMs,
                damagedExtents: res.damagedExtents,
                coverage: downgradedCoverage,
                skippedPermissionFiles: res.skippedPermissionFiles,
                skippedDatalessFiles: res.skippedDatalessFiles,
                skippedFiles: res.skippedFiles,
                traversalErrors: res.traversalErrors,
                unexpectedEOFCount: res.unexpectedEOFCount,
                wasCancelled: res.wasCancelled,
                wasCapped: res.wasCapped,
                identityChanged: true
            )
        }

        guard res.coverage == .complete || !res.damagedExtents.isEmpty else { return res }

        // CLI exits immediately after this call. Commit the scan result before returning.
        engineLock.lock()
        let updateResult = PersistentStateStore.updateStateWithStatus(currentState: state, lastSavedState: &lastSavedState) { stored in
            PersistentStateStore.applyScanResult(res, driveKey: driveKey, to: &stored)
        }
        if updateResult.committed {
            state = updateResult.state
        }
        engineLock.unlock()
        guard updateResult.committed else {
            ConfigManager.shared.log("ERROR: Failed to commit surface scan result for '\(driveKey)' to state.json.")
            let note = " Durable state commit failed; scan result was not persisted."
            let downgradedCoverage: ScanCoverage = (res.coverage == .complete) ? .partial : res.coverage
            return .init(
                ok: false,
                summary: rewriteDowngradedSummary(res.summary, res.coverage, downgradedCoverage) + note,
                filesScanned: res.filesScanned,
                bytesScanned: res.bytesScanned,
                readErrors: res.readErrors,
                elapsedMs: res.elapsedMs,
                damagedExtents: res.damagedExtents,
                coverage: downgradedCoverage,
                skippedPermissionFiles: res.skippedPermissionFiles,
                skippedDatalessFiles: res.skippedDatalessFiles,
                skippedFiles: res.skippedFiles,
                traversalErrors: res.traversalErrors,
                unexpectedEOFCount: res.unexpectedEOFCount,
                wasCancelled: res.wasCancelled,
                wasCapped: res.wasCapped,
                identityChanged: res.identityChanged
            )
        }
        if res.readErrors > 0 {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                _ = self?.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: true, persistState: true)
            }
        }
        return res
    }
}
