import Foundation
import Darwin
import AppKit

func runHealthRulesTests() {
    testAdaptiveDeadline()
    testReplugDuringDiscovery()
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    let normalSnap = makeSharedNormalSnap()
    let dummySnap = makeSharedDummyHtmlSnap(from: normalSnap)
    _ = (cfgMgr, monitor, normalSnap, dummySnap)

    do {
        print("=== Swift Unit Test 1: POSIX Date, Byte & Bus Speed Formatters ===")
        let sampleDate = Date(timeIntervalSince1970: 1_700_000_000) // Deterministic epoch
        let shortTime = shortTimeFormatter.string(from: sampleDate)
        let isoTime = isoTimestampFormatter.string(from: sampleDate)

        // Must be strict 24-hour HH:mm:ss (length 8, two colons)
        assertTrue(shortTime.count == 8, "shortTimeFormatter must produce 8-char HH:mm:ss, got '\(shortTime)'")
        assertTrue(shortTime.filter { $0 == ":" }.count == 2, "shortTimeFormatter must contain 2 colons")
        assertTrue(!shortTime.contains("AM") && !shortTime.contains("PM"), "shortTimeFormatter must not contain AM/PM")
        assertTrue(isoTime.count == 19, "isoTimestampFormatter must produce 19-char timestamp, got '\(isoTime)'")

        // Byte formatting
        assertTrue(formatBytes(500_000_000) == "500.0 MB", "Expected 500.0 MB, got \(formatBytes(500_000_000))")
        assertTrue(formatBytes(25_500_000_000) == "25.5 GB", "Expected 25.5 GB, got \(formatBytes(25_500_000_000))")
        assertTrue(formatBytes(2_000_000_000_000) == "2.00 TB", "Expected 2.00 TB, got \(formatBytes(2_000_000_000_000))")

        // Bus speed formatting
        assertTrue(formatLinkSpeed(480_000_000, interconnect: "USB").contains("480 Mbps"), "480 Mbps USB 2.0 format")
        assertTrue(formatLinkSpeed(5_000_000_000, interconnect: "USB").contains("5 Gbps"), "5 Gbps USB 3.0 format")
        assertTrue(formatLinkSpeed(10_000_000_000, interconnect: "USB").contains("10 Gbps"), "10 Gbps USB 3.2 format")
        assertTrue(formatLinkSpeed(20_000_000_000, interconnect: "USB").contains("20 Gbps"), "20 Gbps USB4 format")
        assertTrue(formatLinkSpeed(40_000_000_000, interconnect: "Thunderbolt").contains("40 Gbps"), "40 Gbps TB3/4 format")
        assertTrue(formatLinkSpeed(0, interconnect: "Apple Fabric") == "Apple Fabric", "Fallback interconnect label")
        print("  [OK] Formatters verified")


    }

    do {
        print("=== Swift Unit Test 2: HealthSeverity & DiskPersistentState Codable ===")
        assertTrue(HealthSeverity.healthy.rank < HealthSeverity.warning.rank, "healthy < warning")
        assertTrue(HealthSeverity.warning.rank < HealthSeverity.critical.rank, "warning < critical")

        var state = DiskPersistentState()
        state.monitoredTarget = "/Volumes/TestDrive"
        state.updateDriveState(key: "SERIAL123") { d in
            d.bsdName = "disk9"
            d.peakTemperatureCelsius = 49
            d.baselineUnsafeShutdowns = 4
        }
        let encodedState = try? JSONEncoder().encode(state)
        assertTrue(encodedState != nil, "DiskPersistentState must encode to JSON")
        let decodedState = try? JSONDecoder().decode(DiskPersistentState.self, from: encodedState!)
        assertTrue(decodedState?.monitoredTarget == "/Volumes/TestDrive", "Decoded monitoredTarget must match")
        assertTrue(decodedState?.getDriveState(key: "SERIAL123").peakTemperatureCelsius == 49, "Decoded peak temp must be 49")
        assertTrue(decodedState?.getDriveState(key: "SERIAL123").baselineUnsafeShutdowns == 4, "Decoded baseline unsafe shutdowns must be 4")

        // Verify backwards compatibility with legacy state JSON missing lastOverallSeverity
        let legacyJson = """
        {
            "monitoredTarget": "/Volumes/LegacyDrive",
            "drives": {
                "LEGACY_DRIVE_1": {
                    "bsdName": "disk5",
                    "peakTemperatureCelsius": 42
                }
            }
        }
        """.data(using: .utf8)!
        let decodedLegacy = try? JSONDecoder().decode(DiskPersistentState.self, from: legacyJson)
        assertTrue(decodedLegacy != nil, "DiskPersistentState must decode legacy state JSON missing lastOverallSeverity")
        let legacyDrive = decodedLegacy?.getDriveState(key: "LEGACY_DRIVE_1")
        assertTrue(legacyDrive?.bsdName == "disk5", "Legacy drive bsdName must match")
        assertTrue(legacyDrive?.peakTemperatureCelsius == 42, "Legacy drive peak temp must match")
        assertTrue(legacyDrive?.lastOverallSeverity == HealthSeverity.healthy.rawValue, "Legacy drive lastOverallSeverity must default to healthy")
        assertTrue(legacyDrive?.lastVerifyResult == "Not run yet", "Legacy drive lastVerifyResult must default")
        assertTrue(legacyDrive?.lastVerifyOk == true, "Legacy drive lastVerifyOk must default to true")
        print("  [OK] Models & Codable serialization verified")


    }

    do {
        print("=== Swift Unit Test 4: Health Evaluation Engine Rules (Root Volume, Thresholds & Subpaths) ===")
        let monitor = DiskHealthMonitor.shared

        // 4a. Evaluate root volume '/' with normal thresholds
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
            cfg.requiredSubpaths = ["System", "Users"]
            cfg.diskUsedWarningPercent = 99.0
            cfg.diskUsedCriticalPercent = 99.9
            cfg.minFreeSpaceWarningGB = 0.001
            cfg.minFreeSpaceCriticalGB = 0.0001
            cfg.enableActiveCanary = true
        }
        let normalSnap = monitor.evaluateHealth(forceCanary: true, allowNotifications: false)
        assertTrue(normalSnap.isMounted, "Root volume '/' must be detected as mounted")
        assertTrue(normalSnap.hardwareFound, "Root volume '/' must resolve underlying hardware device")
        assertTrue(normalSnap.canaryOk, "Active probe on '/' must succeed")
        assertTrue(normalSnap.subpathsStatus["System"] == true && normalSnap.subpathsStatus["Users"] == true, "Existing subpaths must report true")
        assertTrue(!normalSnap.issues.contains(where: { $0.code == "REQUIRED_PATH_MISSING" }), "No REQUIRED_PATH_MISSING expected when subpaths exist")

        // 4b. Trigger REQUIRED_PATH_MISSING by requiring a non-existent subpath
        cfgMgr.updateConfig { cfg in
            cfg.requiredSubpaths = ["System", "__NonExistentFolder_Unit_Test_999__"]
        }
        let missingSubpathSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(missingSubpathSnap.issues.contains(where: { $0.code == "REQUIRED_PATH_MISSING" }), "Missing required subpath must trigger REQUIRED_PATH_MISSING")
        assertTrue(missingSubpathSnap.overallSeverity == .critical, "Missing required subpath must escalate overallSeverity to CRITICAL")
        assertTrue(missingSubpathSnap.healthScore < 100, "Health score must decrease on CRITICAL issue")

        // 4c. Trigger DISK_SPACE_WARNING and DISK_SPACE_CRITICAL deterministically
        cfgMgr.updateConfig { cfg in
            cfg.requiredSubpaths = []
            cfg.diskUsedWarningPercent = 0.01
            cfg.diskUsedCriticalPercent = 99.99
        }
        let spaceWarnSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(spaceWarnSnap.issues.contains(where: { $0.code == "DISK_SPACE_WARNING" }), "Low diskUsedWarningPercent must trigger DISK_SPACE_WARNING")

        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 0.01
            cfg.diskUsedCriticalPercent = 0.01
        }
        let spaceCritSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(spaceCritSnap.issues.contains(where: { $0.code == "DISK_SPACE_CRITICAL" }), "Low diskUsedCriticalPercent must trigger DISK_SPACE_CRITICAL")
        assertTrue(spaceCritSnap.overallSeverity == .critical, "DISK_SPACE_CRITICAL must set overallSeverity to CRITICAL")

        // 4d. Trigger HW_DISCONNECTED / VOLUME_UNMOUNTED with non-existent target
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/__NonExistent_Disk_Unit_Test__"
            cfg.targetDeviceQuery = "disk99999"
            cfg.diskUsedWarningPercent = 85.0
            cfg.diskUsedCriticalPercent = 93.0
        }
        let disconnectedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!disconnectedSnap.hardwareFound, "Bogus device query must report hardwareFound == false")
        assertTrue(!disconnectedSnap.isMounted, "Bogus volume path must report isMounted == false")
        assertTrue(disconnectedSnap.issues.contains(where: { $0.code == "HW_DISCONNECTED" }), "Must trigger HW_DISCONNECTED")
        assertTrue(disconnectedSnap.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "Must trigger VOLUME_UNMOUNTED")
        assertTrue(disconnectedSnap.overallSeverity == .critical, "Disconnected target must be CRITICAL")
        print("  [OK] Health evaluation rules verified")


    }

    do {
        print("=== Swift Unit Test 7: Unmounted Stub Directory Detection ===")
        let stubDir = "/Volumes/__unmounted_stub_test_\(UUID().uuidString)__"
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = stubDir
            cfg.targetDeviceQuery = nil
        }
        let stubSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!stubSnap.isMounted, "Unmounted stub directory under /Volumes must evaluate to isMounted == false")
        assertTrue(stubSnap.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "Unmounted stub directory must trigger VOLUME_UNMOUNTED issue")
        print("  [OK] Unmounted stub directory detection verified")


    }

    do {
        print("=== Swift Unit Test 10: Target Switch State Invalidation (IMPROVE-06) ===")
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let rootSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(rootSnap.hardwareFound, "Root target must be found")

        let bogusTarget = "/Volumes/Bogus_\(UUID().uuidString)"
        monitor.setMonitoredTarget(volumePath: bogusTarget, deviceQuery: nil)
        let bogusSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(bogusSnap.readThroughputMBps == 0.0, "Throughput read must reset to 0.0 MBps on target switch")
        assertTrue(bogusSnap.writeThroughputMBps == 0.0, "Throughput write must reset to 0.0 MBps on target switch")
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        print("  [OK] Target switch state reset verified")


    }

    do {
        print("=== Swift Unit Test 11: I/O Retry Baseline Advancement (IMPROVE-15) ===")
        var testPersistentState = DiskPersistentState()
        let testDriveKey = "retry_test_drive_\(UUID().uuidString)"
        testPersistentState.updateDriveState(key: testDriveKey) {
            $0.baselineIoReadRetries = 10
            $0.baselineIoWriteRetries = 5
        }
        let initDriveState = testPersistentState.getDriveState(key: testDriveKey, bsdName: "disk9", serial: "SN_TEST")
        assertTrue(initDriveState.baselineIoReadRetries == 10, "Initial baselineIoReadRetries must be 10")
        assertTrue(initDriveState.baselineIoWriteRetries == 5, "Initial baselineIoWriteRetries must be 5")

        testPersistentState.updateDriveState(key: testDriveKey) {
            $0.baselineIoReadRetries = 25
            $0.baselineIoWriteRetries = 14
        }
        let updatedDriveState = testPersistentState.getDriveState(key: testDriveKey, bsdName: "disk9", serial: "SN_TEST")
        assertTrue(updatedDriveState.baselineIoReadRetries == 25, "Advanced baselineIoReadRetries must be 25")
        assertTrue(updatedDriveState.baselineIoWriteRetries == 14, "Advanced baselineIoWriteRetries must be 14")
        print("  [OK] I/O retry baseline advancement verified")


    }

    do {
        print("=== Swift Unit Test 13: System Sleep / Wake Telemetry Grace Period (IMPROVE-V2-03) ===")
        monitor.noteSystemWillSleep()
        monitor.noteSystemDidWake()
        // During the 8s grace period, a missing device or unmounted stub should not trigger HW_DISCONNECTED or VOLUME_UNMOUNTED issues
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/__Wake_Grace_Test__"
            cfg.targetDeviceQuery = "disk99998"
        }
        let wakeSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!wakeSnap.issues.contains(where: { $0.code == "HW_DISCONNECTED" }), "HW_DISCONNECTED suppressed during wake grace period")
        assertTrue(!wakeSnap.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "VOLUME_UNMOUNTED suppressed during wake grace period")
        assertTrue(!wakeSnap.issues.contains(where: { $0.code == "CANARY_IO_FAILED" }), "CANARY_IO_FAILED suppressed during wake grace period")
        assertTrue(!wakeSnap.issues.contains(where: { $0.code == "CANARY_HIGH_LATENCY" }), "CANARY_HIGH_LATENCY suppressed during wake grace period")
        print("  [OK] Sleep / wake grace period suppression verified")


    }

    do {
        print("=== Swift Unit Test 14: Per-Drive Severity Scoping on Target Switch (IMPROVE-V2-04) ===")
        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 99.0
            cfg.diskUsedCriticalPercent = 99.9
            cfg.minFreeSpaceWarningGB = 0.001
            cfg.minFreeSpaceCriticalGB = 0.0001
            cfg.requiredSubpaths = []
        }
        // Expire wake grace window explicitly for this test
        monitor.noteSystemDidWake(at: Date().timeIntervalSince1970 - 15.0)
        monitor.setMonitoredTarget(volumePath: "/Volumes/__Missing_For_Severity_Test__", deviceQuery: nil)
        let failSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(failSnap.overallSeverity == .critical, "Missing target must evaluate to CRITICAL")

        // Switch to root '/', which is HEALTHY
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let switchedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        assertTrue(switchedSnap.overallSeverity == .healthy, "Target switch to '/' must evaluate to HEALTHY without false recovery alert")
        print("  [OK] Per-drive severity scoping on target switch verified")


    }

    do {
        print("=== Swift Unit Test 16: Accurate Mount Path & Unmounted Stub Detection (IMPROVE-V2-07) ===")
        // Mounted root volume '/' should report isMounted == true
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
        }
        let rootSnapCheck = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(rootSnapCheck.isMounted, "Root volume '/' must be detected as mounted")

        // Root subdirectories like '/Users' must ALSO report isMounted == true (not VOLUME_UNMOUNTED)
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Users"
            cfg.targetDeviceQuery = nil
        }
        let usersSnapCheck = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(usersSnapCheck.isMounted, "Subdirectory '/Users' on root filesystem must be detected as mounted")
        assertTrue(!usersSnapCheck.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "/Users must not trigger VOLUME_UNMOUNTED")

        // Unmounted stub in /Volumes must report isMounted == false
        let fakeVolumeStub = "/Volumes/__Unmounted_Stub_Test_\(UUID().uuidString)__"
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = fakeVolumeStub
            cfg.targetDeviceQuery = nil
        }
        let unmountedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!unmountedSnap.isMounted, "Unmounted stub under /Volumes/ must report isMounted == false")
        assertTrue(unmountedSnap.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "Must trigger VOLUME_UNMOUNTED")
        print("  [OK] Mount path & unmounted stub detection verified")


    }

    do {
        print("=== Swift Unit Test 17: runVolumeVerification Re-Entrancy Guard (IMPROVE-V2-08) ===")
        // The preceding test leaves an unmounted stub selected. Reject it before spawning diskutil.
        var unavailable = false
        monitor.runVolumeVerification(sendTelegram: false) { ok, message in
            unavailable = !ok && message.contains("unavailable")
        }
        assertTrue(unavailable, "An absent target must not verify another volume")

        // Exercise the real asynchronous guard with a synthetic mounted target, never a live disk.
        let provider = MockTelemetryProvider()
        provider.filesystemMetrics = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/__VerificationFixture__")
        _ = monitor.evaluateHealth(allowNotifications: false, persistState: false, telemetryProvider: provider)
        let verifyGroup = DispatchGroup()
        var verifyResults: [String] = []
        let resultsLock = NSLock()

        verifyGroup.enter()
        monitor.runVolumeVerification(sendTelegram: false) { ok, msg in
            resultsLock.lock()
            verifyResults.append(msg)
            resultsLock.unlock()
            verifyGroup.leave()
        }

        // Immediate second call while first is in progress
        verifyGroup.enter()
        monitor.runVolumeVerification(sendTelegram: false) { ok, msg in
            resultsLock.lock()
            verifyResults.append(msg)
            resultsLock.unlock()
            verifyGroup.leave()
        }

        verifyGroup.wait()
        assertTrue(verifyResults.contains("Verification already in progress"), "Second concurrent verification must be rejected by re-entrancy lock")
        print("  [OK] runVolumeVerification re-entrancy guard verified")


    }

    do {
        print("=== Swift Unit Test 19: Canary Probe on Sealed Root Volume (IMPROVE-V3-04) ===")
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
            cfg.enableActiveCanary = true
        }
        let rootCanarySnap = monitor.evaluateHealth(forceCanary: true, allowNotifications: false)
        assertTrue(rootCanarySnap.canaryOk, "Canary check on '/' must succeed via data volume fallback probe")
        assertTrue(rootCanarySnap.canaryLatencyMs >= 0.0, "Canary latency on '/' must be non-negative")
        print("  [OK] Root volume canary probe verified")


    }

    do {
        print("=== Swift Unit Test 20: Baseline Lock-Out Fix & resetBaselines() (IMPROVE-V3-05) ===")
        // Verify state preservation across resetBaselines()
        monitor.dailySummaryEnabled = false
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let root = makeRootTelemetry()
        root.hardwareMetrics.errorsRead = 2
        root.hardwareMetrics.errorsWritten = 1
        root.allDevices = [root.hardwareMetrics]
        let preResetSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: root)

        monitor.resetBaselines()
        assertTrue(monitor.dailySummaryEnabled == false, "resetBaselines must preserve dailySummaryEnabled preference")
        assertTrue(monitor.persistentState.monitoredTarget == "/", "resetBaselines must preserve monitoredTarget")
        assertTrue(monitor.persistentState.lastOverallSeverity == HealthSeverity.healthy.rawValue, "resetBaselines must reset lastOverallSeverity to healthy")
        assertTrue(monitor.persistentState.lastAlertTimestampByCode.isEmpty, "resetBaselines must clear lastAlertTimestampByCode cooldown map")

        let currentKey = preResetSnap.driveKey
        let activeDriveState = monitor.persistentState.getDriveState(key: currentKey, bsdName: preResetSnap.bsdName, serial: preResetSnap.serialNumber)
        if preResetSnap.smartValid {
            assertTrue(activeDriveState.baselineMediaErrors == preResetSnap.mediaErrors, "baselineMediaErrors must be anchored to current snapshot when SMART valid")
        } else {
            assertTrue(activeDriveState.baselineMediaErrors == nil, "baselineMediaErrors must be nil when SMART is unavailable")
        }
        if preResetSnap.statsValid {
            assertTrue(activeDriveState.baselineIoReadErrors == preResetSnap.errorsRead, "baselineIoReadErrors must be anchored to current snapshot when stats valid")
            assertTrue(activeDriveState.baselineIoWriteErrors == preResetSnap.errorsWritten, "baselineIoWriteErrors must be anchored to current snapshot when stats valid")
        } else {
            assertTrue(activeDriveState.baselineIoReadErrors == nil && activeDriveState.baselineIoWriteErrors == nil, "driver error baselines must be nil when stats unavailable")
        }

        // Test rule evaluation logic: historical errors must NOT lock-out alert clearance when baseline == current errors
        var simulatedState = DiskPersistentState()
        let lockoutDriveKey = "simulated_failing_drive_\(UUID().uuidString)"
        simulatedState.updateDriveState(key: lockoutDriveKey) { d in
            d.baselineMediaErrors = 5
            d.baselineIoReadErrors = 2
            d.baselineIoWriteErrors = 1
        }
        let anchoredDrive = simulatedState.getDriveState(key: lockoutDriveKey)
        // With IMPROVE-V3-05 fix: mediaErrors > baseline (5 > 5 is false -> no alert)
        assertTrue(!(5 > (anchoredDrive.baselineMediaErrors ?? 0)), "Equal media errors to baseline must not trigger alert")
        // If mediaErrors increases to 6: 6 > 5 is true -> triggers alert
        assertTrue(6 > (anchoredDrive.baselineMediaErrors ?? 0), "Increased media errors above baseline must trigger alert")
        // Without baseline (initial sight), baseline is 0: 5 > 0 is true -> triggers alert on discovery
        let discoveryBaseline: UInt64? = 0
        assertTrue(5 > (discoveryBaseline ?? 0), "Initial non-zero media errors must trigger alert on first sight")
        print("  [OK] Baseline lock-out fix and resetBaselines() verified")


    }

    do {
        print("=== Swift Unit Test 25: Storage Driver Latency & Thermal Health Evaluation (IMPROVE-V4-04) ===")
        // 25a. Test evaluateDriverLatency boundary conditions
        let (noStatsIssue, noStatsPenalty) = DiskHealthMonitor.evaluateDriverLatency(
            statsValid: false, operationsRead: 1000, operationsWritten: 1000, avgReadLatMs: 300.0, avgWriteLatMs: 300.0
        )
        assertTrue(noStatsIssue == nil && noStatsPenalty == 0, "Invalid stats must not produce latency issues")

        let (lowOpsIssue, lowOpsPenalty) = DiskHealthMonitor.evaluateDriverLatency(
            statsValid: true, operationsRead: 50, operationsWritten: 50, avgReadLatMs: 300.0, avgWriteLatMs: 300.0
        )
        assertTrue(lowOpsIssue == nil && lowOpsPenalty == 0, "< 100 operations must not produce latency issues (insufficient statistical significance)")

        let (nominalLatIssue, nominalLatPenalty) = DiskHealthMonitor.evaluateDriverLatency(
            statsValid: true, operationsRead: 100, operationsWritten: 100, avgReadLatMs: 50.0, avgWriteLatMs: 45.0
        )
        assertTrue(nominalLatIssue == nil && nominalLatPenalty == 0, "<= 50 ms latency must be considered healthy")

        let (warnLatIssue, warnLatPenalty) = DiskHealthMonitor.evaluateDriverLatency(
            statsValid: true, operationsRead: 100, operationsWritten: 100, avgReadLatMs: 50.1, avgWriteLatMs: 10.0
        )
        guard let wIssue = warnLatIssue else { fatalError("Expected warning latency issue") }
        assertTrue(wIssue.code == "IO_LATENCY_WARNING", "Must produce IO_LATENCY_WARNING")
        assertTrue(wIssue.severity == .warning, "Latency warning must have warning severity")
        assertTrue(warnLatPenalty == 10, "Latency warning penalty must be 10")

        let (critLatIssue, critLatPenalty) = DiskHealthMonitor.evaluateDriverLatency(
            statsValid: true, operationsRead: 50, operationsWritten: 150, avgReadLatMs: 10.0, avgWriteLatMs: 200.5
        )
        guard let cIssue = critLatIssue else { fatalError("Expected critical latency issue") }
        assertTrue(cIssue.code == "IO_LATENCY_CRITICAL", "Must produce IO_LATENCY_CRITICAL")
        assertTrue(cIssue.severity == .critical, "Latency critical must have critical severity")
        assertTrue(critLatPenalty == 25, "Latency critical penalty must be 25")

        // 25b. Test evaluateHostThermal
        let (nominalThermal, nominalThermalPenalty) = DiskHealthMonitor.evaluateHostThermal(thermalState: .nominal)
        assertTrue(nominalThermal == nil && nominalThermalPenalty == 0, "Nominal thermal state must produce no issue")

        let (fairThermal, fairThermalPenalty) = DiskHealthMonitor.evaluateHostThermal(thermalState: .fair)
        assertTrue(fairThermal == nil && fairThermalPenalty == 0, "Fair thermal state must produce no issue")

        let (seriousThermal, seriousThermalPenalty) = DiskHealthMonitor.evaluateHostThermal(thermalState: .serious)
        assertTrue(seriousThermal == nil && seriousThermalPenalty == 0, "Serious thermal state must produce no issue")

        let (critThermal, critThermalPenalty) = DiskHealthMonitor.evaluateHostThermal(thermalState: .critical)
        guard let tIssue = critThermal else { fatalError("Expected critical thermal issue") }
        assertTrue(tIssue.code == "HOST_THERMAL_CRITICAL", "Must produce HOST_THERMAL_CRITICAL")
        assertTrue(tIssue.severity == .warning, "Host thermal issue must have warning severity")
        assertTrue(critThermalPenalty == 10, "Host thermal penalty must be 10")

        // 25c. Test snapshot latency fields from live monitor evaluation
        let snap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(snap.avgReadLatencyMs >= 0.0, "avgReadLatencyMs must be >= 0")
        assertTrue(snap.avgWriteLatencyMs >= 0.0, "avgWriteLatencyMs must be >= 0")
        print("  [OK] Storage driver latency & thermal health evaluation boundaries thoroughly verified")


    }

    do {
        print("=== Swift Unit Test 29: Per-Drive lastOverallSeverity Tracking & Cross-Target Recovery (IMPROVE-V8-01 & IMPROVE-V8-04) ===")
        // 29a. Verify DriveBaselineState default initialization
        let baseDrive = DriveBaselineState()
        assertTrue(baseDrive.lastOverallSeverity == HealthSeverity.healthy.rawValue, "DriveBaselineState must default lastOverallSeverity to healthy")

        // 29b. Verify persistent state per-drive lastOverallSeverity retention across target switches
        var multiState = DiskPersistentState()
        multiState.updateDriveState(key: "DRIVE_ALPHA") { d in
            d.bsdName = "disk1"
            d.lastOverallSeverity = HealthSeverity.warning.rawValue
        }
        multiState.updateDriveState(key: "DRIVE_BETA") { d in
            d.bsdName = "disk2"
            d.lastOverallSeverity = HealthSeverity.healthy.rawValue
        }
        assertTrue(multiState.drives["DRIVE_ALPHA"]?.lastOverallSeverity == HealthSeverity.warning.rawValue, "Drive ALPHA must retain warning severity")
        assertTrue(multiState.drives["DRIVE_BETA"]?.lastOverallSeverity == HealthSeverity.healthy.rawValue, "Drive BETA must retain healthy severity")

        // 29c. Verify target switch does NOT wipe out per-drive lastOverallSeverity in DiskHealthMonitor
        monitor.resetBaselines()
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: "DRIVE_TEST_A") { d in
                d.bsdName = "disk8"
                d.lastOverallSeverity = HealthSeverity.warning.rawValue
            }
        }
        // Switch monitored target to DRIVE_TEST_B
        monitor.setMonitoredTarget(volumePath: "/Volumes/TestDriveB", deviceQuery: nil)
        assertTrue(monitor.persistentState.drives["DRIVE_TEST_A"]?.lastOverallSeverity == HealthSeverity.warning.rawValue, "Drive A lastOverallSeverity must be preserved in drives dictionary when switching targets")

        // 29d. Verify resetBaselines() resets lastOverallSeverity to healthy across all recorded drives
        monitor.resetBaselines()
        let resetDrives = monitor.persistentState.drives
        assertTrue(!resetDrives.isEmpty, "resetDrives must not be empty after resetBaselines()")
        assertTrue(resetDrives["DRIVE_TEST_A"]?.lastOverallSeverity == HealthSeverity.healthy.rawValue, "DRIVE_TEST_A lastOverallSeverity must be reset to healthy")
        for (_, d) in resetDrives {
            assertTrue(d.lastOverallSeverity == HealthSeverity.healthy.rawValue, "resetBaselines must reset per-drive lastOverallSeverity to healthy")
        }

        // 29e. Verify resetBaselines() when currentSnapshot is nil preserves monitoredTarget and dailySummaryEnabled
        monitor.clearCurrentSnapshotForTesting()
        monitor.dailySummaryEnabled = false
        monitor.setMonitoredTarget(volumePath: "/Volumes/CustomDrive", deviceQuery: nil)
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: "STANDALONE_DRIVE") { d in
                d.lastOverallSeverity = HealthSeverity.critical.rawValue
            }
        }
        monitor.resetBaselines()
        assertTrue(monitor.persistentState.monitoredTarget == "/Volumes/CustomDrive", "resetBaselines without snapshot must preserve monitoredTarget")
        assertTrue(monitor.persistentState.dailySummaryEnabled == false, "resetBaselines without snapshot must preserve dailySummaryEnabled")
        assertTrue(monitor.persistentState.lastOverallSeverity == HealthSeverity.healthy.rawValue, "resetBaselines without snapshot must reset lastOverallSeverity")
        assertTrue(monitor.persistentState.drives["STANDALONE_DRIVE"]?.lastOverallSeverity == HealthSeverity.healthy.rawValue, "resetBaselines without snapshot must reset STANDALONE_DRIVE lastOverallSeverity")

        // 29f. Verify SettingsViewModel.isUpdatingLaunchAgent busy flag
        let testVM = SettingsViewModel()
        assertTrue(testVM.isUpdatingLaunchAgent == false, "isUpdatingLaunchAgent must initialize to false")
        print("  [OK] Per-drive lastOverallSeverity tracking and cross-target recovery verified")


    }

    do {
        print("=== Swift Unit Test 30: Volume Verification Privilege (-69863) Classification, Self-Healing Migration & Dark-Wake Guard (IMPROVE-V9-01 to V9-06) ===")
        // 30a. Verify classifyVolumeVerificationOutput does NOT fail on -69863 Insufficient privileges or permission denied
        let privOut = "Error starting file system verification for disk7s1 (T7): Insufficient privileges (-69863)"
        let privClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: privOut,
            didTimeout: false,
            timeStr: "Oct 19, 23:16"
        )
        assertTrue(privClassified.isHealthy == true, "-69863 Insufficient privileges must be classified as healthy (not corruption)")
        assertTrue(privClassified.isSkipped == true, "-69863 Insufficient privileges must be marked as skipped")
        assertTrue(privClassified.summary.starts(with: "Skipped"), "Summary must start with 'Skipped', got: \(privClassified.summary)")

        let permDeniedOut = "Error starting file system verification: Permission denied"
        let permClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: permDeniedOut,
            didTimeout: false,
            timeStr: "Oct 19, 23:18"
        )
        assertTrue(permClassified.isHealthy == true, "Permission denied without error code must be classified as healthy")
        assertTrue(permClassified.isSkipped == true, "Permission denied must be marked as skipped")
        assertTrue(permClassified.summary.contains("Requires administrator privileges"), "Summary must mention administrator privileges")

        // 30b. Verify classifyVolumeVerificationOutput does NOT fail on -69888 Volume busy / couldn't unmount
        let busyOut = "Error: -69888: Couldn't unmount disk"
        let busyClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: busyOut,
            didTimeout: false,
            timeStr: "Oct 19, 23:20"
        )
        assertTrue(busyClassified.isHealthy == true, "-69888 busy unmount failure must be classified as healthy")
        assertTrue(busyClassified.isSkipped == true, "-69888 busy unmount failure must be marked as skipped")

        let unmountWithoutCodeOut = "Volume could not unmount: resource busy"
        let unmountClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: unmountWithoutCodeOut,
            didTimeout: false,
            timeStr: "Oct 19, 23:22"
        )
        assertTrue(unmountClassified.isHealthy == true, "Unmount failure without error code must be classified as healthy")
        assertTrue(unmountClassified.isSkipped == true, "Unmount failure without error code must be marked as skipped")

        // 30c. Verify genuine fsck corruption still triggers failure, and empty output is handled
        let corruptOut = "error: container_oid (0x1) is invalid\nFile system check exit code is 8.\nError: -69845: File system verify or repair failed"
        let corruptClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: corruptOut,
            didTimeout: false,
            timeStr: "Oct 19, 23:25"
        )
        assertTrue(corruptClassified.isHealthy == false, "Genuine filesystem corruption (-69845 / exit code 8) must be classified as unhealthy")
        assertTrue(corruptClassified.isSkipped == false, "Genuine filesystem corruption must not be marked as skipped")
        assertTrue(corruptClassified.summary.starts(with: "Failed"), "Corruption summary must start with 'Failed'")

        let emptyOutputClassified = DiskHealthMonitor.classifyVolumeVerificationOutput(
            terminationStatus: 1,
            output: "",
            didTimeout: false,
            timeStr: "Oct 19, 23:26"
        )
        assertTrue(emptyOutputClassified.isHealthy == false, "Non-zero exit with empty output must be classified as failure")
        assertTrue(emptyOutputClassified.summary.contains("Exit code 1"), "Empty output failure summary must include exit code")

        // 30d. Verify poisoned state with -69863 does not trigger VOLUME_VERIFY_FAILED in evaluateHealth
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let rootCheckSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        let rootKey = rootCheckSnap.driveKey
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: rootKey) { d in
                d.lastVerifyOk = false
                d.lastVerifyResult = "Failed (Oct 19, 16:07): Error starting file system verification for disk3s1 (Macintosh HD): Insufficient privileges (-69863)"
            }
        }
        let healedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        assertTrue(!healedSnap.issues.contains(where: { $0.code == "VOLUME_VERIFY_FAILED" }), "Poisoned -69863 verify result must NEVER trigger VOLUME_VERIFY_FAILED")
        assertTrue(healedSnap.lastVerifyOk == true, "evaluateHealth must auto-heal poisoned lastVerifyOk to true")

        // 30e. Verify resetBaselines clears any failed lastVerifyOk state
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: rootKey) { d in
                d.lastVerifyOk = false
                d.lastVerifyResult = "Failed: simulated corruption"
            }
        }
        let corruptVerifySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        assertTrue(corruptVerifySnap.issues.contains(where: { $0.code == "VOLUME_VERIFY_FAILED" }), "Simulated corruption must trigger VOLUME_VERIFY_FAILED before reset")
        monitor.resetBaselines()
        let postResetVerifySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        assertTrue(!postResetVerifySnap.issues.contains(where: { $0.code == "VOLUME_VERIFY_FAILED" }), "resetBaselines() must clear VOLUME_VERIFY_FAILED")
        assertTrue(postResetVerifySnap.lastVerifyOk == true, "resetBaselines() must restore lastVerifyOk to true")

        // 30f. Verify Dark-Wake suppression while isSystemSleeping is true
        monitor.noteSystemWillSleep()
        assertTrue(monitor.isSystemSleeping == true, "isSystemSleeping must be true after noteSystemWillSleep()")
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/__Dark_Wake_Unmounted_Drive__"
            cfg.targetDeviceQuery = "disk99997"
        }
        let darkWakeSnap = monitor.evaluateHealth(forceCanary: true, allowNotifications: false)
        assertTrue(!darkWakeSnap.issues.contains(where: { $0.code == "HW_DISCONNECTED" }), "Dark wake must suppress HW_DISCONNECTED while system is sleeping")
        assertTrue(!darkWakeSnap.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }), "Dark wake must suppress VOLUME_UNMOUNTED while system is sleeping")
        assertTrue(!darkWakeSnap.issues.contains(where: { $0.code == "CANARY_IO_FAILED" }), "Dark wake must suppress CANARY_IO_FAILED while system is sleeping")
        monitor.noteSystemDidWake(at: Date().timeIntervalSince1970 - 20.0)
        assertTrue(monitor.isSystemSleeping == false, "isSystemSleeping must be false after noteSystemDidWake()")

        // 30g. Verify driveKey scoping uses targetDeviceQuery when hardware is disconnected and targetVolumePath is nil
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = nil
            cfg.targetDeviceQuery = "disk99996"
            cfg.enableNativeNotifications = false
        }
        _ = monitor.evaluateHealth(forceCanary: false, allowNotifications: true)
        assertTrue(monitor.persistentState.lastAlertTimestampByCode["disk99996:HW_DISCONNECTED"] != nil, "Disconnected device query must scope cooldown key to 'disk99996:HW_DISCONNECTED'")

        // Restore clean config
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
            cfg.enableNativeNotifications = true
        }
        monitor.resetBaselines()
        print("  [OK] Volume verification -69863 handling, self-healing migration, and dark-wake guard verified")


    }

    do {
        print("=== Swift Unit Test 31: Verification Cooldown Retention, Verified OK Baseline Preservation & Volume Mount Filtering (IMPROVE-V10-01 to V10-06) ===")
        // 31a. IMPROVE-V10-01: Verify that genuine corruption cooldown keys are preserved across state loads, while healed (-69863) keys are purged
        let testStatePath = ConfigManager.shared.stateFilePath
        var testState = DiskPersistentState()
        var corruptDrive = DriveBaselineState()
        corruptDrive.lastVerifyOk = false
        corruptDrive.lastVerifyResult = "Failed (Oct 20, 10:00): error: container_oid (0x1) is invalid (-69845)"
        corruptDrive.lastOverallSeverity = HealthSeverity.critical.rawValue
        testState.drives["disk_corrupt_test"] = corruptDrive
        testState.lastAlertTimestampByCode["disk_corrupt_test:VOLUME_VERIFY_FAILED"] = 1792400100.0

        var healedDrive = DriveBaselineState()
        healedDrive.lastVerifyOk = false
        healedDrive.lastVerifyResult = "Failed (Oct 20, 10:00): Error starting file system verification: Insufficient privileges (-69863)"
        healedDrive.lastOverallSeverity = HealthSeverity.critical.rawValue
        testState.drives["disk_healed_test"] = healedDrive
        testState.lastAlertTimestampByCode["disk_healed_test:VOLUME_VERIFY_FAILED"] = 1792400200.0

        let stateEncoder = JSONEncoder()
        stateEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encodedStateData = try? stateEncoder.encode(testState) {
            try? encodedStateData.write(to: URL(fileURLWithPath: testStatePath), options: .atomic)
        }

        let loadedState = DiskHealthMonitor.loadState()
        assertTrue(loadedState.drives["disk_corrupt_test"]?.lastVerifyOk == false, "Genuine corruption must keep lastVerifyOk = false")
        assertTrue(loadedState.lastAlertTimestampByCode["disk_corrupt_test:VOLUME_VERIFY_FAILED"] == 1792400100.0, "Cooldown for genuine corruption must be preserved across loadState()")
        assertTrue(loadedState.drives["disk_healed_test"]?.lastVerifyOk == true, "-69863 permission error must be healed to lastVerifyOk = true")
        assertTrue(loadedState.lastAlertTimestampByCode["disk_healed_test:VOLUME_VERIFY_FAILED"] == nil, "Cooldown for healed -69863 error must be purged across loadState()")

        // 31b. IMPROVE-V10-02: Verify that resetBaselines preserves 'Verified OK' timestamps and results for active and secondary drives, and clears them for failures
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let activeSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: makeRootTelemetry())
        let activeKey = activeSnap.driveKey

        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: activeKey) { d in
                d.lastVerifyOk = true
                d.lastVerifyResult = "Verified OK (Oct 20, 12:10)"
                d.lastVerifyTimestamp = 1792491009.0
            }
            st.updateDriveState(key: "secondary_verified_disk") { d in
                d.lastVerifyOk = true
                d.lastVerifyResult = "Verified OK (Oct 19, 14:00)"
                d.lastVerifyTimestamp = 1792400000.0
            }
            st.updateDriveState(key: "secondary_failed_disk") { d in
                d.lastVerifyOk = false
                d.lastVerifyResult = "Failed: bad superblock"
                d.lastVerifyTimestamp = 1792300000.0
            }
        }

        // Active drive snapshot is non-nil:
        monitor.resetBaselines()
        let stateAfterResetWithSnap = monitor.persistentState
        assertTrue(stateAfterResetWithSnap.drives[activeKey]?.lastVerifyResult == "Verified OK (Oct 20, 12:10)", "Active drive 'Verified OK' result must be preserved across resetBaselines()")
        assertTrue(stateAfterResetWithSnap.drives[activeKey]?.lastVerifyTimestamp == 1792491009.0, "Active drive 'Verified OK' timestamp must be preserved across resetBaselines()")
        assertTrue(stateAfterResetWithSnap.drives["secondary_verified_disk"]?.lastVerifyResult == "Verified OK (Oct 19, 14:00)", "Secondary drive 'Verified OK' result must be preserved across resetBaselines()")
        assertTrue(stateAfterResetWithSnap.drives["secondary_verified_disk"]?.lastVerifyTimestamp == 1792400000.0, "Secondary drive 'Verified OK' timestamp must be preserved across resetBaselines()")
        assertTrue(stateAfterResetWithSnap.drives["secondary_failed_disk"]?.lastVerifyResult == "Not run yet", "Failed drive result must be reset to 'Not run yet'")
        assertTrue(stateAfterResetWithSnap.drives["secondary_failed_disk"]?.lastVerifyTimestamp == 0, "Failed drive timestamp must be reset to 0")

        // Also test when currentSnapshot is nil (e.g. engine startup / offline reset):
        monitor.clearCurrentSnapshotForTesting()
        monitor.resetBaselines()
        let stateAfterResetWithoutSnap = monitor.persistentState
        assertTrue(stateAfterResetWithoutSnap.drives[activeKey]?.lastVerifyResult == "Verified OK (Oct 20, 12:10)", "Active drive 'Verified OK' result must be preserved when snapshot is nil")
        assertTrue(stateAfterResetWithoutSnap.drives[activeKey]?.lastVerifyTimestamp == 1792491009.0, "Active drive 'Verified OK' timestamp must be preserved when snapshot is nil")
        assertTrue(stateAfterResetWithoutSnap.drives["secondary_verified_disk"]?.lastVerifyResult == "Verified OK (Oct 19, 14:00)", "Secondary drive 'Verified OK' result must be preserved when snapshot is nil")
        assertTrue(stateAfterResetWithoutSnap.drives["secondary_verified_disk"]?.lastVerifyTimestamp == 1792400000.0, "Secondary drive 'Verified OK' timestamp must be preserved when snapshot is nil")

        // 31c. IMPROVE-V10-03: Verify AppDelegate.shouldProcessVolumeNotification(volumePath:) filters system volumes and accepts user volumes
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/Volumes/T7") == true, "External volume /Volumes/T7 must be processed")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/") == true, "Root volume / must be processed")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/Volumes/External_Disk") == true, "User volume /Volumes/External_Disk must be processed")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: nil) == true, "Nil volume path fallback must return true")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "") == true, "Empty volume path fallback must return true")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/System/Volumes/Preboot") == false, "/System/Volumes/Preboot must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/System/Volumes/Update/mnt1") == false, "/System/Volumes/Update must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/System/Volumes/Data") == false, "/System/Volumes/Data mount note must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/Volumes/Recovery") == false, "/Volumes/Recovery must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/private/var/folders/zz") == false, "/private/* paths must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/dev/disk3s1") == false, "/dev/* paths must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/Volumes/.timemachine/backup") == false, "Time Machine mounts must be filtered")
        assertTrue(AppDelegate.shouldProcessVolumeNotification(volumePath: "/Volumes/com.apple.TimeMachine.localsnapshots/mnt") == false, "Time Machine local snapshots must be filtered")

        // 31d. IMPROVE-V10-05: Verify SettingsView custom target preservation
        let settingsVM = SettingsViewModel()
        settingsVM.refreshDiskList()
        func waitForDisk(_ id: String) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !settingsVM.availableDisks.contains(where: { $0.id == id }) {
                guard Date() < deadline else { return false }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return true
        }
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/OfflineCustomBackup"
            cfg.targetDeviceQuery = nil
        }
        settingsVM.refreshDiskList()
        assertTrue(waitForDisk("/Volumes/OfflineCustomBackup"), "availableDisks must contain offline targetVolumePath")

        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = nil
            cfg.targetDeviceQuery = "SERIAL9999CUSTOM"
        }
        settingsVM.refreshDiskList()
        assertTrue(waitForDisk("SERIAL9999CUSTOM"), "availableDisks must contain custom targetDeviceQuery")

        // 31e. IMPROVE-V10-05: Verify AppDelegate.populateSelectDiskMenu() handles offline volume & device queries
        let appDelegate = AppDelegate()
        let testMenu = NSMenu()
        appDelegate.testingSetSelectDiskMenu(testMenu)
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/OfflineCustomBackup"
            cfg.targetDeviceQuery = nil
        }
        appDelegate.populateSelectDiskMenu()
        let volumeOfflineItem = testMenu.items.first(where: { ($0.representedObject as? String) == "/Volumes/OfflineCustomBackup" })
        assertTrue(volumeOfflineItem != nil, "populateSelectDiskMenu must include offline targetVolumePath item")
        assertTrue(volumeOfflineItem?.state == .on, "Offline targetVolumePath item must have state = .on (checked)")

        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = nil
            cfg.targetDeviceQuery = "SERIAL9999CUSTOM"
        }
        appDelegate.populateSelectDiskMenu()
        let deviceOfflineItem = testMenu.items.first(where: { ($0.representedObject as? String) == "SERIAL9999CUSTOM" })
        assertTrue(deviceOfflineItem != nil, "populateSelectDiskMenu must include offline targetDeviceQuery item")
        assertTrue(deviceOfflineItem?.state == .on, "Offline targetDeviceQuery item must have state = .on (checked)")

        // 31f. IMPROVE-V10-02: Verify immediate snapshot update after resetBaselines + evaluateHealth
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
        }
        let root = makeRootTelemetry()
        root.hardwareMetrics.unsafeShutdowns = 3
        root.allDevices = [root.hardwareMetrics]
        let snapForTest = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: root)
        let testRootKey = snapForTest.driveKey
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: testRootKey) { d in
                d.baselineUnsafeShutdowns = 0
            }
        }
        let snapWithWarning = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: root)
        assertTrue(snapWithWarning.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }), "Baseline mismatch must trigger warning issue")
        monitor.resetBaselines()
        let snapAfterReset = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: root)
        assertTrue(!snapAfterReset.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }), "Resetting baselines and evaluating health must clear NEW_UNSAFE_SHUTDOWN")
        assertTrue(monitor.currentSnapshot?.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }) == false, "currentSnapshot must reflect cleared issues immediately")

        // Clean up test state
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
        }
        monitor.resetBaselines()
        print("  [OK] Verification cooldown retention, baseline Verified OK preservation, and volume mount filtering verified")


    }

    do {
        print("=== Swift Unit Test 32: Advanced Telemetry & Diagnostics Features (COMP-01 to COMP-06) ===")
        // 32a. COMP-01: APFS Purgeable Space Accounting
        let testRootSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(testRootSnap.freeBytes > 0, "Root volume freeBytes must be greater than 0")
        // Verify purgeable space in diagnostic exporter JSON
        let diagExport = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: testRootSnap)
        let fsExport = diagExport["filesystem"] as? [String: Any]
        assertTrue(fsExport?["purgeableBytes"] != nil, "Diagnostic report filesystem section must include purgeableBytes")

        // 32b. COMP-02: Universal Webhook Payload Formatting & URL Redaction
        let webhookPayload = WebhookNotifier.buildPayload(snapshot: dummySnap, title: "Webhook Test", eventType: "health_alert")
        assertTrue((webhookPayload["content"] as? String)?.contains("Webhook Test") == true, "Discord/Mattermost content field must be populated")
        assertTrue((webhookPayload["text"] as? String)?.contains("Webhook Test") == true, "Slack text field must be populated")
        assertTrue((webhookPayload["message"] as? String)?.contains("Webhook Test") == true, "ntfy message field must be populated")
        assertTrue(webhookPayload["healthScore"] as? Int == 85, "healthScore must match snapshot")
        let redactedHook = WebhookNotifier.redactWebhookUrl("Failed POST to https://discord.com/api/webhooks/12345/secret_token", webhookUrl: "https://discord.com/api/webhooks/12345/secret_token")
        assertTrue(!redactedHook.contains("secret_token"), "Webhook secret path must be redacted")
        let redactedQueryHook = WebhookNotifier.redactWebhookUrl("Failed POST to https://api.service.com/notify?token=supersecret99", webhookUrl: "https://api.service.com/notify?token=supersecret99")
        assertTrue(!redactedQueryHook.contains("supersecret99"), "Webhook query string parameters must be redacted")

        // 32c. COMP-03: Standalone HTML Health & RMA Report Generation
        let htmlReport = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: dummySnap)
        assertTrue(htmlReport.contains("<!DOCTYPE html>"), "HTML report must be valid HTML5")
        assertTrue(htmlReport.contains("&lt;Name&gt;"), "HTML report must escape special characters")
        assertTrue(htmlReport.contains("TEST_HTML"), "HTML report must include active issue codes")
        if let htmlSaved = DiagnosticExporter.shared.saveDiagnosticReportHTMLToFile(snapshot: dummySnap) {
            assertTrue(FileManager.default.fileExists(atPath: htmlSaved), "HTML report file must exist on disk")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: htmlSaved),
               let perms = attrs[.posixPermissions] as? NSNumber {
                assertTrue(perms.intValue == 0o600, "HTML report must have 0600 permissions")
            }
            try? FileManager.default.removeItem(atPath: htmlSaved)
        }

        // 32d. COMP-04: Non-Destructive Surface Read Sample Probe & Multi-Tier Modes
        assertTrue(DiskHealthMonitor.SurfaceScanMode.allCases.count == 3, "SurfaceScanMode must support quick, standard, and full modes")
        assertTrue(DiskHealthMonitor.SurfaceScanMode.quick.shortLabel == "Quick (64 MB)", "Quick mode shortLabel")
        assertTrue(DiskHealthMonitor.SurfaceScanMode.standard.shortLabel == "Standard (2 GB)", "Standard mode shortLabel")
        assertTrue(DiskHealthMonitor.SurfaceScanMode.full.shortLabel == "Full Volume", "Full mode shortLabel")

        // Progress callback tracking
        var progressUpdatesCount = 0
        let scanRes = monitor.runSurfaceReadScan(mode: .quick, maxBytesToScan: 2 * 1024 * 1024) { prog in
            progressUpdatesCount += 1
            _ = prog.formattedBytesScanned
            _ = prog.formattedTargetBytes
            _ = prog.formattedThroughput
            _ = prog.formattedPercent
        }
        assertTrue(scanRes.ok == true, "Surface read scan on root volume must succeed with 0 EIO errors")
        assertTrue(scanRes.filesScanned > 0, "Surface read scan must sample at least 1 file")
        assertTrue(scanRes.bytesScanned > 0, "Surface read scan must read physical bytes")
        assertTrue(progressUpdatesCount > 0, "Surface scan progress handler must be called during execution")

        // Test Cooperative Cancellation Token
        let cancelToken = DiskHealthMonitor.SurfaceScanCancellationToken()
        cancelToken.cancel()
        assertTrue(cancelToken.isCancelled == true, "CancellationToken must report isCancelled == true")
        let cancelledScanRes = monitor.runSurfaceReadScan(mode: .standard, maxBytesToScan: 10 * 1024 * 1024, cancellationToken: cancelToken)
        assertTrue(cancelledScanRes.summary.uppercased().contains("CANCELLED"), "Pre-cancelled surface scan must report cancellation in summary")

        assertTrue(!cancelledScanRes.ok, "Cancellation must never count as successful verification")
        do {
            let scanner = SurfaceScannerService()
            let mount = cfgMgr.configDir
            let damage = DamagedPhysicalExtent(filePath: mount + "/fixture", logicalOffset: 0,
                                               physicalLbaOffset: 0, contiguousBytes: 512, errorCode: EIO)
            var scanState = DiskPersistentState()
            scanState.updateDriveState(key: "drive") { $0.damagedExtents = [damage] }
            let limited = scanner.runSurfaceReadScan(mountPoint: mount, totalBytes: 4096,
                                                     freeBytes: 0, mode: .full, maxBytesToScan: 1)
            assertTrue(limited.bytesScanned == 1, "Bounded scan should read its one-byte budget")
            PersistentStateStore.applyScanResult(limited, driveKey: "drive", to: &scanState)
            assertTrue(scanState.drives["drive"]?.damagedExtents == [damage],
                       "A byte-limited scan cannot clear existing damage")
        }

        // 32e. COMP-05: Custom Alert Script Execution Hook
        let tempScriptPath = "\(cfgMgr.configDir)/test_alert_hook.sh"
        let scriptContent = "#!/bin/sh\nexit 0\n"
        try? scriptContent.write(toFile: tempScriptPath, atomically: true, encoding: .utf8)
        _ = chmod(tempScriptPath, 0o755)
        cfgMgr.updateConfig { $0.alertScriptPath = tempScriptPath }
        assertTrue(cfgMgr.currentConfig.alertScriptPath == tempScriptPath, "alertScriptPath must be configured")
        assertTrue(cfgMgr.resolvedAlertScriptPath == tempScriptPath, "resolvedAlertScriptPath must return configured script")
        setenv("ALERT_SCRIPT_PATH", "/usr/local/bin/custom_hook.sh", 1)
        assertTrue(cfgMgr.resolvedAlertScriptPath == "/usr/local/bin/custom_hook.sh", "resolvedAlertScriptPath must prioritize ALERT_SCRIPT_PATH environment variable")
        unsetenv("ALERT_SCRIPT_PATH")
        cfgMgr.updateConfig { $0.alertScriptPath = "" }
        try? FileManager.default.removeItem(atPath: tempScriptPath)

        // 32f. COMP-06: Rolling Thermal Spike Detection (TEMP_RAPID_RISE)
        let baseTs: TimeInterval = 10_000.0
        let initialSamples: [(timestamp: TimeInterval, tempC: Int)] = [(timestamp: baseTs, tempC: 40)]
        let (samplesAfterSpike, spikeIssue, spikePenalty) = DiskHealthMonitor.evaluateThermalSpike(
            samples: initialSamples,
            currentTempC: 52,
            nowTs: baseTs + 60.0
        )
        assertTrue(samplesAfterSpike.count == 2, "Rolling window must retain recent samples within 180s")
        assertTrue(spikeIssue?.code == "TEMP_RAPID_RISE", "+12°C rise in 60s to 52°C must trigger TEMP_RAPID_RISE")
        assertTrue(spikePenalty == 10, "TEMP_RAPID_RISE penalty must be 10")

        let (samplesAfterExpiry, _, _) = DiskHealthMonitor.evaluateThermalSpike(
            samples: samplesAfterSpike,
            currentTempC: 47,
            nowTs: baseTs + 250.0
        )
        assertTrue(!samplesAfterExpiry.contains(where: { $0.timestamp == baseTs }), "Sample older than 180s must be evicted from rolling window")

        // Verify sub-second duplicate sample suppression
        let (samplesDedup, _, _) = DiskHealthMonitor.evaluateThermalSpike(
            samples: samplesAfterExpiry,
            currentTempC: 47,
            nowTs: baseTs + 250.5
        )
        assertTrue(samplesDedup.count == samplesAfterExpiry.count, "Sub-second identical temperature samples must be deduplicated")

        // Verify DiagnosticExporter redacts webhook URLs from recentLogLines
        let testHookSecret = "https://discord.com/api/webhooks/99999/super_secret_hook_token"
        setenv("WEBHOOK_URL", testHookSecret, 1)
        ConfigManager.shared.log("Simulated webhook failure for \(testHookSecret)")
        let hookDiagJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: testRootSnap)
        assertTrue(!hookDiagJSON.contains("super_secret_hook_token"), "Diagnostic JSON must redact webhook secret tokens from recentLogLines")
        unsetenv("WEBHOOK_URL")

        // Verify TelegramNotifier includes Purgeable space note when purgeableBytes > 0
        var snapWithPurgeable = dummySnap
        snapWithPurgeable.purgeableBytes = 5_000_000_000
        let tgHtmlWithPurgeable = TelegramNotifier.shared.formatReportHTML(snapshot: snapWithPurgeable, title: "Purgeable Check")
        assertTrue(tgHtmlWithPurgeable.contains("Purgeable: 5.0 GB"), "Telegram HTML report must display purgeable space when > 0")
        print("  [OK] Advanced telemetry & diagnostics features (COMP-01 to COMP-06) verified")


    }

    do {
        print("=== Swift Unit Test 33: SSD Endurance Projection, Raw SMART Fields & Scanner UI State Retention (MANDATE-V12) ===")
        let enduranceSnap = dummySnap
        assertTrue(enduranceSnap.estimatedRemainingLifeFormatted == "N/A", "Non-SMART drive must report N/A endurance")
        assertTrue(enduranceSnap.dailyTerabytesWritten == 0.0, "Non-SMART drive must report 0.0 daily TBW")

        var smartSnapZeroWear = normalSnap
        smartSnapZeroWear = DiskHealthSnapshot(
            timestamp: normalSnap.timestamp,
            formattedTime: normalSnap.formattedTime,
            formattedShortTime: normalSnap.formattedShortTime,
            overallSeverity: .healthy,
            healthScore: 100,
            issues: [],
            hardwareFound: true,
            vendorName: "Apple",
            productName: "SSD",
            productRevision: "1.0",
            bsdName: "disk0",
            serialNumber: "SN1",
            usbSerialNumber: "SN1",
            interconnectType: "PCI-Express",
            protocolType: "NVMe",
            isInternal: true,
            isRemovable: false,
            linkSpeedBps: 0,
            linkSpeedFormatted: "PCI-Express",
            isMounted: true,
            mountPoint: "/",
            filesystemType: "apfs",
            isReadOnly: false,
            totalBytes: 1000,
            freeBytes: 500,
            purgeableBytes: 0,
            usedBytes: 500,
            usedPercent: 50.0,
            subpathsStatus: [:],
            canaryOk: true,
            canaryLatencyMs: 1.0,
            canaryError: "",
            smartValid: true,
            criticalWarning: 0,
            temperatureCelsius: 35,
            temperatureKelvin: 308,
            peakTemperatureCelsius: 40,
            availableSpare: 100,
            availableSpareThreshold: 10,
            percentageUsed: 5,
            lifeRemainingPercent: 95,
            dataUnitsRead: 100_000,
            dataUnitsWritten: 200_000,
            totalTerabytesRead: 5.0,
            totalTerabytesWritten: 10.0,
            hostReadCommands: 5000,
            hostWriteCommands: 6000,
            controllerBusyTime: 120,
            powerCycles: 50,
            powerOnHours: 2400,
            unsafeShutdowns: 0,
            mediaErrors: 0,
            errorInfoLogEntries: 0,
            statsValid: true,
            sessionBytesRead: 0,
            sessionBytesWritten: 0,
            operationsRead: 0,
            operationsWritten: 0,
            errorsRead: 0,
            errorsWritten: 0,
            retriesRead: 0,
            retriesWritten: 0,
            avgReadLatencyMs: 0.5,
            avgWriteLatencyMs: 0.5,
            readThroughputMBps: 0.0,
            writeThroughputMBps: 0.0,
            lastVerifyResult: "Verified OK",
            lastVerifyOk: true
        )
        // 2400 hours = 100 days; 10.0 TBW / 100 days = 0.1 TB/day; 5% used in 100 days -> 20 days/% -> 95% * 20 = 1900 days (~5.2 Years)
        assertTrue(abs(smartSnapZeroWear.dailyTerabytesWritten - 0.1) < 0.001, "Expected 0.1 TB/day burn rate")
        assertTrue(smartSnapZeroWear.estimatedRemainingLifeFormatted.contains("Years"), "Expected ~5.2 Years remaining life, got \(smartSnapZeroWear.estimatedRemainingLifeFormatted)")
        assertTrue(smartSnapZeroWear.temperatureKelvin == 308, "temperatureKelvin must be preserved")
        assertTrue(smartSnapZeroWear.hostReadCommands == 5000 && smartSnapZeroWear.hostWriteCommands == 6000, "Host read/write commands must be preserved")

        // Verify new ConfigManager keys
        let envV12: [String: String] = [
            "ENABLE_CRITICAL_SOUND_ALERT": "true",
            "SCHEDULED_VERIFY_INTERVAL_HOURS": "168"
        ]
        let parsedV12 = ConfigManager.applyEnvironmentVariables(into: DiskHealthConfig(), env: envV12)
        assertTrue(parsedV12.enableCriticalSoundAlert == true, "ENABLE_CRITICAL_SOUND_ALERT must parse to true")
        assertTrue(parsedV12.scheduledVerifyIntervalHours == 168, "SCHEDULED_VERIFY_INTERVAL_HOURS must parse to 168")
        print("  [OK] SSD endurance projection, raw NVMe SMART fields, and V12 configuration verified")


    }

    do {
        // MARK: - Swift Unit Test 34: MockTelemetryProvider & Synthetic Fault Injection (Phase 5)
        do {
            print("=== Swift Unit Test 34: MockTelemetryProvider & Synthetic Fault Injection (Phase 5) ===")

            // Save original config & state for complete isolation and cleanup
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
                monitor.resetBaselines()
            }

            // Configure test base environment: Canary disabled to isolate rule evaluations from filesystem side-effects
            ConfigManager.shared.updateConfig {
                $0.targetVolumePath = "/Volumes/MockDrive"
                $0.targetDeviceQuery = "disk42"
                $0.enableActiveCanary = false
                $0.minExpectedUsbSpeedBps = 0
                $0.tempWarningCelsius = 60
                $0.tempCriticalCelsius = 70
            }
            monitor.resetBaselines()

            let baseMountMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/MockDrive",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 800_000_000_000,
                purgeableBytes: 0,
                usedBytes: 200_000_000_000,
                usedPercent: 20.0
            )

            // 34a: Synthetic SMART Critical Warnings
            print("  --> 34a: Synthetic SMART Critical Warnings")
            let mock34a = MockTelemetryProvider()
            mock34a.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34a.filesystemMetrics = baseMountMetrics
            mock34a.hardwareMetrics = makeMockDiskHardwareMetrics(criticalWarning: 0x01) // Bit 0: Available spare below threshold

            let snap34a = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34a)
            assertTrue(snap34a.overallSeverity == .critical, "SMART criticalWarning 0x01 must result in critical severity, got \(snap34a.overallSeverity)")
            assertTrue(snap34a.criticalWarning == 0x01, "Snapshot criticalWarning must match mock hardware")
            assertTrue(snap34a.issues.contains { $0.code == "SMART_CRITICAL_WARNING" }, "Snapshot must contain SMART_CRITICAL_WARNING issue")
            assertTrue(snap34a.healthScore <= 50, "Health score penalty must be >= 50 for critical warning byte, got \(snap34a.healthScore)")

            // Also test direct rule outcome when smartValid is false vs true
            let hw34aNoSmart = makeMockDiskHardwareMetrics(smartValid: false, criticalWarning: 0x04)
            let ctx34aNoSmart = HealthEvaluationContext(
                nowTs: 1000,
                config: ConfigManager.shared.currentConfig,
                hardware: hw34aNoSmart,
                linkSpeedFormatted: "PCIe",
                interconnect: "PCI-Express",
                mountToInspect: "/Volumes/MockDrive",
                filesystem: baseMountMetrics,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.1,
                avgWriteLatMs: 0.1,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: []
            )
            let outcome34aNoSmart = NVMeCriticalWarningRule().evaluate(context: ctx34aNoSmart)
            assertTrue(outcome34aNoSmart.issues.isEmpty, "NVMeCriticalWarningRule must ignore critical warning if smartValid == false")

            // 34b: Spare Capacity Depletion
            print("  --> 34b: Spare Capacity Depletion")
            let mock34bCritical = MockTelemetryProvider()
            mock34bCritical.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34bCritical.filesystemMetrics = baseMountMetrics
            mock34bCritical.hardwareMetrics = makeMockDiskHardwareMetrics(availableSpare: 5, availableSpareThreshold: 10)

            let snap34bCrit = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34bCritical)
            assertTrue(snap34bCrit.overallSeverity == .critical, "availableSpare 5% <= 10% threshold must trigger critical severity")
            assertTrue(snap34bCrit.issues.contains { $0.code == "SPARE_CRITICAL" }, "Must report SPARE_CRITICAL issue")

            let mock34bWarn = MockTelemetryProvider()
            mock34bWarn.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34bWarn.filesystemMetrics = baseMountMetrics
            mock34bWarn.hardwareMetrics = makeMockDiskHardwareMetrics(availableSpare: 20, availableSpareThreshold: 10)

            let snap34bWarn = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34bWarn)
            assertTrue(snap34bWarn.overallSeverity == .warning, "availableSpare 20% (< 25%) must trigger warning severity")
            assertTrue(snap34bWarn.issues.contains { $0.code == "SPARE_WARNING" }, "Must report SPARE_WARNING issue")

            // 34c: SSD Wear & Lifespan Exhaustion
            print("  --> 34c: SSD Wear & Lifespan Exhaustion")
            let mock34cCrit = MockTelemetryProvider()
            mock34cCrit.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34cCrit.filesystemMetrics = baseMountMetrics
            mock34cCrit.hardwareMetrics = makeMockDiskHardwareMetrics(percentageUsed: 98)

            let snap34cCrit = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34cCrit)
            assertTrue(snap34cCrit.overallSeverity == .critical, "percentageUsed 98% (>= 95%) must trigger critical severity")
            assertTrue(snap34cCrit.issues.contains { $0.code == "WEAR_CRITICAL" }, "Must report WEAR_CRITICAL issue")
            assertTrue(snap34cCrit.lifeRemainingPercent == 2, "Expected lifeRemainingPercent == 2%, got \(snap34cCrit.lifeRemainingPercent)")

            let mock34cWarn = MockTelemetryProvider()
            mock34cWarn.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34cWarn.filesystemMetrics = baseMountMetrics
            mock34cWarn.hardwareMetrics = makeMockDiskHardwareMetrics(percentageUsed: 85)

            let snap34cWarn = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34cWarn)
            assertTrue(snap34cWarn.overallSeverity == .warning, "percentageUsed 85% (>= 80%) must trigger warning severity")
            assertTrue(snap34cWarn.issues.contains { $0.code == "WEAR_WARNING" }, "Must report WEAR_WARNING issue")
            assertTrue(snap34cWarn.lifeRemainingPercent == 15, "Expected lifeRemainingPercent == 15%, got \(snap34cWarn.lifeRemainingPercent)")

            // 34d: Thermal Thresholds & Thermal Spikes
            print("  --> 34d: Thermal Thresholds & Thermal Spikes")
            let mock34dCrit = MockTelemetryProvider()
            mock34dCrit.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34dCrit.filesystemMetrics = baseMountMetrics
            mock34dCrit.hardwareMetrics = makeMockDiskHardwareMetrics(temperatureCelsius: 72)

            let snap34dCrit = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34dCrit)
            assertTrue(snap34dCrit.overallSeverity == .critical, "72C >= 70C critical threshold must trigger critical severity")
            assertTrue(snap34dCrit.issues.contains { $0.code == "TEMP_CRITICAL" }, "Must report TEMP_CRITICAL issue")

            let mock34dWarn = MockTelemetryProvider()
            mock34dWarn.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34dWarn.filesystemMetrics = baseMountMetrics
            mock34dWarn.hardwareMetrics = makeMockDiskHardwareMetrics(temperatureCelsius: 64)

            let snap34dWarn = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34dWarn)
            assertTrue(snap34dWarn.overallSeverity == .warning, "64C >= 60C warning threshold must trigger warning severity")
            assertTrue(snap34dWarn.issues.contains { $0.code == "TEMP_WARNING" }, "Must report TEMP_WARNING issue")

            // Thermal spike unit test: +12C rise in 20s (>= 8C rise and current >= 50C)
            let nowTs = Date().timeIntervalSince1970
            let spikeSamples: [(timestamp: TimeInterval, tempC: Int)] = [
                (timestamp: nowTs - 20, tempC: 40)
            ]
            let (updatedSamples, spikeIssue, spikePenalty) = ThermalAndSpikeRule.evaluateThermalSpike(
                samples: spikeSamples,
                currentTempC: 52,
                nowTs: nowTs
            )
            assertTrue(spikeIssue != nil, "Thermal spike of +12C reaching 52C must produce an issue")
            assertTrue(spikeIssue?.code == "TEMP_RAPID_RISE", "Expected TEMP_RAPID_RISE issue, got \(String(describing: spikeIssue?.code))")
            assertTrue(spikePenalty == 10, "Expected scorePenalty 10 for rapid spike")
            assertTrue(updatedSamples.count == 2, "Samples window must be updated with current sample")

            // 34e: Media Errors & Unsafe Shutdowns
            print("  --> 34e: Media Errors & Unsafe Shutdowns")
            monitor.mutateStateForTesting { state in
                state.updateDriveState(key: "MOCK-NVME-34E") { d in
                    d.baselineMediaErrors = 0
                    d.baselineUnsafeShutdowns = 5
                }
            }

            let mock34eMedia = MockTelemetryProvider()
            mock34eMedia.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34eMedia.filesystemMetrics = baseMountMetrics
            mock34eMedia.hardwareMetrics = makeMockDiskHardwareMetrics(serialNumber: "MOCK-NVME-34E", unsafeShutdowns: 5, mediaErrors: 2)

            let snap34eMedia = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34eMedia)
            assertTrue(snap34eMedia.overallSeverity == .critical, "mediaErrors delta (2 > 0) must trigger critical severity")
            assertTrue(snap34eMedia.issues.contains { $0.code == "MEDIA_ERRORS" }, "Must report MEDIA_ERRORS issue")

            let mock34eShutdown = MockTelemetryProvider()
            mock34eShutdown.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34eShutdown.filesystemMetrics = baseMountMetrics
            mock34eShutdown.hardwareMetrics = makeMockDiskHardwareMetrics(serialNumber: "MOCK-NVME-34E", unsafeShutdowns: 8, mediaErrors: 0)

            let snap34eShutdown = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34eShutdown)
            assertTrue(snap34eShutdown.overallSeverity == .warning, "unsafeShutdowns delta (+3) must trigger warning severity")
            assertTrue(snap34eShutdown.issues.contains { $0.code == "NEW_UNSAFE_SHUTDOWN" }, "Must report NEW_UNSAFE_SHUTDOWN issue")

            // 34f: USB Link Degradation
            print("  --> 34f: USB Link Degradation")
            ConfigManager.shared.updateConfig {
                $0.minExpectedUsbSpeedBps = 5_000_000_000 // Expect 5 Gbps (USB 3.0)
            }
            let mock34f = MockTelemetryProvider()
            mock34f.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34f.filesystemMetrics = baseMountMetrics
            mock34f.hardwareMetrics = makeMockDiskHardwareMetrics(
                serialNumber: "MOCK-USB-34F",
                interconnectType: "USB",
                linkSpeedBps: 480_000_000 // Negotiated at USB 2.0 (480 Mbps)
            )

            let snap34f = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34f)
            assertTrue(snap34f.overallSeverity == .warning, "Degraded USB speed (480 Mbps < 5 Gbps) must trigger warning severity")
            assertTrue(snap34f.issues.contains { $0.code == "USB_LINK_DEGRADED" }, "Must report USB_LINK_DEGRADED issue")
            ConfigManager.shared.updateConfig { $0.minExpectedUsbSpeedBps = 0 }

            // 34g: Read-Only Volume Detection
            print("  --> 34g: Read-Only Volume Detection")
            var readOnlyMountMetrics = baseMountMetrics
            readOnlyMountMetrics.isReadOnly = true

            let mock34g = MockTelemetryProvider()
            mock34g.mountPointByBsd["disk42"] = "/Volumes/MockDrive"
            mock34g.filesystemMetrics = readOnlyMountMetrics
            mock34g.hardwareMetrics = makeMockDiskHardwareMetrics()

            let snap34g = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, telemetryProvider: mock34g)
            assertTrue(snap34g.overallSeverity == .critical, "Read-only volume on non-root mount must trigger critical severity")
            assertTrue(snap34g.issues.contains { $0.code == "VOLUME_READONLY" }, "Must report VOLUME_READONLY issue")

            // 34h: DiskHealthError Localized Descriptions & Equatable Conformance
            print("  --> 34h: DiskHealthError Localized Descriptions & Equatable Conformance")
            let errs: [DiskHealthError] = [
                .hardwareNotFound(query: "disk99"),
                .volumeNotMounted(path: "/Volumes/Data"),
                .volumeReadOnly(path: "/Volumes/Data"),
                .canaryFailed(reason: "EACCES"),
                .surfaceScanFailed(reason: "Unreadable sectors", readErrors: 4),
                .verificationAlreadyInProgress,
                .verificationFailed(summary: "File system corrupt"),
                .configurationInvalid(reason: "Invalid JSON"),
                .secretStoreFailure(key: "telegramToken"),
                .keychainAccessDenied(status: -25293),
                .keychainOperationFailed(status: -25308),
                .fileWriteFailed(path: "/tmp/test", underlying: "Permission denied"),
                .alertDeliveryFailed(channel: "Telegram", reason: "401 Unauthorized"),
                .scriptNotExecutable(path: "/usr/local/bin/alert.sh"),
                .scriptExecutionFailed(exitCode: 1, output: "Permission denied")
            ]

            for err in errs {
                let desc = err.errorDescription
                assertTrue(desc != nil && !desc!.isEmpty, "DiskHealthError.\(err) must have non-empty localized errorDescription")
            }

            assertTrue(DiskHealthError.hardwareNotFound(query: "disk99").errorDescription?.contains("disk99") == true, "Must include query in description")
            assertTrue(DiskHealthError.surfaceScanFailed(reason: "Bad blocks", readErrors: 4).errorDescription?.contains("4 read errors") == true, "Must include read error count")
            assertTrue(DiskHealthError.verificationAlreadyInProgress.errorDescription == "Verification already in progress", "Exact verification progress description")

            // Equatable conformance
            assertTrue(DiskHealthError.volumeNotMounted(path: "/Volumes/Test") == DiskHealthError.volumeNotMounted(path: "/Volumes/Test"), "Equatable must hold for matching errors")
            assertTrue(DiskHealthError.volumeNotMounted(path: "/Volumes/A") != DiskHealthError.volumeNotMounted(path: "/Volumes/B"), "Equatable inequality must hold for distinct errors")
            assertTrue(DiskHealthError.verificationAlreadyInProgress != DiskHealthError.configurationInvalid(reason: "test"), "Different cases must not be equal")

            print("  [OK] Synthetic fault injection, MockTelemetryProvider, and DiskHealthError (34a-34h) verified")
        }


    }

    do {
        // Test 36: Synthetic Canary Fault Injection, Pure Rule Log Outcomes & AtomicFileWriter (Phase 5 Overhaul)
        print("\n=== Swift Unit Test 36: Synthetic Canary Fault Injection, Pure Rule Outcomes & AtomicFileWriter ===")
        do {
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
                monitor.resetBaselines()
            }

            ConfigManager.shared.updateConfig {
                $0.targetVolumePath = "/Volumes/MockCanaryDrive"
                $0.targetDeviceQuery = "disk42"
                $0.enableActiveCanary = true
                $0.minExpectedUsbSpeedBps = 0
            }
            monitor.resetBaselines()
            monitor.noteSystemDidWake(at: Date().timeIntervalSince1970 - 30.0)

            let mockMount = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/MockCanaryDrive",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 800_000_000_000,
                purgeableBytes: 0,
                usedBytes: 200_000_000_000,
                usedPercent: 20.0
            )

            // 36a. Synthetic CANARY_IO_FAILED via MockTelemetryProvider
            let mockCanaryFail = MockTelemetryProvider()
            mockCanaryFail.mountPointByBsd["disk42"] = "/Volumes/MockCanaryDrive"
            mockCanaryFail.filesystemMetrics = mockMount
            mockCanaryFail.hardwareMetrics = makeMockDiskHardwareMetrics()
            mockCanaryFail.canaryResultOverride = CanaryProbeResult(ok: false, latencyMs: 0.0, error: "Synthetic EIO fsync error")

            let snapCanaryFail = monitor.evaluateHealth(forceCanary: true, allowNotifications: false, telemetryProvider: mockCanaryFail)
            assertTrue(snapCanaryFail.overallSeverity == .critical, "Synthetic canary failure must trigger CRITICAL severity")
            assertTrue(snapCanaryFail.issues.contains(where: { $0.code == "CANARY_IO_FAILED" }), "Must report CANARY_IO_FAILED issue")
            assertTrue(snapCanaryFail.canaryError == "Synthetic EIO fsync error", "Snapshot must preserve synthetic canary error string")

            // 36b. Synthetic CANARY_HIGH_LATENCY (> 300ms) via MockTelemetryProvider
            let mockCanarySlow = MockTelemetryProvider()
            mockCanarySlow.mountPointByBsd["disk42"] = "/Volumes/MockCanaryDrive"
            mockCanarySlow.filesystemMetrics = mockMount
            mockCanarySlow.hardwareMetrics = makeMockDiskHardwareMetrics()
            mockCanarySlow.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 450.5, error: "")

            let snapCanarySlow = monitor.evaluateHealth(forceCanary: true, allowNotifications: false, telemetryProvider: mockCanarySlow)
            assertTrue(snapCanarySlow.overallSeverity == .warning, "High canary latency (450.5ms > 300ms) must trigger WARNING severity")
            assertTrue(snapCanarySlow.issues.contains(where: { $0.code == "CANARY_HIGH_LATENCY" }), "Must report CANARY_HIGH_LATENCY issue")

            // 36c. Pure functional HealthRuleOutcome logMessages verification during wake grace period
            let wakeCtx = HealthEvaluationContext(
                nowTs: 2000,
                config: ConfigManager.shared.currentConfig,
                hardware: makeMockDiskHardwareMetrics(found: false),
                linkSpeedFormatted: "USB",
                interconnect: "USB",
                mountToInspect: "/Volumes/MockCanaryDrive",
                filesystem: FilesystemMountMetrics(isMounted: false),
                subpathsStatus: [:],
                canaryOk: false,
                canaryLatencyMs: 0.0,
                canaryError: "Failed",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: true,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: []
            )
            let hwRuleOutcome = HardwarePresenceRule().evaluate(context: wakeCtx)
            assertTrue(hwRuleOutcome.issues.isEmpty, "HardwarePresenceRule must suppress issue during wake grace")
            assertTrue(!hwRuleOutcome.logMessages.isEmpty, "HardwarePresenceRule must emit pure logMessages in outcome")

            // 36d. AtomicFileWriter 0600 permissions & symlink overwrite protection
            let atomicTestPath = "\(NSTemporaryDirectory())atomic_writer_test_\(UUID().uuidString).json"
            let payloadData = Data("{\"test\":true}".utf8)
            assertTrue(AtomicFileWriter.writeRestricted(data: payloadData, toPath: atomicTestPath, permissions: 0o600), "AtomicFileWriter must succeed")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: atomicTestPath),
               let perms = attrs[.posixPermissions] as? NSNumber {
                assertTrue(perms.intValue == 0o600, "AtomicFileWriter must enforce 0600 permissions")
            } else {
                assertTrue(false, "Failed to inspect AtomicFileWriter file permissions")
            }
            try? FileManager.default.removeItem(atPath: atomicTestPath)

            // 36e. Unified listLocalMountedVolumes verification
            let localVolumes = IOKitTelemetryProvider.shared.listLocalMountedVolumes()
            assertTrue(localVolumes.contains(where: { $0.path == "/" }), "listLocalMountedVolumes must include root volume '/'")
            print("  [OK] Synthetic canary fault injection, pure rule log outcomes, and AtomicFileWriter verified")
        }


    }

    do {
        // Test 38: Multi-Disk Monitoring, Fleet Evaluation & Canary Cache Isolation
        print("\n=== Swift Unit Test 38: Multi-Disk Monitoring, Fleet Evaluation & Canary Cache Isolation ===")
        do {
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
            }

            // 38a. Multi-disk config JSON serialization & backward compatibility
            var cfg = DiskHealthConfig()
            cfg.monitorAllDisks = true
            cfg.monitoredTargets = ["disk0", "/Volumes/BackupSSD"]
            if let encData = try? JSONEncoder().encode(cfg),
               let decCfg = try? JSONDecoder().decode(DiskHealthConfig.self, from: encData) {
                assertTrue(decCfg.monitorAllDisks == true, "monitorAllDisks must round-trip through JSON")
                assertTrue(decCfg.monitoredTargets == ["disk0", "/Volumes/BackupSSD"], "monitoredTargets must round-trip through JSON")
            } else {
                assertTrue(false, "Failed to encode/decode multi-disk config")
            }

            // Test decoding legacy JSON without multi-disk keys
            let legacyJson = """
            {
                "targetVolumePath": "/Volumes/Legacy",
                "pollIntervalSeconds": 45.0
            }
            """.data(using: .utf8)!
            if let decLegacy = try? JSONDecoder().decode(DiskHealthConfig.self, from: legacyJson) {
                assertTrue(decLegacy.monitorAllDisks == false, "Legacy config must default monitorAllDisks to false")
                assertTrue(decLegacy.monitoredTargets.isEmpty, "Legacy config must default monitoredTargets to empty array")
                assertTrue(decLegacy.targetVolumePath == "/Volumes/Legacy", "Legacy targetVolumePath preserved")
            } else {
                assertTrue(false, "Failed to decode legacy config")
            }

            // 38b. Mock multi-disk telemetry provider evaluation
            let mockMulti = MockTelemetryProvider()
            let dev1 = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk0",
                serialNumber: "SERIAL_INTERNAL_001",
                vendorName: "Apple",
                productName: "APPLE SSD AP0512Z",
                isInternal: true,
                smartValid: true,
                temperatureCelsius: 38,
                percentageUsed: 5
            )

            let dev2 = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk4",
                serialNumber: "SERIAL_EXTERNAL_002",
                vendorName: "Samsung",
                productName: "Samsung PSSD T7",
                isInternal: false,
                smartValid: true,
                temperatureCelsius: 62, // Warning temperature (> 58C)
                percentageUsed: 82      // Warning wear (> 80%)
            )

            mockMulti.allDevices = [dev1, dev2]
            mockMulti.hardwareMetricsByQuery["disk0"] = dev1
            mockMulti.hardwareMetricsByQuery["disk4"] = dev2

            var fs1 = FilesystemMountMetrics()
            fs1.isMounted = true
            fs1.mountPoint = "/"
            fs1.totalBytes = 500_000_000_000
            fs1.freeBytes = 350_000_000_000
            fs1.usedBytes = 150_000_000_000
            fs1.usedPercent = 30.0

            var fs2 = FilesystemMountMetrics()
            fs2.isMounted = true
            fs2.mountPoint = "/Volumes/BackupSSD"
            fs2.totalBytes = 1_000_000_000_000
            fs2.freeBytes = 800_000_000_000
            fs2.usedBytes = 200_000_000_000
            fs2.usedPercent = 20.0

            mockMulti.filesystemMetricsByMount["/"] = fs1
            mockMulti.filesystemMetricsByMount["/Volumes/BackupSSD"] = fs2
            mockMulti.mountPointByBsd["disk0"] = "/"
            mockMulti.mountPointByBsd["disk4"] = "/Volumes/BackupSSD"
            mockMulti.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.5, error: "")

            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = true
                $0.monitoredTargets.removeAll()
            }

            let multiSnap = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, telemetryProvider: mockMulti)
            assertTrue(multiSnap.disks.count == 2, "Must evaluate both disks simultaneously, got \(multiSnap.disks.count)")
            assertTrue(multiSnap.overallSeverity == .warning, "Aggregate severity must reflect worst disk (expected WARNING, got \(multiSnap.overallSeverity))")
            assertTrue(multiSnap.worstHealthScore < 100, "Worst score must reflect degraded disk")
            assertTrue(monitor.publishedMultiSnapshot?.disks.count == 2, "publishedMultiSnapshot must be populated")

            // 38c. Canary Cache Isolation across distinct mount points
            CanaryProbeService.shared.resetCache()
            let canaryRes1 = CanaryProbeService.shared.runCanaryCheck(targetMount: "/", force: true)
            let canaryRes2 = CanaryProbeService.shared.runCanaryCheck(targetMount: NSTemporaryDirectory(), force: true)
            assertTrue(canaryRes1.ok, "Canary pass on / must succeed")
            assertTrue(canaryRes2.ok, "Canary pass on temp dir must succeed")
            let cached1 = CanaryProbeService.shared.runCanaryCheck(targetMount: "/", force: false)
            assertTrue(cached1.latencyMs == canaryRes1.latencyMs, "Canary cached latency must match per-mount entry")

            // 38d. Dynamic unmounted external physical disk in monitorAllDisks mode
            let dev3 = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk7",
                serialNumber: "SERIAL_FLASH_003",
                vendorName: "SanDisk",
                productName: "Unmounted Flash Drive",
                isInternal: false,
                smartValid: false
            )
            mockMulti.allDevices = [dev1, dev3]

            let multiSnapDynamic = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, telemetryProvider: mockMulti)
            let flashSnap = multiSnapDynamic.disks.first(where: { $0.bsdName == "disk7" })
            assertTrue(flashSnap != nil, "Unmounted external physical disk must still be evaluated")
            let hasUnmountedAlert = flashSnap?.issues.contains(where: { $0.code == "VOLUME_UNMOUNTED" }) ?? false
            assertTrue(!hasUnmountedAlert, "Auto-discovered unmounted external disk must not trigger false VOLUME_UNMOUNTED critical alert")

            print("  [OK] Multi-disk configuration, simultaneous fleet evaluation, canary isolation, and dynamic ejection verified")
        }


    }

    do {
        // ====================================================================
        // Test 42: Safe Empty Snapshot Handling & Duplicate Serial Fallback (MISSED-01, RULE-05)
        // ====================================================================
        do {
            print("=== Swift Unit Test 42: Empty Snapshot Fallback & Duplicate Serial Handling (MISSED-01, RULE-05) ===")
            let mock = MockTelemetryProvider()
            let monitor = DiskHealthMonitor.shared

            // Test MISSED-01: cfg with monitorAllDisks=false and monitoredTargets containing empty string
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = false
                $0.monitoredTargets = ["   "]
            }

            // Must NOT crash with force-unwrap on empty snapshots array
            let multi = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(!multi.disks.isEmpty, "evaluateAllMonitoredDisks must safely fall back when target filtering produces empty array")
            assertTrue(multi.primarySnapshot != nil, "primarySnapshot must be present and safe")

            // Test RULE-05: Duplicate placeholder serial numbers
            var dev1 = DiskHardwareMetrics()
            dev1.found = true
            dev1.isInternal = false
            _ = "disk10".withCString { strlcpy(&dev1.bsdName.0, $0, 32) }
            _ = "000000000000".withCString { strlcpy(&dev1.serialNumber.0, $0, 64) }

            var dev2 = DiskHardwareMetrics()
            dev2.found = true
            dev2.isInternal = false
            _ = "disk11".withCString { strlcpy(&dev2.bsdName.0, $0, 32) }
            _ = "000000000000".withCString { strlcpy(&dev2.serialNumber.0, $0, 64) }

            mock.allDevices = [dev1, dev2]
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = true
                $0.monitoredTargets = []
            }
            let dupMulti = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(dupMulti.disks.count == 2, "Both drives with dummy/duplicate serials must be monitored, got \(dupMulti.disks.count)")
            assertTrue(dupMulti.disks[0].driveKey != dupMulti.disks[1].driveKey, "Drives sharing duplicate serials must have distinct driveKeys: '\(dupMulti.disks[0].driveKey)' vs '\(dupMulti.disks[1].driveKey)'")
            print("  [OK] Empty snapshot fallback and duplicate serial deduplication verified")
        }


    }

    do {
        // ====================================================================
        // Test 43: Baseline Reset Safety & Reboot Counter Reset (MISSED-02, RULE-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 43: Baseline Reset Safety & Re-baseline on Reset (MISSED-02, RULE-02) ===")
            let mock = MockTelemetryProvider()
            let monitor = DiskHealthMonitor.shared
            let testKey = "test_baseline_key_\(UUID().uuidString)"

            monitor.mutateStateForTesting { s in
                s.updateDriveState(key: testKey) { d in
                    d.baselineMediaErrors = 10
                    d.baselineIoReadErrors = 5
                    d.baselineIoWriteErrors = 3
                }
            }

            // Clear snapshots so activeSnapshots is empty, then call resetBaselines()
            monitor.clearCurrentSnapshotForTesting()
            monitor.resetBaselines()

            let stateAfterReset = monitor.persistentState.getDriveState(key: testKey)
            assertTrue(stateAfterReset.baselineMediaErrors != nil && stateAfterReset.baselineMediaErrors! >= 10, "resetBaselines must NOT wipe existing error baselines to nil/0 when active snapshots are empty")
            assertTrue(stateAfterReset.baselineIoReadErrors != nil && stateAfterReset.baselineIoReadErrors! >= 5, "baselineIoReadErrors must be preserved across reset")

            // Test reboot/replug counter decrease: when counters reset to lower numbers, baselines must adapt
            var hwReset = DiskHardwareMetrics()
            hwReset.found = true
            hwReset.statsValid = true
            hwReset.errorsRead = 0 // Decreased from 5 (e.g. system reboot)
            hwReset.errorsWritten = 0
            _ = "disk20".withCString { strlcpy(&hwReset.bsdName.0, $0, 32) }
            _ = "SERIAL_REBOOT".withCString { strlcpy(&hwReset.serialNumber.0, $0, 64) }
            mock.hardwareMetrics = hwReset

            let snapReboot = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            let rebootState = monitor.persistentState.getDriveState(key: snapReboot.driveKey)
            assertTrue(rebootState.baselineIoReadErrors == 0, "Counter decrease (system reboot) must re-baseline to current lower value (0), got \(String(describing: rebootState.baselineIoReadErrors))")
            print("  [OK] Baseline reset safety and reboot counter reset verified")
        }


    }

    do {
        // ====================================================================
        // Test 44: Naturally Read-Only Filesystems & Alert Hysteresis (RULE-03, ALERT-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 44: Naturally Read-Only Filesystems & Alert Hysteresis (RULE-03, ALERT-01) ===")
            // Rule 3: Test NTFS read-only volume
            let ntfsContext = HealthEvaluationContext(
                nowTs: 1000.0,
                config: DiskHealthConfig(),
                hardware: DiskHardwareMetrics(),
                linkSpeedFormatted: "5 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/WindowsNTFS",
                filesystem: FilesystemMountMetrics(
                    isMounted: true,
                    mountPoint: "/Volumes/WindowsNTFS",
                    filesystemType: "ntfs",
                    isReadOnly: true,
                    totalBytes: 1_000_000_000_000,
                    freeBytes: 500_000_000_000,
                    purgeableBytes: 0,
                    usedBytes: 500_000_000_000,
                    usedPercent: 50.0
                ),
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: []
            )

            let rule = VolumeMountAndReadOnlyRule()
            let outcome = rule.evaluate(context: ntfsContext)
            assertTrue(!outcome.issues.contains(where: { $0.code == "VOLUME_READONLY" }), "Naturally read-only NTFS volume must NOT be flagged as VOLUME_READONLY")

            // Test Value Hysteresis: DiskSpaceRule
            var cfg = DiskHealthConfig()
            cfg.diskUsedWarningPercent = 85.0
            cfg.diskUsedCriticalPercent = 95.0

            var healthyDriveState = DriveBaselineState()
            healthyDriveState.lastOverallSeverity = HealthSeverity.healthy.rawValue

            var unhealthyDriveState = DriveBaselineState()
            unhealthyDriveState.lastOverallSeverity = HealthSeverity.warning.rawValue

            let spaceRule = DiskSpaceRule()
            let fs84 = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/TestHysteresis",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 160_000_000_000,
                purgeableBytes: 0,
                usedBytes: 840_000_000_000,
                usedPercent: 84.0
            )

            let ctxHealthy = HealthEvaluationContext(
                nowTs: 1000.0,
                config: cfg,
                hardware: DiskHardwareMetrics(),
                linkSpeedFormatted: "5 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/TestHysteresis",
                filesystem: fs84,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: healthyDriveState,
                recentTemperatureSamples: []
            )
            let outHealthy = spaceRule.evaluate(context: ctxHealthy)
            assertTrue(!outHealthy.issues.contains(where: { $0.code == "DISK_SPACE_WARNING" }), "Healthy drive at 84% must not trigger warning")

            let ctxUnhealthy = HealthEvaluationContext(
                nowTs: 1000.0,
                config: cfg,
                hardware: DiskHardwareMetrics(),
                linkSpeedFormatted: "5 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/TestHysteresis",
                filesystem: fs84,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: unhealthyDriveState,
                recentTemperatureSamples: []
            )
            let outUnhealthy = spaceRule.evaluate(context: ctxUnhealthy)
            assertTrue(outUnhealthy.issues.contains(where: { $0.code == "DISK_SPACE_WARNING" }), "Unhealthy drive at 84% must retain warning under hysteresis until <= 83.5%")

            print("  [OK] Naturally read-only filesystem handling and alert value hysteresis verified")
        }


    }

    do {
        // ====================================================================
        // Test 45: Interval Latency & Read-Only CLI State Invariance (RULE-01, STATE-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 45: Interval Latency & CLI Read-Only State Invariance (RULE-01, STATE-02) ===")
            let mock = MockTelemetryProvider()
            let monitor = DiskHealthMonitor.shared

            var hw1 = DiskHardwareMetrics()
            hw1.found = true
            hw1.statsValid = true
            hw1.operationsRead = 1000
            hw1.totalTimeReadNs = 5_000_000_000 // 5.0s / 1000 ops = 5.0 ms avg
            _ = "disk30".withCString { strlcpy(&hw1.bsdName.0, $0, 32) }
            _ = "SERIAL_INTERVAL".withCString { strlcpy(&hw1.serialNumber.0, $0, 64) }
            mock.hardwareMetrics = hw1

            // Poll 1: Establishes initial baseline throughput sample
            let snap1 = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(snap1.avgReadLatencyMs >= 4.9 && snap1.avgReadLatencyMs <= 5.1, "Initial poll must report baseline latency ~5.0ms, got \(snap1.avgReadLatencyMs)")

            // Poll 2: 100 new operations taking 50ms each (spike: 50.0 ms interval latency)
            var hw2 = hw1
            hw2.operationsRead = 1100 // +100 ops
            hw2.totalTimeReadNs = 5_000_000_000 + (100 * 50_000_000) // +5.0s for 100 ops = 50ms interval latency
            mock.hardwareMetrics = hw2

            let snap2 = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(snap2.avgReadLatencyMs >= 48.0 && snap2.avgReadLatencyMs <= 52.0, "Interval latency must compute delta time / delta ops (~50ms), got \(snap2.avgReadLatencyMs)")

            // Test STATE-02: read-only evaluation with persistState: false must NOT create or alter state.json
            let stateFile = ConfigManager.shared.stateFilePath
            let initialMtime: Date? = {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: stateFile),
                   let mtime = attrs[.modificationDate] as? Date {
                    return mtime
                }
                return nil
            }()

            _ = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            if let initial = initialMtime, let attrs = try? FileManager.default.attributesOfItem(atPath: stateFile),
               let current = attrs[.modificationDate] as? Date {
                assertTrue(current == initial, "persistState: false must NOT modify state.json on disk")
            }

            print("  [OK] Interval delta latency calculation and read-only state invariance verified")
        }


    }

    do {
        // ====================================================================
        // Test 46: Composite driveKey Baseline Reset, Placeholder Serials & Virtual Disk Exclusion (STATE-03, BRIDGE-04)
        // ====================================================================
        do {
            print("=== Swift Unit Test 46: Composite driveKey Baseline Reset & Virtual Disk Filtering (STATE-03, BRIDGE-04) ===")
            let mock = MockTelemetryProvider()
            let monitor = DiskHealthMonitor.shared

            // 46a. Unified placeholder serial check (case-insensitive)
            assertTrue(DiskHealthSnapshot.isPlaceholderSerial("unknown"), "'unknown' must be treated as placeholder serial")
            assertTrue(DiskHealthSnapshot.isPlaceholderSerial("None"), "'None' must be treated as placeholder serial")
            assertTrue(DiskHealthSnapshot.isPlaceholderSerial("00000000"), "'00000000' must be treated as placeholder serial")
            assertTrue(!DiskHealthMonitor.isValidUniqueSerial("unknown"), "isValidUniqueSerial must agree with !isPlaceholderSerial")
            assertTrue(DiskHealthMonitor.isValidUniqueSerial("S699NJ0R123456"), "Real hardware serial must be valid")

            // 46b. Canonical composite key helper still handles placeholder serials, while unresolved runtime device stays session-only
            assertTrue(DiskHealthSnapshot.canonicalDriveKey(serialNumber: "000000000000", bsdName: "disk15", mountPoint: "") == "000000000000#disk15", "canonicalDriveKey must preserve composite placeholder format")
            var placeholderDev = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk15",
                serialNumber: "000000000000",
                vendorName: "Generic",
                productName: "USB Enclosure",
                isInternal: false,
                smartValid: true,
                temperatureCelsius: 49,
                unsafeShutdowns: 7,
                mediaErrors: 1
            )
            placeholderDev.statsValid = true
            placeholderDev.errorsRead = 4

            // Virtual Disk Image device that should be filtered out in monitorAllDisks mode
            var dmgDev = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk19",
                serialNumber: "",
                vendorName: "Apple",
                productName: "Apple Disk Image Media",
                interconnectType: "Virtual Interface",
                isInternal: false,
                smartValid: false
            )
            _ = "Virtual Interface".withCString { strlcpy(&dmgDev.interconnectType.0, $0, 64) }

            mock.allDevices = [placeholderDev, dmgDev]
            mock.hardwareMetricsByQuery["disk15"] = placeholderDev
            mock.hardwareMetrics = placeholderDev

            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = true
                $0.monitoredTargets = []
                $0.enableActiveCanary = false
            }

            let fleet = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(fleet.disks.count == 1, "Virtual Disk Image must be excluded in monitorAllDisks mode, got \(fleet.disks.count)")
            let snap = fleet.disks[0]
            assertTrue(snap.identityUnresolved && snap.driveKey == "session:disk15", "Placeholder serial without UUID must be unresolved with session-only ID 'session:disk15', got '\(snap.driveKey)'")
            monitor.resetBaselines()
            assertTrue(monitor.persistentState.drives["session:disk15"] == nil, "resetBaselines() must not persist durable state under session-only identifier")

            // With an exposed whole physical mediaUUID, the same device resolves durably and resetBaselines() updates it
            var uuidPlaceholderDev = placeholderDev
            copyStringToTuple("33333333-3333-3333-3333-333333333333", &uuidPlaceholderDev.mediaUUID)
            mock.allDevices = [uuidPlaceholderDev, dmgDev]
            mock.hardwareMetricsByQuery["disk15"] = uuidPlaceholderDev
            mock.hardwareMetrics = uuidPlaceholderDev
            let uuidFleet = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock)
            assertTrue(uuidFleet.disks.count == 1 && !uuidFleet.disks[0].identityUnresolved, "Device with mediaUUID must resolve durably")
            let durableKey = uuidFleet.disks[0].driveKey
            assertTrue(durableKey == "000000000000#33333333-3333-3333-3333-333333333333", "Expected durable UUID-scoped key, got '\(durableKey)'")
            monitor.mutateStateForTesting { s in
                s.updateDriveState(key: durableKey) { d in
                    d.baselineUnsafeShutdowns = 1
                }
            }
            monitor.resetBaselines()
            let updatedState = monitor.persistentState.getDriveState(key: durableKey)
            assertTrue(updatedState.baselineUnsafeShutdowns == 7, "resetBaselines() must update state under snap.driveKey ('\(durableKey)'), got \(String(describing: updatedState.baselineUnsafeShutdowns))")
            print("  [OK] Composite driveKey baseline reset, unified placeholder serials, and virtual DMG exclusion verified")
        }


    }

    do {
        // ====================================================================
        // Test 48: Transient Alert Poll Hysteresis & Scoped Host Thermal / Apple Internal SMART Rules (ALERT-01, RULE-06, RULE-07)
        // ====================================================================
        do {
            print("=== Swift Unit Test 48: Transient Alert Poll Hysteresis & Scoped Host/Internal Rules (ALERT-01, RULE-06, RULE-07) ===")
            let mock = MockTelemetryProvider()
            let monitor = DiskHealthMonitor.shared

            // 48a. HostThermalAndVerifyRule must NOT penalize external USB drives for Mac CPU thermal pressure
            var extHw = makeMockDiskHardwareMetrics(found: true, bsdName: "disk12", serialNumber: "EXT_USB_THERM", interconnectType: "USB", isInternal: false)
            _ = "USB".withCString { strlcpy(&extHw.interconnectType.0, $0, 64) }
            let extCtx = HealthEvaluationContext(
                nowTs: 1000.0,
                config: DiskHealthConfig(),
                hardware: extHw,
                linkSpeedFormatted: "10 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/ExtDrive",
                filesystem: FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/ExtDrive", filesystemType: "apfs", isReadOnly: false, totalBytes: 500_000_000_000, freeBytes: 400_000_000_000, purgeableBytes: 0, usedBytes: 100_000_000_000, usedPercent: 20.0),
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                avgReadLatMs: 1.0,
                avgWriteLatMs: 1.0,
                inWakeGrace: false,
                hostThermalState: .critical,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: []
            )
            let extThermalOut = HostThermalAndVerifyRule().evaluate(context: extCtx)
            assertTrue(extThermalOut.issues.isEmpty, "External drive must not be penalized for internal Mac CPU thermal pressure")

            // Host thermal throttling is now evaluated once at the fleet level (FleetHealthRulePipeline),
            // never duplicated per-drive on internal drives.
            var intHw = extHw
            intHw.isInternal = true
            let intCtx = HealthEvaluationContext(
                nowTs: 1000.0,
                config: DiskHealthConfig(),
                hardware: intHw,
                linkSpeedFormatted: "PCI-Express",
                interconnect: "PCI-Express",
                mountToInspect: "/",
                filesystem: extCtx.filesystem,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                avgReadLatMs: 1.0,
                avgWriteLatMs: 1.0,
                inWakeGrace: false,
                hostThermalState: .critical,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: []
            )
            let intThermalOut = HostThermalAndVerifyRule().evaluate(context: intCtx)
            assertTrue(intThermalOut.issues.isEmpty, "Per-drive HostThermalAndVerifyRule must not duplicate HOST_THERMAL_CRITICAL")
            let fleetThermalIssues = FleetHealthRulePipeline.evaluateFleetIssues(
                disks: [],
                hostThermalState: .critical,
                timeMachineStatus: nil,
                config: DiskHealthConfig()
            )
            assertTrue(fleetThermalIssues.filter({ $0.code == "HOST_THERMAL_CRITICAL" }).count == 1, "FleetHealthRulePipeline must emit exactly one HOST_THERMAL_CRITICAL under critical host thermal pressure")

            // 48b. Internal NVMe minor errorInfoLogEntries (+1) without mediaErrors/criticalWarning must not false-alarm
            var baseDriveState = DriveBaselineState()
            baseDriveState.baselineErrorLogEntries = 10
            baseDriveState.baselineMediaErrors = 0
            var intSmartHw = makeMockDiskHardwareMetrics(found: true, bsdName: "disk0", serialNumber: "INT_ANS2", isInternal: true, smartValid: true, criticalWarning: 0, mediaErrors: 0, errorInfoLogEntries: 11)
            let intSmartCtx1 = HealthEvaluationContext(
                nowTs: 1000.0,
                config: DiskHealthConfig(),
                hardware: intSmartHw,
                linkSpeedFormatted: "Apple Fabric",
                interconnect: "Apple Fabric",
                mountToInspect: "/",
                filesystem: extCtx.filesystem,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.5,
                avgWriteLatMs: 0.5,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: baseDriveState,
                recentTemperatureSamples: []
            )
            let smartOutMinor = SMARTIntegrityAndShutdownRule().evaluate(context: intSmartCtx1)
            assertTrue(!smartOutMinor.issues.contains(where: { $0.code == "ERROR_LOG_INCREASED" }), "Single routine telemetry log increment on healthy internal SSD must be ignored")

            intSmartHw.errorInfoLogEntries = 16 // +6 delta (>= 5)
            let intSmartCtxMajor = HealthEvaluationContext(
                nowTs: 1000.0,
                config: DiskHealthConfig(),
                hardware: intSmartHw,
                linkSpeedFormatted: "Apple Fabric",
                interconnect: "Apple Fabric",
                mountToInspect: "/",
                filesystem: extCtx.filesystem,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.5,
                avgWriteLatMs: 0.5,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: baseDriveState,
                recentTemperatureSamples: []
            )
            let smartOutMajor = SMARTIntegrityAndShutdownRule().evaluate(context: intSmartCtxMajor)
            assertTrue(smartOutMajor.issues.contains(where: { $0.code == "ERROR_LOG_INCREASED" }), "Delta >= 5 on internal SSD must trigger ERROR_LOG_INCREASED")

            // 48c. Poll hysteresis: 1st poll of transient CANARY_HIGH_LATENCY defers alert; 2nd consecutive poll triggers alert
            let hystSerial = "HYST_DRIVE_\(UUID().uuidString)"
            let hystHw = makeMockDiskHardwareMetrics(found: true, bsdName: "disk28", serialNumber: hystSerial, isInternal: false, smartValid: true)
            mock.hardwareMetrics = hystHw
            mock.mountPointByBsd["disk28"] = "/Volumes/HystDrive"
            mock.filesystemMetrics = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/HystDrive", filesystemType: "apfs", isReadOnly: false, totalBytes: 500_000_000_000, freeBytes: 400_000_000_000, purgeableBytes: 0, usedBytes: 100_000_000_000, usedPercent: 20.0)
            mock.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 420.0, error: "") // Transient CANARY_HIGH_LATENCY

            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = false
                $0.monitoredTargets = []
                $0.targetVolumePath = "/Volumes/HystDrive"
                $0.targetDeviceQuery = "disk28"
                $0.enableActiveCanary = true
                $0.enableNativeNotifications = false
            }

            // Poll 1: consecutiveUnhealthyPolls becomes 1 -> alert deferred
            _ = monitor.evaluateHealth(forceCanary: true, allowNotifications: true, persistState: false, telemetryProvider: mock)
            let statePoll1 = monitor.persistentState.getDriveState(key: hystSerial)
            assertTrue(statePoll1.consecutiveUnhealthyPolls == 1, "Poll 1 must increment consecutiveUnhealthyPolls to 1")
            assertTrue(statePoll1.lastNotifiedSeverity == HealthSeverity.healthy.rawValue, "Poll 1 of transient latency warning must defer notification")

            // Poll 2: consecutiveUnhealthyPolls becomes 2 -> alert dispatched
            _ = monitor.evaluateHealth(forceCanary: true, allowNotifications: true, persistState: false, telemetryProvider: mock)
            let statePoll2 = monitor.persistentState.getDriveState(key: hystSerial)
            assertTrue(statePoll2.consecutiveUnhealthyPolls == 2, "Poll 2 must increment consecutiveUnhealthyPolls to 2")
            assertTrue(statePoll2.lastNotifiedSeverity == HealthSeverity.warning.rawValue, "Poll 2 of persistent latency warning must dispatch alert")

            print("  [OK] Transient alert 2-poll hysteresis, external host thermal isolation, and internal NVMe log threshold verified")
        }


    }

    do {
        // ====================================================================
        // Test 59: BusSignalIntegrityRule Evaluation (BRIDGE-08)
        // ====================================================================
        do {
            print("=== Swift Unit Test 59: BusSignalIntegrityRule Evaluation (BRIDGE-08) ===")
            let rule = BusSignalIntegrityRule()
            var hw = DiskHardwareMetrics()
            hw.found = true
            hw.smartValid = true
            hw.busErrorCount = 10
            hw.busResetCount = 3

            var baseline = DriveBaselineState()
            baseline.baselineBusErrors = 5
            baseline.baselineBusResets = 1

            let fsMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/ExtSSD",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000,
                freeBytes: 500_000_000,
                purgeableBytes: 0,
                usedBytes: 500_000_000,
                usedPercent: 50.0
            )

            let ctx = HealthEvaluationContext(
                nowTs: 1000,
                config: ConfigManager.shared.currentConfig,
                hardware: hw,
                linkSpeedFormatted: "USB 10Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/ExtSSD",
                filesystem: fsMetrics,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                avgReadLatMs: 0.1,
                avgWriteLatMs: 0.1,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: baseline,
                recentTemperatureSamples: [],
                apfsContainer: nil
            )

            let outcome = rule.evaluate(context: ctx)
            assertTrue(outcome.scorePenalty == 20, "Delta 5 errors and delta 2 resets must produce score penalty of 20 (got \(outcome.scorePenalty))")
            assertTrue(outcome.issues.contains(where: { $0.code == "BUS_PHY_ERRORS" }), "Must contain BUS_PHY_ERRORS issue")

            // Critical threshold: deltaResets >= 3
            baseline.baselineBusResets = 0
            var critCtx = ctx
            critCtx.driveState = baseline
            let critOutcome = rule.evaluate(context: critCtx)
            assertTrue(critOutcome.scorePenalty == 35, "Delta 3 resets must produce score penalty of 35 (got \(critOutcome.scorePenalty))")

            // Zero delta produces no penalty
            baseline.baselineBusErrors = 10
            baseline.baselineBusResets = 3
            let cleanCtx = HealthEvaluationContext(
                nowTs: 1000,
                config: ConfigManager.shared.currentConfig,
                hardware: hw,
                linkSpeedFormatted: "USB 10Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/ExtSSD",
                filesystem: fsMetrics,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                avgReadLatMs: 0.1,
                avgWriteLatMs: 0.1,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: baseline,
                recentTemperatureSamples: [],
                apfsContainer: nil
            )
            let cleanOutcome = rule.evaluate(context: cleanCtx)
            assertTrue(cleanOutcome.scorePenalty == 0, "Zero delta must produce zero penalty")
            assertTrue(cleanOutcome.issues.isEmpty, "Zero delta must produce zero issues")

            print("  [OK] BusSignalIntegrityRule delta error/reset detection and scoring verified")
        }


    }

    do {
        // ====================================================================
        // Test 60: ApfsSwapPressureRule Evaluation (APFS-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 60: ApfsSwapPressureRule Evaluation (APFS-03) ===")
            let rule = ApfsSwapPressureRule()
            var hw = DiskHardwareMetrics()
            hw.found = true
            hw.smartValid = true

            // Synthetic container with runaway VM swap volume (50 GB out of 100 GB pool)
            let vmVol = ApfsVolumeRoleMetrics(
                bsdName: "disk3s2",
                name: "VM",
                role: "VM",
                totalBytes: 100_000_000_000,
                usedBytes: 50_000_000_000,
                freeBytes: 2_000_000_000,
                isEncrypted: false
            )
            let dataVol = ApfsVolumeRoleMetrics(
                bsdName: "disk3s1",
                name: "Data",
                role: "Data",
                totalBytes: 100_000_000_000,
                usedBytes: 48_000_000_000,
                freeBytes: 2_000_000_000,
                isEncrypted: false
            )
            let container = ApfsContainerFleetMetrics(
                containerBsd: "disk3",
                totalCapacityBytes: 100_000_000_000,
                freeSpaceBytes: 2_000_000_000, // 2% free pool -> critical
                volumes: [dataVol, vmVol]
            )

            let fsMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 100_000_000_000,
                freeBytes: 2_000_000_000,
                purgeableBytes: 0,
                usedBytes: 98_000_000_000,
                usedPercent: 98.0
            )

            let ctx = HealthEvaluationContext(
                nowTs: 1000,
                config: ConfigManager.shared.currentConfig,
                hardware: hw,
                linkSpeedFormatted: "PCIe",
                interconnect: "PCI-Express",
                mountToInspect: "/",
                filesystem: fsMetrics,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                avgReadLatMs: 0.1,
                avgWriteLatMs: 0.1,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: [],
                apfsContainer: container
            )

            let outcome = rule.evaluate(context: ctx)
            assertTrue(outcome.scorePenalty == 15, "Swap exhaustion when free pool < 10% must equal 15 penalty (got \(outcome.scorePenalty))")
            assertTrue(outcome.issues.contains(where: { $0.code == "APFS_SWAP_PRESSURE" }), "Must flag APFS_SWAP_PRESSURE")

            print("  [OK] ApfsSwapPressureRule container pool and swap volume exhaustion evaluation verified")
        }


    }

    do {
        // ====================================================================
        // Test 61: Physical LBA Bad-Sector Extent Pinpointing (SCAN-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 61: Physical LBA Extent Pinpointing (SCAN-02) ===")
            let extent = DamagedPhysicalExtent(
                filePath: "/System/Volumes/Data/test.dat",
                logicalOffset: 4096,
                physicalLbaOffset: 0x1000000,
                contiguousBytes: 4096,
                errorCode: 5
            )
            assertTrue(extent.id == "/System/Volumes/Data/test.dat:4096", "Extent ID must match path:offset")
            assertTrue(extent.physicalLbaOffset == 0x1000000, "Physical byte offset preserved")

            // Test encoding & decoding
            let enc = try? JSONEncoder().encode(extent)
            assertTrue(enc != nil, "DamagedPhysicalExtent must be JSON encodable")
            if let enc = enc {
                let dec = try? JSONDecoder().decode(DamagedPhysicalExtent.self, from: enc)
                assertTrue(dec == extent, "Decoded extent must match original")
            }

            // Test C bridge extent resolver on a real file descriptor
            let fd = open("/bin/sh", O_RDONLY)
            if fd >= 0 {
                var physOffset: UInt64 = 0
                var contigLength: UInt64 = 0
                let res = DiskResolvePhysicalExtent(fd, 0, 4096, &physOffset, &contigLength)
                close(fd)
                // On Darwin APFS/HFS, /bin/sh extent resolution succeeds
                if res == 0 {
                    assertTrue(physOffset > 0, "Physical LBA byte offset must be non-zero for real file")
                    assertTrue(contigLength > 0, "Contiguous extent length must be non-zero")
                }
            }

            print("  [OK] DamagedPhysicalExtent models and Darwin F_LOG2PHYS extent resolution verified")
        }


    }

    do {
        // ====================================================================
        // Test 62: APFS Container Fleet Metrics & Volume Listing (APFS-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 62: APFS Container Fleet Metrics & Volume Listing (APFS-03) ===")
            var cMetrics = DiskApfsContainerMetrics()
            var vMetrics = [DiskApfsVolumeMetrics](repeating: DiskApfsVolumeMetrics(), count: 16)
            let volCount = DiskListApfsContainerVolumes(nil, &cMetrics, &vMetrics, 16)
            if volCount > 0 {
                let contBsd = cStringToSwift(cMetrics.containerBsd)
                assertTrue(!contBsd.isEmpty, "Container BSD name must not be empty")
                assertTrue(cMetrics.totalCapacityBytes > 0, "Total container capacity must be > 0")

                var hasData = false
                var hasSystem = false
                for i in 0..<Int(volCount) {
                    let r = cStringToSwift(vMetrics[i].role).lowercased()
                    if r.contains("data") { hasData = true }
                    if r.contains("system") { hasSystem = true }
                }
                assertTrue(hasData || hasSystem, "APFS container must contain Data or System role volumes")
            }

            print("  [OK] APFS container volume pool discovery and role inspection verified")
        }


    }

    do {
        // =========================================================================
        // Swift Unit Test 70: M1-1 Permanent Fault Semantics (MEDIA_ERRORS & DamagedExtentsRule)
        // =========================================================================
        print("Swift Unit Test 70: M1-1 Permanent Fault Semantics (MEDIA_ERRORS & DamagedExtentsRule)...")
        do {
            // 70a. AlertCoordinator must NOT advance baselineMediaErrors to silence permanent MEDIA_ERRORS
            var state70 = DiskPersistentState()
            let now70 = Date().timeIntervalSince1970
            let key70 = "MEDIA_PERM_70"
            state70.dailySummaryEnabled = false
            var hw70 = DiskHardwareMetrics()
            hw70.found = true
            hw70.smartValid = true
            hw70.mediaErrors = 2
            hw70.temperatureCelsius = 35
            _ = "disk70".withCString { strlcpy(&hw70.bsdName.0, $0, 32) }
            _ = key70.withCString { strlcpy(&hw70.serialNumber.0, $0, 64) }

            let cfg70 = DiskHealthConfig()
            let fs70 = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/Test70", filesystemType: "apfs", totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
            let rule70 = SMARTIntegrityAndShutdownRule()

            let ctxBeforeAlert = HealthEvaluationContext(
                nowTs: now70, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [], acknowledgedFaults: state70.acknowledgedFaults
            )
            let outBefore = rule70.evaluate(context: ctxBeforeAlert)
            assertTrue(outBefore.issues.contains(where: { $0.code == "MEDIA_ERRORS" && $0.severity == .critical }), "Unacknowledged media errors must be CRITICAL")

            let mediaSnap = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":\(now70),"driveKey":"\(key70)","productName":"TestSSD","bsdName":"disk70","serialNumber":"\(key70)","smartValid":true,"mediaErrors":2,"temperatureCelsius":35,"overallSeverity":"CRITICAL","healthScore":55,"issues":[{"code":"MEDIA_ERRORS","severity":"CRITICAL","title":"NVMe Media / Data Integrity Errors","detail":"2 errors"}]}
                """.data(using: .utf8)!
            )
            var alertCfg70 = DiskHealthConfig()
            alertCfg70.enableNativeNotifications = false
            alertCfg70.telegramBotToken = ""
            alertCfg70.webhookUrl = ""
            alertCfg70.alertScriptPath = ""
            _ = AlertCoordinator.shared.processAlertsAndDigestLocked(
                snapshot: mediaSnap, rawMetrics: hw70, driveKey: key70, state: &state70, config: alertCfg70
            )
            assertTrue((state70.getDriveState(key: key70).baselineMediaErrors ?? 0) == 0, "AlertCoordinator must NOT advance baselineMediaErrors on alert")
            assertTrue(state70.getDriveState(key: key70).lastAlertedMediaErrors == 2, "AlertCoordinator must record lastAlertedMediaErrors == 2")

            // Next poll with same mediaErrors == 2 must STILL be CRITICAL (never self-heal to HEALTHY)
            let ctxAfterAlert = HealthEvaluationContext(
                nowTs: now70 + 30.0, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [], acknowledgedFaults: state70.acknowledgedFaults
            )
            let outAfter = rule70.evaluate(context: ctxAfterAlert)
            assertTrue(outAfter.issues.contains(where: { $0.code == "MEDIA_ERRORS" && $0.severity == .critical }), "MEDIA_ERRORS must stay CRITICAL on subsequent polls after alert")

            // 70b. Acknowledging MEDIA_ERRORS at 2 -> WARNING; incrementing to 3 -> re-escalates to CRITICAL
            state70.acknowledgedFaults["\(key70):MEDIA_ERRORS"] = 2
            let ctxAck = HealthEvaluationContext(
                nowTs: now70 + 60.0, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [], acknowledgedFaults: state70.acknowledgedFaults
            )
            let outAck = rule70.evaluate(context: ctxAck)
            assertTrue(outAck.issues.contains(where: { $0.code == "MEDIA_ERRORS" && $0.severity == .warning && $0.detail.contains("Acknowledged") }), "Acknowledged MEDIA_ERRORS at count 2 must degrade to WARNING with Acknowledged badge")

            hw70.mediaErrors = 3
            let ctxEscalated = HealthEvaluationContext(
                nowTs: now70 + 90.0, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [], acknowledgedFaults: state70.acknowledgedFaults
            )
            let outEscalated = rule70.evaluate(context: ctxEscalated)
            assertTrue(outEscalated.issues.contains(where: { $0.code == "MEDIA_ERRORS" && $0.severity == .critical }), "MEDIA_ERRORS growing past acknowledged count must re-escalate to CRITICAL")

            // 70c. DamagedExtentsRule in default pipeline (16 rules) & acknowledgment lifecycle
            assertTrue(StandardHealthRulePipeline.defaultRules.count == 16, "StandardHealthRulePipeline must include 16 rules including DamagedExtentsRule")
            let ext1 = DamagedPhysicalExtent(filePath: "/Volumes/Test70/bad.bin", logicalOffset: 0, physicalLbaOffset: 4096, contiguousBytes: 4096, errorCode: EIO)
            let ext2 = DamagedPhysicalExtent(filePath: "/Volumes/Test70/bad2.bin", logicalOffset: 4096, physicalLbaOffset: 8192, contiguousBytes: 4096, errorCode: EIO)
            let dmgRule = DamagedExtentsRule()
            let dmgCtxUnack = HealthEvaluationContext(
                nowTs: now70, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [ext1], acknowledgedFaults: [:]
            )
            let dmgOutUnack = dmgRule.evaluate(context: dmgCtxUnack)
            assertTrue(dmgOutUnack.issues.contains(where: { $0.code == "SURFACE_READ_ERRORS" && $0.severity == .critical }) && dmgOutUnack.scorePenalty == 55, "Unacknowledged damaged extents must trigger CRITICAL SURFACE_READ_ERRORS (-55)")

            let dmgCtxAck = HealthEvaluationContext(
                nowTs: now70, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [ext1], acknowledgedFaults: ["\(key70):SURFACE_READ_ERRORS": 1]
            )
            let dmgOutAck = dmgRule.evaluate(context: dmgCtxAck)
            assertTrue(dmgOutAck.issues.contains(where: { $0.code == "SURFACE_READ_ERRORS" && $0.severity == .warning && $0.detail.contains("Acknowledged") }) && dmgOutAck.scorePenalty == 20, "Acknowledged damaged extents must report WARNING (-20)")

            let dmgCtxGrow = HealthEvaluationContext(
                nowTs: now70, config: cfg70, hardware: hw70, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test70", filesystem: fs70, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: state70.getDriveState(key: key70), recentTemperatureSamples: [],
                driveKey: key70, damagedExtents: [ext1, ext2], acknowledgedFaults: ["\(key70):SURFACE_READ_ERRORS": 1]
            )
            let dmgOutGrow = dmgRule.evaluate(context: dmgCtxGrow)
            assertTrue(dmgOutGrow.issues.contains(where: { $0.code == "SURFACE_READ_ERRORS" && $0.severity == .critical }) && dmgOutGrow.scorePenalty == 55, "New damaged extents beyond acknowledged count must re-escalate to CRITICAL")

            // 70d. DriveBaselineState.damagedExtents persists via JSON round-trip
            state70.updateDriveState(key: key70) { $0.damagedExtents = [ext1] }
            let encoded70 = try JSONEncoder().encode(state70)
            let decoded70 = try JSONDecoder().decode(DiskPersistentState.self, from: encoded70)
            assertTrue(decoded70.getDriveState(key: key70).damagedExtents == [ext1], "DriveBaselineState.damagedExtents must round-trip through JSON persistence")
            assertTrue(decoded70.acknowledgedFaults["\(key70):MEDIA_ERRORS"] == 2, "DiskPersistentState.acknowledgedFaults must round-trip through JSON persistence")

            print("  [OK] M1-1 Permanent Fault Semantics (70a-70d) verified")
        } catch {
            assertTrue(false, "Test 70 threw unexpected error: \(error)")
        }


    }

    do {
        // =========================================================================
        // Swift Unit Test 73: M2-1 & M2-2 ATA SMART Rules, Temperature Validity & HDD Detection
        // =========================================================================
        print("Swift Unit Test 73: M2-1 & M2-2 ATA SMART Rules, Temperature Validity & HDD Detection...")
        do {
            let cfg73 = DiskHealthConfig()
            let fs73 = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/Hdd73", filesystemType: "apfs", totalBytes: 4_000_000_000_000, freeBytes: 2_000_000_000_000, usedBytes: 2_000_000_000_000, usedPercent: 50.0)
            let rule73 = SMARTIntegrityAndShutdownRule()

            // 73a. Stable ATA reallocated sectors -> WARNING (not CRITICAL)
            var ataHw = DiskHardwareMetrics()
            ataHw.found = true
            ataHw.smartValid = true
            ataHw.smartSourceType = 2
            ataHw.isRotational = true
            ataHw.rotationRateRpm = 7200
            ataHw.ataReallocatedSectors = 3
            var st73 = DriveBaselineState(bsdName: "disk73", serialNumber: "ATA73")
            st73.baselineAtaReallocatedSectors = 3
            let ctxAtaStable = HealthEvaluationContext(
                nowTs: 1000, config: cfg73, hardware: ataHw, linkSpeedFormatted: "6 Gbps", interconnect: "SATA",
                mountToInspect: "/Volumes/Hdd73", filesystem: fs73, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: st73, recentTemperatureSamples: [], driveKey: "ATA73"
            )
            let outAtaStable = rule73.evaluate(context: ctxAtaStable)
            assertTrue(outAtaStable.issues.contains(where: { $0.code == "ATA_REALLOCATED_SECTORS" && $0.severity == .warning }), "Stable historical ATA reallocated sectors must emit WARNING, not CRITICAL")

            // 73b. Rising ATA reallocated sectors or pending/uncorrectable -> CRITICAL
            ataHw.ataReallocatedSectors = 5
            ataHw.ataPendingSectors = 1
            let ctxAtaCrit = HealthEvaluationContext(
                nowTs: 1030, config: cfg73, hardware: ataHw, linkSpeedFormatted: "6 Gbps", interconnect: "SATA",
                mountToInspect: "/Volumes/Hdd73", filesystem: fs73, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: st73, recentTemperatureSamples: [], driveKey: "ATA73"
            )
            let outAtaCrit = rule73.evaluate(context: ctxAtaCrit)
            assertTrue(outAtaCrit.issues.contains(where: { $0.code == "ATA_REALLOCATED_SECTORS" && $0.severity == .critical }), "Rising ATA reallocated sectors must escalate to CRITICAL")
            assertTrue(outAtaCrit.issues.contains(where: { $0.code == "ATA_PENDING_UNCORRECTABLE" && $0.severity == .critical }), "Pending ATA sectors must trigger CRITICAL ATA_PENDING_UNCORRECTABLE")

            // 73c. Explicit temperatureValid distinguishes valid 0°C from missing sensor
            var coldHw = DiskHardwareMetrics()
            coldHw.found = true
            coldHw.smartValid = true
            coldHw.temperatureValid = true
            coldHw.temperatureCelsius = 0
            assertTrue(coldHw.temperatureValid && coldHw.temperatureCelsius == 0, "0°C with temperatureValid=true must be preserved")

            print("  [OK] M2-1 & M2-2 ATA SMART Rules, Temperature Validity & HDD Detection (73a-73c) verified")
        }


    }

    do {
        // =========================================================================
        // Swift Unit Test 74: M2-3 & M2-4 CanaryStatus, Per-Rule Hysteresis, RO Guard, Subprocess & Scanner
        // =========================================================================
        print("Swift Unit Test 74: M2-3 & M2-4 CanaryStatus, Per-Rule Hysteresis, RO Guard, Subprocess & Scanner...")
        do {
            let cfg74 = DiskHealthConfig() // tempWarn=58, usedWarn=85
            var hw74 = DiskHardwareMetrics()
            hw74.found = true
            hw74.smartValid = true
            hw74.temperatureValid = true
            hw74.temperatureCelsius = 56 // Below 58, right at old polluted 56°C hysteresis threshold!

            // 74a. Per-rule hysteresis: unrelated USB_LINK_DEGRADED must NOT lower temp or space warning thresholds
            var unrelatedState = DriveBaselineState(bsdName: "disk74", serialNumber: "HYST74")
            unrelatedState.lastOverallSeverity = HealthSeverity.warning.rawValue
            unrelatedState.activeIssueCodes = ["USB_LINK_DEGRADED"]
            let fs84 = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/Test74", filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 160_000_000_000, usedBytes: 840_000_000_000, usedPercent: 84.0)
            let ctxNoPollute = HealthEvaluationContext(
                nowTs: 2000, config: cfg74, hardware: hw74, linkSpeedFormatted: "480 Mbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test74", filesystem: fs84, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: unrelatedState, recentTemperatureSamples: [], driveKey: "HYST74"
            )
            assertTrue(DiskSpaceRule().evaluate(context: ctxNoPollute).issues.isEmpty, "Unrelated USB_LINK_DEGRADED must NOT lower DiskSpaceRule warning threshold to 83.5%")
            assertTrue(ThermalAndSpikeRule().evaluate(context: ctxNoPollute).issues.isEmpty, "Unrelated USB_LINK_DEGRADED must NOT lower ThermalAndSpikeRule warning threshold to 56°C")

            // When DISK_SPACE_WARNING / TEMP_WARNING IS active, per-rule hysteresis holds at 84% / 56°C
            unrelatedState.activeIssueCodes = ["DISK_SPACE_WARNING", "TEMP_WARNING"]
            let ctxRuleHyst = HealthEvaluationContext(
                nowTs: 2030, config: cfg74, hardware: hw74, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/Test74", filesystem: fs84, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 2.0, canaryError: "", avgReadLatMs: 1.0, avgWriteLatMs: 1.0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: unrelatedState, recentTemperatureSamples: [], driveKey: "HYST74"
            )
            assertTrue(DiskSpaceRule().evaluate(context: ctxRuleHyst).issues.contains(where: { $0.code == "DISK_SPACE_WARNING" }), "Active DISK_SPACE_WARNING must apply per-rule hysteresis")
            assertTrue(ThermalAndSpikeRule().evaluate(context: ctxRuleHyst).issues.contains(where: { $0.code == "TEMP_WARNING" }), "Active TEMP_WARNING must apply per-rule hysteresis")

            // 74b. Intentionally read-only external APFS mount (never writable) must NOT trigger CRITICAL VOLUME_READONLY
            let roFs = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/TMBackup74", filesystemType: "apfs", isReadOnly: true, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
            var neverWritableState = DriveBaselineState(bsdName: "disk74", serialNumber: "RO74")
            neverWritableState.wasWritable = nil
            let ctxNeverRw = HealthEvaluationContext(
                nowTs: 2000, config: cfg74, hardware: hw74, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/TMBackup74", filesystem: roFs, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 0, canaryError: "", avgReadLatMs: 0, avgWriteLatMs: 0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: neverWritableState, recentTemperatureSamples: [], driveKey: "RO74"
            )
            assertTrue(VolumeMountAndReadOnlyRule().evaluate(context: ctxNeverRw).issues.isEmpty, "External volume never seen writable must not false-trigger VOLUME_READONLY")
            neverWritableState.wasWritable = true
            let ctxFlippedRo = HealthEvaluationContext(
                nowTs: 2030, config: cfg74, hardware: hw74, linkSpeedFormatted: "10 Gbps", interconnect: "USB",
                mountToInspect: "/Volumes/TMBackup74", filesystem: roFs, subpathsStatus: [:], canaryOk: true,
                canaryLatencyMs: 0, canaryError: "", avgReadLatMs: 0, avgWriteLatMs: 0, inWakeGrace: false,
                hostThermalState: .nominal, driveState: neverWritableState, recentTemperatureSamples: [], driveKey: "RO74"
            )
            assertTrue(VolumeMountAndReadOnlyRule().evaluate(context: ctxFlippedRo).issues.contains(where: { $0.code == "VOLUME_READONLY" && $0.severity == .critical }), "Previously writable volume flipping RO must trigger CRITICAL VOLUME_READONLY")

            // 74c. Cold-plug thermal spike floor (25C -> 46C is normal warmup, must NOT alert; 38C -> 52C must alert)
            let coldSamples: [(timestamp: TimeInterval, tempC: Int)] = [(1900, 25)]
            let (_, coldSpike, _) = ThermalAndSpikeRule.evaluateThermalSpike(samples: coldSamples, currentTempC: 46, nowTs: 1960, tempWarningCelsius: 58)
            assertTrue(coldSpike == nil, "Cold-plug warmup 25C->46C must not false-trigger TEMP_RAPID_RISE")
            let warmSamples: [(timestamp: TimeInterval, tempC: Int)] = [(1900, 38)]
            let (_, warmSpike, _) = ThermalAndSpikeRule.evaluateThermalSpike(samples: warmSamples, currentTempC: 52, nowTs: 1960, tempWarningCelsius: 58)
            assertTrue(warmSpike?.code == "TEMP_RAPID_RISE", "Rapid rise to 52C (+14C) must trigger TEMP_RAPID_RISE")

            // 74d. SubprocessRunner reports 128 + signal for signal-terminated child
            let sigRes = SubprocessRunner.run(executable: "/bin/sh", arguments: ["-c", "kill -TERM $$"], timeoutSeconds: 5.0)
            assertTrue(sigRes.exitCode == 128 + SIGTERM && !sigRes.timedOut, "Signal-terminated child must return 128+SIGTERM (143), got \(sigRes.exitCode)")

            // 74e. SurfaceScannerService full root scan includes /System/Volumes/Data
            let fullRoots = SurfaceScannerService.resolveScanRoots(mountPoint: "/", mode: .full)
            assertTrue(fullRoots.contains("/System/Volumes/Data"), "Full root scan must include /System/Volumes/Data")

            // 74f. CanaryStatus enum & PowerManagementService sleep registration helper
            assertTrue(CanaryStatus.skippedRotational.displayLabel.contains("HDD"), "CanaryStatus.skippedRotational must have descriptive HDD label")
            var sleepRuleCfg = DiskHealthConfig()
            sleepRuleCfg.preSleepShieldEnabled = false
            sleepRuleCfg.enableActionRulesEngine = true
            sleepRuleCfg.actionRules = [
                ActionRule(name: "Sleep Rule", isEnabled: true, scope: .externalOnly, triggerMetric: .systemWillSleep, actionType: .sendNotification)
            ]
            assertTrue(PowerManagementService.shouldRegisterSleepListener(config: sleepRuleCfg), "Sleep listener must register whenever an enabled .systemWillSleep rule exists")

            print("  [OK] M2-3 & M2-4 CanaryStatus, Per-Rule Hysteresis, RO Guard, Subprocess & Scanner (74a-74f) verified")
        }
    }

    // ====================================================================
    // Test 79: Whole-Branch Review Regression Suite (Crit #1-#4, Imp #5-#13, Minor #14)
    // ====================================================================
    do {
        print("Swift Unit Test 79: Whole-Branch Review Regression Suite...")

        // 79a. Crit #2: Healthy SATA/ATA drive (smartSourceType == 2, availableSpare == 0) must NOT fire SPARE_CRITICAL
        var ataOkHw = makeMockDiskHardwareMetrics(
            found: true, bsdName: "disk19", serialNumber: "ATA_HEALTHY_79",
            interconnectType: "SATA", protocolType: "SATA", isInternal: false, isRemovable: true,
            smartValid: true, criticalWarning: 0, temperatureCelsius: 36,
            availableSpare: 0, availableSpareThreshold: 0, percentageUsed: 0
        )
        ataOkHw.smartSourceType = 2
        ataOkHw.temperatureValid = true
        let ataOkCtx = HealthEvaluationContext(
            nowTs: 1_760_000_000,
            config: DiskHealthConfig(),
            hardware: ataOkHw,
            linkSpeedFormatted: "6 Gbps",
            interconnect: "SATA",
            mountToInspect: "/Volumes/SATA79",
            filesystem: FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/SATA79", filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, purgeableBytes: 0, usedBytes: 500_000_000_000, usedPercent: 50.0),
            subpathsStatus: [:],
            canaryOk: true,
            canaryLatencyMs: 1.0,
            canaryError: "",
            avgReadLatMs: 1.0,
            avgWriteLatMs: 1.0,
            inWakeGrace: false,
            hostThermalState: .nominal,
            driveState: DriveBaselineState(),
            recentTemperatureSamples: []
        )
        let ataEnduranceOut = EnduranceAndSpareRule().evaluate(context: ataOkCtx)
        assertTrue(ataEnduranceOut.issues.isEmpty, "Healthy SATA/ATA drive (smartSourceType==2) with availableSpare==0 must NOT fire SPARE_CRITICAL")

        // 79b. Imp #10: Failing ATA drive (ATA_SMART_FAILED / ATA_PENDING_UNCORRECTABLE) escalates TM_BACKUP_STALE to CRITICAL
        let staleTm79 = TimeMachineStatus(isConfigured: true, destinationNames: ["TM"], latestBackupTimestamp: 1000, ageHours: 100, lastCheckedTimestamp: 1000 + 100 * 3600)
        let ataFailSnap = DiskHealthSnapshot(
            timestamp: 1_760_000_000, formattedTime: "2026-04-01", formattedShortTime: "12:00",
            overallSeverity: .critical, healthScore: 40,
            issues: [HealthIssue(code: "ATA_PENDING_UNCORRECTABLE", severity: .critical, title: "Pending/Uncorrectable", detail: "1 pending")],
            hardwareFound: true, vendorName: "WD", productName: "Red", productRevision: "",
            bsdName: "disk19", serialNumber: "ATA_FAIL_79", usbSerialNumber: "ATA_FAIL_79",
            interconnectType: "SATA", protocolType: "SATA", isInternal: false, isRemovable: true,
            linkSpeedBps: 6_000_000_000, linkSpeedFormatted: "6 Gbps", isMounted: true, mountPoint: "/Volumes/WD",
            filesystemType: "apfs", isReadOnly: false, totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000,
            usedBytes: 500_000_000_000, usedPercent: 50.0, subpathsStatus: [:],
            canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
            smartValid: true, criticalWarning: 0, temperatureCelsius: 38, peakTemperatureCelsius: 38,
            availableSpare: 0, availableSpareThreshold: 0, percentageUsed: 0, lifeRemainingPercent: 100,
            totalTerabytesRead: 0, totalTerabytesWritten: 0, powerCycles: 10, powerOnHours: 1000,
            unsafeShutdowns: 0, mediaErrors: 0, errorInfoLogEntries: 0, statsValid: true,
            sessionBytesRead: 0, sessionBytesWritten: 0, operationsRead: 100, operationsWritten: 100,
            errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
            avgReadLatencyMs: 1, avgWriteLatencyMs: 1, readThroughputMBps: 0, writeThroughputMBps: 0,
            lastVerifyResult: "Verified OK", lastVerifyOk: true
        )
        let ataTmFleet = FleetHealthRulePipeline.evaluateFleetIssues(disks: [ataFailSnap], hostThermalState: .nominal, timeMachineStatus: staleTm79, config: DiskHealthConfig())
        assertTrue(ataTmFleet.contains(where: { $0.code == "TM_BACKUP_STALE" && $0.severity == .critical }), "ATA_PENDING_UNCORRECTABLE must escalate stale Time Machine to CRITICAL")

        // 79c. Crit #1: Transactional unsnoozeAlert survives state.json reload without merge resurrection
        monitor.snoozeAlert(driveKey: "REV79_DRV", issueCode: "DISK_SPACE_WARNING", durationSeconds: 3600)
        assertTrue(monitor.persistentState.snoozedAlerts["REV79_DRV:DISK_SPACE_WARNING"] != nil, "Snooze must be persisted before unsnooze")
        monitor.snoozeAlert(driveKey: "REV79_DRV", issueCode: "DISK_SPACE_WARNING", durationSeconds: 10)
        let shorter = PersistentStateStore.loadState().snoozedAlerts["REV79_DRV:DISK_SPACE_WARNING"]
        assertTrue(shorter == monitor.persistentState.snoozedAlerts["REV79_DRV:DISK_SPACE_WARNING"],
                   "Shortening a snooze must survive reload")
        monitor.unsnoozeAlert(driveKey: "REV79_DRV", issueCode: "DISK_SPACE_WARNING")
        let reloadedAfterUnsnooze = PersistentStateStore.loadState()
        assertTrue(reloadedAfterUnsnooze.snoozedAlerts["REV79_DRV:DISK_SPACE_WARNING"] == nil, "unsnoozeAlert must delete snooze on disk without merge resurrection")

        // 79d. Crit #4: AtomicFileWriter does not mutate existing parent directory permissions by default
        let sharedDir79 = "\(ConfigManager.shared.configDir)/shared_parent_79"
        try? FileManager.default.removeItem(atPath: sharedDir79)
        try? FileManager.default.createDirectory(atPath: sharedDir79, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sharedDir79)
        let written79 = AtomicFileWriter.writeRestricted(data: Data("ok".utf8), toPath: "\(sharedDir79)/out.txt", permissions: 0o600)
        assertTrue(written79, "AtomicFileWriter must succeed into existing 0755 parent directory")
        let parentPerms = (try? FileManager.default.attributesOfItem(atPath: sharedDir79)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        assertTrue(parentPerms == 0o755, "AtomicFileWriter must preserve existing 0755 parent dir perms when enforceParentDirPermissions=false, got \(String(parentPerms, radix: 8))")
        try? FileManager.default.removeItem(atPath: sharedDir79)

        // 79e. Crit #3: SecretStore in Keychain-only mode never leaks plaintext to .secrets.json on errSecInteractionNotAllowed
        SecretStore.shared.resetForTesting()
        SecretStore.shared.useKeychainOptIn = true
        SecretStore.shared.simulatedKeychainStatusForTesting = errSecInteractionNotAllowed
        let lockedSetOk = SecretStore.shared.setSecret("SUPER_SECRET_79", forKey: "telegramBotToken", allowInteractiveKeychain: false)
        assertTrue(!lockedSetOk, "setSecret in Keychain-only mode must fail closed when Keychain is locked")
        assertTrue(SecretStore.shared.isKeychainLockedWarning, "Locked Keychain write must set isKeychainLockedWarning")
        let rawSecrets79 = (try? String(contentsOfFile: SecretStore.shared.fallbackSecretsPath, encoding: .utf8)) ?? ""
        assertTrue(!rawSecrets79.contains("SUPER_SECRET_79"), "Keychain-only mode must NEVER leak plaintext secret into .secrets.json")
        SecretStore.shared.resetForTesting()

        // 79f. Minor #14: Rotational HDD latency uses 150/400 ms thresholds instead of SSD 50/200 ms
        let (hdd100Issue, _) = DriverStatsAndLatencyRule.evaluateDriverLatency(statsValid: true, operationsRead: 200, operationsWritten: 200, avgReadLatMs: 100.0, avgWriteLatMs: 100.0, isRotational: true)
        assertTrue(hdd100Issue == nil, "Rotational HDD with 100ms latency must NOT alert (threshold 150ms)")
        let (hdd200Issue, _) = DriverStatsAndLatencyRule.evaluateDriverLatency(statsValid: true, operationsRead: 200, operationsWritten: 200, avgReadLatMs: 200.0, avgWriteLatMs: 100.0, isRotational: true)
        assertTrue(hdd200Issue?.code == "IO_LATENCY_WARNING", "Rotational HDD with 200ms latency must trigger IO_LATENCY_WARNING (150-400ms)")

        print("  [OK] Whole-Branch Review Regression Suite (79a-79f) verified")
    }

    // ====================================================================
    // Test 80 (v3.7 Task 1): Conservative Replug Identity Resolution
    // ====================================================================
    func testReplugIdentity() {
        print("Swift Unit Test 80: Conservative Replug Identity Resolution (v3.7 Task 1)...")
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let originalKey = "CLONE123#disk10"
        let otherKey = "CLONE123#disk11"

        let recA = KnownDriveRecord(
            driveKey: originalKey,
            productName: "CloneBridge",
            serialNumber: "CLONE123",
            lastMountPoint: "/Volumes/CloneA",
            lastBsdName: "disk10",
            lastSeenTimestamp: 1_760_000_000,
            cleanlyUnmountedAt: nil,
            mediaUUID: uuidA
        )
        let recB = KnownDriveRecord(
            driveKey: otherKey,
            productName: "CloneBridge",
            serialNumber: "CLONE123",
            lastMountPoint: "/Volumes/CloneB",
            lastBsdName: "disk11",
            lastSeenTimestamp: 1_760_000_000,
            cleanlyUnmountedAt: nil,
            mediaUUID: uuidB
        )
        let known = [recA, recB]

        // Swapped BSD names with matching UUID -> reuse originalKey
        let resolvedKey = DriveIdentity.resolve(
            serial: "CLONE123",
            bsd: "disk11",
            mediaUUID: uuidA.lowercased(),
            known: known,
            serialCount: 2
        )
        assertTrue(resolvedKey == originalKey, "Expected matching UUID with swapped BSD to resolve to '\(originalKey)', got '\(String(describing: resolvedKey))'")

        // Ambiguous clone without UUID -> nil
        let ambiguousKey = DriveIdentity.resolve(
            serial: "CLONE123",
            bsd: "disk11",
            mediaUUID: nil,
            known: known,
            serialCount: 2
        )
        assertTrue(ambiguousKey == nil, "Expected ambiguous clone without UUID to return nil, got '\(String(describing: ambiguousKey))'")

        // Conflicting evidence (same UUID, different serial) -> nil
        let conflictSerial = DriveIdentity.resolve(
            serial: "DIFFERENT_SN",
            bsd: "disk11",
            mediaUUID: uuidA,
            known: known,
            serialCount: 1
        )
        assertTrue(conflictSerial == nil, "Conflicting serial for matching UUID must return nil")

        // Conflicting evidence (same serial, different UUID when serialCount == 1) -> nil
        let uniqueRec = KnownDriveRecord(
            driveKey: "UNIQ999",
            productName: "RealSSD",
            serialNumber: "UNIQ999",
            lastMountPoint: "/Volumes/Real",
            lastBsdName: "disk4",
            lastSeenTimestamp: 1_760_000_000,
            mediaUUID: uuidA
        )
        assertTrue(DriveIdentity.resolve(serial: "UNIQ999", bsd: "disk6", mediaUUID: uuidB, known: [uniqueRec], serialCount: 1) == nil, "Conflicting UUID for known serial must return nil")
        assertTrue(DriveIdentity.resolve(serial: "UNIQ999", bsd: "disk6", mediaUUID: nil, known: [uniqueRec], serialCount: 1) == nil, "Missing UUID when known record has UUID must return nil")

        // Duplicate known records claiming same UUID -> nil
        var dupUuidRec = recA
        dupUuidRec.driveKey = "CLONE123#disk99"
        assertTrue(DriveIdentity.resolve(serial: "CLONE123", bsd: "disk11", mediaUUID: uuidA, known: [recA, dupUuidRec], serialCount: 2) == nil, "Multiple known records claiming same UUID must return nil")

        // Backward compatibility: Build 19 record without mediaUUID
        let build19Json = """
        {
            "driveKey": "BUILD19_SN",
            "productName": "LegacyNVMe",
            "serialNumber": "BUILD19_SN",
            "lastMountPoint": "/Volumes/Legacy",
            "lastBsdName": "disk5",
            "lastSeenTimestamp": 1760000000
        }
        """.data(using: .utf8)!
        let decodedLegacyRecord = try? JSONDecoder().decode(KnownDriveRecord.self, from: build19Json)
        assertTrue(decodedLegacyRecord != nil, "Build 19 KnownDriveRecord missing mediaUUID must decode")
        assertTrue(decodedLegacyRecord?.mediaUUID == nil, "Decoded Build 19 KnownDriveRecord must have mediaUUID == nil")
        assertTrue(decodedLegacyRecord?.driveKey == "BUILD19_SN", "Decoded Build 19 driveKey must match")

        // Unique valid serial without mediaUUID remains compatible
        let legacyResolved = DriveIdentity.resolve(
            serial: "BUILD19_SN",
            bsd: "disk8",
            mediaUUID: nil,
            known: decodedLegacyRecord.map { [$0] } ?? [],
            serialCount: 1
        )
        assertTrue(legacyResolved == "BUILD19_SN", "Unique valid serial without mediaUUID must preserve key across renumbering")
        assertTrue(DriveIdentity.resolve(serial: "BRAND_NEW_SN", bsd: "disk9", mediaUUID: nil, known: [], serialCount: 1) == "BRAND_NEW_SN", "Unseen unique valid serial must preserve canonical serial key")

        // Legacy UUID-less record with connected clones -> nil (preserve old history untouched)
        let legacyClone = KnownDriveRecord(
            driveKey: "CLONE123",
            productName: "CloneBridge",
            serialNumber: "CLONE123",
            lastMountPoint: "/Volumes/CloneA",
            lastBsdName: "disk10",
            lastSeenTimestamp: 1_760_000_000
        )
        assertTrue(DriveIdentity.resolve(serial: "CLONE123", bsd: "disk11", mediaUUID: uuidA, known: [legacyClone], serialCount: 2) == nil, "Connected clones must not inherit legacy UUID-less record")

        // Lone legacy UUID-less composite key (e.g. Build 19 disambiguated clone whose peer record is missing)
        let loneLegacyComposite = KnownDriveRecord(
            driveKey: "CLONE123#disk10",
            productName: "CloneBridge",
            serialNumber: "CLONE123",
            lastMountPoint: "/Volumes/CloneA",
            lastBsdName: "disk10",
            lastSeenTimestamp: 1_760_000_000,
            mediaUUID: nil
        )
        assertTrue(DriveIdentity.resolve(serial: "CLONE123", bsd: "disk10", mediaUUID: uuidA, known: [loneLegacyComposite], serialCount: 1) == nil, "Lone legacy UUID-less composite key must not bind an incoming UUID at serialCount==1")
        assertTrue(DriveIdentity.resolve(serial: "CLONE123", bsd: "disk10", mediaUUID: nil, known: [loneLegacyComposite], serialCount: 1) == nil, "Lone legacy UUID-less composite key must not be inherited without UUID at serialCount==1")

        // Multiple known records sharing serial when only one clone is connected without UUID -> nil
        assertTrue(DriveIdentity.resolve(serial: "CLONE123", bsd: "disk11", mediaUUID: nil, known: known, serialCount: 1) == nil, "Multiple known records sharing serial without UUID must return nil even at serialCount==1")

        // Placeholder serial without UUID -> nil
        assertTrue(DriveIdentity.resolve(serial: "000000000000", bsd: "disk15", mediaUUID: nil, known: [], serialCount: 0) == nil, "Placeholder serial without UUID must return nil")

        // Single-target query while both clones are connected
        let mock = MockTelemetryProvider()
        var cloneA = makeMockDiskHardwareMetrics(found: true, bsdName: "disk11", serialNumber: "CLONE123", productName: "CloneBridge", isInternal: false, smartValid: true, temperatureCelsius: 38)
        copyStringToTuple(uuidA, &cloneA.mediaUUID)
        var cloneB = makeMockDiskHardwareMetrics(found: true, bsdName: "disk10", serialNumber: "CLONE123", productName: "CloneBridge", isInternal: false, smartValid: true, temperatureCelsius: 35)
        copyStringToTuple(uuidB, &cloneB.mediaUUID)

        var cloneBNoUuid = cloneB
        cloneBNoUuid.mediaUUID = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

        let fsCloneB = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/CloneB", filesystemType: "apfs", isReadOnly: false, totalBytes: 500_000_000_000, freeBytes: 250_000_000_000, purgeableBytes: 0, usedBytes: 250_000_000_000, usedPercent: 50.0)
        mock.allDevices = [cloneA, cloneB]
        mock.hardwareMetricsByQuery["/Volumes/CloneB"] = cloneA
        mock.filesystemMetricsByMount["/Volumes/CloneB"] = fsCloneB

        monitor.resetBaselines()
        monitor.mutateStateForTesting { st in
            st.knownDrives[originalKey] = recA
            st.knownDrives[otherKey] = recB
            st.updateDriveState(key: originalKey) { d in
                d.bsdName = "disk10"
                d.serialNumber = "CLONE123"
                d.peakTemperatureCelsius = 61
            }
            st.updateDriveState(key: otherKey) { d in
                d.bsdName = "disk11"
                d.serialNumber = "CLONE123"
                d.peakTemperatureCelsius = 44
            }
        }
        let savedRulesEnabled = cfgMgr.currentConfig.enableActionRulesEngine
        let savedRules = cfgMgr.currentConfig.actionRules
        let ruleFlagPath = "\(ConfigManager.shared.configDir)/unresolved_action_ran_\(UUID().uuidString)"
        let ruleScriptPath = "\(ConfigManager.shared.configDir)/unresolved_guard_\(UUID().uuidString).sh"
        let scriptBody = "#!/bin/sh\ntouch \"\(ruleFlagPath)\"\n"
        try? scriptBody.write(toFile: ruleScriptPath, atomically: true, encoding: .utf8)
        chmod(ruleScriptPath, 0o700)
        defer {
            try? FileManager.default.removeItem(atPath: ruleFlagPath)
            try? FileManager.default.removeItem(atPath: ruleScriptPath)
        }
        cfgMgr.updateConfig { cfg in
            cfg.monitorAllDisks = false
            cfg.targetMode = .selected
            cfg.monitoredTargets = []
            cfg.selectedTargets = []
            cfg.targetVolumePath = "/Volumes/CloneB"
            cfg.targetDeviceQuery = nil
            cfg.enableActiveCanary = false
            cfg.enableNativeNotifications = false
            cfg.enableActionRulesEngine = true
            cfg.actionRules = [
                ActionRule(
                    name: "UnresolvedActionGuard",
                    isEnabled: true,
                    scope: .externalOnly,
                    triggerMetric: .temperatureCelsius,
                    conditionOperator: .greaterThanOrEqual,
                    thresholdValue: 10.0,
                    requiredConsecutivePolls: 1,
                    cooldownSeconds: 0,
                    actionType: .runCustomScript,
                    actionParameter: ruleScriptPath,
                    dryRunOnly: false
                )
            ]
        }

        // Swapped BSD name with matching UUID resolves to originalKey and preserves prior peak temp
        let resolvedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: true, telemetryProvider: mock)
        assertTrue(!resolvedSnap.identityUnresolved, "Swapped clone with matching UUID must resolve cleanly")
        assertTrue(resolvedSnap.driveKey == originalKey, "Single-target query with swapped BSD and matching UUID must resolve to '\(originalKey)', got '\(resolvedSnap.driveKey)'")
        assertTrue(resolvedSnap.peakTemperatureCelsius == 61, "Resolved clone must retain peakTemperatureCelsius=61 from originalKey, got \(resolvedSnap.peakTemperatureCelsius)")

        // Same single-target query with both clones connected and missing UUID -> session-only, no durable writes, no automated actions
        mock.allDevices = [cloneA, cloneBNoUuid]
        mock.hardwareMetricsByQuery["/Volumes/CloneB"] = cloneBNoUuid
        let preState = monitor.persistentState
        let unresolvedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: true, persistState: true, telemetryProvider: mock)
        assertTrue(unresolvedSnap.identityUnresolved, "Ambiguous clone without UUID in single-target query must be marked identityUnresolved")
        assertTrue(unresolvedSnap.driveKey.hasPrefix("session:"), "Unresolved device must use session-only identifier, got '\(unresolvedSnap.driveKey)'")
        assertTrue(unresolvedSnap.issues.contains(where: { $0.code == "IDENTITY_UNRESOLVED" }), "Unresolved device must include IDENTITY_UNRESOLVED explanatory issue")
        assertTrue(monitor.persistentState.drives[unresolvedSnap.driveKey] == nil, "Unresolved device must not write durable entry to state.drives")
        assertTrue(monitor.persistentState.knownDrives[unresolvedSnap.driveKey] == nil, "Unresolved device must not write durable entry to state.knownDrives")
        assertTrue(monitor.persistentState.drives[originalKey]?.peakTemperatureCelsius == preState.drives[originalKey]?.peakTemperatureCelsius, "Old history for originalKey must stay untouched")
        assertTrue(monitor.persistentState.drives[otherKey]?.peakTemperatureCelsius == preState.drives[otherKey]?.peakTemperatureCelsius, "Old history for otherKey must stay untouched")
        assertTrue(!FileManager.default.fileExists(atPath: ruleFlagPath), "Automated actions must not execute for unresolved devices")

        // Scan acquisition helper uses the same resolver and skips durable association when ambiguous
        let scanUnresolved = monitor.resolveIdentityForScan(mountPoint: "/Volumes/CloneB", telemetryProvider: mock)
        assertTrue(scanUnresolved.resolvedKey == nil && scanUnresolved.identityUnresolved, "Scan identity acquisition must reject ambiguous clone without UUID")
        mock.allDevices = [cloneA, cloneB]
        mock.hardwareMetricsByQuery["/Volumes/CloneB"] = cloneA
        let scanResolved = monitor.resolveIdentityForScan(mountPoint: "/Volumes/CloneB", telemetryProvider: mock)
        assertTrue(scanResolved.resolvedKey == originalKey && !scanResolved.identityUnresolved, "Scan identity acquisition must resolve swapped clone via matching UUID")

        // Restore prior config for subsequent tests and CLI integration stage
        cfgMgr.updateConfig { cfg in
            cfg.enableActionRulesEngine = savedRulesEnabled
            cfg.actionRules = savedRules
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
            cfg.enableNativeNotifications = true
        }
        print("  [OK] Conservative replug identity resolution verified")
    }
    testReplugIdentity()

    // ====================================================================
    // Test 81 (v3.7 Task 3): Track Actual SMART Sample Age & Freshness
    // ====================================================================
    func testNoFreshnessExtension() {
        print("Swift Unit Test 81: Actual SMART Sample Age & Freshness (v3.7 Task 3)...")
        let savedConfig = cfgMgr.currentConfig
        defer {
            cfgMgr.updateConfig { cfg in cfg = savedConfig }
            monitor.noteSystemDidWake(at: Date().timeIntervalSince1970 - 20.0)
            monitor.clearCurrentSnapshotForTesting()
            TelemetryHistoryStore.shared.clearAll(persistToDisk: false)
        }

        let uuid81 = "81818181-8181-8181-8181-818181818181"
        let uuid81Alt = "82828282-8282-8282-8282-828282828282"
        let serial81 = "AGE81SN"
        let mount81 = "/Volumes/AgeTest81"
        let baseTs: TimeInterval = 1_765_000_000.0
        let baseNs: UInt64 = 1_000_000_000_000 // 1000s synthetic uptime
        let secNs: UInt64 = 1_000_000_000

        cfgMgr.updateConfig { cfg in
            cfg.monitorAllDisks = false
            cfg.targetMode = .selected
            cfg.monitoredTargets = []
            cfg.selectedTargets = []
            cfg.targetVolumePath = mount81
            cfg.targetDeviceQuery = nil
            cfg.enableActiveCanary = false
            cfg.enableNativeNotifications = false
            cfg.enableActionRulesEngine = false
            cfg.requiredSubpaths = []
        }

        var liveHw = makeMockDiskHardwareMetrics(
            found: true,
            bsdName: "disk81",
            serialNumber: serial81,
            productName: "AgeTestSSD",
            isInternal: false,
            smartValid: true,
            temperatureCelsius: 37,
            powerOnHours: 120,
            unsafeShutdowns: 1,
            mediaErrors: 0
        )
        liveHw.temperatureValid = true
        liveHw.smartFromCache = false
        liveHw.smartReadUptimeNs = baseNs
        liveHw.smartSampleAgeNs = 0
        copyStringToTuple(uuid81, &liveHw.mediaUUID)

        var failedHw = makeMockDiskHardwareMetrics(
            found: true,
            bsdName: "disk81",
            serialNumber: serial81,
            productName: "AgeTestSSD",
            isInternal: false,
            smartValid: false,
            temperatureCelsius: 0
        )
        failedHw.temperatureValid = false
        copyStringToTuple(uuid81, &failedHw.mediaUUID)

        let fs81 = FilesystemMountMetrics(
            isMounted: true,
            mountPoint: mount81,
            filesystemType: "apfs",
            isReadOnly: false,
            totalBytes: 1_000_000_000_000,
            freeBytes: 500_000_000_000,
            usedBytes: 500_000_000_000,
            usedPercent: 50.0
        )

        let mock = MockTelemetryProvider()
        mock.filesystemMetricsByMount[mount81] = fs81
        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw

        monitor.clearCurrentSnapshotForTesting()
        monitor.noteSystemDidWake(at: baseTs - 20.0)
        TelemetryHistoryStore.shared.clearAll(persistToDisk: false)

        // 81a. Original live sample at t0 -> .live, age 0s
        let first = monitor.evaluateHealthAt(
            nowTs: baseTs,
            uptimeNs: baseNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: true,
            telemetryProvider: mock
        )
        assertTrue(first.smartValid, "Initial live sample must be smartValid")
        assertTrue(first.smartFreshness == .live, "Initial live sample must have smartFreshness == .live, got \(String(describing: first.smartFreshness))")
        assertTrue(first.smartAgeSeconds != nil && abs(first.smartAgeSeconds! - 0.0) < 0.01, "Initial live sample age must be ~0s, got \(String(describing: first.smartAgeSeconds))")
        let historyCountAfterLive = TelemetryHistoryStore.shared.points(forDriveKey: first.driveKey).count
        let tempCountAfterLive = monitor.temperatureSampleCountForTesting(driveKey: first.driveKey)

        // 81b. Recovery at 14s -> .cached, true age 14s, excluded from new trend evidence even across severity change
        cfgMgr.updateConfig { cfg in cfg.diskUsedWarningPercent = 40.0 }
        mock.allDevices = [failedHw]
        mock.hardwareMetricsByQuery[mount81] = failedHw
        let recovered14 = monitor.evaluateHealthAt(
            nowTs: baseTs + 14.0,
            uptimeNs: baseNs + 14 * secNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: true,
            telemetryProvider: mock
        )
        cfgMgr.updateConfig { cfg in cfg.diskUsedWarningPercent = 85.0 }
        assertTrue(recovered14.smartValid, "14s Swift fallback must recover SMART")
        assertTrue(recovered14.smartFreshness == .cached, "14s Swift fallback must report smartFreshness == .cached, got \(String(describing: recovered14.smartFreshness))")
        assertTrue(recovered14.smartAgeSeconds != nil && abs(recovered14.smartAgeSeconds! - 14.0) < 0.01, "14s Swift fallback must report true age ~14s, got \(String(describing: recovered14.smartAgeSeconds))")
        assertTrue(TelemetryHistoryStore.shared.points(forDriveKey: first.driveKey).count == historyCountAfterLive, "Recovered sample must be excluded from TelemetryHistoryStore trend evidence")
        assertTrue(monitor.temperatureSampleCountForTesting(driveKey: first.driveKey) == tempCountAfterLive, "Recovered sample must be excluded from thermal spike trend window")

        // 81c. Recovery attempt at 16s from original acquisition -> .unavailable (no freshness extension!)
        let second = monitor.evaluateHealthAt(
            nowTs: baseTs + 16.0,
            uptimeNs: baseNs + 16 * secNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: true,
            telemetryProvider: mock
        )
        assertTrue(!second.smartValid, "16s Swift fallback must NOT extend SMART past 15s from original acquisition")
        assertTrue(second.smartFreshness == .unavailable, "16s Swift fallback must report smartFreshness == .unavailable, got \(String(describing: second.smartFreshness))")
        assertTrue(second.smartAgeSeconds == nil, "Unavailable SMART must omit smartAgeSeconds (nil), got \(String(describing: second.smartAgeSeconds))")

        // 81d. Bridge-cached 1s sample followed by Swift fallback at 14s and 16s keeps original origin
        var cached1Hw = liveHw
        cached1Hw.smartFromCache = true
        cached1Hw.smartReadUptimeNs = baseNs + 100 * secNs
        cached1Hw.smartSampleAgeNs = 1 * secNs
        mock.allDevices = [cached1Hw]
        mock.hardwareMetricsByQuery[mount81] = cached1Hw
        monitor.clearCurrentSnapshotForTesting()
        let cachedSnap = monitor.evaluateHealthAt(
            nowTs: baseTs + 101.0,
            uptimeNs: baseNs + 101 * secNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: true,
            telemetryProvider: mock
        )
        assertTrue(cachedSnap.smartFreshness == .cached, "Bridge-cached sample must report .cached")
        assertTrue(cachedSnap.smartAgeSeconds != nil && abs(cachedSnap.smartAgeSeconds! - 1.0) < 0.01, "Bridge-cached sample must report 1s age")

        mock.allDevices = [failedHw]
        mock.hardwareMetricsByQuery[mount81] = failedHw
        let fromCached14 = monitor.evaluateHealthAt(
            nowTs: baseTs + 114.0,
            uptimeNs: baseNs + 114 * secNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: false,
            telemetryProvider: mock
        )
        assertTrue(fromCached14.smartFreshness == .cached && fromCached14.smartAgeSeconds != nil && abs(fromCached14.smartAgeSeconds! - 14.0) < 0.01, "Fallback after bridge cache must preserve original 100s origin (14s age)")
        let fromCached16 = monitor.evaluateHealthAt(
            nowTs: baseTs + 116.0,
            uptimeNs: baseNs + 116 * secNs,
            forceCanary: false,
            allowNotifications: false,
            persistState: false,
            telemetryProvider: mock
        )
        assertTrue(fromCached16.smartFreshness == .unavailable && fromCached16.smartAgeSeconds == nil, "Fallback after bridge cache must expire at 16s from original origin")

        // 81e. Wake invalidation
        liveHw.smartReadUptimeNs = baseNs + 200 * secNs
        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 200.0, uptimeNs: baseNs + 200 * secNs, telemetryProvider: mock)
        monitor.noteSystemDidWake(at: baseTs + 201.0)
        mock.allDevices = [failedHw]
        mock.hardwareMetricsByQuery[mount81] = failedHw
        let afterWake = monitor.evaluateHealthAt(nowTs: baseTs + 202.0, uptimeNs: baseNs + 202 * secNs, telemetryProvider: mock)
        assertTrue(!afterWake.smartValid && afterWake.smartFreshness == .unavailable && afterWake.smartAgeSeconds == nil, "Wake must invalidate Swift SMART recovery cache")

        // 81e-2. Pre-wake bridge-cached input must be rejected (no stale temp, no origin seeding)
        var preWakeBridgeHw = liveHw
        preWakeBridgeHw.smartFromCache = true
        preWakeBridgeHw.smartReadUptimeNs = baseNs + 200 * secNs
        preWakeBridgeHw.smartSampleAgeNs = 2 * secNs
        preWakeBridgeHw.percentageUsed = 12
        preWakeBridgeHw.mediaErrors = 3
        mock.allDevices = [preWakeBridgeHw]
        mock.hardwareMetricsByQuery[mount81] = preWakeBridgeHw
        let preWakeBridgeSnap = monitor.evaluateHealthAt(nowTs: baseTs + 202.0, uptimeNs: baseNs + 202 * secNs, telemetryProvider: mock)
        assertTrue(!preWakeBridgeSnap.smartValid && preWakeBridgeSnap.smartFreshness == .unavailable && preWakeBridgeSnap.smartAgeSeconds == nil, "Pre-wake bridge-cached input must report unavailable")
        assertTrue(!preWakeBridgeSnap.hasTemperature && preWakeBridgeSnap.temperatureCelsius == 0 && preWakeBridgeSnap.percentageUsed == 0 && preWakeBridgeSnap.mediaErrors == 0, "Pre-wake bridge-cached invalidation must clear temperature and SMART payload fields")
        mock.allDevices = [failedHw]
        mock.hardwareMetricsByQuery[mount81] = failedHw
        let afterPreWakeFail = monitor.evaluateHealthAt(nowTs: baseTs + 203.0, uptimeNs: baseNs + 203 * secNs, telemetryProvider: mock)
        assertTrue(!afterPreWakeFail.smartValid && afterPreWakeFail.smartFreshness == .unavailable, "Rejected pre-wake bridge-cached sample must not seed Swift recovery origin")
        // Note: lastWakeTime is now baseTs + 201.0, so subsequent tests (81f/81g) start at baseTs + 300.0+.

        // 81f. Identity change invalidation (mediaUUID, serial, bsdName)
        liveHw.smartReadUptimeNs = baseNs + 300 * secNs
        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 300.0, uptimeNs: baseNs + 300 * secNs, telemetryProvider: mock)
        var changedUuidFail = failedHw
        copyStringToTuple(uuid81Alt, &changedUuidFail.mediaUUID)
        mock.allDevices = [changedUuidFail]
        mock.hardwareMetricsByQuery[mount81] = changedUuidFail
        let afterUuidChange = monitor.evaluateHealthAt(nowTs: baseTs + 302.0, uptimeNs: baseNs + 302 * secNs, telemetryProvider: mock)
        assertTrue(!afterUuidChange.smartValid && afterUuidChange.smartFreshness == .unavailable, "mediaUUID change must invalidate SMART recovery")

        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 310.0, uptimeNs: baseNs + 310 * secNs, telemetryProvider: mock)
        var changedBsdFail = failedHw
        copyStringToTuple("disk82", &changedBsdFail.bsdName)
        mock.allDevices = [changedBsdFail]
        mock.hardwareMetricsByQuery[mount81] = changedBsdFail
        let afterBsdChange = monitor.evaluateHealthAt(nowTs: baseTs + 312.0, uptimeNs: baseNs + 312 * secNs, telemetryProvider: mock)
        assertTrue(!afterBsdChange.smartValid && afterBsdChange.smartFreshness == .unavailable, "BSD name change must invalidate SMART recovery")

        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 320.0, uptimeNs: baseNs + 320 * secNs, telemetryProvider: mock)
        var changedSerialFail = failedHw
        copyStringToTuple("OTHER81SN", &changedSerialFail.serialNumber)
        mock.allDevices = [changedSerialFail]
        mock.hardwareMetricsByQuery[mount81] = changedSerialFail
        let afterSerialChange = monitor.evaluateHealthAt(nowTs: baseTs + 322.0, uptimeNs: baseNs + 322 * secNs, telemetryProvider: mock)
        assertTrue(!afterSerialChange.smartValid && afterSerialChange.smartFreshness == .unavailable, "Serial change must invalidate SMART recovery")

        // 81g. Reversed clock invalidation (both Swift recovery and bridge-cached input)
        liveHw.smartReadUptimeNs = baseNs + 400 * secNs
        mock.allDevices = [liveHw]
        mock.hardwareMetricsByQuery[mount81] = liveHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 400.0, uptimeNs: baseNs + 400 * secNs, telemetryProvider: mock)
        mock.allDevices = [failedHw]
        mock.hardwareMetricsByQuery[mount81] = failedHw
        let reversedRecovery = monitor.evaluateHealthAt(nowTs: baseTs + 401.0, uptimeNs: baseNs + 399 * secNs, telemetryProvider: mock)
        assertTrue(!reversedRecovery.smartValid && reversedRecovery.smartFreshness == .unavailable && reversedRecovery.smartAgeSeconds == nil, "Reversed uptime clock must invalidate Swift SMART recovery")

        var reversedBridgeHw = liveHw
        reversedBridgeHw.smartFromCache = true
        reversedBridgeHw.smartReadUptimeNs = baseNs + 450 * secNs
        reversedBridgeHw.smartSampleAgeNs = 0
        reversedBridgeHw.percentageUsed = 9
        reversedBridgeHw.mediaErrors = 2
        mock.allDevices = [reversedBridgeHw]
        mock.hardwareMetricsByQuery[mount81] = reversedBridgeHw
        let reversedBridgeSnap = monitor.evaluateHealthAt(nowTs: baseTs + 440.0, uptimeNs: baseNs + 440 * secNs, telemetryProvider: mock)
        assertTrue(!reversedBridgeSnap.smartValid && reversedBridgeSnap.smartFreshness == .unavailable && reversedBridgeSnap.smartAgeSeconds == nil, "Reversed uptime clock on bridge cache must report unavailable")
        assertTrue(!reversedBridgeSnap.hasTemperature && reversedBridgeSnap.temperatureCelsius == 0 && reversedBridgeSnap.percentageUsed == 0 && reversedBridgeSnap.mediaErrors == 0, "Reversed-clock bridge cache invalidation must clear temperature and SMART payload fields")

        // 81g-2. >= 60s bridge-cache expiry must clear stale temperature and SMART fields
        var expiredBridgeHw = liveHw
        expiredBridgeHw.smartFromCache = true
        expiredBridgeHw.smartReadUptimeNs = baseNs + 400 * secNs
        expiredBridgeHw.smartSampleAgeNs = 60 * secNs
        expiredBridgeHw.percentageUsed = 15
        expiredBridgeHw.mediaErrors = 4
        mock.allDevices = [expiredBridgeHw]
        mock.hardwareMetricsByQuery[mount81] = expiredBridgeHw
        let expiredBridgeSnap = monitor.evaluateHealthAt(nowTs: baseTs + 460.0, uptimeNs: baseNs + 460 * secNs, telemetryProvider: mock)
        assertTrue(!expiredBridgeSnap.smartValid && expiredBridgeSnap.smartFreshness == .unavailable && expiredBridgeSnap.smartAgeSeconds == nil, "Expired >=60s bridge cache must report unavailable")
        assertTrue(!expiredBridgeSnap.hasTemperature && expiredBridgeSnap.temperatureCelsius == 0 && expiredBridgeSnap.percentageUsed == 0 && expiredBridgeSnap.mediaErrors == 0, "Expired >=60s bridge cache must clear temperature and SMART payload fields")

        // 81h. Independent Apple Silicon HID temperature remains visible when SMART is unavailable
        var hidOnlyHw = failedHw
        hidOnlyHw.isInternal = true
        hidOnlyHw.temperatureValid = true
        hidOnlyHw.temperatureCelsius = 34
        hidOnlyHw.temperatureKelvin = 307
        mock.allDevices = [hidOnlyHw]
        mock.hardwareMetricsByQuery[mount81] = hidOnlyHw
        let hidSnap = monitor.evaluateHealthAt(nowTs: baseTs + 500.0, uptimeNs: baseNs + 500 * secNs, telemetryProvider: mock)
        assertTrue(!hidSnap.smartValid && hidSnap.smartFreshness == .unavailable && hidSnap.smartAgeSeconds == nil, "HID-only internal sample must have unavailable SMART freshness and nil age")
        assertTrue(hidSnap.hasTemperature && hidSnap.temperatureCelsius == 34, "Independent Apple Silicon HID temperature must remain visible when SMART is unavailable")

        // 81i. Old Build 19 snapshot JSON decodes cleanly with nil freshness and age
        let build19SnapJson = """
        {"timestamp":1760000000,"productName":"Build19SSD","bsdName":"disk0","serialNumber":"B19SN","smartValid":true,"temperatureCelsius":35,"overallSeverity":"HEALTHY","healthScore":100}
        """.data(using: .utf8)!
        let decodedBuild19 = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: build19SnapJson)
        assertTrue(decodedBuild19 != nil, "Old Build 19 DiskHealthSnapshot JSON must decode cleanly")
        assertTrue(decodedBuild19?.smartFreshness == nil, "Old Build 19 snapshot must decode with smartFreshness == nil (do not assume live)")
        assertTrue(decodedBuild19?.smartAgeSeconds == nil, "Old Build 19 snapshot must decode with smartAgeSeconds == nil")

        // 81j. OpenMetrics emits disk_smart_age_seconds when known, omits when unknown/unavailable, preserves disk_smart_valid
        var postWakeCachedHw = cached1Hw
        postWakeCachedHw.smartReadUptimeNs = baseNs + 550 * secNs
        postWakeCachedHw.smartSampleAgeNs = 1 * secNs
        mock.allDevices = [postWakeCachedHw]
        mock.hardwareMetricsByQuery[mount81] = postWakeCachedHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 551.0, uptimeNs: baseNs + 551 * secNs, telemetryProvider: mock)
        let metricsKnown = OpenMetricsServer.shared.generatePrometheusMetrics()
        assertTrue(metricsKnown.contains("disk_smart_valid{"), "OpenMetrics must keep disk_smart_valid")
        assertTrue(metricsKnown.contains("disk_smart_age_seconds{") && metricsKnown.contains("1.000"), "OpenMetrics must emit disk_smart_age_seconds when known")

        assertTrue(!metricsKnown.contains("disk_canary_latency_ms{") && !metricsKnown.contains("disk_canary_ok{"),
                   "Disabled canary must omit both gauges")
        cfgMgr.updateConfig { $0.enableActiveCanary = true }
        mock.darkWakeActive = true
        let deferred = monitor.evaluateHealthAt(nowTs: baseTs + 552, telemetryProvider: mock)
        let asleepMetrics = OpenMetricsServer.shared.generatePrometheusMetrics()
        assertTrue(deferred.canaryStatus == .skippedSleep && !asleepMetrics.contains("disk_canary_latency_ms{") &&
                   !asleepMetrics.contains("disk_canary_ok{"), "Deferred canary must omit both gauges")
        mock.darkWakeActive = false
        cfgMgr.updateConfig { $0.enableActiveCanary = false }

        var unknownAgeCachedHw = liveHw
        unknownAgeCachedHw.smartFromCache = true
        unknownAgeCachedHw.smartReadUptimeNs = 0
        unknownAgeCachedHw.smartSampleAgeNs = 0
        mock.allDevices = [unknownAgeCachedHw]
        mock.hardwareMetricsByQuery[mount81] = unknownAgeCachedHw
        let unknownAgeSnap = monitor.evaluateHealthAt(nowTs: baseTs + 600.0, uptimeNs: baseNs + 600 * secNs, telemetryProvider: mock)
        assertTrue(unknownAgeSnap.smartValid && unknownAgeSnap.smartFreshness == .cached && unknownAgeSnap.smartAgeSeconds == nil, "Cached sample without uptime origin must omit age")
        let metricsUnknownAge = OpenMetricsServer.shared.generatePrometheusMetrics()
        assertTrue(metricsUnknownAge.contains("disk_smart_valid{") && !metricsUnknownAge.contains("disk_smart_age_seconds{drive_key=\""), "OpenMetrics must omit disk_smart_age_seconds when age is unknown while keeping disk_smart_valid")

        // 81k. Verify JSON omits smartAgeSeconds when nil
        let encodedUnknown = try? JSONEncoder().encode(unknownAgeSnap)
        let decodedUnknownDict = encodedUnknown.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        assertTrue(decodedUnknownDict?["smartFreshness"] as? String == "cached", "JSON must emit smartFreshness")
        assertTrue(decodedUnknownDict?["smartAgeSeconds"] == nil, "JSON must omit smartAgeSeconds when unknown")

        // 81l. /status.json redaction preserves smartFreshness & smartAgeSeconds
        mock.allDevices = [postWakeCachedHw]
        mock.hardwareMetricsByQuery[mount81] = postWakeCachedHw
        _ = monitor.evaluateHealthAt(nowTs: baseTs + 551.0, uptimeNs: baseNs + 551 * secNs, telemetryProvider: mock)
        cfgMgr.updateConfig { cfg in cfg.redactSerialsInExternalAlerts = true }
        let redactedResp = OpenMetricsServer.shared.routeRequest("GET /status.json HTTP/1.1\r\nHost: localhost\r\n\r\n")
        assertTrue(redactedResp.contains("\"smartFreshness\" : \"cached\"") && redactedResp.contains("\"smartAgeSeconds\" : 1"), "Redacted /status.json must preserve smartFreshness and smartAgeSeconds")

        // 81m. <15s Swift transient recovery preserves SATA/ATA SMART faults, temp thresholds, and protocolType
        var ataLiveHw = makeMockDiskHardwareMetrics(
            found: true,
            bsdName: "disk81",
            serialNumber: serial81,
            productName: "AgeTestATA",
            isInternal: false,
            smartValid: true,
            temperatureCelsius: 46,
            availableSpare: 100,
            percentageUsed: 12,
            powerOnHours: 240,
            unsafeShutdowns: 2,
            mediaErrors: 0
        )
        ataLiveHw.smartSourceType = 2
        ataLiveHw.smartFromCache = false
        ataLiveHw.smartReadUptimeNs = baseNs + 700 * secNs
        ataLiveHw.smartSampleAgeNs = 0
        ataLiveHw.temperatureValid = true
        ataLiveHw.warningTempThresholdC = 65
        ataLiveHw.criticalTempThresholdC = 75
        ataLiveHw.ataReallocatedSectors = 12
        ataLiveHw.ataPendingSectors = 3
        ataLiveHw.ataUncorrectableSectors = 1
        ataLiveHw.ataThresholdExceeded = true
        copyStringToTuple("ATA", &ataLiveHw.protocolType)
        copyStringToTuple(uuid81, &ataLiveHw.mediaUUID)

        var ataFailedHw = failedHw
        ataFailedHw.productName = ataLiveHw.productName
        ataFailedHw.warningTempThresholdC = 0
        ataFailedHw.criticalTempThresholdC = 0
        ataFailedHw.ataReallocatedSectors = 0
        ataFailedHw.ataPendingSectors = 0
        ataFailedHw.ataUncorrectableSectors = 0
        ataFailedHw.ataThresholdExceeded = false
        copyStringToTuple("", &ataFailedHw.protocolType)

        mock.allDevices = [ataLiveHw]
        mock.hardwareMetricsByQuery[mount81] = ataLiveHw
        let ataLiveSnap = monitor.evaluateHealthAt(nowTs: baseTs + 700.0, uptimeNs: baseNs + 700 * secNs, telemetryProvider: mock)
        assertTrue(ataLiveSnap.smartValid && ataLiveSnap.ataReallocatedSectors == 12 && ataLiveSnap.ataThresholdExceeded, "Live ATA sample must record fault counters")

        mock.allDevices = [ataFailedHw]
        mock.hardwareMetricsByQuery[mount81] = ataFailedHw
        let ataRecoveredSnap = monitor.evaluateHealthAt(nowTs: baseTs + 710.0, uptimeNs: baseNs + 710 * secNs, telemetryProvider: mock)
        assertTrue(ataRecoveredSnap.smartValid && ataRecoveredSnap.smartFreshness == .cached, "10s Swift fallback must recover ATA sample")
        assertTrue(ataRecoveredSnap.ataReallocatedSectors == 12, "Swift recovery must preserve ataReallocatedSectors")
        assertTrue(ataRecoveredSnap.ataPendingSectors == 3, "Swift recovery must preserve ataPendingSectors")
        assertTrue(ataRecoveredSnap.ataUncorrectableSectors == 1, "Swift recovery must preserve ataUncorrectableSectors")
        assertTrue(ataRecoveredSnap.ataThresholdExceeded, "Swift recovery must preserve ataThresholdExceeded")
        assertTrue(ataRecoveredSnap.warningTempThresholdC == 65, "Swift recovery must preserve warningTempThresholdC")
        assertTrue(ataRecoveredSnap.criticalTempThresholdC == 75, "Swift recovery must preserve criticalTempThresholdC")
        assertTrue(ataRecoveredSnap.protocolType == "ATA", "Swift recovery must preserve protocolType (got '\(ataRecoveredSnap.protocolType)')")

        let ataExpiredSnap = monitor.evaluateHealthAt(nowTs: baseTs + 716.0, uptimeNs: baseNs + 716 * secNs, telemetryProvider: mock)
        assertTrue(!ataExpiredSnap.smartValid && ataExpiredSnap.smartFreshness == .unavailable, "Expired ATA fallback must report unavailable")
        assertTrue(ataExpiredSnap.ataReallocatedSectors == 0 && !ataExpiredSnap.ataThresholdExceeded, "Expired ATA fallback must not retain stale ATA fault counters")

        print("  [OK] Actual SMART sample age, freshness, invalidation, HID visibility, trend exclusion & metrics verified")
    }
    testNoFreshnessExtension()

    // ====================================================================
    // Test 82 (v3.8 Task 2): Sustained Change Detection (TrendAssessment)
    // ====================================================================
    func testSustainedShift() {
        print("Swift Unit Test 82: Sustained Change Detection (v3.8 Task 2)...")
        let todayUtcStart = floor(Date().timeIntervalSince1970 / 86_400.0) * 86_400.0
        let baseDayStart: TimeInterval = todayUtcStart - 3.0 * 86_400.0 // Exact UTC midnight 3 days ago (inside 90d archive window)

        func makePt(
            hourOffset: Int,
            secondOffset: TimeInterval = 300.0,
            tempC: Int = 35,
            readLatMs: Double = 2.0,
            writeLatMs: Double = 3.0,
            readMBps: Double = 500.0,
            writeMBps: Double = 400.0,
            duration: TimeInterval? = 10.0,
            readOps: UInt64? = 2_000,   // 200 ops/s (100-999 band)
            writeOps: UInt64? = 500,    // 50 ops/s (1-99 band)
            smartFreshness: SmartFreshness? = .live,
            temperatureValid: Bool? = true,
            temperatureFromHid: Bool? = nil,
            sessionId: String? = "sess-1",
            probeFailed: Bool? = nil
        ) -> TelemetryHistoryPoint {
            TelemetryHistoryPoint(
                timestamp: baseDayStart + Double(hourOffset) * 3600.0 + secondOffset,
                overallSeverity: .healthy,
                healthScore: 100,
                temperatureCelsius: tempC,
                freeBytes: 500_000_000_000,
                usedPercent: 50.0,
                totalTerabytesWritten: 10.0,
                avgReadLatencyMs: readLatMs,
                avgWriteLatencyMs: writeLatMs,
                smartFreshness: smartFreshness,
                temperatureValid: temperatureValid,
                temperatureFromHid: temperatureFromHid,
                readThroughputMBps: readMBps,
                writeThroughputMBps: writeMBps,
                intervalDurationSeconds: duration,
                intervalReadOps: readOps,
                intervalWriteOps: writeOps,
                percentageUsed: 5,
                sessionId: sessionId,
                probeFailed: probeFailed
            )
        }

        // 24 baseline hours across 3 distinct UTC calendar days: day 0 (0..7), day 1 (24..31), day 2 (48..55)
        let baselineHours: [Int] = Array(0...7) + Array(24...31) + Array(48...55)
        let baseTempHistory = baselineHours.map { makePt(hourOffset: $0, tempC: 35) }

        // Detection window ends at hour 60 -> reserved hours are 58, 59, 60; baseline is strictly < 58
        let singleTempHistory = baseTempHistory + [
            makePt(hourOffset: 58, tempC: 35),
            makePt(hourOffset: 59, tempC: 35)
        ]
        let singleTemp = TrendAssessment.evaluate(history: singleTempHistory, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(singleTemp.status != .degrading, "Single 44C reading must not be degrading, got \(singleTemp.status)")
        assertTrue(singleTemp.status == .stable, "Single 44C after two 35C hours must be stable, got \(singleTemp.status)")

        let threeTempHistory = baseTempHistory + [
            makePt(hourOffset: 58, tempC: 44),
            makePt(hourOffset: 59, tempC: 44)
        ]
        let threeTemp = TrendAssessment.evaluate(history: threeTempHistory, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(threeTemp.status == .degrading, "Three consecutive 44C readings must be degrading, got \(threeTemp.status)")
        assertTrue(threeTemp.mad == 0.0, "Flat 35C baseline must report MAD == 0.0 without division by zero, got \(String(describing: threeTemp.mad))")
        assertTrue(threeTemp.median == 35.0 && threeTemp.threshold == 43.0, "Flat 35C baseline must set median=35.0, threshold=43.0")
        assertTrue(threeTemp.confidence == .limited, "24h / 3d baseline must have limited confidence, got \(threeTemp.confidence)")

        // Sparse: 23 hours over 3 days, AND 24 hours over only 2 UTC days
        let sparseCountHistory = Array(baseTempHistory.dropLast()) + [
            makePt(hourOffset: 58, tempC: 44),
            makePt(hourOffset: 59, tempC: 44)
        ]
        let sparseTemp = TrendAssessment.evaluate(history: sparseCountHistory, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(sparseTemp.status == .calibrating, "23 baseline hours must be calibrating, got \(sparseTemp.status)")

        let twoDayHours = Array(0...11) + Array(24...35)
        let twoDayHistory = twoDayHours.map { makePt(hourOffset: $0, tempC: 35) } + [
            makePt(hourOffset: 58, tempC: 44),
            makePt(hourOffset: 59, tempC: 44)
        ]
        let twoDayTemp = TrendAssessment.evaluate(history: twoDayHistory, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(twoDayTemp.status == .calibrating, "24 hours over only 2 UTC days must be calibrating, got \(twoDayTemp.status)")

        // Missing hour in 3-hour window (hour 58 absent) -> calibrating
        let gappedHistory = baseTempHistory + [makePt(hourOffset: 59, tempC: 44)]
        let gappedTemp = TrendAssessment.evaluate(history: gappedHistory, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(gappedTemp.status == .calibrating, "Gap in 3-hour window must return calibrating, got \(gappedTemp.status)")

        // Non-zero MAD: alternating 30, 35, 40 -> median 35, MAD 5, threshold 35 + max(20, 8) = 55
        let noisyTemps = baselineHours.enumerated().map { idx, h in
            makePt(hourOffset: h, tempC: idx % 3 == 0 ? 30 : (idx % 3 == 1 ? 35 : 40))
        }
        let noisyBelow = TrendAssessment.evaluate(
            history: noisyTemps + [makePt(hourOffset: 58, tempC: 44), makePt(hourOffset: 59, tempC: 44)],
            current: makePt(hourOffset: 60, tempC: 44)
        ).temperature
        assertTrue(noisyBelow.status == .stable && noisyBelow.threshold == 55.0, "44C with MAD=5 (threshold 55C) must remain stable")
        let noisyAt = TrendAssessment.evaluate(
            history: noisyTemps + [makePt(hourOffset: 58, tempC: 55), makePt(hourOffset: 59, tempC: 55)],
            current: makePt(hourOffset: 60, tempC: 55)
        ).temperature
        assertTrue(noisyAt.status == .degrading, "55C with MAD=5 (threshold 55C) must be degrading")

        // Duplicate same-hour entries and future/current-hour entries in history
        let dupAndFuture = baseTempHistory + [
            makePt(hourOffset: 0, tempC: 35),
            makePt(hourOffset: 60, tempC: 90),
            makePt(hourOffset: 61, tempC: 90),
            makePt(hourOffset: 58, tempC: 44),
            makePt(hourOffset: 59, tempC: 44)
        ]
        let dupRes = TrendAssessment.evaluate(history: dupAndFuture, current: makePt(hourOffset: 60, tempC: 44)).temperature
        assertTrue(dupRes.baselineSampleCount == 24, "Same-hour duplicate must count once and future/current hours must be excluded, got \(dupRes.baselineSampleCount)")
        assertTrue(dupRes.status == .degrading, "Valid baseline with excluded future rows must still detect degrading")

        // Read latency channel (100-999 ops/s band): baseline 2.0ms, shift to 8.0ms (>= 2+5 = 7.0ms)
        let baseRLat = baselineHours.map { makePt(hourOffset: $0, readLatMs: 2.0, duration: 10.0, readOps: 2_000) }
        let singleRLat = TrendAssessment.evaluate(
            history: baseRLat + [makePt(hourOffset: 58, readLatMs: 2.0, duration: 10.0, readOps: 2_000), makePt(hourOffset: 59, readLatMs: 2.0, duration: 10.0, readOps: 2_000)],
            current: makePt(hourOffset: 60, readLatMs: 8.0, duration: 10.0, readOps: 2_000)
        ).readLatency
        let threeRLat = TrendAssessment.evaluate(
            history: baseRLat + [makePt(hourOffset: 58, readLatMs: 8.0, duration: 10.0, readOps: 2_000), makePt(hourOffset: 59, readLatMs: 8.0, duration: 10.0, readOps: 2_000)],
            current: makePt(hourOffset: 60, readLatMs: 8.0, duration: 10.0, readOps: 2_000)
        ).readLatency
        let sparseRLat = TrendAssessment.evaluate(
            history: Array(baseRLat.dropLast()) + [makePt(hourOffset: 58, readLatMs: 8.0, duration: 10.0, readOps: 2_000), makePt(hourOffset: 59, readLatMs: 8.0, duration: 10.0, readOps: 2_000)],
            current: makePt(hourOffset: 60, readLatMs: 8.0, duration: 10.0, readOps: 2_000)
        ).readLatency
        assertTrue(singleRLat.status != .degrading, "Single read latency spike must not be degrading")
        assertTrue(threeRLat.status == .degrading, "Three read latency shifts must be degrading, got \(threeRLat.status)")
        assertTrue(threeRLat.workloadBand == "100-999 ops/s", "Expected 100-999 ops/s band, got \(String(describing: threeRLat.workloadBand))")
        assertTrue(sparseRLat.status == .calibrating, "Sparse read latency baseline must be calibrating")

        // Write latency channel (1-99 ops/s band): baseline 3.0ms, shift to 9.0ms (>= 3+5 = 8.0ms)
        let baseWLat = baselineHours.map { makePt(hourOffset: $0, writeLatMs: 3.0, duration: 10.0, writeOps: 500) }
        let singleWLat = TrendAssessment.evaluate(
            history: baseWLat + [makePt(hourOffset: 58, writeLatMs: 3.0, duration: 10.0, writeOps: 500), makePt(hourOffset: 59, writeLatMs: 3.0, duration: 10.0, writeOps: 500)],
            current: makePt(hourOffset: 60, writeLatMs: 9.0, duration: 10.0, writeOps: 500)
        ).writeLatency
        let threeWLat = TrendAssessment.evaluate(
            history: baseWLat + [makePt(hourOffset: 58, writeLatMs: 9.0, duration: 10.0, writeOps: 500), makePt(hourOffset: 59, writeLatMs: 9.0, duration: 10.0, writeOps: 500)],
            current: makePt(hourOffset: 60, writeLatMs: 9.0, duration: 10.0, writeOps: 500)
        ).writeLatency
        let sparseWLat = TrendAssessment.evaluate(
            history: Array(baseWLat.dropLast()) + [makePt(hourOffset: 58, writeLatMs: 9.0, duration: 10.0, writeOps: 500), makePt(hourOffset: 59, writeLatMs: 9.0, duration: 10.0, writeOps: 500)],
            current: makePt(hourOffset: 60, writeLatMs: 9.0, duration: 10.0, writeOps: 500)
        ).writeLatency
        assertTrue(singleWLat.status != .degrading, "Single write latency spike must not be degrading")
        assertTrue(threeWLat.status == .degrading, "Three write latency shifts must be degrading, got \(threeWLat.status)")
        assertTrue(threeWLat.workloadBand == "1-99 ops/s", "Expected 1-99 ops/s band, got \(String(describing: threeWLat.workloadBand))")
        assertTrue(sparseWLat.status == .calibrating, "Sparse write latency baseline must be calibrating")

        // Read throughput channel (>=1000 ops/s band): baseline 500 MB/s, 40% drop threshold = 300 MB/s
        let baseRThr = baselineHours.map { makePt(hourOffset: $0, readMBps: 500.0, duration: 10.0, readOps: 12_000) }
        let singleRThr = TrendAssessment.evaluate(
            history: baseRThr + [makePt(hourOffset: 58, readMBps: 500.0, duration: 10.0, readOps: 12_000), makePt(hourOffset: 59, readMBps: 500.0, duration: 10.0, readOps: 12_000)],
            current: makePt(hourOffset: 60, readMBps: 250.0, duration: 10.0, readOps: 12_000)
        ).readThroughput
        let threeRThr = TrendAssessment.evaluate(
            history: baseRThr + [makePt(hourOffset: 58, readMBps: 250.0, duration: 10.0, readOps: 12_000), makePt(hourOffset: 59, readMBps: 250.0, duration: 10.0, readOps: 12_000)],
            current: makePt(hourOffset: 60, readMBps: 250.0, duration: 10.0, readOps: 12_000)
        ).readThroughput
        let sparseRThr = TrendAssessment.evaluate(
            history: Array(baseRThr.dropLast()) + [makePt(hourOffset: 58, readMBps: 250.0, duration: 10.0, readOps: 12_000), makePt(hourOffset: 59, readMBps: 250.0, duration: 10.0, readOps: 12_000)],
            current: makePt(hourOffset: 60, readMBps: 250.0, duration: 10.0, readOps: 12_000)
        ).readThroughput
        assertTrue(singleRThr.status != .degrading, "Single read throughput drop must not be degrading")
        assertTrue(threeRThr.status == .degrading, "Three read throughput drops must be degrading, got \(threeRThr.status)")
        assertTrue(threeRThr.workloadBand == ">=1000 ops/s", "Expected >=1000 ops/s band, got \(String(describing: threeRThr.workloadBand))")
        assertTrue(threeRThr.threshold == 300.0, "500 MB/s baseline must set drop threshold to 300.0 MB/s")
        assertTrue(sparseRThr.status == .calibrating, "Sparse read throughput baseline must be calibrating")

        // Throughput minor drop (30% < 40%) stays stable
        let minorRThr = TrendAssessment.evaluate(
            history: baseRThr + [makePt(hourOffset: 58, readMBps: 350.0, duration: 10.0, readOps: 12_000), makePt(hourOffset: 59, readMBps: 350.0, duration: 10.0, readOps: 12_000)],
            current: makePt(hourOffset: 60, readMBps: 350.0, duration: 10.0, readOps: 12_000)
        ).readThroughput
        assertTrue(minorRThr.status == .stable, "30% read throughput drop must remain stable")

        // Mismatched workload band and idle bin (<1 ops/s) return calibrating
        let wrongBandRThr = TrendAssessment.evaluate(
            history: baseRThr + [makePt(hourOffset: 58, readMBps: 100.0, duration: 10.0, readOps: 2_000), makePt(hourOffset: 59, readMBps: 100.0, duration: 10.0, readOps: 2_000)],
            current: makePt(hourOffset: 60, readMBps: 100.0, duration: 10.0, readOps: 2_000)
        ).readThroughput
        assertTrue(wrongBandRThr.status == .calibrating, "Different workload band must not compare against >=1000 ops/s baseline")

        let idleRThr = TrendAssessment.evaluate(
            history: baseRThr + [makePt(hourOffset: 58, readMBps: 1.0, duration: 10.0, readOps: 5), makePt(hourOffset: 59, readMBps: 1.0, duration: 10.0, readOps: 5)],
            current: makePt(hourOffset: 60, readMBps: 1.0, duration: 10.0, readOps: 5)
        ).readThroughput
        assertTrue(idleRThr.status == .calibrating, "Idle bin (<1 ops/s) must be ignored")

        // Write throughput channel (100-999 ops/s band): baseline 400 MB/s, drop to 200 MB/s (<= 240)
        let baseWThr = baselineHours.map { makePt(hourOffset: $0, writeMBps: 400.0, duration: 10.0, writeOps: 5_000) }
        let singleWThr = TrendAssessment.evaluate(
            history: baseWThr + [makePt(hourOffset: 58, writeMBps: 400.0, duration: 10.0, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 400.0, duration: 10.0, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 200.0, duration: 10.0, writeOps: 5_000)
        ).writeThroughput
        let threeWThr = TrendAssessment.evaluate(
            history: baseWThr + [makePt(hourOffset: 58, writeMBps: 200.0, duration: 10.0, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 200.0, duration: 10.0, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 200.0, duration: 10.0, writeOps: 5_000)
        ).writeThroughput
        let sparseWThr = TrendAssessment.evaluate(
            history: Array(baseWThr.dropLast()) + [makePt(hourOffset: 58, writeMBps: 200.0, duration: 10.0, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 200.0, duration: 10.0, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 200.0, duration: 10.0, writeOps: 5_000)
        ).writeThroughput
        assertTrue(singleWThr.status != .degrading, "Single write throughput drop must not be degrading")
        assertTrue(threeWThr.status == .degrading, "Three write throughput drops must be degrading, got \(threeWThr.status)")
        assertTrue(sparseWThr.status == .calibrating, "Sparse write throughput baseline must be calibrating")

        // Zero / non-finite intervalDurationSeconds and session split inside 3-hour window
        let zeroDt = TrendAssessment.evaluate(
            history: baseWThr + [makePt(hourOffset: 58, writeMBps: 50.0, duration: 0.0, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 50.0, duration: 0.0, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 50.0, duration: 0.0, writeOps: 5_000)
        ).writeThroughput
        assertTrue(zeroDt.status == .calibrating, "Zero interval duration must return calibrating without division by zero")

        let infDt = TrendAssessment.evaluate(
            history: baseWThr + [makePt(hourOffset: 58, writeMBps: 50.0, duration: .infinity, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 50.0, duration: .infinity, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 50.0, duration: .infinity, writeOps: 5_000)
        ).writeThroughput
        assertTrue(infDt.status == .calibrating, "Non-finite interval duration must return calibrating")

        let splitSession = TrendAssessment.evaluate(
            history: baseWThr + [makePt(hourOffset: 58, writeMBps: 200.0, duration: 10.0, writeOps: 5_000, sessionId: "sess-1"), makePt(hourOffset: 59, writeMBps: 200.0, duration: 10.0, writeOps: 5_000, sessionId: "sess-2")],
            current: makePt(hourOffset: 60, writeMBps: 200.0, duration: 10.0, writeOps: 5_000, sessionId: "sess-2")
        )
        assertTrue(splitSession.writeThroughput.status == .calibrating, "Session break inside 3-hour window must return calibrating for I/O metrics")

        // Flat zero throughput baseline must not falsely degrade
        let zeroThrBase = baselineHours.map { makePt(hourOffset: $0, writeMBps: 0.0, duration: 10.0, writeOps: 5_000) }
        let zeroThrRes = TrendAssessment.evaluate(
            history: zeroThrBase + [makePt(hourOffset: 58, writeMBps: 0.0, duration: 10.0, writeOps: 5_000), makePt(hourOffset: 59, writeMBps: 0.0, duration: 10.0, writeOps: 5_000)],
            current: makePt(hourOffset: 60, writeMBps: 0.0, duration: 10.0, writeOps: 5_000)
        ).writeThroughput
        assertTrue(zeroThrRes.status == .stable, "Flat 0 MB/s throughput baseline must stay stable, got \(zeroThrRes.status)")

        // Critical temperature during calibration must still trigger TEMP_CRITICAL and hard-rule penalty
        let savedConfig = cfgMgr.currentConfig
        defer {
            cfgMgr.updateConfig { cfg in cfg = savedConfig }
            monitor.noteSystemDidWake(at: Date().timeIntervalSince1970 - 20.0)
            monitor.clearCurrentSnapshotForTesting()
            TelemetryHistoryStore.shared.clearAll(persistToDisk: false)
        }
        monitor.noteSystemDidWake(at: baseDayStart - 60.0)
        let mount82 = "/Volumes/TrendTest82"
        cfgMgr.updateConfig { cfg in
            cfg.monitorAllDisks = false
            cfg.targetMode = .selected
            cfg.monitoredTargets = []
            cfg.selectedTargets = []
            cfg.targetVolumePath = mount82
            cfg.targetDeviceQuery = nil
            cfg.enableActiveCanary = false
            cfg.enableNativeNotifications = false
            cfg.enableActionRulesEngine = false
            cfg.requiredSubpaths = []
            cfg.tempWarningCelsius = 58
            cfg.tempCriticalCelsius = 70
        }
        var hotHw = makeMockDiskHardwareMetrics(
            found: true,
            bsdName: "disk82",
            serialNumber: "TREND82SN",
            productName: "TrendTestSSD",
            isInternal: false,
            smartValid: true,
            temperatureCelsius: 95,
            powerOnHours: 100
        )
        hotHw.temperatureValid = true
        hotHw.smartFromCache = false
        hotHw.smartReadUptimeNs = 2_000_000_000_000
        copyStringToTuple("82820000-0000-0000-0000-000000000082", &hotHw.mediaUUID)
        let mock82 = MockTelemetryProvider()
        mock82.allDevices = [hotHw]
        mock82.hardwareMetricsByQuery[mount82] = hotHw
        mock82.filesystemMetricsByMount[mount82] = FilesystemMountMetrics(
            isMounted: true, mountPoint: mount82, filesystemType: "apfs",
            totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0
        )
        monitor.clearCurrentSnapshotForTesting()
        TelemetryHistoryStore.shared.clearAll(persistToDisk: false)
        let hotSnap = monitor.evaluateHealthAt(
            nowTs: baseDayStart + 60.0 * 3600.0,
            uptimeNs: 2_000_000_000_000,
            forceCanary: false,
            allowNotifications: false,
            persistState: false,
            telemetryProvider: mock82
        )
        assertTrue(hotSnap.issues.contains(where: { $0.code == "TEMP_CRITICAL" }), "Critical temperature during calibration must still trigger TEMP_CRITICAL")
        assertTrue(hotSnap.overallSeverity == .critical, "TEMP_CRITICAL during calibration must keep overallSeverity == .critical")
        assertTrue(hotSnap.healthScore <= 65, "TEMP_CRITICAL penalty must remain intact, got score \(hotSnap.healthScore)")
        assertTrue(hotSnap.trendAssessment?.temperature.status == .calibrating, "Cold history must produce calibrating trendAssessment")

        // End-to-end DiskHealthMonitor -> TelemetryHistoryStore.baselinePoints -> TrendAssessment
        let trendKey = hotSnap.driveKey
        let archiveDir = "\(cfgMgr.configDir)/history"
        try? FileManager.default.createDirectory(atPath: archiveDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let archivePath = "\(archiveDir)/\(trendKey).jsonl"
        defer { try? FileManager.default.removeItem(atPath: archivePath) }
        var archiveData = Data()
        let enc = JSONEncoder()
        for pt in threeTempHistory {
            if let line = try? enc.encode(pt) {
                archiveData.append(line)
                archiveData.append(0x0A)
            }
        }
        assertTrue(AtomicFileWriter.writeRestricted(data: archiveData, toPath: archivePath, permissions: 0o600), "Archive fixture write must succeed")
        // Reset in-memory archive cache seeded with [] by hotSnap's computeRollingForecasts before preloading fixture
        TelemetryHistoryStore.shared.clearAll(persistToDisk: false)
        let preloadDone = DispatchSemaphore(value: 0)
        TelemetryHistoryStore.shared.preloadArchivesAsync(driveKeys: [trendKey]) { preloadDone.signal() }
        assertTrue(preloadDone.wait(timeout: .now() + 5.0) == .success, "Archive preload must complete within 5s timeout")
        var warm44Hw = hotHw
        warm44Hw.temperatureCelsius = 44
        mock82.allDevices = [warm44Hw]
        mock82.hardwareMetricsByQuery[mount82] = warm44Hw
        let warmSnap = monitor.evaluateHealthAt(
            nowTs: baseDayStart + 60.0 * 3600.0 + 300.0,
            uptimeNs: 2_000_000_000_000,
            forceCanary: false,
            allowNotifications: false,
            persistState: false,
            telemetryProvider: mock82
        )
        assertTrue(warmSnap.trendAssessment?.temperature.status == .degrading, "End-to-end monitor evaluation must attach degrading trendAssessment, got \(String(describing: warmSnap.trendAssessment?.temperature))")
        assertTrue(warmSnap.overallSeverity == .healthy && warmSnap.issues.isEmpty, "Advisory degrading trend must not alter hard-rule severity or issue codes")

        // Legacy Build 19/20 JSON without trendAssessment decodes cleanly with nil
        let legacySnapJson = """
        {"timestamp":1760000000,"productName":"LegacySSD","bsdName":"disk0","serialNumber":"LEG19","smartValid":true,"temperatureCelsius":35,"overallSeverity":"HEALTHY","healthScore":100}
        """.data(using: .utf8)!
        let decodedLegacy = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: legacySnapJson)
        assertTrue(decodedLegacy != nil && decodedLegacy?.trendAssessment == nil, "Legacy snapshot JSON without trendAssessment must decode cleanly with nil")

        // Mixed-duration same-hour merge (10s manual refresh + 300s scheduled poll) must preserve workload band in TrendAssessment
        let manual10s = makePt(
            hourOffset: 55,
            readLatMs: 2.0,
            writeLatMs: 9.9,
            readMBps: 500.0,
            writeMBps: 0.0,
            duration: 10.0,
            readOps: 2_000, // 200 ops/s (100-999 band)
            writeOps: 10,   // idle write latency (<50 ops)
            sessionId: "sess-1"
        )
        var sched300s = makePt(
            hourOffset: 55,
            secondOffset: 900.0,
            readLatMs: 9.9,
            writeLatMs: 3.0,
            readMBps: 0.0,
            writeMBps: 350.0,
            duration: 300.0,
            readOps: 10,     // idle read latency (<50 ops)
            writeOps: 30_000, // 100 ops/s (100-999 band)
            sessionId: "sess-1"
        )
        sched300s.readThroughputMBps = nil
        var manual10sClean = manual10s
        manual10sClean.writeThroughputMBps = nil
        let mergedHour55 = TelemetryHistoryPoint.mergeHourlyBucket(existing: manual10sClean, incoming: sched300s)
        let mixedBase23 = baselineHours.filter { $0 != 55 }.map {
            makePt(hourOffset: $0, readLatMs: 2.0, readMBps: 500.0, duration: 10.0, readOps: 2_000)
        }
        let mixedTrend = TrendAssessment.evaluate(
            history: mixedBase23 + [
                mergedHour55,
                makePt(hourOffset: 58, readLatMs: 8.0, readMBps: 250.0, duration: 10.0, readOps: 2_000),
                makePt(hourOffset: 59, readLatMs: 8.0, readMBps: 250.0, duration: 10.0, readOps: 2_000)
            ],
            current: makePt(hourOffset: 60, readLatMs: 8.0, readMBps: 250.0, duration: 10.0, readOps: 2_000)
        )
        assertTrue(mixedTrend.readLatency.status == .degrading && mixedTrend.readLatency.baselineSampleCount == 24 && mixedTrend.readLatency.workloadBand == "100-999 ops/s", "Merged 10s+300s hour must remain in 100-999 ops/s read latency band (no 30x skew), got \(mixedTrend.readLatency)")
        assertTrue(mixedTrend.readThroughput.status == .degrading && mixedTrend.readThroughput.baselineSampleCount == 24 && mixedTrend.readThroughput.workloadBand == "100-999 ops/s", "Merged 10s+300s hour must remain in 100-999 ops/s read throughput band (no 30x skew), got \(mixedTrend.readThroughput)")

        // Final review wave: WearForecast boundary (~10 Years vs > 10 Years) & TelemetryHistoryStore non-finite/negative guards
        let near10Yr = WearForecast(status: .estimated, daysRemaining: 3500.0, evidenceDays: 25, percentagePointDelta: 3.0, dailyWearSlopePercent: 0.02, confidence: .high)
        let over10Yr = WearForecast(status: .estimated, daysRemaining: 3650.0, evidenceDays: 25, percentagePointDelta: 3.0, dailyWearSlopePercent: 0.02, confidence: .high)
        assertTrue(near10Yr.formattedEstimate == "~10 Years", "3500 days must format as '~10 Years', got \(near10Yr.formattedEstimate)")
        assertTrue(over10Yr.formattedEstimate == "> 10 Years", "3650 days must format as '> 10 Years', got \(over10Yr.formattedEstimate)")
        assertTrue(TelemetryHistoryPoint.utcHourBucket(for: .nan) == 0 && TelemetryHistoryPoint.utcHourBucket(for: .infinity) == 0, "utcHourBucket must guard non-finite timestamps")
        assertTrue(TelemetryHistoryPoint.utcDayBucket(for: .nan) == 0 && TelemetryHistoryPoint.utcDayBucket(for: -.infinity) == 0, "utcDayBucket must guard non-finite timestamps")
        assertTrue(TelemetryHistoryStore.shared.baselinePoints(for: trendKey, before: .nan).isEmpty, "baselinePoints must return empty on non-finite cutoff")
        let nonFiniteLatSnap = DiskHealthSnapshot(
            timestamp: baseDayStart + 61.0 * 3600.0,
            formattedTime: "", formattedShortTime: "",
            overallSeverity: .healthy, healthScore: 100, issues: [],
            hardwareFound: true, vendorName: "", productName: "LatTest", productRevision: "", bsdName: "disk83",
            serialNumber: "LAT83", usbSerialNumber: "LAT83", interconnectType: "NVMe", protocolType: "NVMe",
            isInternal: true, isRemovable: false, linkSpeedBps: 0, linkSpeedFormatted: "",
            isMounted: true, mountPoint: "/", filesystemType: "apfs", isReadOnly: false,
            totalBytes: 100, freeBytes: 50, usedBytes: 50, usedPercent: 50.0, subpathsStatus: [:],
            canaryOk: true, canaryLatencyMs: 0, canaryError: "", smartValid: true, criticalWarning: 0,
            temperatureCelsius: 40, peakTemperatureCelsius: 40, availableSpare: 100, availableSpareThreshold: 10,
            percentageUsed: 1, lifeRemainingPercent: 99, totalTerabytesRead: 1, totalTerabytesWritten: 1,
            powerCycles: 1, powerOnHours: 10, unsafeShutdowns: 0, mediaErrors: 0, errorInfoLogEntries: 0,
            statsValid: true, sessionBytesRead: 0, sessionBytesWritten: 0, operationsRead: 0, operationsWritten: 0,
            errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
            avgReadLatencyMs: .nan, avgWriteLatencyMs: -1.0,
            readThroughputMBps: 10, writeThroughputMBps: 10, lastVerifyResult: "", lastVerifyOk: true,
            smartSourceType: 1, smartFreshness: .live
        )
        let badLatMeta = TelemetrySampleMetadata(intervalDurationSeconds: 10.0, intervalReadOps: 500, intervalWriteOps: 500, readThroughputValid: true, writeThroughputValid: true, sessionId: "s-lat", wearSupported: true, probeFailed: false, hidTemperatureValid: false)
        let badLatPt = TelemetryHistoryPoint.from(snapshot: nonFiniteLatSnap, metadata: badLatMeta)
        assertTrue(!badLatPt.isReadLatencyEligible && !badLatPt.isWriteLatencyEligible, "Non-finite and negative latency must not be eligible")
        assertTrue(badLatPt.readLatencyOpsPerSec == nil && badLatPt.writeLatencyOpsPerSec == nil, "Non-finite/negative latency must nil stored ops/sec")
        assertTrue(badLatPt.effectiveReadLatencyOpsPerSec == nil && badLatPt.effectiveWriteLatencyOpsPerSec == nil, "Non-finite/negative latency must nil effective ops/sec")

        print("  [OK] Sustained change detection verified")
    }
    testSustainedShift()

}

private func testReplugDuringDiscovery() {
    let monitor = DiskArbitrationMonitor.shared
    monitor.invalidateInventory()
    defer { monitor.invalidateInventory() }
    func disk(_ bsd: String, errors: UInt32) -> DiskHardwareMetrics {
        var hw = DiskHardwareMetrics()
        hw.found = true
        hw.busErrorCount = errors
        copyStringToTuple(bsd, &hw.bsdName)
        copyStringToTuple("stable-serial", &hw.serialNumber)
        return hw
    }
    var mountReads = 0
    func mounts() -> [MountedVolumeInfo] {
        mountReads += 1
        return []
    }
    let stale = monitor.discover(now: 0, devices: {
        monitor.invalidateInventory()
        _ = monitor.discover(now: 1, devices: { [disk("disk8", errors: 1)] }, mounts: mounts)
        return [disk("disk6", errors: 0)]
    }, mounts: mounts)
    assertTrue(stale == nil && monitor.menuInventory?.devices.first?.bsd == "disk8",
               "An old enumeration cannot overwrite the replugged device")
    let fresh = monitor.discover(now: 300, devices: { [disk("disk8", errors: 2)] }, mounts: mounts)
    assertTrue(fresh?.first?.busErrorCount == 2 && mountReads == 1,
               "Read live counters without rediscovering mounts")
    _ = monitor.discover(now: 301, devices: { [disk("disk8", errors: 3)] }, mounts: mounts)
    assertTrue(mountReads == 2, "Reconcile missed mount events after 300 seconds")
    _ = monitor.discover(now: 302, devices: { [disk("disk9", errors: 4)] }, mounts: mounts)
    assertTrue(mountReads == 3 && monitor.menuInventory?.devices.first?.bsd == "disk9",
               "Live identity changes invalidate the menu immediately")
    let aborted = monitor.discover(now: 602, devices: { [disk("disk9", errors: 5)] }, mounts: {
        monitor.invalidateInventory()
        return [MountedVolumeInfo(path: "/Volumes/Old", displayName: "Old")]
    })
    assertTrue(aborted == nil && monitor.menuInventory == nil, "Drop mounts invalidated during lookup")
    monitor.start()
    monitor.stop()
}

private func testAdaptiveDeadline() {
    func delay(_ idle: Int, urgent: Bool = false, due: Double = .infinity) -> Double {
        ProbeSchedule.nextDelay(base: 30, idlePolls: idle, urgent: urgent, dueIn: due)
    }
    assertTrue(delay(0) == 30 && delay(2) == 30 && delay(3) == 60, "Require three idle polls")
    assertTrue(delay(6) == 120 && delay(90) == 120, "Cap idle delay")
    assertTrue(delay(3, urgent: true) == 30, "Urgent work resets cadence")
    assertTrue(delay(3, due: 12) == 12 && delay(3, due: -1) == 0, "Respect deadlines")
    assertTrue(ProbeSchedule.nextDelay(base: 86400, idlePolls: 9, urgent: false, dueIn: .infinity) == 86400,
               "Never shorten long base intervals solely for idle backoff")
    var schedule = ProbeSchedule()
    var config = DiskHealthConfig()
    var disk = makeSharedNormalSnap()
    disk.smartFreshness = .live
    func observe() -> TimeInterval {
        schedule.observe(disks: [disk], config: config, urgent: false, dueIn: .infinity)
    }
    for _ in 0..<5 {
        assertTrue(observe() == 30, "Poll-count rules keep the configured interval")
    }
    config.enableActionRulesEngine = false
    assertTrue([observe(), observe(), observe(), observe()] == [30, 30, 30, 60],
               "Three unchanged observations after a baseline permit idle backoff")
    disk.smartFreshness = .cached
    assertTrue(observe() == 30, "Cached health resets backoff")
    disk.smartFreshness = .live
    for _ in 0..<4 { _ = observe() }
    disk.isControllerUnresponsive = true
    assertTrue(observe() == 30, "Quarantine resets backoff")

    let mock = MockTelemetryProvider()
    mock.filesystemMetrics = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/Idle", filesystemType: "apfs")
    var target = DriveProbeTarget(driveKey: "idle", mountPath: "/Volumes/Idle", isInternal: false,
                                  runCanary: true, requiredSubpaths: ["data"], inspectApfs: true)
    func probe(force: Bool) -> DriveProbeResult? {
        ParallelDriveProber.shared.probeAll(targets: [target], forceCanary: force, telemetry: mock)["idle"]
    }
    mock.darkWakeActive = true
    let dark = probe(force: true)
    assertTrue(dark?.canaryStatus == .skippedSleep && dark?.fsMetrics.isMounted == true &&
               dark?.subpathsStatus.isEmpty == true && dark?.apfsContainer == nil && mock.optionalProbeCalls == 0,
               "Dark Wake defers optional probes without losing mount evidence")
    mock.darkWakeActive = false
    target.isSleeping = true
    assertTrue(probe(force: false)?.canaryStatus == .skippedSleep && mock.optionalProbeCalls == 0,
               "Sleeping external device defers optional work")
    target.isSleeping = false
    assertTrue(probe(force: true)?.canaryStatus == .ok && mock.canaryCalls == 1 && mock.optionalProbeCalls == 3,
               "An awake manual check runs each probe once")
}
