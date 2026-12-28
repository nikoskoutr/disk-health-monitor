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

            var dummySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false,
                                                  persistState: false, telemetryProvider: makeRootTelemetry())
            assertTrue(dummySnap.driveKey == "TEST-ROOT-900", "Archive fixture must resolve to its stable serial")
            dummySnap.rolling7dTerabytesWrittenPerDay = 0.05
            dummySnap.rolling30dTerabytesWrittenPerDay = 0.05
            dummySnap.p95WriteLatencyMs = 1.8
            dummySnap.p95TemperatureCelsius = 42

            // Test 90-day archive append
            store.appendArchiveRecord(snapshot: dummySnap)
            let archivePath = "\(ConfigManager.shared.configDir)/history/TEST-ROOT-900.jsonl"
            assertTrue(FileManager.default.fileExists(atPath: archivePath), "\(archivePath) must exist after appendArchiveRecord")
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: archivePath))
                let lastLine = data.split(separator: 0x0A).last ?? Data()
                let point = try JSONDecoder().decode(TelemetryHistoryPoint.self, from: lastLine)
                assertTrue(point.timestamp == dummySnap.timestamp, "Archive must contain the newly appended sample")
            } catch {
                assertTrue(false, "Cannot read or decode \(archivePath): \(error)")
            }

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

    testStaleWriter()
    testComparableHours()
    testWearCoverage()
}

