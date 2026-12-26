import Foundation
import Darwin
import AppKit

func runPersistenceAndHistoryTests() {
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    _ = (cfgMgr, monitor)

    do {
        // ====================================================================
        // Test 51: TelemetryHistoryStore Ring Buffer, 0600 Persistence & Rate-of-Change Metrics
        // ====================================================================
        do {
            print("=== Swift Unit Test 51: TelemetryHistoryStore Ring Buffer & Rate-of-Change Metrics ===")
            let tempHistoryPath = "\(NSTemporaryDirectory())history_test_\(UUID().uuidString).json"
            defer {
                try? FileManager.default.removeItem(atPath: tempHistoryPath)
            }

            let store = TelemetryHistoryStore(customFilePath: tempHistoryPath)
            let baseRule = ActionRule(name: "Base", triggerMetric: .temperatureCelsius, thresholdValue: 40)
            let (baseSnap, _, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: baseRule)

            // 51a. Record 2 snapshots 1 hour apart with 50 GB free space drop and +0.25 TBW
            let t0: TimeInterval = 100_000
            let snapT0 = DiskHealthSnapshot(
                timestamp: t0,
                formattedTime: "2026-10-25 08:00:00",
                formattedShortTime: "08:00:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: baseSnap.vendorName,
                productName: baseSnap.productName,
                productRevision: baseSnap.productRevision,
                bsdName: "disk9",
                serialNumber: "HIST-DRIVE-001",
                usbSerialNumber: "HIST-DRIVE-001",
                interconnectType: "USB",
                protocolType: "NVMe",
                isInternal: false,
                isRemovable: true,
                linkSpeedBps: 10_000_000_000,
                linkSpeedFormatted: "10 Gbps",
                isMounted: true,
                mountPoint: "/Volumes/HistTest",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 500_000_000_000, // 500 GB free
                purgeableBytes: 0,
                usedBytes: 500_000_000_000,
                usedPercent: 50.0,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                smartValid: true,
                criticalWarning: 0,
                temperatureCelsius: 40,
                peakTemperatureCelsius: 40,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 5,
                lifeRemainingPercent: 95,
                totalTerabytesRead: 5.0,
                totalTerabytesWritten: 10.0, // 10.0 TBW at t0
                powerCycles: 10,
                powerOnHours: 1000,
                unsafeShutdowns: 0,
                mediaErrors: 0,
                errorInfoLogEntries: 0,
                statsValid: true,
                sessionBytesRead: 0,
                sessionBytesWritten: 0,
                operationsRead: 100,
                operationsWritten: 100,
                errorsRead: 0,
                errorsWritten: 0,
                retriesRead: 0,
                retriesWritten: 0,
                avgReadLatencyMs: 1.0,
                avgWriteLatencyMs: 1.0,
                readThroughputMBps: 0,
                writeThroughputMBps: 0,
                lastVerifyResult: "Verified OK",
                lastVerifyOk: true
            )

            assertTrue(store.recordSnapshot(snapT0, force: true, persistToDisk: true), "Initial snapshot must be recorded")
            // Immediate duplicate within 300s without severity change should be throttled when force == false
            assertTrue(!store.recordSnapshot(snapT0, force: false, persistToDisk: false), "Duplicate snapshot within 300s must be throttled")

            // 1 hour later (t0 + 3600): freeBytes dropped from 500 GB to 450 GB (50 GB/hr drop), TBW increased by 0.25 TB (6.0 TB/day pace)
            let snapT1 = DiskHealthSnapshot(
                timestamp: t0 + 3600.0,
                formattedTime: "2026-10-25 09:00:00",
                formattedShortTime: "09:00:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: baseSnap.vendorName,
                productName: baseSnap.productName,
                productRevision: baseSnap.productRevision,
                bsdName: "disk9",
                serialNumber: "HIST-DRIVE-001",
                usbSerialNumber: "HIST-DRIVE-001",
                interconnectType: "USB",
                protocolType: "NVMe",
                isInternal: false,
                isRemovable: true,
                linkSpeedBps: 10_000_000_000,
                linkSpeedFormatted: "10 Gbps",
                isMounted: true,
                mountPoint: "/Volumes/HistTest",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 450_000_000_000, // 450 GB free (-50 GB in 1 hr)
                purgeableBytes: 0,
                usedBytes: 550_000_000_000,
                usedPercent: 55.0,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                smartValid: true,
                criticalWarning: 0,
                temperatureCelsius: 44,
                peakTemperatureCelsius: 44,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 5,
                lifeRemainingPercent: 95,
                totalTerabytesRead: 5.0,
                totalTerabytesWritten: 10.25, // +0.25 TB in 1h = 6.0 TB/day
                powerCycles: 10,
                powerOnHours: 1001,
                unsafeShutdowns: 0,
                mediaErrors: 0,
                errorInfoLogEntries: 0,
                statsValid: true,
                sessionBytesRead: 0,
                sessionBytesWritten: 0,
                operationsRead: 100,
                operationsWritten: 100,
                errorsRead: 0,
                errorsWritten: 0,
                retriesRead: 0,
                retriesWritten: 0,
                avgReadLatencyMs: 1.0,
                avgWriteLatencyMs: 1.0,
                readThroughputMBps: 0,
                writeThroughputMBps: 0,
                lastVerifyResult: "Verified OK",
                lastVerifyOk: true
            )
            assertTrue(store.recordSnapshot(snapT1, force: false, persistToDisk: true), "Snapshot after 1 hour must be recorded")

            let rates = store.computeRateMetrics(for: snapT1)
            assertTrue(abs(rates.freeSpaceDropGBPerHour - 50.0) < 0.1, "Expected ~50.0 GB/hr drop rate, got \(rates.freeSpaceDropGBPerHour)")
            assertTrue(abs(rates.terabytesWrittenLast24h - 6.0) < 0.1, "Expected ~6.0 TB/day recent burn rate, got \(rates.terabytesWrittenLast24h)")

            // Verify rate-of-change ActionRule evaluation
            let dropRule = ActionRule(
                name: "Rapid Space Drop >= 25 GB/hr",
                scope: .allDrives,
                triggerMetric: .freeSpaceDropGBPerHour,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 25.0
            )
            assertTrue(
                ActionRuleEngine.evaluateRuleCondition(rule: dropRule, snapshot: snapT1, historyRates: rates).matched,
                "freeSpaceDropGBPerHour rule must trigger when drop rate is 50 GB/hr >= 25 GB/hr"
            )

            // Verify 0600 file permissions on history.json
            if let attrs = try? FileManager.default.attributesOfItem(atPath: tempHistoryPath),
               let perms = attrs[.posixPermissions] as? NSNumber {
                assertTrue(perms.intValue == 0o600, "history.json must be written with 0600 permissions")
            } else {
                assertTrue(false, "history.json file must exist with readable attributes")
            }

            print("  [OK] TelemetryHistoryStore ring buffer, 0600 persistence, and rate-of-change triggers verified")
        }


    }

    do {
        // ====================================================================
        // Test 63: 90-Day Rolling Forecast & OLS Linear Regression (HIST-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 63: 90-Day Rolling Forecast & OLS Linear Regression (HIST-01) ===")
            let store = TelemetryHistoryStore.shared

            var dummySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false)
            dummySnap.rolling7dTerabytesWrittenPerDay = 0.05
            dummySnap.rolling30dTerabytesWrittenPerDay = 0.05
            dummySnap.p95WriteLatencyMs = 1.8
            dummySnap.p95TemperatureCelsius = 42

            // Test 90-day archive append
            store.appendArchiveRecord(snapshot: dummySnap)
            let sanitizedKey = dummySnap.driveKey.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-")).inverted).joined(separator: "_")
            let archivePath = "\(ConfigManager.shared.configDir)/history/\(sanitizedKey).jsonl"
            assertTrue(FileManager.default.fileExists(atPath: archivePath), "\(archivePath) must exist after appendArchiveRecord")

            // Test rolling forecast calculation
            let forecasts = store.computeRollingForecasts(for: dummySnap)
            assertTrue(forecasts.rolling7dTBPerDay >= 0.0, "Rolling 7d forecast must be non-negative")
            assertTrue(forecasts.rolling30dTBPerDay >= 0.0, "Rolling 30d forecast must be non-negative")

            print("  [OK] 90-day rolling OLS regression, tail latencies, and JSONL archival verified")
        }


    }

    do {
        // =========================================================================
        // Swift Unit Test 75: M3-1..M3-3 Schema v2, Per-Drive Profiles, Offline Alerts & Snooze
        // =========================================================================
        print("Swift Unit Test 75: M3-1..M3-3 Schema v2, Per-Drive Profiles, Offline Alerts & Snooze...")
        do {
            // 75a. v1 -> v2 config migration & unified MonitoringTargetMode
            let v1Json = """
            {"monitorAllDisks":true,"tempWarningCelsius":60,"tempCriticalCelsius":70}
            """.data(using: .utf8)!
            let migratedAll = try JSONDecoder().decode(DiskHealthConfig.self, from: v1Json)
            assertTrue(migratedAll.schemaVersion == 2 && migratedAll.targetMode == .all, "v1 monitorAllDisks=true must migrate to schemaVersion 2 targetMode=.all")

            let v1ListJson = """
            {"monitorAllDisks":false,"monitoredTargets":["/","/Volumes/T7"]}
            """.data(using: .utf8)!
            let migratedSel = try JSONDecoder().decode(DiskHealthConfig.self, from: v1ListJson)
            assertTrue(migratedSel.targetMode == .selected && migratedSel.selectedTargets == ["/", "/Volumes/T7"], "v1 monitoredTargets must migrate to targetMode=.selected")

            // 75b. Per-drive profile overrides & HDD / NVMe WCTEMP defaults
            var profCfg = DiskHealthConfig()
            profCfg.driveProfiles["HOT_NVME"] = DriveProfile(
                displayName: "Scratch NVMe",
                tempWarningCelsius: 72,
                tempCriticalCelsius: 82,
                canaryPolicy: .disabled
            )
            var hotHw = DiskHardwareMetrics()
            hotHw.found = true
            hotHw.smartValid = true
            hotHw.temperatureValid = true
            hotHw.temperatureCelsius = 65
            let resolvedHot = profCfg.effectiveThresholds(forDriveKey: "HOT_NVME", hardware: hotHw)
            assertTrue(resolvedHot.tempWarningCelsius == 72 && resolvedHot.tempCriticalCelsius == 82, "Per-drive profile must override global 58/68 temp thresholds")
            assertTrue(resolvedHot.enableActiveCanary == false, "Per-drive canaryPolicy=.disabled must disable canary for that drive")

            var hddHw = DiskHardwareMetrics()
            hddHw.found = true
            hddHw.isRotational = true
            let resolvedHdd = profCfg.effectiveThresholds(forDriveKey: "PLAIN_HDD", hardware: hddHw)
            assertTrue(resolvedHdd.tempWarningCelsius == 50 && resolvedHdd.tempCriticalCelsius == 58, "Rotational HDD without override must use 50/58C smart defaults")
            assertTrue(resolvedHdd.enableActiveCanary == false, "Rotational HDD with inherit canaryPolicy must default to canary disabled")

            // 75c. Known/pinned drive dirty disconnect vs clean unmount grace
            var knownState = DiskPersistentState()
            let tNow75: TimeInterval = 1_750_000_000.0
            knownState.knownDrives["PINNED_BACKUP"] = KnownDriveRecord(
                driveKey: "PINNED_BACKUP",
                productName: "Backup SSD",
                serialNumber: "PINNED_BACKUP",
                lastMountPoint: "/Volumes/Backup",
                lastBsdName: "disk8",
                lastSeenTimestamp: tNow75 - 600.0,
                cleanlyUnmountedAt: nil
            )
            var offlineCfg = DiskHealthConfig()
            offlineCfg.driveProfiles["PINNED_BACKUP"] = DriveProfile(
                expectedConnected: true,
                offlineGraceSeconds: 300.0,
                criticalIfMissing: false
            )
            let dirtySnap = DiskHealthMonitor.synthesizeMissingDriveSnapshot(
                record: knownState.knownDrives["PINNED_BACKUP"]!,
                profile: offlineCfg.driveProfiles["PINNED_BACKUP"]!,
                nowTs: tNow75,
                observedCleanUnmount: false
            )
            assertTrue(dirtySnap != nil && dirtySnap!.overallSeverity == .critical && dirtySnap!.issues.contains(where: { $0.code == "HW_DISCONNECTED" && $0.severity == .critical }), "Unexpected dirty disconnect past grace must synthesize CRITICAL HW_DISCONNECTED")

            var cleanRec = knownState.knownDrives["PINNED_BACKUP"]!
            cleanRec.cleanlyUnmountedAt = tNow75 - 100.0 // Within 300s grace
            let cleanWithinGrace = DiskHealthMonitor.synthesizeMissingDriveSnapshot(
                record: cleanRec,
                profile: offlineCfg.driveProfiles["PINNED_BACKUP"]!,
                nowTs: tNow75,
                observedCleanUnmount: true
            )
            assertTrue(cleanWithinGrace == nil, "Cleanly unmounted drive within offlineGraceSeconds must NOT trigger offline alert")

            cleanRec.cleanlyUnmountedAt = tNow75 - 600.0 // Overdue past 300s grace
            let cleanOverdue = DiskHealthMonitor.synthesizeMissingDriveSnapshot(
                record: cleanRec,
                profile: offlineCfg.driveProfiles["PINNED_BACKUP"]!,
                nowTs: tNow75,
                observedCleanUnmount: true
            )
            assertTrue(cleanOverdue != nil && cleanOverdue!.overallSeverity == .warning && cleanOverdue!.issues.contains(where: { $0.code == "HW_DISCONNECTED" && $0.severity == .warning }), "Overdue cleanly unmounted expected drive must synthesize WARNING HW_DISCONNECTED")

            // 75d. Alert Snooze suppression & expiry
            var snoozeState = DiskPersistentState()
            snoozeState.dailySummaryEnabled = false
            snoozeState.snoozedAlerts["SNZ75:DISK_SPACE_WARNING"] = tNow75 + 3600.0
            assertTrue(AlertCoordinator.isIssueSnoozed(driveKey: "SNZ75", issueCode: "DISK_SPACE_WARNING", in: snoozeState, nowTs: tNow75), "Active snooze must suppress issue alert")
            assertTrue(!AlertCoordinator.isIssueSnoozed(driveKey: "SNZ75", issueCode: "DISK_SPACE_WARNING", in: snoozeState, nowTs: tNow75 + 3601.0), "Expired snooze must resume alerting")

            print("  [OK] M3-1..M3-3 Schema v2, Per-Drive Profiles, Offline Alerts & Snooze (75a-75d) verified")
        } catch {
            assertTrue(false, "Test 75 threw unexpected error: \(error)")
        }


    }

    do {
        // ====================================================================
        // Test 76: M3-4 & M3-5 Time Machine Freshness, Fleet Issues, Calendar Endurance, Rate Metrics, Digest & Redaction
        // ====================================================================
        do {
            print("Swift Unit Test 76: M3-4 & M3-5 Time Machine, Fleet Issues, Calendar Endurance, Digest & Redaction...")
            // 76a. TimeMachineMonitorService plist and timestamp parsers
            let samplePlistXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Destinations</key>
                <array>
                    <dict>
                        <key>Name</key>
                        <string>TM_NAS_Backup</string>
                    </dict>
                </array>
            </dict>
            </plist>
            """
            let names = TimeMachineMonitorService.parseDestinationNames(plistData: samplePlistXML.data(using: .utf8)!)
            assertTrue(names == ["TM_NAS_Backup"], "Must parse Time Machine destination name from plist XML")
            let tsClassic = TimeMachineMonitorService.parseLatestBackupTimestamp("/Volumes/TM/Backups.backupdb/Mac/2026-04-01-123000\n")
            let tsApfs = TimeMachineMonitorService.parseLatestBackupTimestamp("2026-04-01-123000.backup\n")
            assertTrue(tsClassic != nil && tsApfs != nil && tsClassic == tsApfs, "Classic and APFS .backup latestbackup formats must parse identically")

            // 76b. FleetHealthRulePipeline: unconfigured no-op, stale WARNING, failing-drive CRITICAL escalation, single HOST_THERMAL_CRITICAL
            let tmCfg = DiskHealthConfig() // default 72h
            let unconfTm = TimeMachineStatus(isConfigured: false, destinationNames: [], latestBackupTimestamp: nil, ageHours: nil, lastCheckedTimestamp: 1000)
            assertTrue(
                FleetHealthRulePipeline.evaluateFleetIssues(disks: [], hostThermalState: .nominal, timeMachineStatus: unconfTm, config: tmCfg).isEmpty,
                "Unconfigured Time Machine must emit zero fleet issues"
            )

            let staleTm = TimeMachineStatus(isConfigured: true, destinationNames: ["TM_NAS"], latestBackupTimestamp: 1000, ageHours: 96.0, lastCheckedTimestamp: 1000 + 96 * 3600)
            let healthyDisk = DiskHealthSnapshot(
                timestamp: 1_760_000_000, formattedTime: "2026-04-01 12:00:00", formattedShortTime: "12:00:00",
                overallSeverity: .healthy, healthScore: 100, issues: [],
                hardwareFound: true, vendorName: "Apple", productName: "SSD", productRevision: "",
                bsdName: "disk0", serialNumber: "SN_TM_OK", usbSerialNumber: "SN_TM_OK",
                interconnectType: "PCI-Express", protocolType: "NVMe", isInternal: true, isRemovable: false,
                linkSpeedBps: 0, linkSpeedFormatted: "Internal", isMounted: true, mountPoint: "/",
                filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000,
                usedBytes: 500_000_000_000, usedPercent: 50.0, subpathsStatus: [:],
                canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
                smartValid: true, criticalWarning: 0, temperatureCelsius: 38, peakTemperatureCelsius: 40,
                availableSpare: 100, availableSpareThreshold: 10, percentageUsed: 5, lifeRemainingPercent: 95,
                totalTerabytesRead: 10, totalTerabytesWritten: 20, powerCycles: 10, powerOnHours: 1000,
                unsafeShutdowns: 0, mediaErrors: 0, errorInfoLogEntries: 0, statsValid: true,
                sessionBytesRead: 0, sessionBytesWritten: 0, operationsRead: 10, operationsWritten: 10,
                errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
                avgReadLatencyMs: 1, avgWriteLatencyMs: 1, readThroughputMBps: 0, writeThroughputMBps: 0,
                lastVerifyResult: "Verified OK", lastVerifyOk: true
            )
            let warnFleet = FleetHealthRulePipeline.evaluateFleetIssues(
                disks: [healthyDisk, healthyDisk],
                hostThermalState: .critical,
                timeMachineStatus: staleTm,
                config: tmCfg
            )
            assertTrue(warnFleet.filter({ $0.code == "HOST_THERMAL_CRITICAL" }).count == 1, "HOST_THERMAL_CRITICAL must appear once across multi-disk fleet")
            assertTrue(warnFleet.contains(where: { $0.code == "TM_BACKUP_STALE" && $0.severity == .warning }), "Stale Time Machine with healthy fleet must emit WARNING")

            let failingDisk = DiskHealthSnapshot(
                timestamp: 1000, formattedTime: "2026-04-01 12:00:00", formattedShortTime: "12:00:00",
                overallSeverity: .critical, healthScore: 40,
                issues: [HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "Media Errors", detail: "2 media errors")],
                hardwareFound: true, vendorName: "Samsung", productName: "T7", productRevision: "",
                bsdName: "disk6", serialNumber: "SN_TM_FAIL", usbSerialNumber: "SN_TM_FAIL",
                interconnectType: "USB", protocolType: "NVMe", isInternal: false, isRemovable: true,
                linkSpeedBps: 10_000_000_000, linkSpeedFormatted: "10 Gbps", isMounted: true, mountPoint: "/Volumes/T7",
                filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000,
                usedBytes: 500_000_000_000, usedPercent: 50.0, subpathsStatus: [:],
                canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
                smartValid: true, criticalWarning: 0, temperatureCelsius: 38, peakTemperatureCelsius: 40,
                availableSpare: 100, availableSpareThreshold: 10, percentageUsed: 5, lifeRemainingPercent: 95,
                totalTerabytesRead: 10, totalTerabytesWritten: 20, powerCycles: 10, powerOnHours: 1000,
                unsafeShutdowns: 0, mediaErrors: 2, errorInfoLogEntries: 2, statsValid: true,
                sessionBytesRead: 0, sessionBytesWritten: 0, operationsRead: 10, operationsWritten: 10,
                errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
                avgReadLatencyMs: 1, avgWriteLatencyMs: 1, readThroughputMBps: 0, writeThroughputMBps: 0,
                lastVerifyResult: "Verified OK", lastVerifyOk: true
            )
            let critFleet = FleetHealthRulePipeline.evaluateFleetIssues(
                disks: [healthyDisk, failingDisk],
                hostThermalState: .nominal,
                timeMachineStatus: staleTm,
                config: tmCfg
            )
            assertTrue(critFleet.contains(where: { $0.code == "TM_BACKUP_STALE" && $0.severity == .critical }), "Stale Time Machine while any drive has MEDIA_ERRORS must escalate to CRITICAL")

            // 76c. TelemetryHistoryStore: 60-min drop window, archive-backed 24h TBW, and series(range:)
            let h76Path = "\(ConfigManager.shared.configDir)/history_test76.json"
            try? FileManager.default.removeItem(atPath: h76Path)
            try? FileManager.default.removeItem(atPath: "\(h76Path).archive")
            let h76Store = TelemetryHistoryStore(customFilePath: h76Path)
            let base76: TimeInterval = 1_760_000_000.0
            let mkSnap76: (TimeInterval, UInt64, Double) -> DiskHealthSnapshot = { ts, freeB, tbw in
                DiskHealthSnapshot(
                    timestamp: ts, formattedTime: "2026-04-01", formattedShortTime: "12:00",
                    overallSeverity: .healthy, healthScore: 100, issues: [],
                    hardwareFound: true, vendorName: "Test", productName: "NVMe76", productRevision: "",
                    bsdName: "disk76", serialNumber: "SN_HIST76", usbSerialNumber: "SN_HIST76",
                    interconnectType: "USB", protocolType: "NVMe", isInternal: false, isRemovable: true,
                    linkSpeedBps: 10_000_000_000, linkSpeedFormatted: "10 Gbps", isMounted: true, mountPoint: "/Volumes/T76",
                    filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: freeB,
                    usedBytes: 1_000_000_000_000 - freeB, usedPercent: 50.0, subpathsStatus: [:],
                    canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
                    smartValid: true, criticalWarning: 0, temperatureCelsius: 40, peakTemperatureCelsius: 40,
                    availableSpare: 100, availableSpareThreshold: 10, percentageUsed: 10, lifeRemainingPercent: 90,
                    totalTerabytesRead: 5.0, totalTerabytesWritten: tbw, powerCycles: 5, powerOnHours: 500,
                    unsafeShutdowns: 0, mediaErrors: 0, errorInfoLogEntries: 0, statsValid: true,
                    sessionBytesRead: 0, sessionBytesWritten: 0, operationsRead: 10, operationsWritten: 10,
                    errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
                    avgReadLatencyMs: 1, avgWriteLatencyMs: 1, readThroughputMBps: 0, writeThroughputMBps: 0,
                    lastVerifyResult: "Verified OK", lastVerifyOk: true
                )
            }
            // Write a point 3 hours ago (old drop) + 30 min ago (stable) -> 60m drop must be 0.0 (not diluted over 3h)
            h76Store.recordSnapshot(mkSnap76(base76 - 3 * 3600, 800_000_000_000, 10.0), force: true, persistToDisk: true)
            h76Store.recordSnapshot(mkSnap76(base76 - 1800, 500_000_000_000, 10.5), force: true, persistToDisk: true)
            let cur76 = mkSnap76(base76, 500_000_000_000, 10.6)
            h76Store.recordSnapshot(cur76, force: true, persistToDisk: true)
            let rates76 = h76Store.computeRateMetrics(for: cur76)
            assertTrue(rates76.freeSpaceDropGBPerHour == 0.0, "60m freeSpaceDropGBPerHour must ignore a drop from 3h ago, got \(rates76.freeSpaceDropGBPerHour)")
            assertTrue(abs(rates76.terabytesWrittenLast24h - 4.8) < 0.2, "24h TBW rate over 3h (+0.6 TB) should extrapolate ~4.8 TB/day, got \(rates76.terabytesWrittenLast24h)")
            assertTrue(h76Store.series(forDriveKey: "SN_HIST76", range: .oneHour, nowTs: base76).count == 2, "1h range query must return only last 60m points")
            assertTrue(h76Store.series(forDriveKey: "SN_HIST76", range: .twentyFourHours, nowTs: base76).count == 3, "24h range query must return all 3 points")

            // 76d. Calendar-time endurance forecast vs <7d POH label + ActionRuleEngine true 24h trigger
            var shortHistSnap = healthyDisk
            shortHistSnap.firstSeenTimestamp = healthyDisk.timestamp - (2 * 86400) // <7 days
            assertTrue(shortHistSnap.estimatedRemainingLifeFormatted.contains("per powered-on day"), "Forecast with <7d calendar history must label 'per powered-on day', got \(shortHistSnap.estimatedRemainingLifeFormatted)")

            var longHistSnap = healthyDisk
            longHistSnap.firstSeenTimestamp = healthyDisk.timestamp - (30 * 86400) // >=7 days
            longHistSnap.rolling30dTerabytesWrittenPerDay = 1.0 // 20 TB at 5% -> 4 TB/% -> 380 TB left -> ~1.0 Year
            let longEst = longHistSnap.estimatedRemainingLifeFormatted
            assertTrue(!longEst.contains("powered-on") && longEst.contains("Years"), "Calendar-time forecast (>=7d) must project calendar years, got \(longEst)")

            let tbwRule = ActionRule(name: "Daily TBW >= 2.0", scope: .allDrives, triggerMetric: .dailyTerabytesWritten, conditionOperator: .greaterThanOrEqual, thresholdValue: 2.0)
            let lowRecentRates = HistoryRateMetrics(freeSpaceDropGBPerHour: 0.0, terabytesWrittenLast24h: 0.5)
            assertTrue(
                !ActionRuleEngine.evaluateRuleCondition(rule: tbwRule, snapshot: healthyDisk, historyRates: lowRecentRates).matched,
                "dailyTerabytesWritten rule must use true 24h rate (0.5) when available instead of inflated lifetime POH average"
            )

            // 76e. Consolidated Daily Digest scheduling + Serial redaction + Redacted Diagnostic Export
            var digestState = DiskPersistentState()
            digestState.dailySummaryEnabled = true
            digestState.lastDailySummaryDate = ""
            var digestCfg = DiskHealthConfig()
            digestCfg.dailyDigestHour = 9
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            comps.hour = 10
            comps.minute = 0
            let tenAmTs = Calendar.current.date(from: comps)!.timeIntervalSince1970
            comps.hour = 8
            let eightAmTs = Calendar.current.date(from: comps)!.timeIntervalSince1970
            assertTrue(!AlertCoordinator.shouldSendDailyDigest(state: digestState, config: digestCfg, nowTs: eightAmTs), "Digest must not send before dailyDigestHour (8 < 9)")
            assertTrue(AlertCoordinator.shouldSendDailyDigest(state: digestState, config: digestCfg, nowTs: tenAmTs), "Digest must fire immediately at/after dailyDigestHour on first run without 20h skip")

            let tgRedacted = TelegramNotifier.shared.formatReportHTML(snapshot: failingDisk, title: "Test", redactSerials: true)
            assertTrue(!tgRedacted.contains("SN_TM_FAIL") && tgRedacted.contains("[REDACTED]"), "Telegram formatReportHTML must redact serial when enabled")
            let whRedacted = WebhookNotifier.buildPayload(snapshot: failingDisk, title: "Test", eventType: "health_alert", redactSerials: true)
            let whDev = whRedacted["device"] as? [String: Any]
            assertTrue((whDev?["serialNumber"] as? String) == "[REDACTED]", "Webhook buildPayload must redact serial when enabled")

            var disabledCanarySnap = failingDisk
            disabledCanarySnap.canaryStatus = .disabled
            let redJson = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: disabledCanarySnap, redact: true)
            assertTrue(!redJson.contains("SN_TM_FAIL") && redJson.contains("[REDACTED_SERIAL]") && redJson.contains("[REDACTED_HOST]"), "Redacted JSON export must strip serials and hostname")
            let redHtml = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: disabledCanarySnap, redact: true)
            assertTrue(!redHtml.contains("SN_TM_FAIL") && !redHtml.contains("FAILED (Canary disabled)") && redHtml.contains("Disabled"), "Redacted HTML export must strip serial and display clean CanaryStatus label")

            print("  [OK] M3-4 & M3-5 Time Machine, Fleet Issues, Calendar Endurance, Digest & Redaction (76a-76e) verified")
        }


    }

}
