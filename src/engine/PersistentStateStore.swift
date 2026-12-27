// ============================================================================
// File: PersistentStateStore.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Atomic inter-process persistent state storage (state.json),
//          cross-process flock locking, migration, baseline anchoring/reset,
//          and latest_status.json serialization.
// Concurrency: Called under DiskHealthMonitor engineLock with state.lock flock.
// ============================================================================

import Foundation
import Darwin

/// Encapsulates persistent state loading, migration, atomic saving, and per-drive baseline management.
enum PersistentStateStore {
    static let prettyJSONEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static func withStateFileLock<T>(_ body: () -> T) -> T {
        let lockPath = "\(ConfigManager.shared.stateDir)/state.lock"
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

    /// Loads `state.json` under `state.lock` flock and runs idempotent migrations for stale verification/alert flags.
    static func loadState() -> DiskPersistentState {
        let path = ConfigManager.shared.stateFilePath
        return withStateFileLock {
            guard FileManager.default.fileExists(atPath: path) else {
                return DiskPersistentState()
            }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                ConfigManager.shared.log("Warning: Unable to read state.json at \(path); starting with fresh state.")
                return DiskPersistentState()
            }
            guard var decoded = try? JSONDecoder().decode(DiskPersistentState.self, from: data) else {
                let backupPath = "\(path).corrupt.\(Int(Date().timeIntervalSince1970))"
                _ = AtomicFileWriter.writeRestricted(data: data, toPath: backupPath, permissions: 0o600)
                ConfigManager.shared.log("Warning: Failed to decode state.json; preserved backup at \(backupPath).")
                return DiskPersistentState()
            }
            var migrated = false
            for (k, var d) in decoded.drives {
                if !d.lastVerifyOk && VolumeVerifierService.isNonCorruptionVerifyFailure(d.lastVerifyResult) {
                    d.lastVerifyOk = true
                    d.lastVerifyResult = "Skipped: Requires administrator privileges (-69863)"
                    if d.lastOverallSeverity == HealthSeverity.critical.rawValue {
                        d.lastOverallSeverity = HealthSeverity.healthy.rawValue
                    }
                    decoded.drives[k] = d
                    migrated = true
                }
                if d.lastVerifyOk {
                    let verifyAlertKey = "\(k):VOLUME_VERIFY_FAILED"
                    if decoded.lastAlertTimestampByCode.removeValue(forKey: verifyAlertKey) != nil {
                        migrated = true
                    }
                }
                if d.lastVerifyResult == "Not run yet" && d.lastVerifyTimestamp > 0 {
                    d.lastVerifyTimestamp = 0
                    decoded.drives[k] = d
                    migrated = true
                }
            }
            if decoded.lastAlertTimestampByCode.removeValue(forKey: "VOLUME_VERIFY_FAILED") != nil {
                migrated = true
            }
            if migrated {
                if decoded.lastOverallSeverity == HealthSeverity.critical.rawValue &&
                   !decoded.drives.values.contains(where: { $0.lastOverallSeverity == HealthSeverity.critical.rawValue }) {
                    decoded.lastOverallSeverity = HealthSeverity.healthy.rawValue
                }
                if let outData = try? prettyJSONEncoder.encode(decoded) {
                    _ = AtomicFileWriter.writeRestricted(data: outData, toPath: path, permissions: 0o600)
                }
            }
            return decoded
        }
    }