private func testStaleWriter() {
    print("=== Swift Unit Test: testStaleWriter (3-Way Concurrent State Merge & Fail-Closed Commits) ===")
    let statePath = ConfigManager.shared.stateFilePath
    let lockPath = "\(ConfigManager.shared.stateDir)/state.lock"
    let hadOriginalState = FileManager.default.fileExists(atPath: statePath)
    let originalStateData = try? Data(contentsOf: URL(fileURLWithPath: statePath))
    let hadOriginalLock = FileManager.default.fileExists(atPath: lockPath)
    defer {
        PersistentStateStore.forceWriteFailureForTesting = false
        try? FileManager.default.removeItem(atPath: lockPath)
        if hadOriginalState, let data = originalStateData {
            _ = AtomicFileWriter.writeRestricted(data: data, toPath: statePath, permissions: 0o600)
        } else {
            try? FileManager.default.removeItem(atPath: statePath)
        }
        if hadOriginalLock && !FileManager.default.fileExists(atPath: lockPath) {
            let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 { close(fd) }
        }
    }

    let driveId = "STALE_WRITER_DRV"
    let snoozeKey = "\(driveId):DISK_SPACE_WARNING"
    let ackKey = "\(driveId):SURFACE_READ_ERRORS"
    let mediaAckKey = "\(driveId):MEDIA_ERRORS"
    let oldExtent = DamagedPhysicalExtent(
        filePath: "/Volumes/Test/old.bin",
        logicalOffset: 0,
        physicalLbaOffset: 4096,
        contiguousBytes: 4096,
        errorCode: EIO
    )
    let newExtent = DamagedPhysicalExtent(
        filePath: "/Volumes/Test/new.bin",
        logicalOffset: 4096,
        physicalLbaOffset: 8192,
        contiguousBytes: 4096,
        errorCode: EIO
    )
    let auditOld = ActionExecutionRecord(
        id: "audit-old-1",
        timestamp: 1000.0,
        formattedTime: "2026-12-27 10:00:00",
        ruleId: "rule-1",
        ruleName: "Rule 1",
        driveKey: driveId,
        driveDisplayName: "Test NVMe",
        actionType: .sendNotification,
        status: .succeeded,
        triggerReason: "temp",
        outputDetail: "sent"
    )
    let auditNew = ActionExecutionRecord(
        id: "audit-new-2",
        timestamp: 2000.0,
        formattedTime: "2026-12-27 10:05:00",
        ruleId: "rule-2",
        ruleName: "Rule 2",
        driveKey: driveId,
        driveDisplayName: "Test NVMe",
        actionType: .captureTopIoProcesses,
        status: .succeeded,
        triggerReason: "latency",
        outputDetail: "captured"
    )

    let makeBase: () -> DiskPersistentState = {
        var s = DiskPersistentState()
        s.updateDriveState(key: driveId) { d in
            d.bsdName = "disk12"
            d.serialNumber = "SN_STALE_12"
            d.peakTemperatureCelsius = 50
            d.damagedExtents = [oldExtent]
            d.lastVerifyTimestamp = 100.0
            d.lastVerifyResult = "Verified OK (old)"
            d.lastVerifyOk = true
            d.lastAlertedMediaErrors = 1
        }
        s.knownDrives[driveId] = KnownDriveRecord(
            driveKey: driveId,
            productName: "Test NVMe",
            serialNumber: "SN_STALE_12",
            lastMountPoint: "/Volumes/Test",
            lastBsdName: "disk12",
            lastSeenTimestamp: 1000.0,
            cleanlyUnmountedAt: nil,
            mediaUUID: "11111111-2222-3333-4444-555555555555"
        )
        s.snoozedAlerts[snoozeKey] = 9999.0
        s.acknowledgedFaults[ackKey] = 1
        s.acknowledgedFaults[mediaAckKey] = 1
        s.recentActionExecutions = [auditOld]
        s.lastAlertTimestampByCode["\(driveId):TEMP_WARNING"] = 500.0
        return s
    }

    let seedState: (DiskPersistentState) -> Void = { s in
        try? FileManager.default.removeItem(atPath: statePath)
        var saved: DiskPersistentState? = nil
        _ = PersistentStateStore.saveState(s, lastSavedState: &saved, force: true, replaceAll: true)
    }

    // 1. Unsnooze (A) vs new peak temperature (B)
    do {
        let base = makeBase()
        seedState(base)
        var stateA = base
        var savedA: DiskPersistentState? = base
        var stateB = base
        var savedB: DiskPersistentState? = base

        stateA.snoozedAlerts.removeValue(forKey: snoozeKey)
        _ = PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)

        stateB.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 73 }
        _ = PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)

        let reloaded = PersistentStateStore.loadState()
        assertTrue(reloaded.snoozedAlerts[snoozeKey] == nil, "Unsnooze from A must not be resurrected by stale writer B")
        assertTrue(reloaded.drives[driveId]?.peakTemperatureCelsius == 73, "Peak temperature 73 from B must survive unsnooze from A")
    }

    // 2. Cleared audit entries (A) vs new peak temperature and new audit record (B)
    do {
        let base = makeBase()
        seedState(base)
        var stateA = base
        var savedA: DiskPersistentState? = base
        var stateB = base
        var savedB: DiskPersistentState? = base

        stateA.recentActionExecutions.removeAll()
        _ = PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)

        stateB.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 73 }
        stateB.recentActionExecutions.insert(auditNew, at: 0)
        _ = PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)

        let reloaded = PersistentStateStore.loadState()
        assertTrue(!reloaded.recentActionExecutions.contains(where: { $0.id == auditOld.id }), "Cleared audit entry from A must not be resurrected by stale writer B")
        assertTrue(reloaded.recentActionExecutions.contains(where: { $0.id == auditNew.id }), "New audit entry from B must be preserved")
        assertTrue(reloaded.drives[driveId]?.peakTemperatureCelsius == 73, "Peak temperature 73 from B must survive audit clear from A")
    }

    // 3. Cleared damage (A) vs new peak temperature (B) — both orders
    do {
        let base = makeBase()
        seedState(base)
        var stateA = base
        var savedA: DiskPersistentState? = base
        var stateB = base
        var savedB: DiskPersistentState? = base

        stateA.updateDriveState(key: driveId) { $0.damagedExtents = [] }
        stateA.acknowledgedFaults.removeValue(forKey: ackKey)
        _ = PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)

        stateB.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 73 }
        _ = PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)

        let reloaded = PersistentStateStore.loadState()
        assertTrue((reloaded.drives[driveId]?.damagedExtents ?? [oldExtent]).isEmpty, "Cleared damagedExtents from A must not be resurrected by stale writer B")
        assertTrue(reloaded.acknowledgedFaults[ackKey] == nil, "Cleared acknowledgement from A must not be resurrected by stale writer B")
        assertTrue(reloaded.drives[driveId]?.peakTemperatureCelsius == 73, "Peak temperature 73 from B must survive damage clear from A")

        // Reverse order: B writes peak first, A clears damage and ack second
        seedState(base)
        var stateB2 = base
        var savedB2: DiskPersistentState? = base
        var stateA2 = base
        var savedA2: DiskPersistentState? = base

        stateB2.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 73 }
        _ = PersistentStateStore.saveState(stateB2, lastSavedState: &savedB2, force: true)

        stateA2.updateDriveState(key: driveId) { $0.damagedExtents = [] }
        stateA2.acknowledgedFaults.removeValue(forKey: ackKey)
        _ = PersistentStateStore.saveState(stateA2, lastSavedState: &savedA2, force: true)

        let reloadedRev = PersistentStateStore.loadState()
        assertTrue((reloadedRev.drives[driveId]?.damagedExtents ?? [oldExtent]).isEmpty, "Cleared damagedExtents from A must persist when B wrote peak first")
        assertTrue(reloadedRev.acknowledgedFaults[ackKey] == nil, "Cleared acknowledgement from A must persist when B wrote peak first")
        assertTrue(reloadedRev.drives[driveId]?.peakTemperatureCelsius == 73, "Peak temperature 73 on disk must survive damage clear from A")
    }

    // 4. Direct mergeStates(onDisk:incoming:base:) invariants
    do {
        let base = makeBase()

        var ejected = base
        ejected.knownDrives[driveId]?.cleanlyUnmountedAt = 1001
        var mounted = ejected
        mounted.knownDrives[driveId]?.cleanlyUnmountedAt = nil
        mounted.knownDrives[driveId]?.lastSeenTimestamp = 1010
        var renamed = ejected
        renamed.knownDrives[driveId]?.productName = "Updated"
        for (disk, incoming) in [(mounted, renamed), (renamed, mounted)] {
            let merged = PersistentStateStore.mergeStates(onDisk: disk, incoming: incoming, base: ejected)
            assertTrue(merged.knownDrives[driveId]?.cleanlyUnmountedAt == nil, "Concurrent metadata must not restore an old eject after remount")
        }

        // 4a. Cleared damage/ack is NOT allowed to drop newer damage or newer verify timestamp on disk
        var diskNewDmg = base
        diskNewDmg.updateDriveState(key: driveId) { $0.damagedExtents = [oldExtent, newExtent] }
        var incClear = base
        incClear.updateDriveState(key: driveId) { $0.damagedExtents = [] }
        incClear.acknowledgedFaults.removeValue(forKey: ackKey)
        let mergedNewDmg = PersistentStateStore.mergeStates(onDisk: diskNewDmg, incoming: incClear, base: base)
        assertTrue(mergedNewDmg.drives[driveId]?.damagedExtents.count == 2, "Incoming clear must NOT drop newer damagedExtents recorded on disk")
        assertTrue(mergedNewDmg.acknowledgedFaults[ackKey] == 1, "Incoming ack clear must NOT drop ack when onDisk recorded newer damage")

        var diskNewVerify = base
        diskNewVerify.updateDriveState(key: driveId) {
            $0.lastVerifyTimestamp = 250.0
            $0.lastVerifyResult = "Verified OK (newer)"
            $0.lastVerifyOk = true
        }
        let mergedNewVerify = PersistentStateStore.mergeStates(onDisk: diskNewVerify, incoming: incClear, base: base)
        assertTrue(mergedNewVerify.drives[driveId]?.damagedExtents == [oldExtent], "Incoming clear must preserve onDisk extents when onDisk has newer lastVerifyTimestamp")
        assertTrue(mergedNewVerify.acknowledgedFaults[ackKey] == 1, "Incoming ack clear must preserve onDisk ack when onDisk has newer lastVerifyTimestamp")

        // 4b. Simultaneous edits: newer verification timestamp, max fault count, cooldown recovery, knownDrives mediaUUID
        var diskSim = base
        diskSim.updateDriveState(key: driveId) {
            $0.lastVerifyTimestamp = 300.0
            $0.lastVerifyResult = "Verified OK (disk 300)"
            $0.lastVerifyOk = true
            $0.lastAlertedMediaErrors = 4
            $0.lastRecoveryTimestamp = 800.0
        }
        diskSim.acknowledgedFaults[mediaAckKey] = 4
        diskSim.lastAlertTimestampByCode.removeValue(forKey: "\(driveId):TEMP_WARNING")
        diskSim.knownDrives[driveId] = KnownDriveRecord(
            driveKey: driveId,
            productName: "Test NVMe",
            serialNumber: "SN_STALE_12",
            lastMountPoint: "/Volumes/Test",
            lastBsdName: "disk12",
            lastSeenTimestamp: 1500.0,
            cleanlyUnmountedAt: nil,
            mediaUUID: nil
        )

        var incSim = base
        incSim.updateDriveState(key: driveId) {
            $0.lastVerifyTimestamp = 200.0
            $0.lastVerifyResult = "Failed (inc 200)"
            $0.lastVerifyOk = false
            $0.lastAlertedMediaErrors = 2
            $0.lastRecoveryTimestamp = 600.0
        }
        incSim.acknowledgedFaults[mediaAckKey] = 2
        incSim.lastAlertTimestampByCode["\(driveId):TEMP_WARNING"] = 750.0
        incSim.knownDrives[driveId]?.lastSeenTimestamp = 1200.0

        let mergedSim = PersistentStateStore.mergeStates(onDisk: diskSim, incoming: incSim, base: base)
        assertTrue(mergedSim.drives[driveId]?.lastVerifyTimestamp == 300.0 && mergedSim.drives[driveId]?.lastVerifyResult == "Verified OK (disk 300)" && mergedSim.drives[driveId]?.lastVerifyOk == true, "Newer verification timestamp must win simultaneous edit")
        assertTrue(mergedSim.drives[driveId]?.lastAlertedMediaErrors == 4, "Maximum lastAlertedMediaErrors must win")
        assertTrue(mergedSim.acknowledgedFaults[mediaAckKey] == 4, "Maximum acknowledgement fault count must win")
        assertTrue(mergedSim.lastAlertTimestampByCode["\(driveId):TEMP_WARNING"] == nil, "Cooldown older than onDisk recovery timestamp must not be resurrected")
        assertTrue(mergedSim.knownDrives[driveId]?.lastSeenTimestamp == 1500.0, "Newer knownDrives lastSeenTimestamp must win")
        assertTrue(mergedSim.knownDrives[driveId]?.mediaUUID == "11111111-2222-3333-4444-555555555555", "Non-nil mediaUUID must be preserved when merging knownDrives")

        // 4c. base == nil preserves existing disjoint merge and preserves non-nil mediaUUID
        var noBaseDisk = DiskPersistentState()
        noBaseDisk.updateDriveState(key: "ONLY_DISK") { $0.peakTemperatureCelsius = 44 }
        noBaseDisk.knownDrives[driveId] = KnownDriveRecord(
            driveKey: driveId,
            productName: "Test NVMe",
            serialNumber: "SN_STALE_12",
            lastMountPoint: "/Volumes/Test",
            lastBsdName: "disk12",
            lastSeenTimestamp: 1600.0,
            cleanlyUnmountedAt: nil,
            mediaUUID: nil
        )
        var noBaseInc = DiskPersistentState()
        noBaseInc.updateDriveState(key: "ONLY_INC") { $0.peakTemperatureCelsius = 66 }
        noBaseInc.knownDrives[driveId] = base.knownDrives[driveId]
        let mergedNoBase = PersistentStateStore.mergeStates(onDisk: noBaseDisk, incoming: noBaseInc, base: nil)
        assertTrue(mergedNoBase.drives["ONLY_DISK"]?.peakTemperatureCelsius == 44 && mergedNoBase.drives["ONLY_INC"]?.peakTemperatureCelsius == 66, "Initial merge without base must preserve existing disjoint merge")
        assertTrue(mergedNoBase.knownDrives[driveId]?.mediaUUID == "11111111-2222-3333-4444-555555555555", "Initial merge without base must preserve non-nil mediaUUID")
    }

    // 5. Fail closed on write failure; retry preserves both writers; fail closed on corrupt decode and lock symlink
    do {
        let base = makeBase()
        seedState(base)
        var stateA = base
        var savedA: DiskPersistentState? = base
        var stateB = base
        var savedB: DiskPersistentState? = base

        // A unsnoozes and commits successfully
        stateA.snoozedAlerts.removeValue(forKey: snoozeKey)
        let committedA = PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)
        assertTrue(committedA != nil && savedA?.snoozedAlerts[snoozeKey] == nil, "Writer A commit must succeed and update base")

        // Inject write failure for B
        stateB.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 73 }
        PersistentStateStore.forceWriteFailureForTesting = true
        let failedB = PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)
        assertTrue(failedB == nil, "Failed write must return nil")
        assertTrue(savedB == base, "Failed write must NOT advance lastSavedState base")
        assertTrue(stateB.drives[driveId]?.peakTemperatureCelsius == 73, "Pending edits must remain in writer B state")
        let onDiskAfterFail = PersistentStateStore.loadState()
        assertTrue(onDiskAfterFail.snoozedAlerts[snoozeKey] == nil && onDiskAfterFail.drives[driveId]?.peakTemperatureCelsius == 50, "Failed write must leave on-disk state intact")

        // Retry after write recovery preserves both A's unsnooze and B's peak 73
        PersistentStateStore.forceWriteFailureForTesting = false
        let committedB = PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)
        assertTrue(committedB != nil && committedB == savedB, "Retry must return committed state and refresh base together")
        let onDiskAfterRetry = PersistentStateStore.loadState()
        assertTrue(onDiskAfterRetry.snoozedAlerts[snoozeKey] == nil, "Retry must preserve Writer A's unsnooze")
        assertTrue(onDiskAfterRetry.drives[driveId]?.peakTemperatureCelsius == 73, "Retry must preserve Writer B's pending peak 73")

        // updateState write failure keeps pending edit separate from uncommitted on-disk state and base
        var stateC = base
        var savedC: DiskPersistentState? = base
        PersistentStateStore.forceWriteFailureForTesting = true
        stateC = PersistentStateStore.updateState(currentState: stateC, lastSavedState: &savedC) { st in
            st.acknowledgedFaults.removeValue(forKey: mediaAckKey)
        }
        assertTrue(savedC == base, "updateState write failure must NOT advance lastSavedState")
        assertTrue(stateC.acknowledgedFaults[mediaAckKey] == nil, "updateState write failure must retain pending mutation")
        assertTrue(stateC.drives[driveId]?.peakTemperatureCelsius == 50, "updateState write failure must not mix uncommitted on-disk edits into pending state")
        PersistentStateStore.forceWriteFailureForTesting = false
        let committedC = PersistentStateStore.saveState(stateC, lastSavedState: &savedC, force: true)
        assertTrue(committedC?.acknowledgedFaults[mediaAckKey] == nil && committedC?.drives[driveId]?.peakTemperatureCelsius == 73 && committedC?.snoozedAlerts[snoozeKey] == nil, "Retrying after updateState write failure must preserve A, B, and C")

        // Corrupt state.json fails closed on saveState and updateState (does not overwrite corrupt bytes)
        let corruptBytes = Data("{not-valid-json".utf8)
        _ = AtomicFileWriter.writeRestricted(data: corruptBytes, toPath: statePath, permissions: 0o600)
        var savedCorrupt: DiskPersistentState? = base
        let corruptSave = PersistentStateStore.saveState(stateB, lastSavedState: &savedCorrupt, force: true)
        assertTrue(corruptSave == nil && savedCorrupt == base, "Corrupt state.json must fail closed on saveState")
        let corruptAfterSave = try? Data(contentsOf: URL(fileURLWithPath: statePath))
        assertTrue(corruptAfterSave == corruptBytes, "Corrupt state.json must not be overwritten by saveState")
        let corruptUpdate = PersistentStateStore.updateState(currentState: base, lastSavedState: &savedCorrupt) {
            $0.snoozedAlerts.removeValue(forKey: snoozeKey)
        }
        assertTrue(corruptUpdate == base && savedCorrupt == base, "Corrupt state.json must fail closed on updateState")

        // Symlink state.lock fails closed (O_NOFOLLOW)
        seedState(base)
        let symlinkTarget = "\(NSTemporaryDirectory())state_lock_target_\(UUID().uuidString)"
        _ = AtomicFileWriter.writeRestricted(data: Data("KEEP".utf8), toPath: symlinkTarget, permissions: 0o600)
        try? FileManager.default.removeItem(atPath: lockPath)
        _ = symlink(symlinkTarget, lockPath)
        defer {
            try? FileManager.default.removeItem(atPath: lockPath)
            try? FileManager.default.removeItem(atPath: symlinkTarget)
        }
        var savedLockFail: DiskPersistentState? = base
        var lockState = base
        lockState.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 99 }
        let lockSave = PersistentStateStore.saveState(lockState, lastSavedState: &savedLockFail, force: true)
        assertTrue(lockSave == nil && savedLockFail == base, "Symlink state.lock must fail closed on saveState")
        let targetAfter = try? String(contentsOfFile: symlinkTarget, encoding: .utf8)
        assertTrue(targetAfter == "KEEP", "Symlink target must remain untouched")
    }

    // 6. Explicit shorter snooze stays transactional via updateState
    do {
        let base = makeBase()
        seedState(base)
        var stateA = base
        var savedA: DiskPersistentState? = base
        stateA.updateDriveState(key: driveId) { $0.peakTemperatureCelsius = 74 }
        _ = PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)

        var savedB: DiskPersistentState? = base
        let updatedB = PersistentStateStore.updateState(currentState: base, lastSavedState: &savedB) { st in
            st.snoozedAlerts[snoozeKey] = 1234.0
        }
        assertTrue(updatedB.snoozedAlerts[snoozeKey] == 1234.0, "Explicit shorter snooze via updateState must win")
        assertTrue(updatedB.drives[driveId]?.peakTemperatureCelsius == 74, "Transactional shorter snooze must preserve Writer A's peak temp")
        assertTrue(savedB == updatedB, "updateState must refresh base to committed state")
    }

    // 7. updateStateWithStatus committed == false on corrupt/unreadable/locked state.json and failed no-op reset
    do {
        let monitor = DiskHealthMonitor.shared
        let resetMarker = "Persistent baselines and health state reset for active fleet."
        let countResetLogs: () -> Int = {
            guard let text = try? String(contentsOfFile: ConfigManager.shared.logFilePath, encoding: .utf8) else { return 0 }
            return text.components(separatedBy: resetMarker).count - 1
        }
        let base = makeBase()
        let resetLogBefore = countResetLogs()
        monitor.seedTemperatureSamplesForTesting(driveKey: driveId, samples: [(100.0, 55)])
        defer {
            PersistentStateStore.forceWriteFailureForTesting = false
            monitor.seedTemperatureSamplesForTesting(driveKey: driveId, samples: [])
        }

        // 7a. Corrupt state.json
        _ = AtomicFileWriter.writeRestricted(data: Data("{bad".utf8), toPath: statePath, permissions: 0o600)
        var savedCorrupt: DiskPersistentState? = base
        let corruptRes = PersistentStateStore.updateStateWithStatus(currentState: base, lastSavedState: &savedCorrupt) { _ in }
        assertTrue(!corruptRes.committed && corruptRes.state == base && savedCorrupt == base, "updateStateWithStatus must return committed == false on corrupt state.json")
        monitor.resetBaselines()
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: driveId) == 1, "resetBaselines must not clear recentTemperatureSamples on corrupt state.json")
        assertTrue(countResetLogs() == resetLogBefore, "resetBaselines must not log success on corrupt state.json")

        // 7b. Unreadable state.json (symlink rejected by O_NOFOLLOW)
        let stateSymlinkTarget = "\(NSTemporaryDirectory())state_json_target_\(UUID().uuidString)"
        _ = AtomicFileWriter.writeRestricted(data: Data("{}".utf8), toPath: stateSymlinkTarget, permissions: 0o600)
        try? FileManager.default.removeItem(atPath: statePath)
        _ = symlink(stateSymlinkTarget, statePath)
        defer {
            try? FileManager.default.removeItem(atPath: stateSymlinkTarget)
        }
        var savedUnreadable: DiskPersistentState? = base
        let unreadableRes = PersistentStateStore.updateStateWithStatus(currentState: base, lastSavedState: &savedUnreadable) { _ in }
        assertTrue(!unreadableRes.committed && unreadableRes.state == base && savedUnreadable == base, "updateStateWithStatus must return committed == false on unreadable state.json")
        monitor.resetBaselines()
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: driveId) == 1, "resetBaselines must not clear recentTemperatureSamples on unreadable state.json")
        assertTrue(countResetLogs() == resetLogBefore, "resetBaselines must not log success on unreadable state.json")
        try? FileManager.default.removeItem(atPath: statePath)

        // 7c. Symlink state.lock (lock open fails closed via O_NOFOLLOW)
        seedState(base)
        let lockSymlinkTarget = "\(NSTemporaryDirectory())state_lock_reset_target_\(UUID().uuidString)"
        _ = AtomicFileWriter.writeRestricted(data: Data("LOCK".utf8), toPath: lockSymlinkTarget, permissions: 0o600)
        try? FileManager.default.removeItem(atPath: lockPath)
        _ = symlink(lockSymlinkTarget, lockPath)
        defer {
            try? FileManager.default.removeItem(atPath: lockPath)
            try? FileManager.default.removeItem(atPath: lockSymlinkTarget)
        }
        var savedLocked: DiskPersistentState? = base
        let lockedRes = PersistentStateStore.updateStateWithStatus(currentState: base, lastSavedState: &savedLocked) { _ in }
        assertTrue(!lockedRes.committed && lockedRes.state == base && savedLocked == base, "updateStateWithStatus must return committed == false on locked state.lock")
        monitor.resetBaselines()
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: driveId) == 1, "resetBaselines must not clear recentTemperatureSamples when state.lock fails")
        assertTrue(countResetLogs() == resetLogBefore, "resetBaselines must not log success when state.lock fails")
        try? FileManager.default.removeItem(atPath: lockPath)

        // 7d. Write failure on no-op reset
        seedState(base)
        PersistentStateStore.forceWriteFailureForTesting = true
        var savedWriteFail: DiskPersistentState? = base
        let writeFailRes = PersistentStateStore.updateStateWithStatus(currentState: base, lastSavedState: &savedWriteFail) { _ in }
        assertTrue(!writeFailRes.committed && writeFailRes.state == base && savedWriteFail == base, "updateStateWithStatus must return committed == false on failed no-op write")
        monitor.resetBaselines()
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: driveId) == 1, "resetBaselines must not clear recentTemperatureSamples on failed write")
        assertTrue(countResetLogs() == resetLogBefore, "resetBaselines must not log success on failed write")

        // Recovery commit clears samples and logs reset
        PersistentStateStore.forceWriteFailureForTesting = false
        monitor.resetBaselines()
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: driveId) == 0, "resetBaselines must clear recentTemperatureSamples once write commits")
        assertTrue(countResetLogs() == resetLogBefore + 1, "resetBaselines must log success once write commits")
    }

    print("  [OK] testStaleWriter verified")
}

