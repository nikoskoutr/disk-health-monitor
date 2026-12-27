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
    #if TESTING
    /// Test injection hook (compiled only with -DTESTING) to simulate atomic write failures.
    static var forceWriteFailureForTesting: Bool = false
    #endif

    static let prettyJSONEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private enum StateLockError: Error {
        case openFailed(Int32)
        case flockFailed(Int32)
    }

    private enum StateFileReadResult {
        case missing
        case loaded(DiskPersistentState)
        case corrupt(Data, String)
        case unreadable(String)
    }

    private static let maxStateFileBytes = 64 * 1024 * 1024

    private static func withStateFileLock<T>(_ body: () throws -> T) -> Result<T, Error> {
        let stateDir = ConfigManager.shared.stateDir
        let fm = FileManager.default
        if !fm.fileExists(atPath: stateDir) {
            try? fm.createDirectory(atPath: stateDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let lockPath = "\(stateDir)/state.lock"
        let lockFd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFd >= 0 else {
            return .failure(StateLockError.openFailed(errno))
        }
        defer {
            _ = flock(lockFd, LOCK_UN)
            close(lockFd)
        }
        while flock(lockFd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            return .failure(StateLockError.flockFailed(errno))
        }
        do {
            return .success(try body())
        } catch {
            return .failure(error)
        }
    }

    private static func readStateFile(atPath path: String) -> StateFileReadResult {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return .missing }
            return .unreadable("open failed (errno \(errno))")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            return .unreadable("fstat failed (errno \(errno))")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .unreadable("state file is not a regular file")
        }
        guard st.st_size >= 0 && st.st_size <= maxStateFileBytes else {
            return .unreadable("state file exceeds size limit")
        }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buf = [UInt8](repeating: 0, count: 16_384)
        while data.count <= maxStateFileBytes {
            let remaining = maxStateFileBytes - data.count + 1
            let n = Darwin.read(fd, &buf, min(buf.count, remaining))
            if n > 0 {
                data.append(buf, count: n)
            } else if n < 0 {
                if errno == EINTR { continue }
                return .unreadable("read failed (errno \(errno))")
            } else {
                break
            }
        }
        guard data.count <= maxStateFileBytes else {
            return .unreadable("state file grew beyond size limit")
        }

        do {
            let decoded = try JSONDecoder().decode(DiskPersistentState.self, from: data)
            return .loaded(decoded)
        } catch {
            return .corrupt(data, error.localizedDescription)
        }
    }

    private static func writeStateData(_ data: Data, toPath path: String) -> Bool {
        #if TESTING
        if forceWriteFailureForTesting {
            return false
        }
        #endif
        return AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600)
    }

    /// Loads `state.json` under `state.lock` flock and runs idempotent migrations for stale verification/alert flags.
    /// Returns `nil` when no committed baseline exists on disk yet or when locking/reading/decoding fails.
    static func loadStateIfAvailable() -> DiskPersistentState? {
        let path = ConfigManager.shared.stateFilePath
        let result = withStateFileLock { () -> DiskPersistentState? in
            switch readStateFile(atPath: path) {
            case .missing:
                return nil
            case .unreadable(let reason):
                ConfigManager.shared.log("Warning: Unable to read state.json at \(path) (\(reason)); starting with fresh state without baseline.")
                return nil
            case .corrupt(let rawData, let reason):
                let backupPath = "\(path).corrupt.\(Int(Date().timeIntervalSince1970))"
                _ = AtomicFileWriter.writeRestricted(data: rawData, toPath: backupPath, permissions: 0o600)
                ConfigManager.shared.log("Warning: Failed to decode state.json (\(reason)); preserved backup at \(backupPath).")
                return nil
            case .loaded(var decoded):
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
                        _ = writeStateData(outData, toPath: path)
                    }
                }
                return decoded
            }
        }
        switch result {
        case .success(let maybeState):
            return maybeState
        case .failure(let err):
            ConfigManager.shared.log("Warning: Failed to lock state.json at \(path) (\(err)); starting with fresh state without baseline.")
            return nil
        }
    }

    /// Loads `state.json` under `state.lock` flock and runs idempotent migrations for stale verification/alert flags.
    static func loadState() -> DiskPersistentState {
        loadStateIfAvailable() ?? DiskPersistentState()
    }

    // MARK: - Merge Helpers

    private static func mergeScalar<T: Equatable>(
        onDisk: T,
        incoming: T,
        base: T,
        conflict: (T, T) -> T
    ) -> T {
        if incoming == base { return onDisk }
        if onDisk == base { return incoming }
        return conflict(onDisk, incoming)
    }

    private static func mergeOptionalMin<T: Comparable>(_ a: T?, _ b: T?) -> T? {
        switch (a, b) {
        case let (lhs?, rhs?): return min(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    private static func mergeOptionalMax<T: Comparable>(_ a: T?, _ b: T?) -> T? {
        switch (a, b) {
        case let (lhs?, rhs?): return max(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    private static func higherSeverityRaw(_ a: String, _ b: String) -> String {
        let rankA = HealthSeverity(rawValue: a)?.rank ?? 0
        let rankB = HealthSeverity(rawValue: b)?.rank ?? 0
        return rankA >= rankB ? a : b
    }

    private static func mergeKnownDrive(
        onDisk: KnownDriveRecord,
        incoming: KnownDriveRecord,
        base: KnownDriveRecord?
    ) -> KnownDriveRecord {
        let diskIsNewer = onDisk.lastSeenTimestamp > incoming.lastSeenTimestamp
        var winner = diskIsNewer ? onDisk : incoming
        let other = diskIsNewer ? incoming : onDisk
        if winner.mediaUUID?.isEmpty != false {
            winner.mediaUUID = other.mediaUUID
        }

        // A remount clears the previous eject even when another writer edits metadata.
        let oldEject = base?.cleanlyUnmountedAt
        let diskEject = onDisk.cleanlyUnmountedAt
        let incomingEject = incoming.cleanlyUnmountedAt
        if diskEject != incomingEject, let oldEject,
           diskEject == oldEject || incomingEject == oldEject {
            winner.cleanlyUnmountedAt = diskEject == oldEject ? incomingEject : diskEject
        } else {
            winner.cleanlyUnmountedAt = [diskEject, incomingEject].compactMap { $0 }.max()
        }
        if let eject = winner.cleanlyUnmountedAt, eject < winner.lastSeenTimestamp - 60 {
            winner.cleanlyUnmountedAt = nil
        }
        return winner
    }

    private static func isCooldownSuppressedByRecovery(
        key: String,
        alertTimestamp: TimeInterval,
        recoveringState: DiskPersistentState,
        otherState: DiskPersistentState
    ) -> Bool {
        guard let colonIdx = key.firstIndex(of: ":"), !key.hasSuffix(":DAILY_DIGEST") else {
            return false
        }
        let drvKey = String(key[..<colonIdx])
        let recTs = recoveringState.drives[drvKey]?.lastRecoveryTimestamp ?? 0
        let otherRecTs = otherState.drives[drvKey]?.lastRecoveryTimestamp ?? 0
        return recTs > otherRecTs && alertTimestamp <= recTs
    }

    private static func hasNewerDamageOnDisk(
        forAckKey key: String,
        onDisk: DiskPersistentState,
        base: DiskPersistentState
    ) -> Bool {
        guard let colonIdx = key.firstIndex(of: ":") else { return false }
        let drvKey = String(key[..<colonIdx])
        let code = String(key[key.index(after: colonIdx)...])
        guard let diskDrive = onDisk.drives[drvKey] else { return false }
        let baseDrive = base.drives[drvKey] ?? DriveBaselineState()
        if diskDrive.lastVerifyTimestamp > baseDrive.lastVerifyTimestamp {
            return true
        }
        if code == "SURFACE_READ_ERRORS" {
            let baseExtIds = Set(baseDrive.damagedExtents.map(\.id))
            let diskExtIds = Set(diskDrive.damagedExtents.map(\.id))
            return !diskExtIds.subtracting(baseExtIds).isEmpty ||
                   diskDrive.damagedExtents.count > baseDrive.damagedExtents.count
        }
        if code == "MEDIA_ERRORS" {
            return (diskDrive.lastAlertedMediaErrors ?? 0) > (baseDrive.lastAlertedMediaErrors ?? 0)
        }
        return false
    }

    private static func mergeDriveState(
        onDisk: DriveBaselineState,
        incoming: DriveBaselineState,
        base: DriveBaselineState
    ) -> DriveBaselineState {
        var out = onDisk
        out.bsdName = mergeScalar(onDisk: onDisk.bsdName, incoming: incoming.bsdName, base: base.bsdName) { d, i in
            !i.isEmpty ? i : d
        }
        out.serialNumber = mergeScalar(onDisk: onDisk.serialNumber, incoming: incoming.serialNumber, base: base.serialNumber) { d, i in
            !i.isEmpty ? i : d
        }
        out.baselineUnsafeShutdowns = mergeScalar(onDisk: onDisk.baselineUnsafeShutdowns, incoming: incoming.baselineUnsafeShutdowns, base: base.baselineUnsafeShutdowns, conflict: mergeOptionalMin)
        out.baselineMediaErrors = mergeScalar(onDisk: onDisk.baselineMediaErrors, incoming: incoming.baselineMediaErrors, base: base.baselineMediaErrors, conflict: mergeOptionalMin)
        out.baselineErrorLogEntries = mergeScalar(onDisk: onDisk.baselineErrorLogEntries, incoming: incoming.baselineErrorLogEntries, base: base.baselineErrorLogEntries, conflict: mergeOptionalMin)
        out.baselineIoReadErrors = mergeScalar(onDisk: onDisk.baselineIoReadErrors, incoming: incoming.baselineIoReadErrors, base: base.baselineIoReadErrors, conflict: mergeOptionalMin)
        out.baselineIoWriteErrors = mergeScalar(onDisk: onDisk.baselineIoWriteErrors, incoming: incoming.baselineIoWriteErrors, base: base.baselineIoWriteErrors, conflict: mergeOptionalMin)
        out.baselineIoReadRetries = mergeScalar(onDisk: onDisk.baselineIoReadRetries, incoming: incoming.baselineIoReadRetries, base: base.baselineIoReadRetries, conflict: mergeOptionalMin)
        out.baselineIoWriteRetries = mergeScalar(onDisk: onDisk.baselineIoWriteRetries, incoming: incoming.baselineIoWriteRetries, base: base.baselineIoWriteRetries, conflict: mergeOptionalMin)
        out.baselineBusErrors = mergeScalar(onDisk: onDisk.baselineBusErrors, incoming: incoming.baselineBusErrors, base: base.baselineBusErrors, conflict: mergeOptionalMin)
        out.baselineBusResets = mergeScalar(onDisk: onDisk.baselineBusResets, incoming: incoming.baselineBusResets, base: base.baselineBusResets, conflict: mergeOptionalMin)
        out.baselineAtaReallocatedSectors = mergeScalar(onDisk: onDisk.baselineAtaReallocatedSectors, incoming: incoming.baselineAtaReallocatedSectors, base: base.baselineAtaReallocatedSectors, conflict: mergeOptionalMin)
        out.peakTemperatureCelsius = mergeScalar(onDisk: onDisk.peakTemperatureCelsius, incoming: incoming.peakTemperatureCelsius, base: base.peakTemperatureCelsius, conflict: max)

        let incVerifyChanged = incoming.lastVerifyTimestamp != base.lastVerifyTimestamp ||
                               incoming.lastVerifyResult != base.lastVerifyResult ||
                               incoming.lastVerifyOk != base.lastVerifyOk
        let diskVerifyChanged = onDisk.lastVerifyTimestamp != base.lastVerifyTimestamp ||
                                onDisk.lastVerifyResult != base.lastVerifyResult ||
                                onDisk.lastVerifyOk != base.lastVerifyOk
        if incVerifyChanged && !diskVerifyChanged {
            out.lastVerifyTimestamp = incoming.lastVerifyTimestamp
            out.lastVerifyResult = incoming.lastVerifyResult
            out.lastVerifyOk = incoming.lastVerifyOk
        } else if incVerifyChanged && diskVerifyChanged {
            if incoming.lastVerifyTimestamp >= onDisk.lastVerifyTimestamp {
                out.lastVerifyTimestamp = incoming.lastVerifyTimestamp
                out.lastVerifyResult = incoming.lastVerifyResult
                out.lastVerifyOk = incoming.lastVerifyOk
            }
        }

        out.lastOverallSeverity = mergeScalar(onDisk: onDisk.lastOverallSeverity, incoming: incoming.lastOverallSeverity, base: base.lastOverallSeverity, conflict: higherSeverityRaw)
        out.consecutiveUnhealthyPolls = mergeScalar(onDisk: onDisk.consecutiveUnhealthyPolls, incoming: incoming.consecutiveUnhealthyPolls, base: base.consecutiveUnhealthyPolls, conflict: max)
        out.consecutiveHealthyPolls = mergeScalar(onDisk: onDisk.consecutiveHealthyPolls, incoming: incoming.consecutiveHealthyPolls, base: base.consecutiveHealthyPolls, conflict: max)
        out.lastNotifiedSeverity = mergeScalar(onDisk: onDisk.lastNotifiedSeverity, incoming: incoming.lastNotifiedSeverity, base: base.lastNotifiedSeverity, conflict: higherSeverityRaw)
        out.lastRecoveryTimestamp = mergeScalar(onDisk: onDisk.lastRecoveryTimestamp, incoming: incoming.lastRecoveryTimestamp, base: base.lastRecoveryTimestamp, conflict: max)
        out.wasWritable = mergeScalar(onDisk: onDisk.wasWritable, incoming: incoming.wasWritable, base: base.wasWritable) { d, i in
            ((d ?? false) || (i ?? false)) ? true : (i ?? d)
        }
        out.lastAlertedMediaErrors = mergeScalar(onDisk: onDisk.lastAlertedMediaErrors, incoming: incoming.lastAlertedMediaErrors, base: base.lastAlertedMediaErrors, conflict: mergeOptionalMax)

        let incExtChanged = (incoming.damagedExtents != base.damagedExtents)
        let diskExtChanged = (onDisk.damagedExtents != base.damagedExtents)
        if !incExtChanged {
            out.damagedExtents = onDisk.damagedExtents
        } else if !diskExtChanged {
            if incoming.damagedExtents.isEmpty && !base.damagedExtents.isEmpty && onDisk.lastVerifyTimestamp > base.lastVerifyTimestamp {
                out.damagedExtents = onDisk.damagedExtents
            } else {
                out.damagedExtents = incoming.damagedExtents
            }
        } else if incoming.damagedExtents.isEmpty {
            out.damagedExtents = onDisk.damagedExtents
        } else if onDisk.damagedExtents.isEmpty {
            out.damagedExtents = incoming.damagedExtents
        } else {
            out.damagedExtents = SurfaceScannerService.mergeDamagedExtents(
                existing: onDisk.damagedExtents,
                incoming: incoming.damagedExtents
            )
        }

        out.activeIssueCodes = mergeScalar(onDisk: onDisk.activeIssueCodes, incoming: incoming.activeIssueCodes, base: base.activeIssueCodes) { d, i in
            d.union(i)
        }

        let incAnchorChanged = incoming.firstSeenTimestamp != base.firstSeenTimestamp ||
                               incoming.firstSeenPercentageUsed != base.firstSeenPercentageUsed ||
                               incoming.firstSeenDataUnitsWritten != base.firstSeenDataUnitsWritten
        let diskAnchorChanged = onDisk.firstSeenTimestamp != base.firstSeenTimestamp ||
                                onDisk.firstSeenPercentageUsed != base.firstSeenPercentageUsed ||
                                onDisk.firstSeenDataUnitsWritten != base.firstSeenDataUnitsWritten
        if incAnchorChanged && !diskAnchorChanged {
            out.firstSeenTimestamp = incoming.firstSeenTimestamp
            out.firstSeenPercentageUsed = incoming.firstSeenPercentageUsed
            out.firstSeenDataUnitsWritten = incoming.firstSeenDataUnitsWritten
        } else if incAnchorChanged && diskAnchorChanged {
            let pickIncoming: Bool
            if onDisk.firstSeenTimestamp == 0 {
                pickIncoming = incoming.firstSeenTimestamp > 0
            } else if incoming.firstSeenTimestamp == 0 {
                pickIncoming = false
            } else {
                pickIncoming = incoming.firstSeenTimestamp < onDisk.firstSeenTimestamp
            }
            if pickIncoming {
                out.firstSeenTimestamp = incoming.firstSeenTimestamp
                out.firstSeenPercentageUsed = incoming.firstSeenPercentageUsed
                out.firstSeenDataUnitsWritten = incoming.firstSeenDataUnitsWritten
            }
        }
        return out
    }

    private static func mergeIncidentEvents(
        onDisk: [IncidentEvent],
        incoming: [IncidentEvent],
        base: [IncidentEvent]?
    ) -> [IncidentEvent] {
        if let base {
            if incoming == base {
                return IncidentEvent.pruneAndCap(onDisk)
            }
            if onDisk == base {
                return IncidentEvent.pruneAndCap(incoming)
            }
            let baseIds = Set(base.map(\.id))
            let diskIds = Set(onDisk.map(\.id))
            let incIds = Set(incoming.map(\.id))
            var combined: [IncidentEvent] = []
            combined.reserveCapacity(onDisk.count + incoming.count)
            for ev in incoming + onDisk {
                if baseIds.contains(ev.id) && (!incIds.contains(ev.id) || !diskIds.contains(ev.id)) {
                    continue
                }
                combined.append(ev)
            }
            return IncidentEvent.pruneAndCap(combined)
        }
        return IncidentEvent.pruneAndCap(onDisk + incoming)
    }

    private static func latestResolvedTimestamp(
        events: [IncidentEvent],
        category: IncidentCategory
    ) -> TimeInterval? {
        events
            .filter { $0.category == category && $0.transition == .resolved }
            .map(\.timestamp)
            .max()
    }

    private static func mergeActiveIncidents(
        onDisk: [String: ActiveIncidentState],
        incoming: [String: ActiveIncidentState],
        base: [String: ActiveIncidentState]?,
        mergedEvents: [IncidentEvent]
    ) -> [String: ActiveIncidentState] {
        let allCats = Set(onDisk.keys).union(incoming.keys).union(base.map { Array($0.keys) } ?? [])
        var out: [String: ActiveIncidentState] = [:]
        for catKey in allCats {
            let d = onDisk[catKey]
            let i = incoming[catKey]
            if let base {
                let b = base[catKey]
                if i == b {
                    if let d { out[catKey] = d }
                    continue
                }
                if d == b {
                    if let i { out[catKey] = i }
                    continue
                }
            }
            switch (d, i) {
            case let (disk?, inc?):
                let useIncoming: Bool
                if inc.lastChangedAt != disk.lastChangedAt {
                    useIncoming = inc.lastChangedAt > disk.lastChangedAt
                } else {
                    useIncoming = inc.severity.rank >= disk.severity.rank
                }
                var winner = useIncoming ? inc : disk
                winner.openedAt = min(disk.openedAt, inc.openedAt)
                if inc.lastChangedAt == disk.lastChangedAt {
                    winner.codes = Array(Set(disk.codes).union(inc.codes)).sorted()
                }
                out[catKey] = winner
            case let (single?, nil), let (nil, single?):
                if let resolvedAt = latestResolvedTimestamp(events: mergedEvents, category: single.category),
                   resolvedAt >= single.lastChangedAt {
                    continue
                }
                out[catKey] = single
            case (nil, nil):
                break
            }
        }
        return out
    }

    private static func mergeIncidentState(
        onDisk: DiskPersistentState,
        incoming: DiskPersistentState,
        base: DiskPersistentState?,
        into merged: inout DiskPersistentState
    ) {
        let allEventKeys = Set(onDisk.incidentEventsByDrive.keys)
            .union(incoming.incidentEventsByDrive.keys)
            .union(base.map { Array($0.incidentEventsByDrive.keys) } ?? [])
        var mergedEventsByDrive: [String: [IncidentEvent]] = [:]
        for k in allEventKeys {
            let events = mergeIncidentEvents(
                onDisk: onDisk.incidentEventsByDrive[k] ?? [],
                incoming: incoming.incidentEventsByDrive[k] ?? [],
                base: base?.incidentEventsByDrive[k]
            )
            if !events.isEmpty {
                mergedEventsByDrive[k] = events
            }
        }
        merged.incidentEventsByDrive = mergedEventsByDrive

        let allActiveKeys = Set(onDisk.activeIncidentsByDrive.keys)
            .union(incoming.activeIncidentsByDrive.keys)
            .union(base.map { Array($0.activeIncidentsByDrive.keys) } ?? [])
        var mergedActiveByDrive: [String: [String: ActiveIncidentState]] = [:]
        for k in allActiveKeys {
            let active = mergeActiveIncidents(
                onDisk: onDisk.activeIncidentsByDrive[k] ?? [:],
                incoming: incoming.activeIncidentsByDrive[k] ?? [:],
                base: base?.activeIncidentsByDrive[k],
                mergedEvents: mergedEventsByDrive[k] ?? []
            )
            if !active.isEmpty {
                mergedActiveByDrive[k] = active
            }
        }
        merged.activeIncidentsByDrive = mergedActiveByDrive
    }

    private static func mergeDisjointTwoWay(onDisk: DiskPersistentState, incoming: DiskPersistentState) -> DiskPersistentState {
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
            } else if !isCooldownSuppressedByRecovery(key: k, alertTimestamp: diskTs, recoveringState: incoming, otherState: onDisk) {
                merged.lastAlertTimestampByCode[k] = diskTs
            }
        }
        for (k, diskAck) in onDisk.acknowledgedFaults {
            merged.acknowledgedFaults[k] = max(diskAck, merged.acknowledgedFaults[k] ?? 0)
        }
        for (k, diskSnooze) in onDisk.snoozedAlerts {
            merged.snoozedAlerts[k] = max(diskSnooze, merged.snoozedAlerts[k] ?? 0)
        }
        for (k, diskRuleTs) in onDisk.lastRuleFiredTimestampById {
            merged.lastRuleFiredTimestampById[k] = max(diskRuleTs, merged.lastRuleFiredTimestampById[k] ?? 0)
        }
        for (k, diskKnown) in onDisk.knownDrives {
            if let incKnown = merged.knownDrives[k] {
                merged.knownDrives[k] = mergeKnownDrive(onDisk: diskKnown, incoming: incKnown, base: nil)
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
        mergeIncidentState(onDisk: onDisk, incoming: incoming, base: nil, into: &merged)
        return merged
    }

    /// Merges an incoming state snapshot with the latest on-disk state using a 3-way merge when
    /// `base` (the last successfully committed state) is available, preserving concurrent disjoint
    /// edits and intentional deletions. Without a `base`, preserves the initial disjoint merge.
    static func mergeStates(
        onDisk: DiskPersistentState,
        incoming: DiskPersistentState,
        base: DiskPersistentState? = nil
    ) -> DiskPersistentState {
        guard let base else {
            return mergeDisjointTwoWay(onDisk: onDisk, incoming: incoming)
        }

        var merged = onDisk
        merged.schemaVersion = max(onDisk.schemaVersion, incoming.schemaVersion)
        merged.monitoredTarget = mergeScalar(onDisk: onDisk.monitoredTarget, incoming: incoming.monitoredTarget, base: base.monitoredTarget) { d, i in
            !i.isEmpty ? i : d
        }
        merged.lastOverallSeverity = mergeScalar(onDisk: onDisk.lastOverallSeverity, incoming: incoming.lastOverallSeverity, base: base.lastOverallSeverity, conflict: higherSeverityRaw)
        merged.dailySummaryEnabled = mergeScalar(onDisk: onDisk.dailySummaryEnabled, incoming: incoming.dailySummaryEnabled, base: base.dailySummaryEnabled) { _, i in i }
        merged.lastDailySummaryDate = mergeScalar(onDisk: onDisk.lastDailySummaryDate, incoming: incoming.lastDailySummaryDate, base: base.lastDailySummaryDate, conflict: max)

        // drives (keyed by driveKey)
        var mergedDrives: [String: DriveBaselineState] = [:]
        let allDriveKeys = Set(onDisk.drives.keys).union(incoming.drives.keys).union(base.drives.keys)
        for k in allDriveKeys {
            let b = base.drives[k]
            let d = onDisk.drives[k]
            let i = incoming.drives[k]
            if i == b {
                mergedDrives[k] = d
            } else if d == b {
                mergedDrives[k] = i
            } else if let d, let i {
                mergedDrives[k] = mergeDriveState(onDisk: d, incoming: i, base: b ?? DriveBaselineState())
            } else {
                mergedDrives[k] = i ?? d
            }
        }
        merged.drives = mergedDrives

        // knownDrives (keyed by driveKey)
        var mergedKnown: [String: KnownDriveRecord] = [:]
        let allKnownKeys = Set(onDisk.knownDrives.keys).union(incoming.knownDrives.keys).union(base.knownDrives.keys)
        for k in allKnownKeys {
            let b = base.knownDrives[k]
            let d = onDisk.knownDrives[k]
            let i = incoming.knownDrives[k]
            if i == b {
                mergedKnown[k] = d
            } else if d == b {
                mergedKnown[k] = i
            } else if let d, let i {
                mergedKnown[k] = mergeKnownDrive(onDisk: d, incoming: i, base: b)
            } else {
                mergedKnown[k] = i ?? d
            }
        }
        merged.knownDrives = mergedKnown

        // lastAlertTimestampByCode (keyed by drive:issue)
        var mergedAlerts: [String: TimeInterval] = [:]
        let allAlertKeys = Set(onDisk.lastAlertTimestampByCode.keys).union(incoming.lastAlertTimestampByCode.keys).union(base.lastAlertTimestampByCode.keys)
        for k in allAlertKeys {
            let b = base.lastAlertTimestampByCode[k]
            let d = onDisk.lastAlertTimestampByCode[k]
            let i = incoming.lastAlertTimestampByCode[k]
            if i == b {
                mergedAlerts[k] = d
            } else if d == b {
                mergedAlerts[k] = i
            } else if let d, let i {
                mergedAlerts[k] = max(d, i)
            } else if let d, i == nil {
                if !isCooldownSuppressedByRecovery(key: k, alertTimestamp: d, recoveringState: incoming, otherState: onDisk) {
                    mergedAlerts[k] = d
                }
            } else if let i, d == nil {
                if !isCooldownSuppressedByRecovery(key: k, alertTimestamp: i, recoveringState: onDisk, otherState: incoming) {
                    mergedAlerts[k] = i
                }
            }
        }
        merged.lastAlertTimestampByCode = mergedAlerts

        // acknowledgedFaults (keyed by drive:issue)
        var mergedAcks: [String: UInt64] = [:]
        let allAckKeys = Set(onDisk.acknowledgedFaults.keys).union(incoming.acknowledgedFaults.keys).union(base.acknowledgedFaults.keys)
        for k in allAckKeys {
            let b = base.acknowledgedFaults[k]
            let d = onDisk.acknowledgedFaults[k]
            let i = incoming.acknowledgedFaults[k]
            if i == b {
                mergedAcks[k] = d
            } else if d == b {
                if i == nil, let d, hasNewerDamageOnDisk(forAckKey: k, onDisk: onDisk, base: base) {
                    mergedAcks[k] = d
                } else {
                    mergedAcks[k] = i
                }
            } else if let d, let i {
                mergedAcks[k] = max(d, i)
            } else {
                mergedAcks[k] = i ?? d
            }
        }
        merged.acknowledgedFaults = mergedAcks

        // snoozedAlerts (keyed by drive:issue)
        var mergedSnoozes: [String: TimeInterval] = [:]
        let allSnoozeKeys = Set(onDisk.snoozedAlerts.keys).union(incoming.snoozedAlerts.keys).union(base.snoozedAlerts.keys)
        for k in allSnoozeKeys {
            let b = base.snoozedAlerts[k]
            let d = onDisk.snoozedAlerts[k]
            let i = incoming.snoozedAlerts[k]
            if i == b {
                mergedSnoozes[k] = d
            } else if d == b {
                mergedSnoozes[k] = i
            } else if let d, let i {
                mergedSnoozes[k] = max(d, i)
            } else {
                mergedSnoozes[k] = i ?? d
            }
        }
        merged.snoozedAlerts = mergedSnoozes

        // lastRuleFiredTimestampById
        var mergedRuleTs: [String: TimeInterval] = [:]
        let allRuleTsKeys = Set(onDisk.lastRuleFiredTimestampById.keys).union(incoming.lastRuleFiredTimestampById.keys).union(base.lastRuleFiredTimestampById.keys)
        for k in allRuleTsKeys {
            let b = base.lastRuleFiredTimestampById[k]
            let d = onDisk.lastRuleFiredTimestampById[k]
            let i = incoming.lastRuleFiredTimestampById[k]
            if i == b {
                mergedRuleTs[k] = d
            } else if d == b {
                mergedRuleTs[k] = i
            } else if let d, let i {
                mergedRuleTs[k] = max(d, i)
            } else {
                mergedRuleTs[k] = i ?? d
            }
        }
        merged.lastRuleFiredTimestampById = mergedRuleTs

        // consecutiveRuleMatchPollsById
        var mergedRulePolls: [String: Int] = [:]
        let allRulePollKeys = Set(onDisk.consecutiveRuleMatchPollsById.keys).union(incoming.consecutiveRuleMatchPollsById.keys).union(base.consecutiveRuleMatchPollsById.keys)
        for k in allRulePollKeys {
            let b = base.consecutiveRuleMatchPollsById[k]
            let d = onDisk.consecutiveRuleMatchPollsById[k]
            let i = incoming.consecutiveRuleMatchPollsById[k]
            if i == b {
                mergedRulePolls[k] = d
            } else if d == b {
                mergedRulePolls[k] = i
            } else if let d, let i {
                mergedRulePolls[k] = max(d, i)
            } else {
                mergedRulePolls[k] = i ?? d
            }
        }
        merged.consecutiveRuleMatchPollsById = mergedRulePolls

        // recentActionExecutions (by record ID, preserving removals on base entries)
        let baseIds = Set(base.recentActionExecutions.map(\.id))
        let diskIds = Set(onDisk.recentActionExecutions.map(\.id))
        let incIds = Set(incoming.recentActionExecutions.map(\.id))
        var seen = Set<String>()
        var combined: [ActionExecutionRecord] = []
        for rec in (incoming.recentActionExecutions + onDisk.recentActionExecutions).sorted(by: { $0.timestamp > $1.timestamp }) {
            if baseIds.contains(rec.id) && (!incIds.contains(rec.id) || !diskIds.contains(rec.id)) {
                continue
            }
            if seen.insert(rec.id).inserted {
                combined.append(rec)
                if combined.count >= 50 { break }
            }
        }
        merged.recentActionExecutions = combined
        mergeIncidentState(onDisk: onDisk, incoming: incoming, base: base, into: &merged)
        return merged
    }

    /// Atomically reloads `state.json` under `state.lock`, merges with `currentState` using `lastSavedState`
    /// as the 3-way base, applies targeted mutations/deletions directly to the merged state (so explicit
    /// operations apply last within their intended scope), writes `0600` atomically, and returns both the
    /// resulting state and whether the write committed.
    static func updateStateWithStatus(
        currentState: DiskPersistentState,
        lastSavedState: inout DiskPersistentState?,
        _ mutator: (inout DiskPersistentState) -> Void
    ) -> (state: DiskPersistentState, committed: Bool) {
        let path = ConfigManager.shared.stateFilePath
        let priorBase = lastSavedState
        var nextBase = priorBase
        var finalState = currentState
        var committed = false
        let lockResult = withStateFileLock {
            var working: DiskPersistentState
            switch readStateFile(atPath: path) {
            case .missing:
                working = currentState
            case .loaded(let onDisk):
                working = mergeStates(onDisk: onDisk, incoming: currentState, base: priorBase)
            case .unreadable(let reason):
                ConfigManager.shared.log("Warning: Refusing state update because state.json is unreadable (\(reason)).")
                return
            case .corrupt(_, let reason):
                ConfigManager.shared.log("Warning: Refusing state update because state.json failed to decode (\(reason)).")
                return
            }

            mutator(&working)
            guard let data = try? prettyJSONEncoder.encode(working) else {
                ConfigManager.shared.log("Warning: Failed to encode state.json during updateState.")
                var pending = currentState
                mutator(&pending)
                finalState = pending
                return
            }
            guard writeStateData(data, toPath: path) else {
                ConfigManager.shared.log("Warning: Failed to write state.json during updateState; retaining pending edit without advancing base.")
                var pending = currentState
                mutator(&pending)
                finalState = pending
                return
            }
            nextBase = working
            finalState = working
            committed = true
        }
        switch lockResult {
        case .success:
            lastSavedState = nextBase
            return (finalState, committed)
        case .failure(let err):
            ConfigManager.shared.log("Warning: Failed to lock state.json during updateState (\(err)).")
            return (currentState, false)
        }
    }

    /// Atomically reloads `state.json` under `state.lock`, merges with `currentState` using `lastSavedState`
    /// as the 3-way base, applies targeted mutations/deletions directly to the merged state (so explicit
    /// operations apply last within their intended scope), writes `0600` atomically, and returns the
    /// committed state (or pending/unchanged state on failure without advancing `lastSavedState`).
    @discardableResult
    static func updateState(
        currentState: DiskPersistentState,
        lastSavedState: inout DiskPersistentState?,
        _ mutator: (inout DiskPersistentState) -> Void
    ) -> DiskPersistentState {
        updateStateWithStatus(currentState: currentState, lastSavedState: &lastSavedState, mutator).state
    }

    /// Saves `state` to `state.json` under `flock` on `state.lock` using 3-way reload-and-merge
    /// (unless `replaceAll == true`). Fails closed on lock/open/decode/write failure without advancing
    /// `lastSavedState`, returning the committed state on success or `nil` on failure.
    @discardableResult
    static func saveState(
        _ state: DiskPersistentState,
        lastSavedState: inout DiskPersistentState?,
        force: Bool = false,
        replaceAll: Bool = false
    ) -> DiskPersistentState? {
        let path = ConfigManager.shared.stateFilePath
        if !force, let last = lastSavedState, last == state, FileManager.default.fileExists(atPath: path) {
            return state
        }
        let priorBase = lastSavedState
        var committedState: DiskPersistentState? = nil
        let lockResult = withStateFileLock {
            var toWrite = state
            if !replaceAll {
                switch readStateFile(atPath: path) {
                case .missing:
                    break
                case .loaded(let onDisk):
                    toWrite = mergeStates(onDisk: onDisk, incoming: state, base: priorBase)
                case .unreadable(let reason):
                    ConfigManager.shared.log("Warning: Refusing state save because state.json is unreadable (\(reason)).")
                    return
                case .corrupt(_, let reason):
                    ConfigManager.shared.log("Warning: Refusing state save because state.json failed to decode (\(reason)).")
                    return
                }
            }
            guard let data = try? prettyJSONEncoder.encode(toWrite) else {
                ConfigManager.shared.log("Warning: Failed to encode state.json during saveState.")
                return
            }
            guard writeStateData(data, toPath: path) else {
                ConfigManager.shared.log("Warning: Failed to write state.json during saveState; retaining pending state without advancing base.")
                return
            }
            committedState = toWrite
        }
        switch lockResult {
        case .success:
            if let committed = committedState {
                lastSavedState = committed
                return committed
            }
            return nil
        case .failure(let err):
            ConfigManager.shared.log("Warning: Failed to lock state.json during saveState (\(err)).")
            return nil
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
        } else if result.coverage == .complete && result.ok && result.readErrors == 0 && result.totalSkippedFiles == 0 && result.traversalErrors == 0 && result.unexpectedEOFCount == 0 && !result.identityChanged && !result.wasCancelled && !result.wasCapped {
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
        state.activeIncidentsByDrive.removeAll()
    }
}