    /// Merges an incoming state snapshot with the latest on-disk state so concurrent
    /// CLI/LaunchAgent/Menu Bar processes never overwrite each other's disjoint drives,
    /// cooldowns, acknowledgments, snoozes, or action audit logs.
    static func mergeStates(onDisk: DiskPersistentState, incoming: DiskPersistentState) -> DiskPersistentState {
        var merged = incoming
        if merged.monitoredTarget.isEmpty { merged.monitoredTarget = onDisk.monitoredTarget }
        if merged.lastDailySummaryDate.isEmpty { merged.lastDailySummaryDate = onDisk.lastDailySummaryDate }

        for (driveKey, diskDrive) in onDisk.drives {
            if var incDrive = merged.drives[driveKey] {
                if diskDrive.peakTemperatureCelsius > incDrive.peakTemperatureCelsius {
                    incDrive.peakTemperatureCelsius = diskDrive.peakTemperatureCelsius
                }
                if diskDrive.lastVerifyTimestamp > incDrive.lastVerifyTimestamp {
                    incDrive.lastVerifyTimestamp = diskDrive.lastVerifyTimestamp
                    incDrive.lastVerifyResult = diskDrive.lastVerifyResult
                    incDrive.lastVerifyOk = diskDrive.lastVerifyOk
                }
                if incDrive.damagedExtents.isEmpty && !diskDrive.damagedExtents.isEmpty {
                    incDrive.damagedExtents = diskDrive.damagedExtents
                } else if !diskDrive.damagedExtents.isEmpty {
                    incDrive.damagedExtents = SurfaceScannerService.mergeDamagedExtents(
                        existing: diskDrive.damagedExtents,
                        incoming: incDrive.damagedExtents
                    )
                }
                if let diskMediaAlerted = diskDrive.lastAlertedMediaErrors {
                    incDrive.lastAlertedMediaErrors = max(diskMediaAlerted, incDrive.lastAlertedMediaErrors ?? 0)
                }
                if incDrive.wasWritable == nil { incDrive.wasWritable = diskDrive.wasWritable }
                merged.drives[driveKey] = incDrive
            } else {
                merged.drives[driveKey] = diskDrive
            }
        }

        for (k, diskTs) in onDisk.lastAlertTimestampByCode {
            if let incTs = merged.lastAlertTimestampByCode[k] {
                merged.lastAlertTimestampByCode[k] = max(diskTs, incTs)
            } else {
                // Do not resurrect alert cooldowns intentionally purged by a newer recovery on this drive
                if let colonIdx = k.firstIndex(of: ":"), !k.hasSuffix(":DAILY_DIGEST") {
                    let drvKey = String(k[..<colonIdx])
                    let incRecTs = incoming.drives[drvKey]?.lastRecoveryTimestamp ?? 0
                    let diskRecTs = onDisk.drives[drvKey]?.lastRecoveryTimestamp ?? 0
                    if incRecTs > diskRecTs && diskTs <= incRecTs {
                        continue
                    }
                }
                merged.lastAlertTimestampByCode[k] = diskTs
            }
        }
        for (k, diskAck) in onDisk.acknowledgedFaults {
            if let incAck = merged.acknowledgedFaults[k] {
                merged.acknowledgedFaults[k] = max(diskAck, incAck)
            } else {
                merged.acknowledgedFaults[k] = diskAck
            }
        }
        for (k, diskSnooze) in onDisk.snoozedAlerts {
            if let incSnooze = merged.snoozedAlerts[k] {
                merged.snoozedAlerts[k] = max(diskSnooze, incSnooze)
            } else {
                merged.snoozedAlerts[k] = diskSnooze
            }
        }
        for (k, diskRuleTs) in onDisk.lastRuleFiredTimestampById {
            if let incRuleTs = merged.lastRuleFiredTimestampById[k] {
                merged.lastRuleFiredTimestampById[k] = max(diskRuleTs, incRuleTs)
            } else {
                merged.lastRuleFiredTimestampById[k] = diskRuleTs
            }
        }
        for (k, diskKnown) in onDisk.knownDrives {
            if let incKnown = merged.knownDrives[k] {
                if diskKnown.lastSeenTimestamp > incKnown.lastSeenTimestamp {
                    merged.knownDrives[k] = diskKnown
                } else if incKnown.cleanlyUnmountedAt == nil, let cleanAt = diskKnown.cleanlyUnmountedAt {
                    var copy = incKnown
                    copy.cleanlyUnmountedAt = cleanAt
                    merged.knownDrives[k] = copy
                }
            } else {
                merged.knownDrives[k] = diskKnown
            }
        }
        if !onDisk.recentActionExecutions.isEmpty {
            var seen = Set<String>()
            var combined: [ActionExecutionRecord] = []
            for rec in (merged.recentActionExecutions + onDisk.recentActionExecutions).sorted(by: { $0.timestamp > $1.timestamp }) {
                if seen.insert(rec.id).inserted {
                    combined.append(rec)
                    if combined.count >= 50 { break }
                }
            }
            merged.recentActionExecutions = combined
        }
        return merged
    }