private func testComparableHours() {
    print("=== Swift Unit Test: testComparableHours (v3.8 Comparable Hourly Baseline Samples) ===")
    let tmpDir = NSTemporaryDirectory()
    let histPath = (tmpDir as NSString).appendingPathComponent("dhm_comparable_\(UUID().uuidString)_history.json")
    let archDir = "\(histPath).archive"
    defer {
        try? FileManager.default.removeItem(atPath: histPath)
        try? FileManager.default.removeItem(atPath: archDir)
        try? FileManager.default.removeItem(atPath: "\(histPath).lock")
    }

    let driveKey = "SN_COMP_01"
    let nowTs = Date().timeIntervalSince1970
    let baseHourStart = floor((nowTs - (10.0 * 3600.0)) / 3600.0) * 3600.0
    let h: (Int) -> TimeInterval = { hourOffset in baseHourStart + (Double(hourOffset) * 3600.0) }
    let beforeTs = h(5) + 1234.0 // Inside UTC hour 5
    let hourIndex: (TimeInterval) -> Int = { ts in Int(floor((ts - baseHourStart) / 3600.0)) }

    let makeSnap: (TimeInterval, Bool, UInt8, SmartFreshness?, Bool, Int, Double, Double, Double, Double, Bool) -> DiskHealthSnapshot = {
        ts, smartValid, smartSrc, freshness, tempValid, tempC, rLat, wLat, rMBps, wMBps, unresponsive in
        var s = DiskHealthSnapshot(
            timestamp: ts,
            formattedTime: "2026-12-27 12:00:00",
            formattedShortTime: "12:00:00",
            overallSeverity: unresponsive ? .critical : .healthy,
            healthScore: unresponsive ? 45 : 100,
            issues: [],
            hardwareFound: true,
            vendorName: "Test",
            productName: "ComparableSSD",
            productRevision: "1.0",
            bsdName: "disk90",
            serialNumber: driveKey,
            usbSerialNumber: driveKey,
            interconnectType: "PCI-Express",
            protocolType: "NVMe",
            isInternal: true,
            isRemovable: false,
            linkSpeedBps: 0,
            linkSpeedFormatted: "Internal",
            isMounted: true,
            mountPoint: "/Volumes/CompTest",
            filesystemType: "apfs",
            isReadOnly: false,
            totalBytes: 1_000_000_000_000,
            freeBytes: 500_000_000_000,
            usedBytes: 500_000_000_000,
            usedPercent: 50.0,
            subpathsStatus: [:],
            canaryOk: true,
            canaryLatencyMs: 1.0,
            canaryError: "",
            smartValid: smartValid,
            criticalWarning: 0,
            temperatureCelsius: tempC,
            peakTemperatureCelsius: tempC,
            availableSpare: 100,
            availableSpareThreshold: 10,
            percentageUsed: 12,
            lifeRemainingPercent: 88,
            totalTerabytesRead: 10.0,
            totalTerabytesWritten: 20.0,
            powerCycles: 10,
            powerOnHours: 500,
            unsafeShutdowns: 0,
            mediaErrors: 0,
            errorInfoLogEntries: 0,
            statsValid: true,
            sessionBytesRead: 100_000,
            sessionBytesWritten: 100_000,
            operationsRead: 1000,
            operationsWritten: 1000,
            errorsRead: 0,
            errorsWritten: 0,
            retriesRead: 0,
            retriesWritten: 0,
            avgReadLatencyMs: rLat,
            avgWriteLatencyMs: wLat,
            readThroughputMBps: rMBps,
            writeThroughputMBps: wMBps,
            lastVerifyResult: "Verified OK",
            lastVerifyOk: true,
            smartSourceType: smartSrc,
            smartFreshness: freshness,
            smartAgeSeconds: freshness == .live ? 0.0 : (freshness == .cached ? 5.0 : nil),
            isControllerUnresponsive: unresponsive
        )
        s.temperatureValid = tempValid
        return s
    }

    // 1. Decode a Build 19 legacy archive row (no v3.8 fields)
    let legacyTs = h(0) + 60.0
    let legacyJSON = """
    {"timestamp":\(legacyTs),"overallSeverity":"HEALTHY","healthScore":100,"temperatureCelsius":0,"freeBytes":500000000000,"usedPercent":50.0,"totalTerabytesWritten":15.0,"avgReadLatencyMs":0.0,"avgWriteLatencyMs":0.0}
    """
    guard let legacyPt = try? JSONDecoder().decode(TelemetryHistoryPoint.self, from: Data(legacyJSON.utf8)) else {
        assertTrue(false, "Build 19 TelemetryHistoryPoint JSON must decode cleanly")
        return
    }
    assertTrue(legacyPt.smartFreshness == nil, "Build 19 point smartFreshness must default to nil")
    assertTrue(legacyPt.temperatureValid == nil, "Build 19 point temperatureValid must default to nil")
    assertTrue(legacyPt.readThroughputMBps == nil && legacyPt.writeThroughputMBps == nil, "Build 19 throughput must default to nil")
    assertTrue(legacyPt.intervalDurationSeconds == nil, "Build 19 intervalDurationSeconds must default to nil")
    assertTrue(legacyPt.intervalReadOps == nil && legacyPt.intervalWriteOps == nil, "Build 19 interval ops must default to nil")
    assertTrue(legacyPt.percentageUsed == nil, "Build 19 percentageUsed must default to nil")
    assertTrue(legacyPt.sessionId == nil, "Build 19 sessionId must default to nil")
    assertTrue(!legacyPt.isComparable, "Build 19 zero-valued row must never become comparable baseline evidence")

    // 2. Seed JSONL archive with mixed points across UTC hours 0..6 (plus 31d-old out-of-window point)
    let metaActive = TelemetrySampleMetadata(
        intervalDurationSeconds: 300.0,
        intervalReadOps: 150,
        intervalWriteOps: 120,
        readThroughputValid: true,
        writeThroughputValid: true,
        sessionId: "sess-1"
    )
    let pOld31d = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(5) - (31.0 * 86_400.0), true, 1, .live, true, 36, 0.5, 0.6, 50, 40, false),
        metadata: metaActive
    )
    let pHour1 = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(1) + 120.0, true, 1, .live, true, 38, 0.8, 0.9, 100.0, 50.0, false),
        metadata: metaActive
    )
    // Hour 2 sample A: eligible temp 44 + eligible read latency 1.8 (150 ops), idle write latency (10 ops)
    let pHour2a = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 300.0, true, 1, .live, true, 44, 1.8, 9.9, 110.0, 2.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 300.0,
            intervalReadOps: 150,
            intervalWriteOps: 10,
            readThroughputValid: true,
            writeThroughputValid: true,
            sessionId: "sess-1"
        )
    )
    // Hour 2 sample B: ineligible temp (false), idle read latency (5 ops), eligible write latency 2.5 (200 ops) & write throughput 65.0
    let pHour2b = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 1800.0, true, 1, .live, false, 0, 7.7, 2.5, 1.0, 65.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 300.0,
            intervalReadOps: 5,
            intervalWriteOps: 200,
            readThroughputValid: true,
            writeThroughputValid: true,
            sessionId: "sess-1"
        )
    )
    // Hour 2 sample C: failed probe (must NOT overwrite valid Hour 2 metrics)
    let pHour2Failed = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 2400.0, false, 0, .unavailable, false, 0, 99.0, 99.0, 0.0, 0.0, true),
        metadata: TelemetrySampleMetadata(probeFailed: true)
    )
    // Hour 3: cached SMART point (no HID temp, no valid I/O metadata) -> excluded
    let pHour3Cached = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(3) + 120.0, true, 1, .cached, true, 55, 5.0, 5.0, 0.0, 0.0, false),
        metadata: nil
    )
    // Hour 4: live point -> eligible
    let pHour4 = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 120.0, true, 1, .live, true, 41, 0.7, 0.8, 90.0, 45.0, false),
        metadata: metaActive
    )
    // Hour 5 (current hour) & Hour 6 (future) -> excluded
    let pHour5Current = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(5) + 60.0, true, 1, .live, true, 42, 0.7, 0.8, 90.0, 45.0, false),
        metadata: metaActive
    )
    let pHour6Future = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(6) + 60.0, true, 1, .live, true, 43, 0.7, 0.8, 90.0, 45.0, false),
        metadata: metaActive
    )

    try? FileManager.default.createDirectory(atPath: archDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let enc = JSONEncoder()
    let archiveLines = [pOld31d, legacyPt, pHour1, pHour2a, pHour2b, pHour2Failed, pHour3Cached, pHour4, pHour5Current, pHour6Future]
        .compactMap { try? enc.encode($0) }
        .compactMap { String(data: $0, encoding: .utf8) }
        .joined(separator: "\n") + "\n"
    _ = AtomicFileWriter.writeRestricted(data: Data(archiveLines.utf8), toPath: "\(archDir)/\(driveKey).jsonl", permissions: 0o600)

    // 3. Cold-cache returns [] (calibrating) until preloadArchivesAsync finishes
    let store = TelemetryHistoryStore(customFilePath: histPath)
    assertTrue(store.baselinePoints(for: driveKey, before: beforeTs).isEmpty, "Cold archive cache must return [] (calibrating) before preloadArchivesAsync completes")

    let preloadDone = DispatchSemaphore(value: 0)
    store.preloadArchivesAsync(driveKeys: [driveKey], completion: {
        preloadDone.signal()
    })
    assertTrue(preloadDone.wait(timeout: .now() + 5.0) == .success, "preloadArchivesAsync must complete within 5s")

    let baseline = store.baselinePoints(for: driveKey, before: beforeTs)
    let hours = baseline.map { hourIndex($0.timestamp) }
    assertTrue(hours == [1, 2, 4], "Expected comparable UTC hours [1, 2, 4] before hour 5, got \(hours)")

    if baseline.count == 3 {
        let mergedH2 = baseline[1]
        assertTrue(mergedH2.temperatureValid == true && mergedH2.temperatureCelsius == 44, "Hour 2 merge must retain latest eligible temp 44, got \(mergedH2.temperatureCelsius) (valid=\(String(describing: mergedH2.temperatureValid)))")
        assertTrue(mergedH2.intervalReadOps == 150 && abs(mergedH2.avgReadLatencyMs - 1.8) < 0.001, "Hour 2 merge must retain eligible read latency 1.8ms / 150 ops, got \(mergedH2.avgReadLatencyMs) / \(String(describing: mergedH2.intervalReadOps))")
        assertTrue(mergedH2.intervalWriteOps == 200 && abs(mergedH2.avgWriteLatencyMs - 2.5) < 0.001, "Hour 2 merge must take newer eligible write latency 2.5ms / 200 ops, got \(mergedH2.avgWriteLatencyMs) / \(String(describing: mergedH2.intervalWriteOps))")
        assertTrue(mergedH2.writeThroughputMBps != nil && abs(mergedH2.writeThroughputMBps! - 65.0) < 0.001, "Hour 2 merge must take newer eligible write throughput 65.0, got \(String(describing: mergedH2.writeThroughputMBps))")
        assertTrue(mergedH2.percentageUsed == 12, "Hour 2 live NVMe sample must retain percentageUsed=12")
    }

    // Legacy Build 19 row in hour 0 must remain readable for charts
    let chartSeries = store.series(forDriveKey: driveKey, range: .twentyFourHours, nowTs: h(6) + 120.0)
    assertTrue(chartSeries.contains(where: { hourIndex($0.timestamp) == 0 }), "Build 19 legacy rows must remain readable in chart series()")

    // 4. Wear percentage gating & HID temperature independence
    let hidOnlyPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 200.0, false, 0, .unavailable, true, 36, 0.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(hidTemperatureValid: true)
    )
    assertTrue(hidOnlyPt.temperatureValid == true && hidOnlyPt.temperatureFromHid == true, "HID temp must be marked valid independently of SMART")
    assertTrue(hidOnlyPt.percentageUsed == nil, "Unavailable SMART must leave percentageUsed nil")
    assertTrue(hidOnlyPt.isComparable, "Valid HID temp point must be comparable")

    let cachedWithHidPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 220.0, true, 1, .cached, false, 37, 0.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(hidTemperatureValid: true)
    )
    assertTrue(cachedWithHidPt.temperatureValid == true && cachedWithHidPt.temperatureFromHid == true, "Explicit hidTemperatureValid must remain valid even when SMART is cached")
    assertTrue(cachedWithHidPt.percentageUsed == nil && !cachedWithHidPt.isSmartEligible, "Cached SMART must leave percentageUsed nil and not be SMART-eligible")

    let cachedNoHidPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 240.0, true, 1, .cached, true, 55, 0.0, 0.0, 0.0, 0.0, false),
        metadata: nil
    )
    assertTrue(cachedNoHidPt.temperatureValid == false && cachedNoHidPt.percentageUsed == nil && !cachedNoHidPt.isComparable, "Cached SMART without HID must not be eligible")

    let ataLivePt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 260.0, true, 2, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: nil
    )
    assertTrue(ataLivePt.percentageUsed == nil, "ATA SMART (smartSourceType == 2) must leave percentageUsed nil")

    let sourceZeroPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 265.0, true, 0, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: nil
    )
    assertTrue(sourceZeroPt.percentageUsed == nil, "smartSourceType == 0 (None/Unavailable) must leave percentageUsed nil")

    let sourceZeroOverridePt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 268.0, true, 0, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(wearSupported: true)
    )
    assertTrue(sourceZeroOverridePt.percentageUsed == nil, "Explicit wearSupported=true must still leave percentageUsed nil when smartSourceType == 0")

    let sourceThreePt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 270.0, true, 3, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: nil
    )
    assertTrue(sourceThreePt.percentageUsed == nil, "smartSourceType == 3 (USB Vendor Pass-Through) must leave percentageUsed nil")

    let sourceThreeOverridePt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 272.0, true, 3, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(wearSupported: true)
    )
    assertTrue(sourceThreeOverridePt.percentageUsed == nil, "Explicit wearSupported=true must still leave percentageUsed nil when smartSourceType == 3")

    let explicitUnsupportedWearPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(4) + 280.0, true, 1, .live, true, 39, 0.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(wearSupported: false)
    )
    assertTrue(explicitUnsupportedWearPt.percentageUsed == nil, "Explicit wearSupported=false must leave percentageUsed nil")

    // 5. Idle latency and failed probe exclusions
    let idleOnlyPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(3) + 600.0, false, 0, .unavailable, false, 0, 5.0, 5.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(intervalDurationSeconds: 60.0, intervalReadOps: 49, intervalWriteOps: 0, readThroughputValid: false, writeThroughputValid: false, sessionId: "sess-idle")
    )
    assertTrue(!idleOnlyPt.isReadLatencyEligible && !idleOnlyPt.isWriteLatencyEligible && !idleOnlyPt.isComparable, "Idle/low-op (<50 ops) latency without other valid metrics must not be comparable")

    // 6. Session split within mergeHourlyBucket (do not mix session s1 latency into session s2)
    let s1Pt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 100.0, true, 1, .live, true, 40, 2.0, 2.0, 100.0, 80.0, false),
        metadata: TelemetrySampleMetadata(intervalDurationSeconds: 300.0, intervalReadOps: 200, intervalWriteOps: 200, readThroughputValid: true, writeThroughputValid: true, sessionId: "s1")
    )
    let s2ResetPt = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 400.0, true, 1, .live, true, 41, 0.1, 0.1, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(intervalDurationSeconds: nil, intervalReadOps: nil, intervalWriteOps: nil, readThroughputValid: false, writeThroughputValid: false, sessionId: "s2")
    )
    let mergedSplit = TelemetryHistoryPoint.mergeHourlyBucket(existing: s1Pt, incoming: s2ResetPt)
    assertTrue(mergedSplit.sessionId == "s2", "Merged session split must advance to newer sessionId s2")
    assertTrue(mergedSplit.intervalDurationSeconds == nil && mergedSplit.intervalReadOps == nil && mergedSplit.readThroughputMBps == nil, "Merged session split must NOT carry s1 latency/throughput into s2")
    assertTrue(mergedSplit.temperatureValid == true && mergedSplit.temperatureCelsius == 41, "Non-session-relative temperature must stay valid across session split")

    // 6a. Mixed 10s manual refresh + 300s scheduled poll in same UTC hour must preserve per-metric ops/sec (no 30x skew)
    let p10sManual = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 120.0, true, 1, .live, true, 40, 2.0, 9.9, 500.0, 0.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 10.0,
            intervalReadOps: 2_000,   // 200 ops/s (100-999 band)
            intervalWriteOps: 10,     // idle write latency (<50 ops)
            readThroughputValid: true,
            writeThroughputValid: false,
            sessionId: "s-mix"
        )
    )
    let p300sScheduled = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 900.0, true, 1, .live, true, 41, 8.8, 3.0, 0.0, 350.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 300.0,
            intervalReadOps: 10,      // idle read latency (<50 ops)
            intervalWriteOps: 30_000, // 100 ops/s (100-999 band)
            readThroughputValid: false,
            writeThroughputValid: true,
            sessionId: "s-mix"
        )
    )
    let mergedMixed = TelemetryHistoryPoint.mergeHourlyBucket(existing: p10sManual, incoming: p300sScheduled)
    assertTrue(mergedMixed.intervalDurationSeconds == 300.0, "Newer intervalDurationSeconds should remain 300.0")
    assertTrue(mergedMixed.effectiveReadLatencyOpsPerSec != nil && abs(mergedMixed.effectiveReadLatencyOpsPerSec! - 200.0) < 0.001, "Read latency ops/sec must stay 200.0 (not 2000/300=6.67), got \(String(describing: mergedMixed.effectiveReadLatencyOpsPerSec))")
    assertTrue(mergedMixed.effectiveReadThroughputOpsPerSec != nil && abs(mergedMixed.effectiveReadThroughputOpsPerSec! - 200.0) < 0.001, "Read throughput ops/sec must stay 200.0, got \(String(describing: mergedMixed.effectiveReadThroughputOpsPerSec))")
    assertTrue(mergedMixed.effectiveWriteLatencyOpsPerSec != nil && abs(mergedMixed.effectiveWriteLatencyOpsPerSec! - 100.0) < 0.001, "Write latency ops/sec must stay 100.0, got \(String(describing: mergedMixed.effectiveWriteLatencyOpsPerSec))")
    assertTrue(mergedMixed.effectiveWriteThroughputOpsPerSec != nil && abs(mergedMixed.effectiveWriteThroughputOpsPerSec! - 100.0) < 0.001, "Write throughput ops/sec must stay 100.0, got \(String(describing: mergedMixed.effectiveWriteThroughputOpsPerSec))")
    if let mixedData = try? JSONEncoder().encode(mergedMixed),
       let decodedMixed = try? JSONDecoder().decode(TelemetryHistoryPoint.self, from: mixedData) {
        assertTrue(decodedMixed.readLatencyOpsPerSec == 200.0 && decodedMixed.readThroughputOpsPerSec == 200.0, "Encoded/decoded per-metric read ops/sec must persist")
        assertTrue(decodedMixed.writeLatencyOpsPerSec == 100.0 && decodedMixed.writeThroughputOpsPerSec == 100.0, "Encoded/decoded per-metric write ops/sec must persist")
    } else {
        assertTrue(false, "Merged mixed-duration point must JSON round-trip")
    }

    // Bandless older throughput (nil ops) must not inherit newer sample's ops/sec
    let pOlderBandlessThr = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 100.0, true, 1, .live, true, 40, 0.0, 0.0, 500.0, 0.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 10.0,
            intervalReadOps: nil,
            intervalWriteOps: nil,
            readThroughputValid: true,
            writeThroughputValid: false,
            sessionId: "s-mix2"
        )
    )
    let pNewerReadLatOnly = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 500.0, true, 1, .live, true, 41, 2.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 300.0,
            intervalReadOps: 30_000,
            intervalWriteOps: nil,
            readThroughputValid: false,
            writeThroughputValid: false,
            sessionId: "s-mix2"
        )
    )
    let mergedBandless = TelemetryHistoryPoint.mergeHourlyBucket(existing: pOlderBandlessThr, incoming: pNewerReadLatOnly)
    assertTrue(mergedBandless.readThroughputMBps == nil && mergedBandless.readThroughputOpsPerSec == nil, "Bandless older throughput must not inherit newer read ops/duration")
    assertTrue(mergedBandless.effectiveReadLatencyOpsPerSec == 100.0, "Newer read latency ops/sec must stay 100.0")

    // Symmetric case: bandless newer throughput (nil ops) must not inherit older sample's read ops/duration
    let pOlderReadLatOnly = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 100.0, true, 1, .live, true, 40, 2.0, 0.0, 0.0, 0.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 10.0,
            intervalReadOps: 2_000,
            intervalWriteOps: nil,
            readThroughputValid: false,
            writeThroughputValid: false,
            sessionId: "s-mix3"
        )
    )
    let pNewerBandlessThr = TelemetryHistoryPoint.from(
        snapshot: makeSnap(h(2) + 500.0, true, 1, .live, true, 41, 0.0, 0.0, 450.0, 0.0, false),
        metadata: TelemetrySampleMetadata(
            intervalDurationSeconds: 300.0,
            intervalReadOps: nil,
            intervalWriteOps: nil,
            readThroughputValid: true,
            writeThroughputValid: false,
            sessionId: "s-mix3"
        )
    )
    let mergedBandlessNewer = TelemetryHistoryPoint.mergeHourlyBucket(existing: pOlderReadLatOnly, incoming: pNewerBandlessThr)
    assertTrue(mergedBandlessNewer.readThroughputMBps == nil && mergedBandlessNewer.readThroughputOpsPerSec == nil, "Bandless newer throughput must not inherit older read ops/duration")
    assertTrue(mergedBandlessNewer.effectiveReadLatencyOpsPerSec == 200.0, "Older read latency ops/sec must stay 200.0")

    // 6b. Persisting two samples into the same hour via recordSnapshot compacts to one comparable point on reload
    do {
        let pKey = "SN_PERSIST_MERGE"
        let pHistPath = (tmpDir as NSString).appendingPathComponent("dhm_persist_merge_\(UUID().uuidString)_history.json")
        defer {
            try? FileManager.default.removeItem(atPath: pHistPath)
            try? FileManager.default.removeItem(atPath: "\(pHistPath).archive")
            try? FileManager.default.removeItem(atPath: "\(pHistPath).lock")
        }
        let makePersistSnap: (TimeInterval, Bool, Int, Double, Double, Double, Double) -> DiskHealthSnapshot = {
            ts, tempValid, tempC, rLat, wLat, rMBps, wMBps in
            var s = makeSnap(ts, true, 1, .live, tempValid, tempC, rLat, wLat, rMBps, wMBps, false)
            s.customDriveKey = pKey
            return s
        }
        let writer = TelemetryHistoryStore(customFilePath: pHistPath)
        let pDone1 = DispatchSemaphore(value: 0)
        writer.preloadArchivesAsync(driveKeys: [pKey], completion: { pDone1.signal() })
        assertTrue(pDone1.wait(timeout: .now() + 5.0) == .success, "writer preload must finish")
        assertTrue(writer.recordSnapshot(
            makePersistSnap(h(2) + 60.0, true, 46, 1.2, 8.8, 120.0, 3.0),
            metadata: TelemetrySampleMetadata(intervalDurationSeconds: 300.0, intervalReadOps: 180, intervalWriteOps: 5, readThroughputValid: true, writeThroughputValid: true, sessionId: "ps1"),
            force: true,
            persistToDisk: true
        ), "First same-hour snapshot must record")
        assertTrue(writer.recordSnapshot(
            makePersistSnap(h(2) + 600.0, false, 0, 9.9, 2.4, 2.0, 75.0),
            metadata: TelemetrySampleMetadata(intervalDurationSeconds: 300.0, intervalReadOps: 4, intervalWriteOps: 250, readThroughputValid: true, writeThroughputValid: true, sessionId: "ps1"),
            force: true,
            persistToDisk: true
        ), "Second same-hour snapshot must record")

        let reader = TelemetryHistoryStore(customFilePath: pHistPath)
        let pDone2 = DispatchSemaphore(value: 0)
        reader.preloadArchivesAsync(driveKeys: [pKey], completion: { pDone2.signal() })
        assertTrue(pDone2.wait(timeout: .now() + 5.0) == .success, "reader preload must finish")
        let reloadedPts = reader.baselinePoints(for: pKey, before: beforeTs)
        assertTrue(reloadedPts.count == 1, "Reloaded same-hour archive must contain 1 comparable point, got \(reloadedPts.count)")
        if let pt = reloadedPts.first {
            assertTrue(pt.temperatureValid == true && pt.temperatureCelsius == 46, "Reloaded merge must keep eligible temp 46")
            assertTrue(pt.intervalReadOps == 180 && abs(pt.avgReadLatencyMs - 1.2) < 0.001, "Reloaded merge must keep eligible read latency 1.2ms / 180 ops")
            assertTrue(pt.intervalWriteOps == 250 && abs(pt.avgWriteLatencyMs - 2.4) < 0.001, "Reloaded merge must take newer eligible write latency 2.4ms / 250 ops")
            assertTrue(pt.writeThroughputMBps != nil && abs(pt.writeThroughputMBps! - 75.0) < 0.001, "Reloaded merge must take newer eligible write throughput 75.0")
        }
    }

    // 7. Live DiskHealthMonitor interval ops, zero elapsed time, counter reset, and reconnect session split
    do {
        let monitor = DiskHealthMonitor.shared
        let sharedStore = TelemetryHistoryStore.shared
        let cfgMgr = ConfigManager.shared
        let savedTargetMode = cfgMgr.currentConfig.targetMode
        let savedMonitorAll = cfgMgr.currentConfig.monitorAllDisks
        let savedTargets = cfgMgr.currentConfig.monitoredTargets
        let savedSelected = cfgMgr.currentConfig.selectedTargets
        let savedTargetVol = cfgMgr.currentConfig.targetVolumePath
        let savedTargetDev = cfgMgr.currentConfig.targetDeviceQuery
        defer {
            cfgMgr.updateConfig { cfg in
                cfg.targetMode = savedTargetMode
                cfg.monitorAllDisks = savedMonitorAll
                cfg.monitoredTargets = savedTargets
                cfg.selectedTargets = savedSelected
                cfg.targetVolumePath = savedTargetVol
                cfg.targetDeviceQuery = savedTargetDev
            }
            monitor.clearCurrentSnapshotForTesting()
            sharedStore.clearAll(persistToDisk: false)
        }

        let liveKey = "SN_LIVE_COMP_91"
        let liveMount = "/Volumes/LiveComp91"
        cfgMgr.updateConfig { cfg in
            cfg.targetMode = .selected
            cfg.monitorAllDisks = false
            cfg.monitoredTargets = [liveMount]
            cfg.selectedTargets = [liveMount]
            cfg.targetVolumePath = liveMount
            cfg.targetDeviceQuery = nil
        }

        let makeHw: (String, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> DiskHardwareMetrics = {
            bsd, bR, bW, opsR, opsW, tR, tW in
            var hw = DiskHardwareMetrics()
            hw.found = true
            hw.smartValid = true
            hw.smartSourceType = 1
            hw.availableSpare = 100
            hw.availableSpareThreshold = 10
            hw.temperatureValid = true
            hw.temperatureCelsius = 40
            hw.percentageUsed = 7
            hw.statsValid = true
            hw.bytesRead = bR
            hw.bytesWritten = bW
            hw.operationsRead = opsR
            hw.operationsWritten = opsW
            hw.totalTimeReadNs = tR
            hw.totalTimeWriteNs = tW
            hw.isInternal = true
            withUnsafeMutableBytes(of: &hw.bsdName) { buf in
                let bytes = Array(bsd.utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            withUnsafeMutableBytes(of: &hw.serialNumber) { buf in
                let bytes = Array(liveKey.utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            withUnsafeMutableBytes(of: &hw.productName) { buf in
                let bytes = Array("LiveCompSSD".utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            return hw
        }
        let fs = FilesystemMountMetrics(isMounted: true, mountPoint: liveMount, filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
        let mock = MockTelemetryProvider()
        mock.filesystemMetricsByMount[liveMount] = fs
        mock.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")

        monitor.clearCurrentSnapshotForTesting()
        sharedStore.clearAll(persistToDisk: false)
        let tBase = h(1)
        let uBase: UInt64 = 10_000_000_000

        // Poll 1: initial sample -> sessionId assigned, intervals unknown
        let hw1 = makeHw("disk91", 1_000_000, 1_000_000, 1000, 1000, 100_000_000, 100_000_000)
        mock.allDevices = [hw1]
        mock.hardwareMetricsByQuery[liveMount] = hw1
        let r1 = monitor.evaluateHealthAt(nowTs: tBase, uptimeNs: uBase, persistState: true, telemetryProvider: mock)

        // Poll 2: +300s, +200 read ops, +10 write ops -> same session, interval recorded
        let hw2 = makeHw("disk91", 31_000_000, 16_000_000, 1200, 1010, 300_000_000, 120_000_000)
        mock.allDevices = [hw2]
        mock.hardwareMetricsByQuery[liveMount] = hw2
        let r2 = monitor.evaluateHealthAt(nowTs: tBase + 300.0, uptimeNs: uBase + 300_000_000_000, persistState: true, telemetryProvider: mock)

        // Poll 3: counter reset via decreasing bytesRead at +600s
        let hw3Reset = makeHw("disk91", 500_000, 500_000, 100, 100, 10_000_000, 10_000_000)
        mock.allDevices = [hw3Reset]
        mock.hardwareMetricsByQuery[liveMount] = hw3Reset
        let r3 = monitor.evaluateHealthAt(nowTs: tBase + 600.0, uptimeNs: uBase + 600_000_000_000, persistState: true, telemetryProvider: mock)

        // Poll 4: reconnect with BSD renumbering (disk91 -> disk92) at +900s, increasing counters
        let hw4Reconnect = makeHw("disk92", 10_000_000, 10_000_000, 500, 500, 50_000_000, 50_000_000)
        mock.allDevices = [hw4Reconnect]
        mock.hardwareMetricsByQuery[liveMount] = hw4Reconnect
        let r4 = monitor.evaluateHealthAt(nowTs: tBase + 900.0, uptimeNs: uBase + 900_000_000_000, persistState: true, telemetryProvider: mock)

        // Poll 5: zero elapsed time at tBase + 900.0 with severity transition (.healthy -> .critical)
        let hw5ZeroDt = makeHw("disk92", 20_000_000, 20_000_000, 700, 700, 70_000_000, 70_000_000)
        mock.allDevices = [hw5ZeroDt]
        mock.hardwareMetricsByQuery[liveMount] = hw5ZeroDt
        mock.filesystemMetricsByMount[liveMount] = FilesystemMountMetrics(isMounted: true, mountPoint: liveMount, filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 10_000_000_000, usedBytes: 990_000_000_000, usedPercent: 99.0)
        let r5 = monitor.evaluateHealthAt(nowTs: tBase + 900.0, uptimeNs: uBase + 900_000_000_000, persistState: true, telemetryProvider: mock)

        let livePts = sharedStore.points(forDriveKey: liveKey)
        let diag = [r1, r2, r3, r4, r5].map { "\($0.driveKey):\($0.overallSeverity.rawValue):\($0.issues.map(\.code))" }.joined(separator: " | ")
        assertTrue(livePts.count == 5, "Expected 5 live recorded history points, got \(livePts.count) [\(diag)]")
        if livePts.count == 5 {
            assertTrue(livePts[0].sessionId != nil && livePts[0].intervalDurationSeconds == nil && livePts[0].intervalReadOps == nil && livePts[0].readThroughputMBps == nil, "Poll 1 must assign sessionId with unknown interval deltas")
            assertTrue(livePts[1].sessionId == livePts[0].sessionId, "Poll 2 must preserve sessionId")
            assertTrue(livePts[1].intervalDurationSeconds == 300.0 && livePts[1].intervalReadOps == 200 && livePts[1].intervalWriteOps == 10, "Poll 2 must capture dt=300, readOps=200, writeOps=10")
            assertTrue(livePts[1].isReadLatencyEligible && !livePts[1].isWriteLatencyEligible, "Poll 2 read ops 200 must be eligible; write ops 10 must be ineligible (idle)")
            assertTrue(livePts[1].readThroughputMBps != nil && abs(livePts[1].readThroughputMBps! - 0.1) < 0.001, "Poll 2 readThroughputMBps must be ~0.1 MB/s")
            assertTrue(livePts[2].sessionId != nil && livePts[2].sessionId != livePts[1].sessionId, "Counter reset must rotate sessionId")
            assertTrue(livePts[2].intervalDurationSeconds == nil && livePts[2].intervalReadOps == nil && livePts[2].readThroughputMBps == nil, "Counter reset must treat interval deltas as unknown")
            assertTrue(livePts[3].sessionId != nil && livePts[3].sessionId != livePts[2].sessionId, "BSD reconnect must rotate sessionId")
            assertTrue(livePts[3].intervalDurationSeconds == nil && livePts[3].intervalReadOps == nil, "BSD reconnect must treat interval deltas as unknown")
            assertTrue(livePts[4].sessionId == livePts[3].sessionId && livePts[4].intervalDurationSeconds == nil && livePts[4].intervalReadOps == nil && livePts[4].readThroughputMBps == nil, "Zero elapsed time must keep sessionId and treat interval deltas as unknown")
        }
    }

    print("  [OK] testComparableHours verified")
}

private func testWearCoverage() {
    print("=== Swift Unit Test: testWearCoverage (v3.8 Qualified Endurance Estimates) ===")

    let baseDay: TimeInterval = 1_760_054_400.0 // 2025-10-10 00:00:00 UTC (exact midnight boundary)
    let dayTs: (Int, TimeInterval) -> TimeInterval = { dayOffset, secondsInDay in
        baseDay + (Double(dayOffset) * 86_400.0) + secondsInDay
    }
    let makeWearPt: (TimeInterval, UInt8?, SmartFreshness?, Bool?) -> TelemetryHistoryPoint = {
        ts, pct, freshness, failed in
        TelemetryHistoryPoint(
            timestamp: ts,
            overallSeverity: .healthy,
            healthScore: 100,
            temperatureCelsius: 40,
            freeBytes: 500_000_000_000,
            usedPercent: 50.0,
            totalTerabytesWritten: 20.0,
            avgReadLatencyMs: 0.5,
            avgWriteLatencyMs: 0.5,
            smartFreshness: freshness,
            temperatureValid: true,
            percentageUsed: pct,
            probeFailed: failed
        )
    }

    // 1. 10% -> 12% over 20-day span (exact OLS slope 0.1%/day -> 880 days remaining, limited confidence)
    let twentyDayPairs: [(Int, UInt8)] = [
        (0, 10), (1, 10), (2, 10),
        (5, 11), (10, 11), (15, 11),
        (18, 12), (19, 12), (20, 12)
    ]
    let twentyDayPoints = twentyDayPairs.map { makeWearPt(dayTs($0.0, 43_200), $0.1, .live, nil) }
    let forecast20 = WearForecast.estimate(points: twentyDayPoints)
    assertTrue(forecast20.status == .estimated, "20-day wear series must estimate, got \(forecast20.status)")
    assertTrue(forecast20.evidenceDays == 9, "Expected 9 distinct evidence days, got \(forecast20.evidenceDays)")
    assertTrue(forecast20.confidence == .limited, "9 days / 2 pts change must have limited confidence, got \(forecast20.confidence)")
    assertTrue(abs(forecast20.percentagePointDelta - 2.0) < 0.001, "Expected 2 percentage points delta, got \(forecast20.percentagePointDelta)")
    if let days = forecast20.daysRemaining {
        assertTrue(days.isFinite && abs(days - 880.0) < 1.0, "Expected ~880 days remaining, got \(days)")
    } else {
        assertTrue(false, "Expected non-nil daysRemaining for 20-day 10%->12% series")
    }
    assertTrue(forecast20.formattedEstimate == "~2 Years", "880 days must round to whole years '~2 Years', got \(forecast20.formattedEstimate)")

    // 2. High confidence requires >= 21 distinct days AND >= 3 percentage points of change
    let highConfPoints = (0..<21).map { d -> TelemetryHistoryPoint in
        let wear: UInt8 = d < 6 ? 10 : (d < 12 ? 11 : (d < 17 ? 12 : 13))
        return makeWearPt(dayTs(d, 3600), wear, .live, nil)
    }
    let highConfForecast = WearForecast.estimate(points: highConfPoints)
    assertTrue(highConfForecast.status == .estimated && highConfForecast.evidenceDays == 21, "21-day 10%->13% series must estimate with 21 days")
    assertTrue(highConfForecast.confidence == .high, "21 days and 3 points change must earn high confidence, got \(highConfForecast.confidence)")
    assertTrue(highConfForecast.daysRemaining != nil && highConfForecast.daysRemaining!.isFinite, "High-confidence estimate must be finite")

    // 21 days with only 2 points delta remains limited
    let longTwoPt = (0..<21).map { d -> TelemetryHistoryPoint in
        let wear: UInt8 = d < 7 ? 10 : (d < 14 ? 11 : 12)
        return makeWearPt(dayTs(d, 3600), wear, .live, nil)
    }
    assertTrue(WearForecast.estimate(points: longTwoPt).confidence == .limited, "21 days with only 2 points delta must remain limited confidence")

    // 20 days with 3 points delta remains limited
    let shortThreePt = (0..<20).map { d -> TelemetryHistoryPoint in
        let wear: UInt8 = d < 5 ? 10 : (d < 10 ? 11 : (d < 15 ? 12 : 13))
        return makeWearPt(dayTs(d, 3600), wear, .live, nil)
    }
    assertTrue(WearForecast.estimate(points: shortThreePt).confidence == .limited, "20 days with 3 points delta must remain limited confidence")

    // 3. Flat series returns nil daysRemaining (Calibrating)
    let flatPoints = (0..<20).map { d in makeWearPt(dayTs(d, 3600), 10, .live, nil) }
    let flatForecast = WearForecast.estimate(points: flatPoints)
    assertTrue(flatForecast.daysRemaining == nil && flatForecast.status == .calibrating && flatForecast.confidence == .none, "Flat wear series must return nil daysRemaining and calibrating status")
    assertTrue(flatForecast.formattedEstimate == "Calibrating", "Flat series label must be 'Calibrating'")

    // 4. Reset series: insufficient post-reset segment returns nil
    var resetShort = (0..<10).map { d in makeWearPt(dayTs(d, 3600), UInt8(10 + d), .live, nil) }
    resetShort.append(makeWearPt(dayTs(10, 3600), 1, .live, nil))
    resetShort.append(makeWearPt(dayTs(11, 3600), 2, .live, nil))
    resetShort.append(makeWearPt(dayTs(12, 3600), 3, .live, nil))
    let resetShortForecast = WearForecast.estimate(points: resetShort)
    assertTrue(resetShortForecast.daysRemaining == nil && resetShortForecast.status == .calibrating && resetShortForecast.evidenceDays == 3, "Insufficient post-reset segment must return nil and restrict evidenceDays to 3, got \(resetShortForecast)")

    // 4b. Reset series: sufficient post-reset segment uses ONLY samples after the latest reset
    var resetLong = (0..<10).map { d in makeWearPt(dayTs(d, 3600), UInt8(20 + d), .live, nil) }
    resetLong.append(contentsOf: twentyDayPairs.map { makeWearPt(dayTs(10 + $0.0, 43_200), $0.1, .live, nil) })
    let resetLongForecast = WearForecast.estimate(points: resetLong)
    assertTrue(resetLongForecast.status == .estimated && resetLongForecast.evidenceDays == 9, "Sufficient post-reset segment must use only the 9 post-reset days, got \(resetLongForecast)")
    if let days = resetLongForecast.daysRemaining {
        assertTrue(abs(days - 880.0) < 1.0, "Post-reset segment slope must yield ~880 days, got \(days)")
    } else {
        assertTrue(false, "Sufficient post-reset segment must produce non-nil daysRemaining")
    }

    // 5. Depleted (100% and >100%)
    let depletedPt = [makeWearPt(dayTs(0, 3600), 100, .live, nil)]
    let depletedForecast = WearForecast.estimate(points: depletedPt)
    assertTrue(depletedForecast.status == .depleted && depletedForecast.daysRemaining == 0.0, "100% wear must return depleted with 0 days remaining")
    assertTrue(depletedForecast.formattedEstimate.localizedCaseInsensitiveContains("depleted"), "Depleted label must mention depleted, got \(depletedForecast.formattedEstimate)")
    let overWornForecast = WearForecast.estimate(points: [makeWearPt(dayTs(0, 3600), 105, .live, nil)])
    assertTrue(overWornForecast.status == .depleted && overWornForecast.daysRemaining == 0.0, ">100% wear must return depleted")

    // 6. < 7 distinct days returns nil / calibrating
    let sixDayPoints = (0..<6).map { d in makeWearPt(dayTs(d, 3600), UInt8(10 + d), .live, nil) }
    let sixDayForecast = WearForecast.estimate(points: sixDayPoints)
    assertTrue(sixDayForecast.daysRemaining == nil && sixDayForecast.status == .calibrating && sixDayForecast.evidenceDays == 6, "<7 distinct days must stay calibrating with nil daysRemaining")

    // 7. Ineligible points (cached, unavailable, nil freshness, probeFailed, nil wear) ignored;
    //    multiple valid points in same UTC day collapse to the last valid point per UTC day
    var mixedPoints = twentyDayPoints
    // Add an earlier lower reading and later ineligible readings on day 20 (valid day 20 last point is 12%)
    mixedPoints.append(makeWearPt(dayTs(20, 100), 11, .live, nil))       // earlier on day 20
    mixedPoints.append(makeWearPt(dayTs(20, 80_000), 99, .cached, nil))  // cached -> ignored
    mixedPoints.append(makeWearPt(dayTs(20, 80_100), 99, .unavailable, nil))
    mixedPoints.append(makeWearPt(dayTs(20, 80_200), 99, nil, nil))      // legacy nil freshness -> ignored
    mixedPoints.append(makeWearPt(dayTs(20, 80_300), 99, .live, true))   // probeFailed -> ignored
    mixedPoints.append(makeWearPt(dayTs(20, 80_400), nil, .live, nil))   // nil wear -> ignored
    let mixedForecast = WearForecast.estimate(points: mixedPoints)
    assertTrue(mixedForecast.status == .estimated && mixedForecast.evidenceDays == 9, "Ineligible points must be ignored and same-day readings collapsed")
    if let days = mixedForecast.daysRemaining {
        assertTrue(abs(days - 880.0) < 1.0, "Same-day collapse must keep last valid point (12%) yielding ~880 days, got \(days)")
    } else {
        assertTrue(false, "Mixed points must still estimate from valid points")
    }

    // 8. Rounded whole months / years formatting
    let mkEst: (Double) -> String = { days in
        WearForecast(status: .estimated, daysRemaining: days, evidenceDays: 10, percentagePointDelta: 2.0, dailyWearSlopePercent: 0.1, confidence: .limited).formattedEstimate
    }
    assertTrue(mkEst(10.0) == "< 1 Month", "10 days should format '< 1 Month', got \(mkEst(10.0))")
    assertTrue(mkEst(45.0) == "~1 Month", "45 days should format '~1 Month', got \(mkEst(45.0))")
    assertTrue(mkEst(200.0) == "~7 Months", "200 days should format '~7 Months', got \(mkEst(200.0))")
    assertTrue(mkEst(365.0) == "~1 Year", "365 days should format '~1 Year', got \(mkEst(365.0))")
    assertTrue(mkEst(880.0) == "~2 Years", "880 days should format '~2 Years', got \(mkEst(880.0))")
    assertTrue(mkEst(5000.0) == "> 10 Years", "5000 days should format '> 10 Years', got \(mkEst(5000.0))")

    // 9. Finite JSON sanitization & Build 19 snapshot decode compatibility
    let nonFinite = WearForecast(
        status: .estimated,
        daysRemaining: .nan,
        evidenceDays: 10,
        percentagePointDelta: .infinity,
        dailyWearSlopePercent: .infinity,
        confidence: .limited
    )
    assertTrue(nonFinite.daysRemaining == nil && nonFinite.dailyWearSlopePercent == nil && nonFinite.percentagePointDelta == 0.0, "Non-finite WearForecast doubles must sanitize safely")
    if let enc = try? JSONEncoder().encode(nonFinite),
       let jsonStr = String(data: enc, encoding: .utf8),
       let dec = try? JSONDecoder().decode(WearForecast.self, from: enc) {
        assertTrue(!jsonStr.contains("nan") && !jsonStr.contains("inf"), "Encoded WearForecast JSON must be strictly finite")
        assertTrue(dec.daysRemaining == nil && dec.dailyWearSlopePercent == nil, "Decoded WearForecast must preserve nil sanitized values")
    } else {
        assertTrue(false, "Sanitized WearForecast must JSON encode/decode cleanly")
    }

    let legacySnapJSON = """
    {"timestamp":1700000000,"productName":"LegacyNVMe","bsdName":"disk0","serialNumber":"LEG_WEAR","overallSeverity":"HEALTHY","healthScore":100,"smartValid":true,"smartSourceType":1}
    """.data(using: .utf8)!
    if let decodedSnap = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: legacySnapJSON) {
        assertTrue(decodedSnap.wearForecast == nil, "Build 19 snapshot JSON without wearForecast must decode nil")
        assertTrue(decodedSnap.effectiveWearForecast.status == .calibrating, "Legacy supported NVMe snapshot without wear history must default to calibrating")
    } else {
        assertTrue(false, "Legacy Build 19 snapshot must decode cleanly")
    }

    // 10. Unsupported wear status & DiagnosticExporter JSON/HTML escaping + no TBW-only lifetime
    let makeExportSnap: (Bool, UInt8, String, WearForecast?) -> DiskHealthSnapshot = {
        smartValid, smartSrc, productName, wf in
        DiskHealthSnapshot(
            timestamp: baseDay + 100,
            formattedTime: "2025-10-10 00:01:40",
            formattedShortTime: "00:01:40",
            overallSeverity: .healthy,
            healthScore: 100,
            issues: [],
            hardwareFound: true,
            vendorName: "Vendor&Co",
            productName: productName,
            productRevision: "1.0",
            bsdName: "disk55",
            serialNumber: "SN_WEAR_55",
            usbSerialNumber: "SN_WEAR_55",
            interconnectType: "PCI-Express",
            protocolType: "NVMe",
            isInternal: true,
            isRemovable: false,
            linkSpeedBps: 0,
            linkSpeedFormatted: "Internal",
            isMounted: true,
            mountPoint: "/Volumes/Wear55",
            filesystemType: "apfs",
            isReadOnly: false,
            totalBytes: 1_000_000_000_000,
            freeBytes: 500_000_000_000,
            usedBytes: 500_000_000_000,
            usedPercent: 50.0,
            subpathsStatus: [:],
            canaryOk: true,
            canaryLatencyMs: 1.0,
            canaryError: "",
            smartValid: smartValid,
            criticalWarning: 0,
            temperatureCelsius: 39,
            peakTemperatureCelsius: 40,
            availableSpare: 100,
            availableSpareThreshold: 10,
            percentageUsed: 12,
            lifeRemainingPercent: 88,
            totalTerabytesRead: 10.0,
            totalTerabytesWritten: 20.0,
            powerCycles: 5,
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
            avgReadLatencyMs: 0.5,
            avgWriteLatencyMs: 0.5,
            readThroughputMBps: 10.0,
            writeThroughputMBps: 10.0,
            lastVerifyResult: "Verified OK",
            lastVerifyOk: true,
            smartSourceType: smartSrc,
            smartFreshness: smartValid ? .live : .unavailable,
            rolling7dTerabytesWrittenPerDay: 0.25,
            rolling30dTerabytesWrittenPerDay: 1.0,
            wearForecast: wf
        )
    }

    // Calibrating snapshot with high TBW burn must NEVER emit a TBW-only lifetime in JSON or HTML
    let calSnap = makeExportSnap(true, 1, "SSD<script>alert('x')</script>", .calibrating)
    let calJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: calSnap, redact: false)
    if let calData = calJSON.data(using: .utf8),
       let calObj = try? JSONSerialization.jsonObject(with: calData) as? [String: Any],
       let smartObj = calObj["smart"] as? [String: Any],
       let wfObj = smartObj["wearForecast"] as? [String: Any] {
        assertTrue((smartObj["estimatedRemainingLife"] as? String) == "Calibrating", "JSON estimatedRemainingLife must be 'Calibrating', never TBW-only years")
        assertTrue((wfObj["status"] as? String) == "calibrating" && (wfObj["daysRemaining"] is NSNull), "JSON wearForecast must report calibrating and null daysRemaining")
    } else {
        assertTrue(false, "Calibrating JSON export must contain valid finite smart.wearForecast object")
    }
    let calHTML = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: calSnap, redact: false)
    assertTrue(calHTML.contains("Calibrating") && calHTML.contains("0.250 TB/day") && calHTML.contains("1.000 TB/day"), "HTML must show Calibrating plus separate 7d/30d TBW")
    assertTrue(!calHTML.contains("<script>alert('x')</script>") && calHTML.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"), "HTML export must escape XSS characters in device name")
    assertTrue(calHTML.contains("Vendor&amp;Co"), "HTML export must escape ampersands in vendor name")

    // Unsupported ATA SMART must report Unavailable
    let ataSnap = makeExportSnap(true, 2, "ATA_SSD", nil)
    assertTrue(ataSnap.effectiveWearForecast.status == .unavailable, "ATA SMART (source 2) must report unavailable wear forecast")
    let ataJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: ataSnap, redact: false)
    let ataHTML = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: ataSnap, redact: false)
    assertTrue(ataJSON.contains("\"Unavailable\"") && ataHTML.contains("Unavailable"), "ATA exports must report Unavailable wear forecast")

    // Source 0 and source 3 also unsupported
    assertTrue(makeExportSnap(true, 0, "UnknownSrc", nil).effectiveWearForecast.status == .unavailable, "smartSourceType 0 must report unavailable")
    assertTrue(makeExportSnap(true, 3, "VendorUSB", nil).effectiveWearForecast.status == .unavailable, "smartSourceType 3 must report unavailable")
    assertTrue(makeExportSnap(false, 1, "InvalidSmart", nil).effectiveWearForecast.status == .unavailable, "smartValid=false must report unavailable")

    // Estimated snapshot exports rounded years, evidence count, and limited confidence
    let estSnap = makeExportSnap(true, 1, "EstNVMe", forecast20)
    let estJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: estSnap, redact: false)
    if let estData = estJSON.data(using: .utf8),
       let estObj = try? JSONSerialization.jsonObject(with: estData) as? [String: Any],
       let smartObj = estObj["smart"] as? [String: Any],
       let wfObj = smartObj["wearForecast"] as? [String: Any],
       let jsonDays = wfObj["daysRemaining"] as? Double {
        assertTrue((smartObj["estimatedRemainingLife"] as? String) == "~2 Years", "JSON estimatedRemainingLife must be '~2 Years'")
        assertTrue(jsonDays.isFinite && abs(jsonDays - 880.0) < 1.0, "JSON daysRemaining must be finite ~880, got \(jsonDays)")
        assertTrue((wfObj["evidenceDays"] as? Int) == 9 && (wfObj["confidence"] as? String) == "limited", "JSON must export evidenceDays=9 and confidence=limited")
    } else {
        assertTrue(false, "Estimated JSON export must include finite smart.wearForecast fields")
    }
    let estHTML = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: estSnap, redact: false)
    assertTrue(estHTML.contains("~2 Years") && estHTML.contains("9 days") && estHTML.contains("Limited"), "HTML export must display rounded estimate, evidence count, and confidence")

    // 10b. Non-finite rolling TBW and p95 latency values must sanitize cleanly in JSON and HTML exports
    var nonFiniteExportSnap = estSnap
    nonFiniteExportSnap.rolling7dTerabytesWrittenPerDay = .nan
    nonFiniteExportSnap.rolling30dTerabytesWrittenPerDay = .infinity
    nonFiniteExportSnap.p95WriteLatencyMs = -.infinity
    let nfJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: nonFiniteExportSnap, redact: false)
    let nfJSONLower = nfJSON.lowercased()
    assertTrue(!nfJSONLower.contains("nan") && !nfJSONLower.contains("infinity"), "JSON export must not serialize nan/infinity for non-finite rolling/p95 metrics")
    if let nfData = nfJSON.data(using: .utf8),
       let nfObj = try? JSONSerialization.jsonObject(with: nfData) as? [String: Any],
       let rfObj = nfObj["rollingForecasts"] as? [String: Any] {
        assertTrue((rfObj["rolling7dTBPerDay"] as? Double) == 0.0, "Non-finite rolling7dTBPerDay must sanitize to 0.0")
        assertTrue((rfObj["rolling30dTBPerDay"] as? Double) == 0.0, "Non-finite rolling30dTBPerDay must sanitize to 0.0")
        assertTrue((rfObj["p95WriteLatencyMs"] as? Double) == 0.0, "Non-finite p95WriteLatencyMs must sanitize to 0.0")
    } else {
        assertTrue(false, "Non-finite rolling/p95 JSON export must remain valid JSON")
    }
    let nfHTML = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: nonFiniteExportSnap, redact: false)
    let nfHTMLLower = nfHTML.lowercased()
    assertTrue(nfHTML.contains("7-Day: 0.000 TB/day") && nfHTML.contains("30-Day: 0.000 TB/day") && nfHTML.contains("Write Latency: 0.00 ms"), "HTML export must sanitize non-finite rolling TBW and p95 latency to 0.000 / 0.00")
    assertTrue(!nfHTMLLower.contains("nan") && !nfHTMLLower.contains("infinity"), "HTML export must not contain NaN or Infinity strings")

    // 11. Live DiskHealthMonitor wiring populates snapshot.wearForecast cleanly
    do {
        let monitor = DiskHealthMonitor.shared
        let sharedStore = TelemetryHistoryStore.shared
        let cfgMgr = ConfigManager.shared
        let savedTargetMode = cfgMgr.currentConfig.targetMode
        let savedMonitorAll = cfgMgr.currentConfig.monitorAllDisks
        let savedTargets = cfgMgr.currentConfig.monitoredTargets
        let savedSelected = cfgMgr.currentConfig.selectedTargets
        let savedTargetVol = cfgMgr.currentConfig.targetVolumePath
        let savedTargetDev = cfgMgr.currentConfig.targetDeviceQuery
        defer {
            cfgMgr.updateConfig { cfg in
                cfg.targetMode = savedTargetMode
                cfg.monitorAllDisks = savedMonitorAll
                cfg.monitoredTargets = savedTargets
                cfg.selectedTargets = savedSelected
                cfg.targetVolumePath = savedTargetVol
                cfg.targetDeviceQuery = savedTargetDev
            }
            monitor.clearCurrentSnapshotForTesting()
            sharedStore.clearAll(persistToDisk: false)
        }

        let liveMount = "/Volumes/WearLive93"
        cfgMgr.updateConfig { cfg in
            cfg.targetMode = .selected
            cfg.monitorAllDisks = false
            cfg.monitoredTargets = [liveMount]
            cfg.selectedTargets = [liveMount]
            cfg.targetVolumePath = liveMount
            cfg.targetDeviceQuery = nil
        }

        let makeHw: (String, UInt8, UInt8) -> DiskHardwareMetrics = { serial, src, wear in
            var hw = DiskHardwareMetrics()
            hw.found = true
            hw.smartValid = true
            hw.smartSourceType = src
            hw.availableSpare = 100
            hw.availableSpareThreshold = 10
            hw.temperatureValid = true
            hw.temperatureCelsius = 40
            hw.percentageUsed = wear
            hw.statsValid = true
            hw.isInternal = true
            withUnsafeMutableBytes(of: &hw.bsdName) { buf in
                let bytes = Array("disk93".utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            withUnsafeMutableBytes(of: &hw.serialNumber) { buf in
                let bytes = Array(serial.utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            withUnsafeMutableBytes(of: &hw.productName) { buf in
                let bytes = Array("WearLiveSSD".utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
            }
            return hw
        }
        let fs = FilesystemMountMetrics(isMounted: true, mountPoint: liveMount, filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
        let mock = MockTelemetryProvider()
        mock.filesystemMetricsByMount[liveMount] = fs
        mock.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")

        monitor.clearCurrentSnapshotForTesting()
        sharedStore.clearAll(persistToDisk: false)
        let hwCal = makeHw("SN_WEAR_LIVE_CAL", 1, 10)
        mock.allDevices = [hwCal]; mock.hardwareMetricsByQuery[liveMount] = hwCal
        let snapCal = monitor.evaluateHealthAt(nowTs: baseDay + 1000, uptimeNs: 10_000_000_000, persistState: false, telemetryProvider: mock)
        assertTrue(snapCal.wearForecast?.status == .calibrating && snapCal.wearForecast?.evidenceDays == 1, "Live NVMe with 1 sample must populate wearForecast=.calibrating (1 day), got \(String(describing: snapCal.wearForecast))")

        let hwDep = makeHw("SN_WEAR_LIVE_DEP", 1, 100)
        mock.allDevices = [hwDep]; mock.hardwareMetricsByQuery[liveMount] = hwDep
        let snapDep = monitor.evaluateHealthAt(nowTs: baseDay + 2000, uptimeNs: 20_000_000_000, persistState: false, telemetryProvider: mock)
        assertTrue(snapDep.wearForecast?.status == .depleted && snapDep.wearForecast?.daysRemaining == 0.0, "Live NVMe at 100% wear must populate wearForecast=.depleted, got \(String(describing: snapDep.wearForecast))")

        let hwAta = makeHw("SN_WEAR_LIVE_ATA", 2, 10)
        mock.allDevices = [hwAta]; mock.hardwareMetricsByQuery[liveMount] = hwAta
        let snapAta = monitor.evaluateHealthAt(nowTs: baseDay + 3000, uptimeNs: 30_000_000_000, persistState: false, telemetryProvider: mock)
        assertTrue(snapAta.wearForecast?.status == .unavailable, "Live ATA drive must populate wearForecast=.unavailable, got \(String(describing: snapAta.wearForecast))")
    }

    // 12. wearHistoryPoints(for:upTo:) archive + in-memory merge, 90d cutoff, same-day overlap & live evaluateHealthAt wiring
    do {
        let nowUtcMidnight = floor(Date().timeIntervalSince1970 / 86_400.0) * 86_400.0
        // Next UTC day at 12:00 ensures anchorNow >= wall-clock during preloadArchivesAsync and +/-600s stays within the same UTC day
        let anchorNow = nowUtcMidnight + 86_400.0 + 43_200.0
        let spanTs: (Int, TimeInterval) -> TimeInterval = { dayIdx, offsetSec in
            anchorNow - (Double(20 - dayIdx) * 86_400.0) + offsetSec
        }
        let cutoff90 = anchorNow - (90.0 * 86_400.0)

        let makeSnapAt: (String, TimeInterval, UInt8) -> DiskHealthSnapshot = { serial, ts, wear in
            DiskHealthSnapshot(
                timestamp: ts,
                formattedTime: "2026-12-27 12:00:00",
                formattedShortTime: "12:00:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: "Test",
                productName: "WearMergeSSD",
                productRevision: "1.0",
                bsdName: "disk94",
                serialNumber: serial,
                usbSerialNumber: serial,
                interconnectType: "PCI-Express",
                protocolType: "NVMe",
                isInternal: true,
                isRemovable: false,
                linkSpeedBps: 0,
                linkSpeedFormatted: "Internal",
                isMounted: true,
                mountPoint: "/Volumes/WearLive94",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 500_000_000_000,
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
                percentageUsed: wear,
                lifeRemainingPercent: max(0, 100 - Int(wear)),
                totalTerabytesRead: 10.0,
                totalTerabytesWritten: 20.0,
                powerCycles: 5,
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
                avgReadLatencyMs: 0.5,
                avgWriteLatencyMs: 0.5,
                readThroughputMBps: 10.0,
                writeThroughputMBps: 10.0,
                lastVerifyResult: "Verified OK",
                lastVerifyOk: true,
                smartSourceType: 1,
                smartFreshness: .live
            )
        }

        // 12a. Isolated TelemetryHistoryStore with preloaded archive + overlapping in-memory points + 90d/future boundaries
        let tmpDir = NSTemporaryDirectory()
        let isoHistPath = (tmpDir as NSString).appendingPathComponent("dhm_wear_merge_\(UUID().uuidString)_history.json")
        let isoArchDir = "\(isoHistPath).archive"
        let mergeKey = "SN_WEAR_MERGE_94"
        defer {
            try? FileManager.default.removeItem(atPath: isoHistPath)
            try? FileManager.default.removeItem(atPath: isoArchDir)
            try? FileManager.default.removeItem(atPath: "\(isoHistPath).lock")
        }
        try? FileManager.default.createDirectory(atPath: isoArchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let archTooOld = makeWearPt(cutoff90 - 1.0, 5, .live, nil)      // excluded (< 90d cutoff)
        let archExactBoundary = makeWearPt(cutoff90, 9, .live, nil)     // included (== 90d cutoff)
        let archDay18Earlier = makeWearPt(spanTs(18, -600.0), 11, .live, nil) // earlier on day 18 (overridden by in-memory 12%)
        let archRows: [TelemetryHistoryPoint] = [
            archTooOld,
            archExactBoundary,
            makeWearPt(spanTs(0, 0), 10, .live, nil),
            makeWearPt(spanTs(1, 0), 10, .live, nil),
            makeWearPt(spanTs(2, 0), 10, .live, nil),
            makeWearPt(spanTs(5, 0), 11, .live, nil),
            makeWearPt(spanTs(10, 0), 11, .live, nil),
            makeWearPt(spanTs(15, 0), 11, .live, nil),
            archDay18Earlier
        ]
        let enc = JSONEncoder()
        let archContent = archRows
            .compactMap { try? enc.encode($0) }
            .compactMap { String(data: $0, encoding: .utf8) }
            .joined(separator: "\n") + "\n"
        _ = AtomicFileWriter.writeRestricted(data: Data(archContent.utf8), toPath: "\(isoArchDir)/\(mergeKey).jsonl", permissions: 0o600)

        let isoStore = TelemetryHistoryStore(customFilePath: isoHistPath)
        let preloadSem = DispatchSemaphore(value: 0)
        isoStore.preloadArchivesAsync(driveKeys: [mergeKey], completion: { preloadSem.signal() })
        assertTrue(preloadSem.wait(timeout: .now() + 5.0) == .success, "wearHistoryPoints preloadArchivesAsync must finish within 5s")

        // Seed in-memory points overlapping day 18 plus days 19 and 20
        isoStore.recordSnapshot(makeSnapAt(mergeKey, spanTs(18, 0), 12), force: true, persistToDisk: false)
        isoStore.recordSnapshot(makeSnapAt(mergeKey, spanTs(19, 0), 12), force: true, persistToDisk: false)
        isoStore.recordSnapshot(makeSnapAt(mergeKey, spanTs(20, 0), 12), force: true, persistToDisk: false)

        let mergedWearPts = isoStore.wearHistoryPoints(for: mergeKey, upTo: anchorNow)
        assertTrue(!mergedWearPts.contains(where: { $0.timestamp < cutoff90 }), "wearHistoryPoints must exclude points older than 90d cutoff")
        assertTrue(mergedWearPts.contains(where: { $0.timestamp == cutoff90 }), "wearHistoryPoints must include point exactly on 90d cutoff boundary")
        // Verify archive point strictly before earliestInMem (spanTs(18, -600)) and in-memory spanTs(18, 0) are both intact without duplicating spanTs(18, 0)
        let day18Pts = mergedWearPts.filter { TelemetryHistoryPoint.utcDayBucket(for: $0.timestamp) == TelemetryHistoryPoint.utcDayBucket(for: spanTs(18, 0)) }
        assertTrue(day18Pts.count == 2 && day18Pts.last?.percentageUsed == 12, "Same-day archive+in-memory overlap must preserve chronological order ending with in-memory 12%, got \(day18Pts.map { $0.percentageUsed })")
        // Verify future points newer than upTo are excluded (tested separately so recordSnapshot's 90d prune tracks anchorNow+3600)
        isoStore.recordSnapshot(makeSnapAt(mergeKey, anchorNow + 3600.0, 99), force: true, persistToDisk: false)
        let ptsExcludingFuture = isoStore.wearHistoryPoints(for: mergeKey, upTo: anchorNow)
        assertTrue(!ptsExcludingFuture.contains(where: { $0.timestamp > anchorNow }), "wearHistoryPoints must exclude points newer than upTo")
        // Filter out the synthetic 90d-boundary 9% point (which would create an artificial reset before day 0) when asserting the 20-day 10%->12% slope
        let spanOnlyForecast = WearForecast.estimate(points: mergedWearPts.filter { $0.timestamp >= spanTs(0, 0) })
        assertTrue(spanOnlyForecast.status == .estimated && spanOnlyForecast.evidenceDays == 9 && spanOnlyForecast.confidence == .limited, "Merged archive+in-memory wear series must produce 9-day limited estimate, got \(spanOnlyForecast)")
        if let days = spanOnlyForecast.daysRemaining {
            assertTrue(days.isFinite && abs(days - 880.0) < 1.0, "Merged archive+in-memory series must yield ~880 days, got \(days)")
        } else {
            assertTrue(false, "Merged archive+in-memory series must produce non-nil daysRemaining")
        }

        // 12b. Live evaluateHealthAt warms populated JSONL archive on disk and merges with in-memory same-day overlap
        let monitor = DiskHealthMonitor.shared
        let sharedStore = TelemetryHistoryStore.shared
        let cfgMgr = ConfigManager.shared
        let savedTargetMode = cfgMgr.currentConfig.targetMode
        let savedMonitorAll = cfgMgr.currentConfig.monitorAllDisks
        let savedTargets = cfgMgr.currentConfig.monitoredTargets
        let savedSelected = cfgMgr.currentConfig.selectedTargets
        let savedTargetVol = cfgMgr.currentConfig.targetVolumePath
        let savedTargetDev = cfgMgr.currentConfig.targetDeviceQuery
        let liveKey94 = "SN_WEAR_ARCHIVE_94"
        let liveArchDir = "\(cfgMgr.configDir)/history"
        let liveArchPath = "\(liveArchDir)/\(liveKey94).jsonl"
        defer {
            cfgMgr.updateConfig { cfg in
                cfg.targetMode = savedTargetMode
                cfg.monitorAllDisks = savedMonitorAll
                cfg.monitoredTargets = savedTargets
                cfg.selectedTargets = savedSelected
                cfg.targetVolumePath = savedTargetVol
                cfg.targetDeviceQuery = savedTargetDev
            }
            try? FileManager.default.removeItem(atPath: liveArchPath)
            try? FileManager.default.removeItem(atPath: "\(liveArchPath).lock")
            monitor.clearCurrentSnapshotForTesting()
            sharedStore.clearAll(persistToDisk: false)
        }

        try? FileManager.default.createDirectory(atPath: liveArchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let liveArchRows = [
            makeWearPt(cutoff90 - 86_400.0, 99, .live, nil), // excluded (> 90d)
            makeWearPt(spanTs(0, 0), 10, .live, nil),
            makeWearPt(spanTs(1, 0), 10, .live, nil),
            makeWearPt(spanTs(2, 0), 10, .live, nil),
            makeWearPt(spanTs(5, 0), 11, .live, nil),
            makeWearPt(spanTs(10, 0), 11, .live, nil),
            makeWearPt(spanTs(15, 0), 11, .live, nil),
            makeWearPt(spanTs(18, -600.0), 11, .live, nil)
        ]
        let liveArchContent = liveArchRows
            .compactMap { try? enc.encode($0) }
            .compactMap { String(data: $0, encoding: .utf8) }
            .joined(separator: "\n") + "\n"
        _ = AtomicFileWriter.writeRestricted(data: Data(liveArchContent.utf8), toPath: liveArchPath, permissions: 0o600)

        let liveMount94 = "/Volumes/WearLive94"
        cfgMgr.updateConfig { cfg in
            cfg.targetMode = .selected
            cfg.monitorAllDisks = false
            cfg.monitoredTargets = [liveMount94]
            cfg.selectedTargets = [liveMount94]
            cfg.targetVolumePath = liveMount94
            cfg.targetDeviceQuery = nil
        }

        monitor.clearCurrentSnapshotForTesting()
        sharedStore.clearAll(persistToDisk: false)
        // Record in-memory points overlapping day 18 (12%) and day 19 (12%); live evaluateHealthAt supplies day 20 (12%)
        sharedStore.recordSnapshot(makeSnapAt(liveKey94, spanTs(18, 0), 12), force: true, persistToDisk: false)
        sharedStore.recordSnapshot(makeSnapAt(liveKey94, spanTs(19, 0), 12), force: true, persistToDisk: false)

        var hw94 = DiskHardwareMetrics()
        hw94.found = true
        hw94.smartValid = true
        hw94.smartSourceType = 1
        hw94.availableSpare = 100
        hw94.availableSpareThreshold = 10
        hw94.temperatureValid = true
        hw94.temperatureCelsius = 40
        hw94.percentageUsed = 12
        hw94.statsValid = true
        hw94.isInternal = true
        withUnsafeMutableBytes(of: &hw94.bsdName) { buf in
            let bytes = Array("disk94".utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
        }
        withUnsafeMutableBytes(of: &hw94.serialNumber) { buf in
            let bytes = Array(liveKey94.utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
        }
        withUnsafeMutableBytes(of: &hw94.productName) { buf in
            let bytes = Array("WearMergeSSD".utf8); for i in 0..<min(bytes.count, buf.count - 1) { buf[i] = bytes[i] }
        }
        let fs94 = FilesystemMountMetrics(isMounted: true, mountPoint: liveMount94, filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
        let mock94 = MockTelemetryProvider()
        mock94.filesystemMetricsByMount[liveMount94] = fs94
        mock94.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
        mock94.allDevices = [hw94]
        mock94.hardwareMetricsByQuery[liveMount94] = hw94

        let snap94 = monitor.evaluateHealthAt(nowTs: anchorNow, uptimeNs: 40_000_000_000, persistState: false, telemetryProvider: mock94)
        assertTrue(snap94.wearForecast?.status == .estimated && snap94.wearForecast?.evidenceDays == 9 && snap94.wearForecast?.confidence == .limited, "evaluateHealthAt must merge disk archive with in-memory points into 9-day limited estimate, got \(String(describing: snap94.wearForecast))")
        if let days = snap94.wearForecast?.daysRemaining {
            assertTrue(days.isFinite && abs(days - 880.0) < 1.0, "evaluateHealthAt merged archive+in-memory wearForecast must yield ~880 days, got \(days)")
        } else {
            assertTrue(false, "evaluateHealthAt merged archive+in-memory wearForecast must return non-nil daysRemaining")
        }
    }

    print("  [OK] testWearCoverage verified")
}