    /// Atomically reloads `state.json` under `state.lock`, merges with `currentState`, applies targeted
    /// mutations/deletions directly to the reloaded state (so intentional deletions are never resurrected),
    /// writes `0600` atomically, and returns the updated state.
    @discardableResult
    static func updateState(
        currentState: DiskPersistentState,
        lastSavedState: inout DiskPersistentState?,
        _ mutator: (inout DiskPersistentState) -> Void
    ) -> DiskPersistentState {
        let path = ConfigManager.shared.stateFilePath
        var finalState = currentState
        withStateFileLock {
            var base = currentState
            if let diskData = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let onDisk = try? JSONDecoder().decode(DiskPersistentState.self, from: diskData) {
                base = mergeStates(onDisk: onDisk, incoming: currentState)
            }
            mutator(&base)
            if let data = try? prettyJSONEncoder.encode(base),
               AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600) {
                lastSavedState = base
            }
            finalState = base
        }
        return finalState
    }

    /// Saves `state` to `state.json` under `flock` on `state.lock` using reload-and-merge
    /// (unless `replaceAll == true`, used by explicit baseline reset).
    static func saveState(
        _ state: DiskPersistentState,
        lastSavedState: inout DiskPersistentState?,
        force: Bool = false,
        replaceAll: Bool = false
    ) {
        let path = ConfigManager.shared.stateFilePath
        if !force, let last = lastSavedState, last == state, FileManager.default.fileExists(atPath: path) {
            return
        }
        withStateFileLock {
            var toWrite = state
            if !replaceAll,
               let diskData = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let onDisk = try? JSONDecoder().decode(DiskPersistentState.self, from: diskData) {
                toWrite = mergeStates(onDisk: onDisk, incoming: state)
            }
            if let data = try? prettyJSONEncoder.encode(toWrite),
               AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600) {
                lastSavedState = toWrite
            }
        }
    }

    /// Persists `latest_status.json` using single-disk format for 1 drive or multi-disk fleet format otherwise.
    static func saveLatestStatus(multi: MultiDiskHealthSnapshot, primary: DiskHealthSnapshot) {
        let payloadData: Data?
        if multi.disks.count > 1 {
            payloadData = try? prettyJSONEncoder.encode(multi)
        } else {
            payloadData = try? prettyJSONEncoder.encode(primary)
        }
        if let jsonData = payloadData {
            _ = AtomicFileWriter.writeRestricted(data: jsonData, toPath: ConfigManager.shared.latestJsonPath, permissions: 0o600)
        }
    }

    /// Anchors uninitialized baselines and re-baselines counters that decreased across reboots/replugs.
    static func synchronizeBaselines(
        driveState: inout DriveBaselineState,
        hardware hw: DiskHardwareMetrics,
        filesystem fsMetrics: FilesystemMountMetrics
    ) {
        let tempC = Int(hw.temperatureCelsius)
        if (hw.smartValid || tempC > 0) && tempC > driveState.peakTemperatureCelsius {
            driveState.peakTemperatureCelsius = tempC
        }
        if hw.smartValid {
            if driveState.baselineUnsafeShutdowns == nil { driveState.baselineUnsafeShutdowns = hw.unsafeShutdowns }
            if driveState.baselineMediaErrors == nil { driveState.baselineMediaErrors = 0 }
            if driveState.baselineErrorLogEntries == nil { driveState.baselineErrorLogEntries = hw.errorInfoLogEntries }
            if hw.smartSourceType == 2 && driveState.baselineAtaReallocatedSectors == nil {
                driveState.baselineAtaReallocatedSectors = hw.ataReallocatedSectors
            }
            if driveState.firstSeenTimestamp == 0 {
                driveState.firstSeenTimestamp = Date().timeIntervalSince1970
                driveState.firstSeenPercentageUsed = hw.percentageUsed
                driveState.firstSeenDataUnitsWritten = hw.dataUnitsWritten
            }

            if let prevUnsafe = driveState.baselineUnsafeShutdowns, hw.unsafeShutdowns < prevUnsafe {
                driveState.baselineUnsafeShutdowns = hw.unsafeShutdowns
            }
            if let prevMedia = driveState.baselineMediaErrors, hw.mediaErrors < prevMedia {
                driveState.baselineMediaErrors = hw.mediaErrors
            }
            if let prevLog = driveState.baselineErrorLogEntries, hw.errorInfoLogEntries < prevLog {
                driveState.baselineErrorLogEntries = hw.errorInfoLogEntries
            }
        }
        if hw.statsValid {
            if driveState.baselineIoReadErrors == nil { driveState.baselineIoReadErrors = 0 }
            if driveState.baselineIoWriteErrors == nil { driveState.baselineIoWriteErrors = 0 }
            if driveState.baselineIoReadRetries == nil { driveState.baselineIoReadRetries = hw.retriesRead }
            if driveState.baselineIoWriteRetries == nil { driveState.baselineIoWriteRetries = hw.retriesWritten }

            if let prevR = driveState.baselineIoReadErrors, hw.errorsRead < prevR {
                driveState.baselineIoReadErrors = hw.errorsRead
            }
            if let prevW = driveState.baselineIoWriteErrors, hw.errorsWritten < prevW {
                driveState.baselineIoWriteErrors = hw.errorsWritten
            }
            if let prevRetR = driveState.baselineIoReadRetries, hw.retriesRead < prevRetR {
                driveState.baselineIoReadRetries = hw.retriesRead
            }
            if let prevRetW = driveState.baselineIoWriteRetries, hw.retriesWritten < prevRetW {
                driveState.baselineIoWriteRetries = hw.retriesWritten
            }
        }

        if hw.found {
            if driveState.baselineBusErrors == nil {
                driveState.baselineBusErrors = hw.busErrorCount
            } else if let prevBusErr = driveState.baselineBusErrors, hw.busErrorCount < prevBusErr {
                driveState.baselineBusErrors = hw.busErrorCount
            }
            if driveState.baselineBusResets == nil {
                driveState.baselineBusResets = hw.busResetCount
            } else if let prevBusRst = driveState.baselineBusResets, hw.busResetCount < prevBusRst {
                driveState.baselineBusResets = hw.busResetCount
            }
        }

        if fsMetrics.isMounted && !fsMetrics.isReadOnly {
            driveState.wasWritable = true
        }
    }

    /// A mount can be reused by another disk. Apply evidence only to the original drive.
    static func applyScanResult(_ result: SurfaceScannerService.ScanResult, driveKey: String, to state: inout DiskPersistentState) {
        if !result.damagedExtents.isEmpty {
            state.updateDriveState(key: driveKey) { drive in
                drive.damagedExtents = SurfaceScannerService.mergeDamagedExtents(
                    existing: drive.damagedExtents, incoming: result.damagedExtents
                )
            }
        } else if result.completedFullScan {
            state.updateDriveState(key: driveKey) { $0.damagedExtents = [] }
            state.acknowledgedFaults.removeValue(forKey: "\(driveKey):SURFACE_READ_ERRORS")
        }
    }

    /// Resets per-drive error baselines, cooldowns, and alert severity counters across the active fleet.
    static func resetBaselines(in state: inout DiskPersistentState, activeSnapshots: [DiskHealthSnapshot]) {
        if !activeSnapshots.isEmpty {
            for snap in activeSnapshots {
                state.updateDriveState(key: snap.driveKey) { d in
                    d.bsdName = snap.bsdName
                    d.serialNumber = snap.serialNumber
                    d.peakTemperatureCelsius = snap.temperatureCelsius
                    d.baselineUnsafeShutdowns = snap.smartValid ? snap.unsafeShutdowns : nil
                    d.baselineMediaErrors = snap.smartValid ? snap.mediaErrors : nil
                    d.baselineErrorLogEntries = snap.smartValid ? snap.errorInfoLogEntries : nil
                    d.baselineIoReadErrors = snap.statsValid ? snap.errorsRead : nil
                    d.baselineIoWriteErrors = snap.statsValid ? snap.errorsWritten : nil
                    d.baselineIoReadRetries = snap.statsValid ? snap.retriesRead : nil
                    d.baselineIoWriteRetries = snap.statsValid ? snap.retriesWritten : nil
                    d.baselineBusErrors = snap.hardwareFound ? snap.busErrorCount : nil
                    d.baselineBusResets = snap.hardwareFound ? snap.busResetCount : nil
                    d.damagedExtents = []
                    d.lastAlertedMediaErrors = nil
                }
                state.acknowledgedFaults.removeValue(forKey: "\(snap.driveKey):MEDIA_ERRORS")
                state.acknowledgedFaults.removeValue(forKey: "\(snap.driveKey):SURFACE_READ_ERRORS")
            }
        }
        for k in Array(state.drives.keys) {
            state.updateDriveState(key: k) {
                $0.lastVerifyOk = true
                if !$0.lastVerifyResult.starts(with: "Verified OK") {
                    $0.lastVerifyResult = "Not run yet"
                    $0.lastVerifyTimestamp = 0
                }
                $0.lastOverallSeverity = HealthSeverity.healthy.rawValue
                $0.consecutiveHealthyPolls = 0
                $0.consecutiveUnhealthyPolls = 0
                $0.lastNotifiedSeverity = HealthSeverity.healthy.rawValue
            }
        }
        state.lastOverallSeverity = HealthSeverity.healthy.rawValue
        state.lastAlertTimestampByCode.removeAll()
    }
}
