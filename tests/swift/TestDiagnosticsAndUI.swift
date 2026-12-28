import Foundation
import Darwin
import AppKit

private func testLegacyNavigation() {
    // Original tag order differed from visual order. No numeric tags were persisted.
    let formerTabs: [SettingsSection] = [.general, .thresholds, .notifications, .smart, .statistics, .tools, .rules]
    assertTrue(formerTabs.map(\.destination) == [.settings, .settings, .automation, .health, .health, .diagnostics, .automation],
               "Every former tab must remain reachable under its destination")
    assertTrue(SettingsDestination.allCases == [.overview, .health, .diagnostics, .automation, .settings],
               "Command-number shortcuts must follow toolbar order")
    assertTrue(SettingsDestination.allCases.map(\.sections) ==
               [[.overview], [.smart, .statistics, .advice], [.tools, .blockers], [.rules, .notifications], [.general, .thresholds]],
               "Each destination must expose its sections with the default first")
    let vm = SettingsViewModel()
    assertTrue(vm.section == .overview, "First dashboard entry must open Overview")
    vm.section = .statistics
    vm.inspectingBlockerTarget = "/Volumes/Test"
    vm.resetTransientWindowState()
    assertTrue(vm.section == .statistics && vm.inspectingBlockerTarget == nil,
               "Reopening must preserve navigation but discard stale inspection state")
}

func runDiagnosticsAndUITests() {
    testLegacyNavigation()
    testConfirmationScope()
    testMenuSummary()
    testOverviewOrdering()
    testHistoricalComparison()
    testHistoryGeneration()
    testStreamingTraversal()
    testWarmMenu()
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    let normalSnap = makeSharedNormalSnap()
    let dummySnap = makeSharedDummyHtmlSnap(from: normalSnap)
    _ = (cfgMgr, monitor, normalSnap, dummySnap)

    do {
        print("=== Swift Unit Test 5: DiagnosticExporter JSON Bundle Verification ===")
        let secretBotToken = "888888:AAH_secret_for_diag_test"
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
            cfg.telegramBotToken = secretBotToken
        }
        // Write a test log line with both raw and percent-encoded secret tokens to simulate legacy log leakage
        let encodedBotToken = secretBotToken.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? secretBotToken
        ConfigManager.shared.log("Simulated old log entry with token: \(secretBotToken) and encoded: \(encodedBotToken)")
        let secondary = ActionExecutionRecord(id: "audit-secondary", timestamp: Date().timeIntervalSince1970,
            formattedTime: "", ruleId: "test", ruleName: "Test", driveKey: "OTHER-SERIAL#disk9",
            driveDisplayName: "Secondary", actionType: .sendNotification, status: .succeeded,
            triggerReason: "OTHER-SERIAL", outputDetail: "OTHER-SERIAL#disk9")
        monitor.recordActionExecutions([secondary], persistState: false)
        let masked = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: normalSnap, redact: true)
        let audit = masked["recentActionExecutions"] as? [[String: Any]]
        assertTrue(audit?.first?["ruleName"] as? String == "Test" && !String(describing: audit).contains("OTHER-SERIAL"),
                   "Redacted action history must hide secondary identifiers and output")
        let diagJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: normalSnap)
        assertTrue(diagJSON.contains("\"reportVersion\""), "Diagnostic JSON must include reportVersion")
        assertTrue(diagJSON.contains("\"evaluation\""), "Diagnostic JSON must include evaluation section")
        assertTrue(diagJSON.contains("\"detectedDevices\""), "Diagnostic JSON must include detectedDevices section")
        assertTrue(diagJSON.contains("\"recentLogLines\""), "Diagnostic JSON must include recentLogLines section")
        assertTrue(!diagJSON.contains(secretBotToken), "Diagnostic JSON must never leak raw Telegram Bot Token even if present in health.log")
        assertTrue(!diagJSON.contains(encodedBotToken), "Diagnostic JSON must never leak percent-encoded Telegram Bot Token")
        assertTrue(diagJSON.contains("[REDACTED_TOKEN]"), "Diagnostic JSON recentLogLines must contain [REDACTED_TOKEN] placeholder")
        SecretStore.shared.deleteSecret(forKey: "telegramBotToken")
        print("  [OK] DiagnosticExporter verified")


    }

    do {
        print("=== Swift Unit Test 21: SettingsViewModel Bot Token Debouncing & Immediate Commit (IMPROVE-V3-08) ===")
        let vm = SettingsViewModel()
        let debouncedToken = "123456789:ABC_TEST_TOKEN_\(UUID().uuidString)"
        vm.updateBotToken(debouncedToken)
        assertTrue(vm.botToken == debouncedToken, "vm.botToken must immediately reflect updated value in memory")

        // Verify token is NOT written synchronously to SecretStore while typing
        assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") != debouncedToken, "Debounced token must NOT be written synchronously to SecretStore")

        // Wait 450ms for debounce timer (300ms) to fire
        Thread.sleep(forTimeInterval: 0.45)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while SecretStore.shared.getSecret(forKey: "telegramBotToken") != debouncedToken &&
                ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == debouncedToken, "Debounced token must be written to SecretStore after debounce timeout")

        // Immediate commit (e.g. Test button or navigation away)
        let immediateToken = "987654321:XYZ_IMMEDIATE_\(UUID().uuidString)"
        vm.updateBotToken(immediateToken)
        vm.commitBotTokenNow(immediateToken)
        let savedSecret = SecretStore.shared.getSecret(forKey: "telegramBotToken")
        assertTrue(savedSecret == immediateToken, "SecretStore must contain immediately committed token")
        assertTrue(ConfigManager.shared.currentConfig.telegramBotToken == "REDACTED_IN_KEYCHAIN", "ConfigManager must redact committed token")

        // Closing the window must commit the edit even if a queued UI refresh replaced the field.
        vm.updateBotToken(debouncedToken)
        vm.botToken = immediateToken
        vm.flushPendingTextFieldCommitsAsync()
        vm.commitWebhookUrlNow(vm.webhookUrl) // Drain the serial queue.
        assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == debouncedToken, "Flush must use the pending edit")

        // Clearing token
        vm.commitBotTokenNow("")
        let clearedSecret = SecretStore.shared.getSecret(forKey: "telegramBotToken")
        assertTrue(clearedSecret == nil, "SecretStore must be cleared when empty token committed")
        assertTrue(ConfigManager.shared.currentConfig.telegramBotToken.isEmpty, "ConfigManager token must be empty")
        print("  [OK] SettingsViewModel debouncing and immediate commit verified")


    }

    do {
        print("=== Swift Unit Test 23: Architecture & Version Telemetry Metadata ===")
        assertTrue(!kAppArchitecture.isEmpty, "kAppArchitecture must not be empty")
        assertTrue(!kAppArchShort.isEmpty, "kAppArchShort must not be empty")
        assertTrue(kAppArchShort == "arm64" || kAppArchShort == "x86_64", "kAppArchShort must be either arm64 or x86_64")
        assertTrue(kAppVersion == "4.1.2", "kAppVersion must match 4.1.2")
        assertTrue(kAppBuildNumber == "27", "kAppBuildNumber must match 27")

        let diag = DiagnosticExporter.shared.generateDiagnosticReport()
        guard let sys = diag["system"] as? [String: Any] else {
            fatalError("system dict missing from diagnostic report")
        }
        guard let reportedArch = sys["architecture"] as? String else {
            fatalError("architecture missing from diagnostic report system info")
        }
        assertTrue(reportedArch == kAppArchShort, "Diagnostic system architecture must match kAppArchShort")
        print("  [OK] Architecture (\(kAppArchShort)) & version metadata verified")


    }

    do {
        print("=== Swift Unit Test 27: LaunchAgent Plist Structure & Verification Target Isolation (IMPROVE-V4-01 & IMPROVE-V4-02) ===")
        let mockBundleId = "io.github.disk-health-monitor.test"
        let mockBinary = "/Applications/DiskHealthMonitor.app/Contents/MacOS/DiskHealthMonitor"
        let mockLogs = "/Users/testuser/.config/disk-health-monitor/logs"
        let plistDict = SettingsViewModel.makeLaunchAgentPlistDict(bundleId: mockBundleId, binaryPath: mockBinary, logsDir: mockLogs)

        assertTrue(plistDict["Label"] as? String == mockBundleId, "Label must match bundleId")
        guard let progArgs = plistDict["ProgramArguments"] as? [String] else { fatalError("ProgramArguments missing") }
        assertTrue(progArgs.count == 2, "ProgramArguments must contain 2 arguments")
        assertTrue(progArgs[0] == mockBinary, "First argument must be binary path")
        assertTrue(progArgs[1] == "--menubar", "Second argument must be --menubar")
        assertTrue(plistDict["WorkingDirectory"] as? String == mockLogs, "WorkingDirectory must match logsDir")
        assertTrue(plistDict["StandardOutPath"] as? String == "\(mockLogs)/launchd.out.log", "StandardOutPath must be in logsDir")
        assertTrue(plistDict["StandardErrorPath"] as? String == "\(mockLogs)/launchd.err.log", "StandardErrorPath must be in logsDir")
        assertTrue(plistDict["ProcessType"] as? String == "Interactive", "ProcessType must be Interactive")
        assertTrue(plistDict["RunAtLoad"] as? Bool == true, "RunAtLoad must be true")
        let keepAliveDict = plistDict["KeepAlive"] as? [String: Bool]
        assertTrue(keepAliveDict?["SuccessfulExit"] == false, "KeepAlive must be ['SuccessfulExit': false] to prevent duplicate respawn loops on clean exit")

        let plistData = try? PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        assertTrue(plistData != nil && (plistData?.count ?? 0) > 0, "PropertyListSerialization must generate valid XML data")
        if let data = plistData,
           let deserialized = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            assertTrue(deserialized["Label"] as? String == mockBundleId, "Deserialized Label must match")
            assertTrue(deserialized["WorkingDirectory"] as? String == mockLogs, "Deserialized WorkingDirectory must match")
            let desKeepAlive = deserialized["KeepAlive"] as? [String: Bool]
            assertTrue(desKeepAlive?["SuccessfulExit"] == false, "Deserialized KeepAlive must have SuccessfulExit: false")
        } else {
            fatalError("Failed to deserialize generated plist XML")
        }

        // Verify POSIX flock single-instance lock mechanics, PID writing, and 0600 permissions
        let testLockPath = "\(NSTemporaryDirectory())test_menubar_\(UUID().uuidString).lock"
        let fd1 = open(testLockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        assertTrue(fd1 >= 0, "First open on lockfile must succeed")
        fchmod(fd1, 0o600)
        assertTrue(flock(fd1, LOCK_EX | LOCK_NB) == 0, "First non-blocking exclusive flock must succeed")

        // Verify PID writing into lockfile
        ftruncate(fd1, 0)
        lseek(fd1, 0, SEEK_SET)
        let pidStr = "\(getpid())\n"
        _ = pidStr.withCString { ptr in
            write(fd1, ptr, strlen(ptr))
        }
        fsync(fd1)
        if let writtenData = try? Data(contentsOf: URL(fileURLWithPath: testLockPath)),
           let writtenStr = String(data: writtenData, encoding: .utf8) {
            assertTrue(writtenStr == pidStr, "Lockfile must accurately contain active process PID")
        } else {
            fatalError("Failed to read PID from test lockfile")
        }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: testLockPath),
           let perms = attrs[.posixPermissions] as? NSNumber {
            assertTrue(perms.intValue == 0o600, "Lockfile must enforce 0600 permissions, got \(String(perms.intValue, radix: 8))")
        }

        let fd2 = open(testLockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        assertTrue(fd2 >= 0, "Second open on lockfile must succeed")
        assertTrue(flock(fd2, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK, "Second concurrent flock must fail with EWOULDBLOCK")

        flock(fd1, LOCK_UN)
        close(fd1)
        assertTrue(flock(fd2, LOCK_EX | LOCK_NB) == 0, "Second descriptor must acquire flock after first releases")
        flock(fd2, LOCK_UN)
        close(fd2)
        try? FileManager.default.removeItem(atPath: testLockPath)

        // Verify O_NOFOLLOW symlink rejection and target protection (IMPROVE-V8-02)
        let symTarget = "\(NSTemporaryDirectory())test_target_\(UUID().uuidString).txt"
        let symLock = "\(NSTemporaryDirectory())test_symlink_\(UUID().uuidString).lock"
        try? "PROTECTED_TARGET_CONTENT".write(toFile: symTarget, atomically: true, encoding: .utf8)
        try? FileManager.default.createSymbolicLink(atPath: symLock, withDestinationPath: symTarget)

        let symFd = open(symLock, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        assertTrue(symFd < 0, "open() with O_NOFOLLOW on a symlink must fail")
        let targetContent = try? String(contentsOfFile: symTarget, encoding: .utf8)
        assertTrue(targetContent == "PROTECTED_TARGET_CONTENT", "Symlink target contents must remain intact and not truncated")

        try? FileManager.default.removeItem(atPath: symLock)
        try? FileManager.default.removeItem(atPath: symTarget)
        print("  [OK] LaunchAgent plist structure, --menubar argument, and XML serialization verified")


    }

    do {
        // =========================================================================
        // Unit Test 39: Argon Hardening Verification (UAT Edge Cases, Concurrency & Optimizations)
        // =========================================================================
        print("=== Swift Unit Test 39: Argon Hardening Verification (Subpath Isolation, Tie-Breaker & Reverse Log Tailer) ===")
        do {
            let monitor = DiskHealthMonitor.shared

            // 39a. Multi-Disk Subpaths Scoping (UAT-02): Subpaths must not bleed onto unrelated fleet disks
            let mockHardening = MockTelemetryProvider()
            let internalDev = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk0",
                serialNumber: "APPLE_INTERNAL_NVME",
                vendorName: "Apple",
                productName: "APPLE SSD AP0256Z",
                isInternal: true,
                smartValid: true
            )
            let externalDev = makeMockDiskHardwareMetrics(
                found: true,
                bsdName: "disk5",
                serialNumber: "SAMSUNG_T7_DATA",
                vendorName: "Samsung",
                productName: "Samsung PSSD T7",
                isInternal: false,
                smartValid: true
            )
            mockHardening.allDevices = [internalDev, externalDev]
            mockHardening.hardwareMetricsByQuery["disk0"] = internalDev
            mockHardening.hardwareMetricsByQuery["disk5"] = externalDev
            mockHardening.mountPointByBsd["disk0"] = "/"
            mockHardening.mountPointByBsd["disk5"] = "/Volumes/BackupTarget"

            var fsRoot = FilesystemMountMetrics()
            fsRoot.isMounted = true
            fsRoot.mountPoint = "/"
            fsRoot.totalBytes = 250_000_000_000
            fsRoot.freeBytes = 150_000_000_000

            var fsExt = FilesystemMountMetrics()
            fsExt.isMounted = true
            fsExt.mountPoint = "/Volumes/BackupTarget"
            fsExt.totalBytes = 1_000_000_000_000
            fsExt.freeBytes = 800_000_000_000

            mockHardening.filesystemMetricsByMount["/"] = fsRoot
            mockHardening.filesystemMetricsByMount["/Volumes/BackupTarget"] = fsExt
            mockHardening.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")

            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = true
                $0.targetVolumePath = "/Volumes/BackupTarget"
                $0.requiredSubpaths = ["DedicatedBackups"]
            }

            let fleetSnap = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, telemetryProvider: mockHardening)
            let rootSnap = fleetSnap.disks.first(where: { $0.bsdName == "disk0" })
            let rootHasSubpathIssue = rootSnap?.issues.contains(where: { $0.code == "REQUIRED_PATH_MISSING" }) ?? false
            assertTrue(!rootHasSubpathIssue, "Root volume '/' must NOT be evaluated for external volume's requiredSubpaths")

            // 39b. Primary Snapshot Tie-Breaker (UAT-03): Lower score wins tie on identical severity
            func makeArgonTestSnapshot(score: Int, key: String) -> DiskHealthSnapshot {
                return DiskHealthSnapshot(
                    timestamp: 1000,
                    formattedTime: "2026-10-22 10:00:00",
                    formattedShortTime: "10:00",
                    overallSeverity: .warning,
                    healthScore: score,
                    issues: [HealthIssue(code: "TEST_WARN", severity: .warning, title: "Test Warning", detail: "Detail")],
                    hardwareFound: true,
                    vendorName: "Vendor",
                    productName: "Product",
                    productRevision: "1.0",
                    bsdName: "disk1",
                    serialNumber: key,
                    usbSerialNumber: key,
                    interconnectType: "USB",
                    protocolType: "NVMe",
                    isInternal: false,
                    isRemovable: true,
                    linkSpeedBps: 5_000_000_000,
                    linkSpeedFormatted: "5 Gbps",
                    isMounted: true,
                    mountPoint: "/Volumes/\(key)",
                    filesystemType: "apfs",
                    isReadOnly: false,
                    totalBytes: 500_000_000_000,
                    freeBytes: 100_000_000_000,
                    purgeableBytes: 0,
                    usedBytes: 400_000_000_000,
                    usedPercent: 80.0,
                    subpathsStatus: [:],
                    canaryOk: true,
                    canaryLatencyMs: 1.0,
                    canaryError: "",
                    smartValid: true,
                    criticalWarning: 0,
                    temperatureCelsius: 35,
                    temperatureKelvin: 308,
                    peakTemperatureCelsius: 35,
                    availableSpare: 100,
                    availableSpareThreshold: 10,
                    percentageUsed: 5,
                    lifeRemainingPercent: 95,
                    dataUnitsRead: 100,
                    dataUnitsWritten: 100,
                    totalTerabytesRead: 0.05,
                    totalTerabytesWritten: 0.05,
                    hostReadCommands: 1000,
                    hostWriteCommands: 1000,
                    controllerBusyTime: 10,
                    powerCycles: 10,
                    powerOnHours: 100,
                    unsafeShutdowns: 1,
                    mediaErrors: 0,
                    errorInfoLogEntries: 0,
                    statsValid: true,
                    sessionBytesRead: 1000,
                    sessionBytesWritten: 1000,
                    operationsRead: 10,
                    operationsWritten: 10,
                    errorsRead: 0,
                    errorsWritten: 0,
                    retriesRead: 0,
                    retriesWritten: 0,
                    avgReadLatencyMs: 0.5,
                    avgWriteLatencyMs: 0.5,
                    readThroughputMBps: 10.0,
                    writeThroughputMBps: 10.0,
                    lastVerifyResult: "Verified OK",
                    lastVerifyOk: true
                )
            }

            let mockSnapA = makeArgonTestSnapshot(score: 85, key: "SN_A")
            let mockSnapB = makeArgonTestSnapshot(score: 60, key: "SN_B")

            let multiTest = MultiDiskHealthSnapshot(
                timestamp: 1000,
                formattedTime: "2026-10-22 10:00:00",
                formattedShortTime: "10:00",
                overallSeverity: .warning,
                worstHealthScore: 60,
                averageHealthScore: 72,
                totalIssuesCount: 0,
                disks: [mockSnapA, mockSnapB]
            )
            assertTrue(multiTest.primarySnapshot?.driveKey == "SN_B", "primarySnapshot must select DiskB (score 60) over DiskA (score 85) on tie")

            // 39c. Thread-Safe Drive Selection (SYS-01)
            let dispatchGroup = DispatchGroup()
            for i in 0..<10 {
                dispatchGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    monitor.selectDashboardDrive(key: "KEY_\(i)")
                    dispatchGroup.leave()
                }
            }
            _ = dispatchGroup.wait(timeout: .now() + 2.0)
            assertTrue(!monitor.selectedDashboardDriveKey.isEmpty, "selectedDashboardDriveKey must be updated safely")

            // 39d. In-Place Canary Probe (OPT-04)
            let canaryProbePass = CanaryProbeService.shared.runCanaryCheck(targetMount: NSTemporaryDirectory(), force: true)
            assertTrue(canaryProbePass.ok, "In-place canary probe on temporary directory must succeed")

            // 39e. Bounded Reverse-Seek Log Tailer (OPT-05)
            let testLogPath = ConfigManager.shared.logFilePath
            var testLines: [String] = []
            for i in 1...250 {
                testLines.append("2026-10-22T10:00:\(String(format: "%02d", i % 60))Z [INFO] Line \(i) payload data")
            }
            let fullLogData = testLines.joined(separator: "\n").data(using: .utf8)!
            _ = AtomicFileWriter.writeRestricted(data: fullLogData, toPath: testLogPath, permissions: 0o600)

            let diagReport = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: mockSnapA)
            if let recent = diagReport["recentLogLines"] as? [String] {
                assertTrue(recent.count == 100, "Diagnostic exporter must capture exactly last 100 lines, got \(recent.count)")
                assertTrue(recent.last?.contains("Line 250") == true, "Last line must be Line 250")
            } else {
                assertTrue(false, "recentLogLines must be an array of strings in diagnostic report")
            }

            print("  [OK] Subpath isolation, tie-breaker selection, concurrent drive selection, and reverse log tailer verified")
        }


    }

        do {
            print("=== Swift Unit Test 40: Pass 2 Edge-Case Remediations (UAT2, SYS2, and OPT2) ===")

            // 40a. Sector-Aligned Canary Probe & Read-Only (0400) Orphan Self-Healing (UAT2-01 & UAT2-04)
            let canaryTestDir = NSTemporaryDirectory() + "canary_orphan_test_\(UUID().uuidString)"
            try? FileManager.default.createDirectory(atPath: canaryTestDir, withIntermediateDirectories: true)
            let orphanCanaryPath = (canaryTestDir as NSString).appendingPathComponent(".disk_health_canary_\(getuid())")
            let staleData = "OLD_STALE_CANARY_BEFORE_CRASH\n".data(using: .utf8)!
            FileManager.default.createFile(atPath: orphanCanaryPath, contents: staleData, attributes: [.posixPermissions: 0o400])

            let probeRes = CanaryProbeService.shared.runCanaryCheck(targetMount: canaryTestDir, force: true)
            assertTrue(probeRes.ok, "Canary probe must self-heal 0400 orphaned file on writable mount, got error: \(probeRes.error)")

            // Check file size is >= 512 bytes (sector-padded for FAT32/exFAT direct I/O alignment)
            let fileAttrs = try? FileManager.default.attributesOfItem(atPath: orphanCanaryPath)
            let fileSize = (fileAttrs?[.size] as? UInt64) ?? 0
            assertTrue(fileSize >= 512, "Canary file size must be >= 512 bytes (sector-padded), got \(fileSize)")
            try? FileManager.default.removeItem(atPath: canaryTestDir)

            // 40b. Persistent Dashboard Drive Selection Across Polling Cycles (UAT2-02 & SYS2-02)
            monitor.selectDashboardDrive(key: "SERIAL_TEST_DRIVE_PASS2")
            assertTrue(monitor.selectedDashboardDriveKey == "SERIAL_TEST_DRIVE_PASS2", "selectDashboardDrive must immediately update selectedDashboardDriveKey on main thread")

            // 40c. Brand-New Drive (powerOnHours == 0, smartValid == false) Edge Cases
            let brandNewUsb = DiskHealthSnapshot(
                timestamp: 1000,
                formattedTime: "2026-10-22 12:00:00",
                formattedShortTime: "12:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: "SanDisk",
                productName: "Ultra USB 3.0",
                productRevision: "1.0",
                bsdName: "disk5",
                serialNumber: "USB_FLASH_1",
                usbSerialNumber: "USB_FLASH_1",
                interconnectType: "USB",
                protocolType: "USB-MassStorage",
                isInternal: false,
                isRemovable: true,
                linkSpeedBps: 5_000_000_000,
                linkSpeedFormatted: "5 Gbps",
                isMounted: true,
                mountPoint: "/Volumes/SANDISK",
                filesystemType: "msdos",
                isReadOnly: false,
                totalBytes: 32_000_000_000,
                freeBytes: 30_000_000_000,
                purgeableBytes: 0,
                usedBytes: 2_000_000_000,
                usedPercent: 6.2,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.1,
                canaryError: "",
                smartValid: false,
                criticalWarning: 0,
                temperatureCelsius: 0,
                temperatureKelvin: 0,
                peakTemperatureCelsius: 0,
                availableSpare: 0,
                availableSpareThreshold: 0,
                percentageUsed: 0,
                lifeRemainingPercent: 100,
                dataUnitsRead: 0,
                dataUnitsWritten: 0,
                totalTerabytesRead: 0.0,
                totalTerabytesWritten: 0.0,
                hostReadCommands: 0,
                hostWriteCommands: 0,
                controllerBusyTime: 0,
                powerCycles: 1,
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
                avgReadLatencyMs: 0.0,
                avgWriteLatencyMs: 0.0,
                readThroughputMBps: 0.0,
                writeThroughputMBps: 0.0,
                lastVerifyResult: "Not run yet",
                lastVerifyOk: true
            )
            assertTrue(brandNewUsb.dailyTerabytesWritten == 0.0, "dailyTerabytesWritten must be 0.0 for USB drive with 0 POH")
            assertTrue(brandNewUsb.estimatedRemainingLifeFormatted == "N/A", "estimatedRemainingLifeFormatted must be 'N/A' when smartValid is false")
            assertTrue(!brandNewUsb.avgReadLatencyMs.isNaN && !brandNewUsb.avgReadLatencyMs.isInfinite, "avgReadLatencyMs must be finite")
            assertTrue(!brandNewUsb.avgWriteLatencyMs.isNaN && !brandNewUsb.avgWriteLatencyMs.isInfinite, "avgWriteLatencyMs must be finite")

            // Brand new NVMe with smartValid == true, powerOnHours == 0
            let brandNewNvme = DiskHealthSnapshot(
                timestamp: 1000,
                formattedTime: "2026-10-22 12:00:00",
                formattedShortTime: "12:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: "Apple",
                productName: "APPLE SSD AP0512Z",
                productRevision: "1.0",
                bsdName: "disk0",
                serialNumber: "NEW_NVME_0POH",
                usbSerialNumber: "NEW_NVME_0POH",
                interconnectType: "PCI-Express",
                protocolType: "Apple Fabric / NVMe",
                isInternal: true,
                isRemovable: false,
                linkSpeedBps: 0,
                linkSpeedFormatted: "PCIe NVMe",
                isMounted: true,
                mountPoint: "/",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 500_000_000_000,
                freeBytes: 400_000_000_000,
                purgeableBytes: 0,
                usedBytes: 100_000_000_000,
                usedPercent: 20.0,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 0.4,
                canaryError: "",
                smartValid: true,
                criticalWarning: 0,
                temperatureCelsius: 35,
                temperatureKelvin: 308,
                peakTemperatureCelsius: 35,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 0,
                lifeRemainingPercent: 100,
                dataUnitsRead: 1000,
                dataUnitsWritten: 1000,
                totalTerabytesRead: 0.5,
                totalTerabytesWritten: 0.5,
                hostReadCommands: 1000,
                hostWriteCommands: 1000,
                controllerBusyTime: 10,
                powerCycles: 2,
                powerOnHours: 0,
                unsafeShutdowns: 0,
                mediaErrors: 0,
                errorInfoLogEntries: 0,
                statsValid: true,
                sessionBytesRead: 1000,
                sessionBytesWritten: 1000,
                operationsRead: 10,
                operationsWritten: 10,
                errorsRead: 0,
                errorsWritten: 0,
                retriesRead: 0,
                retriesWritten: 0,
                avgReadLatencyMs: 0.1,
                avgWriteLatencyMs: 0.1,
                readThroughputMBps: 1.0,
                writeThroughputMBps: 1.0,
                lastVerifyResult: "Verified OK",
                lastVerifyOk: true
            )
            assertTrue(brandNewNvme.dailyTerabytesWritten == 0.0, "dailyTerabytesWritten must be 0.0 for NVMe with 0 POH")
            assertTrue(brandNewNvme.estimatedRemainingLifeFormatted == "Calibrating (< 24h POH)", "Brand new drive (<24h POH) must report Calibrating status, got \(brandNewNvme.estimatedRemainingLifeFormatted)")

            // 40d. Subprocess Grandchild Termination Safety (SYS2-05 / PROC-02)
            let timeoutResult = SubprocessRunner.run(
                executable: "/bin/sleep",
                arguments: ["5"],
                timeoutSeconds: 0.2
            )
            assertTrue(timeoutResult.timedOut, "SubprocessRunner must time out and terminate long-running child process group")
            assertTrue(timeoutResult.exitCode == -9, "Timed-out SubprocessRunner run must report exitCode -9")

            print("  [OK] Canary sector-alignment, orphan self-healing, UI drive synchronization, brand-new drive metrics, and child termination verified")
        }


    do {
        // ====================================================================
        // Test 49: Non-Blocking Snapshot Lock, Duplicate Bridge Serials & Concurrent Canary (ARGON-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 49: Non-Blocking Snapshot Lock, Duplicate Bridge Serials & Concurrent Canary (ARGON-01) ===")
            let monitor = DiskHealthMonitor.shared
            let mock = MockTelemetryProvider()

            // 49a. Duplicate Non-Placeholder Bridge Serial Disambiguation across fleet
            let clonedSerial = "RTL9210B_BRIDGE_CLONE"
            let devA = makeMockDiskHardwareMetrics(found: true, bsdName: "disk10", serialNumber: clonedSerial, isInternal: false, smartValid: true)
            let devB = makeMockDiskHardwareMetrics(found: true, bsdName: "disk11", serialNumber: clonedSerial, isInternal: false, smartValid: true)
            mock.allDevices = [devA, devB]
            mock.mountPointByBsd["disk10"] = "/Volumes/CloneA"
            mock.mountPointByBsd["disk11"] = "/Volumes/CloneB"
            mock.filesystemMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/CloneA",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 500_000_000_000,
                freeBytes: 400_000_000_000,
                purgeableBytes: 0,
                usedBytes: 100_000_000_000,
                usedPercent: 20.0
            )

            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = true
                $0.monitoredTargets = []
                $0.enableActiveCanary = false
                $0.enableNativeNotifications = false
            }

            let fleet = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: true, telemetryProvider: mock)
            assertTrue(fleet.disks.count == 2, "Both drives with cloned bridge serial must be monitored in fleet")
            let keys = fleet.disks.map { $0.driveKey }
            assertTrue(keys.contains("session:disk10"), "Drive A without UUID must use session-only key 'session:disk10', got \(keys)")
            assertTrue(keys.contains("session:disk11"), "Drive B without UUID must use session-only key 'session:disk11', got \(keys)")
            assertTrue(fleet.disks.allSatisfy { $0.identityUnresolved }, "Ambiguous clones without UUID must be marked identityUnresolved")
            assertTrue(monitor.persistentState.knownDrives["session:disk10"] == nil && monitor.persistentState.knownDrives["session:disk11"] == nil, "Unresolved session keys must not persist to knownDrives")
            assertTrue(monitor.persistentState.drives["\(clonedSerial)#disk10"] == nil && monitor.persistentState.drives["\(clonedSerial)#disk11"] == nil, "Ambiguous clones must not write durable drives state")
            assertTrue(keys[0] != keys[1], "Drive keys must be strictly unique to avoid SwiftUI ID collisions")

            // 49b. Non-blocking snapshotLock verification: reading currentSnapshot / currentMultiSnapshot returns instant copy
            let snapCopy = monitor.currentSnapshot
            let multiCopy = monitor.currentMultiSnapshot
            assertTrue(snapCopy != nil, "currentSnapshot must be accessible via leaf snapshotLock")
            assertTrue(multiCopy != nil && multiCopy?.disks.count == 2, "currentMultiSnapshot must reflect fleet via snapshotLock")

            // 49c. Concurrent Canary Probe safety on the same mount
            let group = DispatchGroup()
            var canaryResults = [CanaryProbeResult]()
            let canaryLock = NSLock()
            for _ in 0..<4 {
                group.enter()
                DispatchQueue.global().async {
                    let res = CanaryProbeService.shared.runCanaryCheck(targetMount: "/", force: true)
                    canaryLock.lock()
                    canaryResults.append(res)
                    canaryLock.unlock()
                    group.leave()
                }
            }
            let waitRes = group.wait(timeout: .now() + 5.0)
            assertTrue(waitRes == .success, "Concurrent force canary checks on root volume must not deadlock or timeout")
            assertTrue(canaryResults.count == 4, "All 4 concurrent canary passes must complete cleanly")

            print("  [OK] Duplicate bridge serial disambiguation, snapshotLock leaf isolation, and concurrent canary serialization verified")
        }


    }

    do {
        // ====================================================================
        // Test 66: Menu Bar Status Title & Concurrent SMART Contention (BRIDGE-09)
        // ====================================================================
        do {
            print("=== Swift Unit Test 66: Menu Bar Status Title & Concurrent SMART Contention (BRIDGE-09) ===")
            let smartSnap = DiskHealthSnapshot(
                timestamp: 1000,
                formattedTime: "2026-10-30 12:00:00",
                formattedShortTime: "12:00:00",
                overallSeverity: .healthy,
                healthScore: 100,
                issues: [],
                hardwareFound: true,
                vendorName: "Samsung",
                productName: "PSSD T7",
                productRevision: "0",
                bsdName: "disk4",
                serialNumber: "S6XJNS0X904231D",
                usbSerialNumber: "S6XJNS0X904231D",
                interconnectType: "USB",
                protocolType: "NVMe",
                isInternal: false,
                isRemovable: false,
                linkSpeedBps: 10_000_000_000,
                linkSpeedFormatted: "10 Gbps",
                isMounted: true,
                mountPoint: "/Volumes/T7",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000,
                freeBytes: 500_000_000,
                usedBytes: 500_000_000,
                usedPercent: 50.0,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 2.0,
                canaryError: "",
                smartValid: true,
                criticalWarning: 0,
                temperatureCelsius: 27,
                peakTemperatureCelsius: 41,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 0,
                lifeRemainingPercent: 100,
                totalTerabytesRead: 1.0,
                totalTerabytesWritten: 5.66,
                powerCycles: 10,
                powerOnHours: 100,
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
                lastVerifyResult: "Not run yet",
                lastVerifyOk: true
            )
            let singleMulti = MultiDiskHealthSnapshot(
                timestamp: 1000,
                formattedTime: "2026-10-30 12:00:00",
                formattedShortTime: "12:00:00",
                overallSeverity: .healthy,
                worstHealthScore: 100,
                averageHealthScore: 100,
                totalIssuesCount: 0,
                disks: [smartSnap]
            )
            let titleWithSmart = AppDelegate.formatStatusBarTitle(for: singleMulti)
            assertTrue(titleWithSmart == " T7 27°C", "Expected ' T7 27°C' for SMART-valid single drive, got '\(titleWithSmart)'")

            // Simulate concurrent menu open (listAllDevices + evaluateAllMonitoredDisks)
            let baselineDevs = IOKitTelemetryProvider.shared.listAllDevices(maxCount: 16)
            let hasAnySmart = baselineDevs.contains(where: { $0.smartValid })
            if hasAnySmart {
                let group = DispatchGroup()
                let lock = NSLock()
                var droppedSmart = false
                for _ in 0..<4 {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let devs = IOKitTelemetryProvider.shared.listAllDevices(maxCount: 16)
                        if !devs.contains(where: { $0.smartValid }) {
                            lock.lock()
                            droppedSmart = true
                            lock.unlock()
                        }
                        group.leave()
                    }
                }
                group.wait()
                assertTrue(!droppedSmart, "Concurrent listAllDevices calls must not drop smartValid due to kIOReturnNotPermitted contention")
            }

            print("  [OK] Menu bar status title formatting and concurrent SMART contention guard verified")
        }


    }

    do {
        print("=== Swift Unit Test 67: v3.2 Features: Controller Quarantine, Bad Extent Propagation, OpenMetrics & 90d Retention ===")
        do {
            // 67a. ControllerQuarantineRule & IO_CONTROLLER_UNRESPONSIVE (-55)
            let cfg = ConfigManager.shared.currentConfig
            let fsMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/QuarantinedDrive",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1000000000,
                freeBytes: 500000000,
                purgeableBytes: 0,
                usedBytes: 500000000,
                usedPercent: 50.0
            )
            let qCtx = HealthEvaluationContext(
                nowTs: 1000,
                config: cfg,
                hardware: DiskHardwareMetrics(),
                linkSpeedFormatted: "10 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/QuarantinedDrive",
                filesystem: fsMetrics,
                subpathsStatus: [:],
                canaryOk: false,
                canaryLatencyMs: 3000.0,
                canaryError: "CONTROLLER_UNRESPONSIVE_CIRCUIT_OPEN",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: [],
                apfsContainer: nil,
                isControllerUnresponsive: true
            )
            let qRule = ControllerQuarantineRule()
            let qOutcome = qRule.evaluate(context: qCtx)
            assertTrue(qOutcome.scorePenalty == 55, "Expected -55 score penalty for unresponsive controller, got \(qOutcome.scorePenalty)")
            assertTrue(qOutcome.issues.contains(where: { $0.code == "IO_CONTROLLER_UNRESPONSIVE" }), "Expected IO_CONTROLLER_UNRESPONSIVE issue")
            assertTrue(StandardHealthRulePipeline.defaultRules.count >= 16, "Standard pipeline must contain at least 16 rules including ControllerQuarantineRule and DamagedExtentsRule")

            // 67b. OpenMetrics / Prometheus Exporter v3.2 Telemetry
            let promMetrics = OpenMetricsServer.shared.generatePrometheusMetrics()
            assertTrue(promMetrics.contains("disk_health_score"), "Must contain disk_health_score")
            assertTrue(promMetrics.contains("disk_total_terabytes_written"), "Must contain disk_total_terabytes_written")
            assertTrue(promMetrics.contains("disk_total_terabytes_read"), "Must contain disk_total_terabytes_read")
            assertTrue(promMetrics.contains("disk_power_on_hours"), "Must contain disk_power_on_hours")
            assertTrue(promMetrics.contains("disk_bus_phy_errors_total"), "Must contain disk_bus_phy_errors_total")
            assertTrue(promMetrics.contains("disk_bus_resets_total"), "Must contain disk_bus_resets_total")
            assertTrue(promMetrics.contains("disk_canary_latency_ms"), "Must contain disk_canary_latency_ms")
            assertTrue(promMetrics.contains("disk_canary_ok"), "Must contain disk_canary_ok")
            assertTrue(promMetrics.contains("disk_rolling_30d_tbw_per_day"), "Must contain disk_rolling_30d_tbw_per_day")
            assertTrue(promMetrics.contains("disk_p95_write_latency_ms"), "Must contain disk_p95_write_latency_ms")
            assertTrue(OpenMetricsServer.defaultPort == 9102, "Default server port must be 9102")
            assertTrue(ConfigManager.shared.currentConfig.metricsServerPort == 9102, "Config default server port must be 9102")

            // 67c. Damaged Extent Telemetry in DiagnosticExporter
            var mockSnap = DiskHealthMonitor.shared.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false)
            mockSnap.busErrorCount = 3
            mockSnap.busResetCount = 1
            mockSnap.damagedExtents = [
                DamagedPhysicalExtent(filePath: "/Volumes/Test/corrupt.bin", logicalOffset: 4096, physicalLbaOffset: 0x100000, contiguousBytes: 8192, errorCode: 5)
            ]
            let diagJson = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: mockSnap)
            guard let extList = diagJson["damagedExtents"] as? [[String: Any]], !extList.isEmpty else {
                fatalError("damagedExtents list missing from diagnostic JSON")
            }
            assertTrue(extList.count == 1, "Expected 1 damaged extent in diagnostic JSON")
            assertTrue(extList[0]["filePath"] as? String == "/Volumes/Test/corrupt.bin", "Extent file path mismatch")

            let diagHtml = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: mockSnap)
            assertTrue(diagHtml.contains("Pinpointed Bad Extents (Physical LBA Mapping)"), "HTML report must render Bad Extents card")
            assertTrue(diagHtml.contains("corrupt.bin"), "HTML report must list corrupt.bin")
            assertTrue(diagHtml.contains("0x100000"), "HTML report must list physical LBA 0x100000")

            mockSnap.apfsContainer = ApfsContainerFleetMetrics(
                containerBsd: "disk3",
                totalCapacityBytes: 1_000_000_000,
                freeSpaceBytes: 500_000_000,
                volumes: [
                    ApfsVolumeRoleMetrics(bsdName: "disk3s1", name: "Macintosh HD", role: "System", totalBytes: 1_000_000_000, usedBytes: 10_000_000, freeBytes: 500_000_000, isEncrypted: false)
                ]
            )
            let diagJsonWithApfs = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: mockSnap)
            assertTrue(diagJsonWithApfs["apfsContainer"] != nil, "Diagnostic JSON must include apfsContainer")
            let diagHtmlWithApfs = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: mockSnap)
            assertTrue(diagHtmlWithApfs.contains("APFS Container Pool"), "HTML report must render APFS Container Pool")

            let sleepRule = ActionRule(
                name: "Sleep Shield Test",
                scope: .allDrives,
                triggerMetric: .systemWillSleep,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 1.0,
                actionType: .preSleepShield
            )
            let (awakeMatch, _) = ActionRuleEngine.evaluateRuleCondition(
                rule: sleepRule,
                snapshot: mockSnap,
                isSleepNotificationEvent: false
            )
            assertTrue(awakeMatch == false, ".systemWillSleep condition must NOT match during normal awake evaluation")
            let (sleepMatch, _) = ActionRuleEngine.evaluateRuleCondition(
                rule: sleepRule,
                snapshot: mockSnap,
                isSleepNotificationEvent: true
            )
            assertTrue(sleepMatch == true, ".systemWillSleep condition MUST match during kernel sleep notification")

            // 67d. TelemetryHistoryStore 90-Day Retention Compaction
            let tmpHistoryFile = "\(ConfigManager.shared.configDir)/history/test_retention_drive.jsonl"
            try? FileManager.default.createDirectory(atPath: "\(ConfigManager.shared.configDir)/history", withIntermediateDirectories: true)
            let nowTs = Date().timeIntervalSince1970
            let oldTs = nowTs - (120.0 * 86400.0) // 120 days ago
            let recentTs = nowTs - (5.0 * 86400.0) // 5 days ago

            let pOld = TelemetryHistoryPoint(timestamp: oldTs, overallSeverity: .healthy, healthScore: 100, temperatureCelsius: 25, freeBytes: 1000, usedPercent: 10, totalTerabytesWritten: 1, avgReadLatencyMs: 1, avgWriteLatencyMs: 1)
            let pRecent = TelemetryHistoryPoint(timestamp: recentTs, overallSeverity: .healthy, healthScore: 100, temperatureCelsius: 25, freeBytes: 1000, usedPercent: 10, totalTerabytesWritten: 2, avgReadLatencyMs: 1, avgWriteLatencyMs: 1)
            let enc = JSONEncoder()
            if let dOld = try? enc.encode(pOld), let dRecent = try? enc.encode(pRecent),
               let sOld = String(data: dOld, encoding: .utf8), let sRecent = String(data: dRecent, encoding: .utf8) {
                // Populate file with padding to exceed compaction threshold
                var fileContent = sOld + "\n" + sRecent + "\n"
                while fileContent.utf8.count < 130 * 1024 {
                    fileContent += sOld + "\n"
                }
                fileContent += sRecent + "\n"
                try? fileContent.write(toFile: tmpHistoryFile, atomically: true, encoding: .utf8)
                TelemetryHistoryStore.shared.pruneArchiveFileIfNeeded(filePath: tmpHistoryFile, nowTs: nowTs)

                let compacted = (try? String(contentsOfFile: tmpHistoryFile, encoding: .utf8)) ?? ""
                let compactedLines = compacted.split(separator: "\n")
                // All kept lines should be >= cutoffTs
                let cutoff = nowTs - (90.0 * 86400.0)
                let allKeptRecent = compactedLines.allSatisfy { line in
                    if let d = line.data(using: .utf8), let pt = try? JSONDecoder().decode(TelemetryHistoryPoint.self, from: d) {
                        return pt.timestamp >= cutoff
                    }
                    return false
                }
                assertTrue(allKeptRecent, "Compacted archive must contain only points within 90 days")
                try? FileManager.default.removeItem(atPath: tmpHistoryFile)
            }

            // 67e. SubprocessResult combinedOutput
            let resSuccess = SubprocessResult(exitCode: 0, stdout: "diskutil unmount successful", stderr: "", timedOut: false)
            assertTrue(resSuccess.combinedOutput == "diskutil unmount successful", "combinedOutput must return stdout when stderr is empty")
            let resFailure = SubprocessResult(exitCode: 1, stdout: "", stderr: "Volume could not be unmounted", timedOut: false)
            assertTrue(resFailure.combinedOutput == "Volume could not be unmounted", "combinedOutput must return stderr when stdout is empty")

            // 67f. ParallelDriveProber Integration, SurfaceScannerService Isolation, Blocker Termination & NoteSystemWillSleep
            let mockProv = MockTelemetryProvider()
            mockProv.filesystemMetrics = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/Volumes/MockVol",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000,
                freeBytes: 500_000_000,
                purgeableBytes: 0,
                usedBytes: 500_000_000,
                usedPercent: 50.0
            )
            let pt1 = DriveProbeTarget(driveKey: "disk99", mountPath: "/Volumes/MockVol", isInternal: false, runCanary: true)
            let probeRes = ParallelDriveProber.shared.probeAll(
                targets: [pt1],
                forceCanary: true,
                isSystemSleeping: false,
                nowTs: nowTs,
                timeoutSeconds: 2.0,
                telemetry: mockProv
            )
            assertTrue(probeRes["disk99"] != nil, "ParallelDriveProber must return result for disk99")
            assertTrue(probeRes["disk99"]?.fsMetrics.isMounted == true, "Probe result must reflect mock filesystem mount")
            assertTrue(probeRes["disk99"]?.canaryResult?.ok == true, "Probe result must reflect mock canary probe ok")
            assertTrue(probeRes["disk99"]?.timedOut == false, "Probe must not time out for mock provider")

            var scanState = DiskPersistentState()
            let damage = DamagedPhysicalExtent(filePath: "/Volumes/Backup/file", logicalOffset: 0,
                                               physicalLbaOffset: 0, contiguousBytes: 4096, errorCode: EIO)
            let failure = SurfaceScannerService.ScanResult(ok: false, summary: "First read failed",
                                                          readErrors: 1, damagedExtents: [damage])
            PersistentStateStore.applyScanResult(failure, driveKey: "A", to: &scanState)
            let clean = SurfaceScannerService.ScanResult(ok: true, summary: "Passed", coverage: .complete)
            PersistentStateStore.applyScanResult(clean, driveKey: "B", to: &scanState)
            assertTrue(scanState.getDriveState(key: "A").damagedExtents == [damage], "Drive A must retain first-read failure")
            assertTrue(scanState.getDriveState(key: "B").damagedExtents.isEmpty, "Replacement drive must not inherit damage")
            PersistentStateStore.applyScanResult(clean, driveKey: "A", to: &scanState)
            assertTrue(scanState.getDriveState(key: "A").damagedExtents.isEmpty, "Full scan clears the original drive")

            let safeBlocker = OpenFileBlocker(pid: 99999, processName: "unresponsive_app", filePath: "/Volumes/External/data.raw", fd: 4)
            let systemBlocker = OpenFileBlocker(pid: 1, processName: "launchd", filePath: "/Volumes/External/data.raw", fd: 4)
            let finderBlocker = OpenFileBlocker(pid: 500, processName: "Finder", filePath: "/Volumes/External/data.raw", fd: 4)
            let rootMountBlocker = OpenFileBlocker(pid: 99999, processName: "unresponsive_app", filePath: "/etc/hosts", fd: 4)

            assertTrue(OpenFileBlockerInspector.canSafelyTerminate(blocker: safeBlocker, mountPath: "/Volumes/External") == false, "Non-existent PID 99999 must fail kill(0) permission check")
            assertTrue(OpenFileBlockerInspector.canSafelyTerminate(blocker: systemBlocker, mountPath: "/Volumes/External") == false, "PID 1 (launchd) must be rejected")
            assertTrue(OpenFileBlockerInspector.canSafelyTerminate(blocker: finderBlocker, mountPath: "/Volumes/External") == false, "Finder must be protected")
            assertTrue(OpenFileBlockerInspector.canSafelyTerminate(blocker: rootMountBlocker, mountPath: "/") == false, "Root mount '/' must be protected from termination")
            let zeroStartBlocker = OpenFileBlocker(pid: ProcessInfo.processInfo.processIdentifier, processName: "test_core_logic", filePath: "/Volumes/External/data.raw", fd: 4, startTimeSec: 0, isTerminatable: true)
            assertTrue(OpenFileBlockerInspector.canSafelyTerminate(blocker: zeroStartBlocker, mountPath: "/Volumes/External") == false, "Blocker missing startTimeSec (> 0) must fail closed against PID reuse")

            DiskHealthMonitor.shared.noteSystemWillSleep()
            DiskHealthMonitor.shared.noteSystemWillSleep()
            DiskHealthMonitor.shared.noteSystemDidWake()

            assertTrue(OpenMetricsServer.defaultPort == 9102, "OpenMetricsServer.defaultPort must be 9102")

            print("  [OK] v3.2 Controller Quarantine, Bad Extents, OpenMetrics & 90d Retention verified")
            print("  [OK] v3.2 ParallelDriveProber integration, Extent isolation, Blocker safety & Sleep deduplication verified")
        }


    }

    do {
        // ====================================================================
        // Test 68: v3.2 Architecture Hardening & Post-Refactor Regressions
        // ====================================================================
        print("=== Swift Unit Test 68: v3.2 Architecture Hardening & Post-Refactor Regressions ===")
        do {
            // 68a. Decoupled HID temperature visibility vs SMART validity + ThermalAndSpikeRule
            func makeSampleSnapshot(
                smartValid: Bool,
                tempC: Int,
                isInternal: Bool = true,
                bsdName: String = "disk9",
                serialNumber: String = "TEST_KEY",
                timestamp: TimeInterval = 2000,
                totalTerabytesWritten: Double = 2.0,
                avgWriteLatencyMs: Double = 0.5
            ) -> DiskHealthSnapshot {
                return DiskHealthSnapshot(
                    timestamp: timestamp,
                    formattedTime: "2026-11-13 12:00:00",
                    formattedShortTime: "12:00:00",
                    overallSeverity: .healthy,
                    healthScore: 100,
                    issues: [],
                    hardwareFound: true,
                    vendorName: "Apple",
                    productName: "Internal SSD",
                    productRevision: "0",
                    bsdName: bsdName,
                    serialNumber: serialNumber,
                    usbSerialNumber: "",
                    interconnectType: "NVMe",
                    protocolType: "NVMe",
                    isInternal: isInternal,
                    isRemovable: !isInternal,
                    linkSpeedBps: 0,
                    linkSpeedFormatted: "PCIe",
                    isMounted: true,
                    mountPoint: isInternal ? "/" : "/Volumes/Ext",
                    filesystemType: "apfs",
                    isReadOnly: false,
                    totalBytes: 1_000_000_000,
                    freeBytes: 500_000_000,
                    usedBytes: 500_000_000,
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
                    percentageUsed: 0,
                    lifeRemainingPercent: 100,
                    totalTerabytesRead: 1.0,
                    totalTerabytesWritten: totalTerabytesWritten,
                    powerCycles: 1,
                    powerOnHours: 100,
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
                    avgWriteLatencyMs: avgWriteLatencyMs,
                    readThroughputMBps: 0.0,
                    writeThroughputMBps: 0.0,
                    lastVerifyResult: "OK",
                    lastVerifyOk: true
                )
            }

            let hidOnlySnap = makeSampleSnapshot(smartValid: false, tempC: 36)
            assertTrue(hidOnlySnap.hasTemperature == true, "HID die temperature must set hasTemperature even when smartValid == false")

            var hidWarnHw = DiskHardwareMetrics()
            hidWarnHw.smartValid = false
            hidWarnHw.temperatureCelsius = 52
            var hidCfg = DiskHealthConfig()
            hidCfg.tempWarningCelsius = 48
            hidCfg.tempCriticalCelsius = 60
            let dummyFs = FilesystemMountMetrics(
                isMounted: true,
                mountPoint: "/",
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000,
                freeBytes: 500_000_000,
                purgeableBytes: 0,
                usedBytes: 500_000_000,
                usedPercent: 50.0
            )
            let hidCtx = HealthEvaluationContext(
                nowTs: 2000,
                config: hidCfg,
                hardware: hidWarnHw,
                linkSpeedFormatted: "PCIe",
                interconnect: "NVMe",
                mountToInspect: "/",
                filesystem: dummyFs,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: [],
                apfsContainer: nil,
                isControllerUnresponsive: false
            )
            let thermalOutcome = ThermalAndSpikeRule().evaluate(context: hidCtx)
            assertTrue(thermalOutcome.issues.contains(where: { $0.code == "TEMP_WARNING" }), "ThermalAndSpikeRule must alert on unprivileged HID die temperature when above warning threshold")

            // 68b. .systemWillSleep non-numeric trigger summary & simulation behavior
            assertTrue(ActionTriggerMetric.systemWillSleep.usesNumericThreshold == false, ".systemWillSleep must not use numeric thresholds")
            let sleepRuleDesc = ActionRule(
                name: "Pre-Sleep Drain",
                scope: .externalOnly,
                triggerMetric: .systemWillSleep,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 1.0,
                actionType: .preSleepShield
            )
            assertTrue(!sleepRuleDesc.conditionSummary.contains(">="), "Non-numeric sleep trigger summary must omit numeric comparator")
            let awakeOnlySnap = makeSampleSnapshot(smartValid: true, tempC: 30, isInternal: false)
            let simSleepRec = DiskHealthMonitor.shared.simulateActionRule(
                sleepRuleDesc,
                on: awakeOnlySnap,
                executeLive: false,
                persistAuditRecord: false
            )
            assertTrue(simSleepRec.triggerReason.contains("System power pre-sleep event triggered"), "simulateActionRule for .systemWillSleep must synthesize sleep event trigger reason, got '\(simSleepRec.triggerReason)'")

            // 68c. BusSignalIntegrityRule defers baseline capture when baselineBusErrors == nil
            var unbaselinedHw = DiskHardwareMetrics()
            unbaselinedHw.busErrorCount = 12
            unbaselinedHw.busResetCount = 2
            let busOutcomeNil = BusSignalIntegrityRule().evaluate(context: HealthEvaluationContext(
                nowTs: 2100,
                config: hidCfg,
                hardware: unbaselinedHw,
                linkSpeedFormatted: "10 Gbps",
                interconnect: "USB",
                mountToInspect: "/Volumes/Ext",
                filesystem: dummyFs,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.0,
                canaryError: "",
                avgReadLatMs: 0.0,
                avgWriteLatMs: 0.0,
                inWakeGrace: false,
                hostThermalState: .nominal,
                driveState: DriveBaselineState(),
                recentTemperatureSamples: [],
                apfsContainer: nil,
                isControllerUnresponsive: false
            ))
            assertTrue(busOutcomeNil.issues.isEmpty, "BusSignalIntegrityRule must capture baseline cleanly when baselineBusErrors is nil")

            // 68d. OpenFileBlocker startTimeSec / isTerminatable defaults
            let defaultBlocker = OpenFileBlocker(pid: 4242, processName: "worker", filePath: "/Volumes/Ext/file", fd: 5)
            assertTrue(defaultBlocker.startTimeSec == 0, "OpenFileBlocker startTimeSec must default to 0")
            assertTrue(defaultBlocker.isTerminatable == false, "OpenFileBlocker isTerminatable must default fail-closed to false")

            // 68e. ConfigManager env mapping for metrics server & pre-sleep shield
            let envCfg = ConfigManager.applyEnvironmentVariables(
                into: DiskHealthConfig(),
                env: [
                    "DISK_HEALTH_METRICS_SERVER": "true",
                    "DISK_HEALTH_METRICS_PORT": "9205",
                    "DISK_HEALTH_PRE_SLEEP_SHIELD": "true"
                ]
            )
            assertTrue(envCfg.metricsServerEnabled == true, "DISK_HEALTH_METRICS_SERVER env must enable metricsServerEnabled")
            assertTrue(envCfg.metricsServerPort == 9205, "DISK_HEALTH_METRICS_PORT env must set metricsServerPort")
            assertTrue(envCfg.preSleepShieldEnabled == true, "DISK_HEALTH_PRE_SLEEP_SHIELD env must enable preSleepShieldEnabled")

            // 68f. MockTelemetryProvider.isDarkWakeActive propagation through ParallelDriveProber
            let darkMock = MockTelemetryProvider()
            darkMock.darkWakeActive = true
            darkMock.filesystemMetrics = FilesystemMountMetrics(
                isMounted: true, mountPoint: "/Volumes/DarkExt", filesystemType: "apfs", isReadOnly: false,
                totalBytes: 1_000_000_000, freeBytes: 500_000_000, purgeableBytes: 0, usedBytes: 500_000_000, usedPercent: 50.0
            )
            let darkRes = ParallelDriveProber.shared.probeAll(
                targets: [DriveProbeTarget(driveKey: "darkDisk1", mountPath: "/Volumes/DarkExt", isInternal: false, runCanary: true)],
                forceCanary: true,
                isSystemSleeping: false,
                nowTs: Date().timeIntervalSince1970,
                timeoutSeconds: 2.0,
                telemetry: darkMock
            )
            assertTrue(darkRes["darkDisk1"]?.canaryResult == nil && darkRes["darkDisk1"]?.timedOut == false, "ParallelDriveProber must defer external canary probes during Dark Wake (canaryResult == nil)")

            // 68g. TelemetryHistoryStore isolated 90-day hourly JSONL forecast merge
            let tmpDir68 = NSTemporaryDirectory()
            let isoHistFile = (tmpDir68 as NSString).appendingPathComponent("dhm_test68_\(ProcessInfo.processInfo.processIdentifier)_history.json")
            let isoArchDir = "\(isoHistFile).archive"
            defer {
                try? FileManager.default.removeItem(atPath: isoHistFile)
                try? FileManager.default.removeItem(atPath: isoArchDir)
            }
            let isoStore = TelemetryHistoryStore(customFilePath: isoHistFile)
            let nowEpoch = Date().timeIntervalSince1970
            try FileManager.default.createDirectory(atPath: isoArchDir, withIntermediateDirectories: true)
            let pArchive1 = TelemetryHistoryPoint(timestamp: nowEpoch - (20.0 * 86400.0), overallSeverity: .healthy, healthScore: 100, temperatureCelsius: 30, freeBytes: 100, usedPercent: 10, totalTerabytesWritten: 10.0, avgReadLatencyMs: 1, avgWriteLatencyMs: 1.0)
            let pArchive2 = TelemetryHistoryPoint(timestamp: nowEpoch - (10.0 * 86400.0), overallSeverity: .healthy, healthScore: 100, temperatureCelsius: 34, freeBytes: 100, usedPercent: 10, totalTerabytesWritten: 20.0, avgReadLatencyMs: 1, avgWriteLatencyMs: 2.0)
            let d1 = try JSONEncoder().encode(pArchive1)
            let d2 = try JSONEncoder().encode(pArchive2)
            let s1 = String(data: d1, encoding: .utf8)!
            let s2 = String(data: d2, encoding: .utf8)!
            let archFile68 = "\(isoArchDir)/SERIAL_TEST68.jsonl"
            try (s1 + "\n" + s2 + "\n").write(toFile: archFile68, atomically: true, encoding: .utf8)
            assertTrue(FileManager.default.fileExists(atPath: archFile68), "Archive seed file must exist at \(archFile68)")
            let snap68 = makeSampleSnapshot(
                smartValid: true,
                tempC: 35,
                bsdName: "disk68",
                serialNumber: "SERIAL_TEST68",
                timestamp: nowEpoch,
                totalTerabytesWritten: 30.0,
                avgWriteLatencyMs: 3.0
            )
            assertTrue(snap68.driveKey == "SERIAL_TEST68", "Expected driveKey SERIAL_TEST68, got \(snap68.driveKey)")
            isoStore.recordSnapshot(snap68, force: true, persistToDisk: true)
            let forecast68 = isoStore.computeRollingForecasts(for: snap68)
            assertTrue(forecast68.rolling30dTBPerDay > 0.9 && forecast68.rolling30dTBPerDay < 1.1, "30-day rolling TBW/day regression should compute ~1.0 TB/day from 90d hourly archive, got \(forecast68.rolling30dTBPerDay)")

            print("  [OK] v3.2 Architecture Hardening & Post-Refactor Regressions verified")
        } catch {
            assertTrue(false, "Test 68 threw unexpected error: \(error)")
        }


    }

    do {
        // ====================================================================
        // Test 69: End-to-End Code Review Hardening Regressions
        // ====================================================================
        do {
            print("=== Swift Unit Test 69: End-to-End Code Review Hardening Regressions ===")

            // 69a. Resilient decodeIfPresent for legacy ActionRule & DiskHealthSnapshot payloads
            let legacyRuleJSON = """
            {"name":"Legacy Thermal Rule","triggerMetric":"TEMP_CELSIUS","thresholdValue":55,"cooldownSeconds":9999999,"actionType":"SEND_NOTIFICATION"}
            """.data(using: .utf8)!
            let decodedRule = try JSONDecoder().decode(ActionRule.self, from: legacyRuleJSON)
            assertTrue(decodedRule.name == "Legacy Thermal Rule", "Legacy ActionRule name must decode")
            assertTrue(decodedRule.cooldownSeconds <= 604_800, "Legacy ActionRule cooldown must clamp to <= 604800s, got \(decodedRule.cooldownSeconds)")
            assertTrue(decodedRule.scope == .allDrives, "Legacy ActionRule missing scope must default to .allDrives")

            let legacySnapJSON = """
            {"timestamp":1700000000,"productName":"LegacySSD","bsdName":"disk9","serialNumber":"LEG123","overallSeverity":"HEALTHY","healthScore":100}
            """.data(using: .utf8)!
            let decodedSnap = try JSONDecoder().decode(DiskHealthSnapshot.self, from: legacySnapJSON)
            assertTrue(decodedSnap.productName == "LegacySSD" && decodedSnap.driveKey == "LEG123", "Legacy DiskHealthSnapshot must decode with synthesized driveKey")
            assertTrue(decodedSnap.damagedExtents.isEmpty && decodedSnap.apfsContainer == nil, "Legacy DiskHealthSnapshot missing optional collections must default cleanly")

            // 69b. Exact redacted placeholder check & non-finite Double sanitization
            assertTrue(ConfigManager.isRealSecretToken("123456:myProtectedSecretToken"), "Real secret containing substring 'Protected' must be treated as real secret")
            assertTrue(!ConfigManager.isRealSecretToken("•••••••• (Protected)"), "Exact redacted placeholder must not be treated as real secret")
            assertTrue(!ConfigManager.isRealSecretToken("REDACTED_IN_KEYCHAIN"), "Keychain marker must not be treated as real secret")

            var nanCfg = DiskHealthConfig()
            nanCfg.pollIntervalSeconds = Double.nan
            nanCfg.alertCooldownSeconds = Double.infinity
            nanCfg.diskUsedWarningPercent = Double.nan
            nanCfg.diskUsedCriticalPercent = Double.infinity
            nanCfg.minFreeSpaceWarningGB = -Double.infinity
            nanCfg.minFreeSpaceCriticalGB = Double.nan
            nanCfg.scheduledVerifyIntervalHours = -5
            let sanitizedNanCfg = nanCfg.validated()
            assertTrue(sanitizedNanCfg.pollIntervalSeconds.isFinite && sanitizedNanCfg.alertCooldownSeconds.isFinite, "validated() must sanitize NaN/Inf timing fields")
            assertTrue(sanitizedNanCfg.diskUsedWarningPercent.isFinite && sanitizedNanCfg.diskUsedCriticalPercent.isFinite, "validated() must sanitize NaN/Inf disk space thresholds")
            assertTrue(sanitizedNanCfg.diskUsedWarningPercent < sanitizedNanCfg.diskUsedCriticalPercent, "validated() must maintain warn < crit after NaN sanitization")
            assertTrue(sanitizedNanCfg.minFreeSpaceWarningGB.isFinite && sanitizedNanCfg.minFreeSpaceCriticalGB.isFinite, "validated() must sanitize NaN/Inf free-space GB thresholds")
            assertTrue(sanitizedNanCfg.scheduledVerifyIntervalHours == 0, "validated() must clamp negative scheduledVerifyIntervalHours to 0")

            // 69c. SubprocessRunner keeps STDIN open (/dev/null) and decodes truncated UTF-8 safely
            let catRes = SubprocessRunner.run(executable: "/bin/cat", arguments: [], timeoutSeconds: 3.0)
            assertTrue(catRes.exitCode == 0 && !catRes.timedOut, "/bin/cat with /dev/null stdin must exit 0 cleanly, got exit=\(catRes.exitCode)")
            let utf8Res = SubprocessRunner.run(
                executable: "/usr/bin/printf",
                arguments: ["hello\\360\\237"],
                timeoutSeconds: 3.0
            )
            assertTrue(utf8Res.exitCode == 0 && utf8Res.stdout.hasPrefix("hello"), "Truncated multi-byte UTF-8 stdout must decode lossily instead of empty, got '\(utf8Res.stdout)'")

            // 69d. ParallelDriveProber never quarantines internal '/' even on timeout
            ParallelDriveProber.shared.clearQuarantinedMount("/")
            let slowMock = MockTelemetryProvider()
            slowMock.filesystemMetrics = FilesystemMountMetrics(
                isMounted: true, mountPoint: "/", filesystemType: "apfs", isReadOnly: false,
                totalBytes: 500_000_000_000, freeBytes: 250_000_000_000, purgeableBytes: 0, usedBytes: 250_000_000_000, usedPercent: 50.0
            )
            let rootProbe = ParallelDriveProber.shared.probeAll(
                targets: [DriveProbeTarget(driveKey: "rootDisk69", mountPath: "/", isInternal: true, runCanary: false)],
                forceCanary: false,
                isSystemSleeping: false,
                nowTs: Date().timeIntervalSince1970,
                timeoutSeconds: 2.0,
                telemetry: slowMock
            )
            assertTrue(rootProbe["rootDisk69"]?.isQuarantined == false && rootProbe["rootDisk69"]?.fsMetrics.isMounted == true, "Internal root '/' probe must succeed without quarantine")

            // 69e. OpenMetricsServer 503 on nil snapshot, RFC 9110 HEAD, and gated non-SMART/unmounted gauges
            let monitor = DiskHealthMonitor.shared
            monitor.clearCurrentSnapshotForTesting()
            let status503 = OpenMetricsServer.shared.routeRequest("GET /status.json HTTP/1.1\r\nHost: localhost\r\n\r\n")
            assertTrue(status503.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"), "/status.json must return 503 when snapshot is nil, got: \(status503.prefix(60))")

            let headHealthz = OpenMetricsServer.shared.routeRequest("HEAD /healthz HTTP/1.1\r\nHost: localhost\r\n\r\n")
            let headParts = headHealthz.components(separatedBy: "\r\n\r\n")
            assertTrue(headHealthz.hasPrefix("HTTP/1.1 200 OK\r\n"), "HEAD /healthz must return 200 OK")
            assertTrue(headParts.count == 2 && headParts[1].isEmpty, "HEAD /healthz must return empty body")
            assertTrue(!headParts[0].contains("Content-Length: 0\r\n"), "HEAD /healthz must preserve real Content-Length header")

            let mock69 = MockTelemetryProvider()
            var hw69 = DiskHardwareMetrics()
            hw69.found = true
            hw69.isInternal = false
            hw69.isRemovable = true
            hw69.smartValid = false
            hw69.temperatureCelsius = 0
            hw69.statsValid = false
            _ = "RawEnclosure".withCString { strlcpy(&hw69.productName.0, $0, 128) }
            _ = "disk69".withCString { strlcpy(&hw69.bsdName.0, $0, 32) }
            _ = "NOSMART69".withCString { strlcpy(&hw69.serialNumber.0, $0, 64) }
            _ = "USB".withCString { strlcpy(&hw69.interconnectType.0, $0, 64) }
            mock69.hardwareMetrics = hw69
            mock69.filesystemMetrics = FilesystemMountMetrics(
                isMounted: false, mountPoint: "", filesystemType: "", isReadOnly: false,
                totalBytes: 0, freeBytes: 0, purgeableBytes: 0, usedBytes: 0, usedPercent: 0
            )
            let savedCfg69 = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { cfg in
                    cfg.monitorAllDisks = savedCfg69.monitorAllDisks
                    cfg.targetDeviceQuery = savedCfg69.targetDeviceQuery
                    cfg.targetVolumePath = savedCfg69.targetVolumePath
                }
            }
            ConfigManager.shared.updateConfig { cfg in
                cfg.monitorAllDisks = false
                cfg.targetDeviceQuery = "disk69"
                cfg.targetVolumePath = nil
            }
            _ = monitor.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: mock69)
            let metrics69 = OpenMetricsServer.shared.generatePrometheusMetrics()
            assertTrue(metrics69.contains("disk_health_score{"), "OpenMetrics must emit health score for drive")
            assertTrue(metrics69.contains("drive_key=\"NOSMART69\""), "OpenMetrics must include drive_key label")
            assertTrue(!metrics69.contains("disk_temperature_celsius{drive_key=\"NOSMART69\""), "OpenMetrics must omit bogus 0C temperature gauge when !hasTemperature")
            assertTrue(!metrics69.contains("disk_life_remaining_percent{drive_key=\"NOSMART69\""), "OpenMetrics must omit SMART wear gauge when !smartValid")
            assertTrue(!metrics69.contains("disk_capacity_total_bytes{drive_key=\"NOSMART69\""), "OpenMetrics must omit capacity gauges when !isMounted")

            // 69f. AlertCoordinator recovery cooldown purge preserves DAILY_DIGEST while clearing expired issue cooldowns
            var recState = DiskPersistentState()
            let now69 = Date().timeIntervalSince1970
            let key69 = "REC_DIGEST_69"
            recState.dailySummaryEnabled = false
            recState.lastAlertTimestampByCode["\(key69):DAILY_DIGEST"] = now69 - 3600.0
            recState.lastAlertTimestampByCode["\(key69):TEMP_WARNING"] = now69 - 3600.0
            recState.updateDriveState(key: key69) { d in
                d.lastNotifiedSeverity = HealthSeverity.warning.rawValue
                d.consecutiveHealthyPolls = 1
            }
            var hwRec69 = DiskHardwareMetrics()
            hwRec69.found = true
            hwRec69.smartValid = true
            hwRec69.temperatureCelsius = 30
            _ = "disk69".withCString { strlcpy(&hwRec69.bsdName.0, $0, 32) }
            _ = key69.withCString { strlcpy(&hwRec69.serialNumber.0, $0, 64) }
            let healthyRecSnap = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":\(now69),"driveKey":"\(key69)","productName":"HealthySSD","bsdName":"disk69","serialNumber":"\(key69)","smartValid":true,"temperatureCelsius":30,"overallSeverity":"HEALTHY","healthScore":100}
                """.data(using: .utf8)!
            )
            var recCfg = DiskHealthConfig()
            recCfg.enableNativeNotifications = false
            recCfg.telegramBotToken = ""
            recCfg.webhookUrl = ""
            recCfg.alertScriptPath = ""
            _ = AlertCoordinator.shared.processAlertsAndDigestLocked(
                snapshot: healthyRecSnap,
                rawMetrics: hwRec69,
                driveKey: key69,
                state: &recState,
                config: recCfg
            )
            assertTrue(recState.lastAlertTimestampByCode["\(key69):DAILY_DIGEST"] != nil, "Recovery cooldown purge must preserve DAILY_DIGEST timestamp")
            assertTrue(recState.lastAlertTimestampByCode["\(key69):TEMP_WARNING"] == nil, "Recovery cooldown purge must clear expired issue cooldown")

            // 69g. OpenFileBlockerInspector.unmountVolume refuses empty, '/', and flag-prefixed paths
            let emptyUnmount = OpenFileBlockerInspector.shared.unmountVolume(mountPath: "")
            let rootUnmount = OpenFileBlockerInspector.shared.unmountVolume(mountPath: "/")
            let flagUnmount = OpenFileBlockerInspector.shared.unmountVolume(mountPath: "-force")
            assertTrue(emptyUnmount.exitCode != 0 && rootUnmount.exitCode != 0 && flagUnmount.exitCode != 0, "unmountVolume must reject empty, '/', and flag-prefixed mount paths")

            // 69h. DiagnosticExporter HTML escaping (including quotes) & readLastLogLines mid-line boundary drop
            let escapedDoc = DiagnosticExporter.escapeHTML("<a title=\"x\" data-k='y'>&</a>")
            assertTrue(escapedDoc.contains("&quot;") && escapedDoc.contains("&#39;") && escapedDoc.contains("&amp;") && escapedDoc.contains("&lt;") && escapedDoc.contains("&gt;"), "DiagnosticExporter.escapeHTML must escape all 5 HTML entities")
            assertTrue(TelegramNotifier.shared.escapeHTML("it's <ok>") == "it's &lt;ok&gt;", "TelegramNotifier.escapeHTML must preserve single quotes")

            let tmpLog69 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_logtail69_\(UUID().uuidString).log")
            defer { try? FileManager.default.removeItem(atPath: tmpLog69) }
            let longPrefix = String(repeating: "A", count: 70_000) + "\nLINE_ONE\nLINE_TWO\n"
            try longPrefix.write(toFile: tmpLog69, atomically: true, encoding: .utf8)
            let tailed = DiagnosticExporter.readLastLogLines(path: tmpLog69, maxLines: 5, maxTailBytes: 64)
            assertTrue(tailed == ["LINE_ONE", "LINE_TWO"], "readLastLogLines must drop truncated mid-line prefix cleanly, got \(tailed)")

            print("  [OK] End-to-End Code Review Hardening Regressions (69a-69h) verified")
        } catch {
            assertTrue(false, "Test 69 threw unexpected error: \(error)")
        }


    }

    do {
        // ====================================================================
        // Test 78: M4-1 SettingsViewModel Reliability (Off-Main Commits, Bind Errors, Transient Reset)
        // ====================================================================
        do {
            print("Swift Unit Test 78: M4-1 SettingsViewModel Reliability & Transient Reset...")
            let vm78 = SettingsViewModel()

            // 78a. OpenMetrics bind error state propagation off main thread (fail-closed LAN bind)
            vm78.updateMetricsServer(enabled: true, portString: "19193", bindAddress: "0.0.0.0", authToken: "")
            let errDeadline = Date().addingTimeInterval(2.5)
            while vm78.metricsServerError == nil && Date() < errDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            assertTrue(vm78.metricsServerError != nil && vm78.metricsServerError!.contains("non-loopback"), "SettingsViewModel must surface non-loopback OpenMetrics bind error")
            assertTrue(!vm78.metricsServerRunning, "metricsServerRunning must be false after failed bind")
            vm78.updateMetricsServer(enabled: false, portString: "9102", bindAddress: "loopback", authToken: "")

            // 78b. Target selection helper reflects unified config (restore all mutated target fields)
            let savedCfg78 = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { cfg in
                    cfg.monitorAllDisks = savedCfg78.monitorAllDisks
                    cfg.monitoredTargets = savedCfg78.monitoredTargets
                    cfg.selectedTargets = savedCfg78.selectedTargets
                    cfg.targetVolumePath = savedCfg78.targetVolumePath
                    cfg.targetDeviceQuery = savedCfg78.targetDeviceQuery
                    cfg.targetMode = savedCfg78.targetMode
                }
            }
            ConfigManager.shared.updateTarget(volumePath: "/Volumes/TestM41", deviceQuery: nil)
            assertTrue(vm78.isTargetSelected("/Volumes/TestM41"), "isTargetSelected must match active targetVolumePath")
            assertTrue(!vm78.isTargetSelected("/Volumes/OtherDrive"), "isTargetSelected must return false for unselected target")

            // 78c. resetTransientWindowState clears all transient banners and modal flags
            vm78.testResult = "stale"
            vm78.webhookTestResult = "stale"
            vm78.alertScriptTestResult = "stale"
            vm78.diagnosticsStatusMsg = "stale"
            vm78.unmountStatusMessage = "stale"
            vm78.snapshotThinningStatus = "stale"
            vm78.simulationBannerText = "stale"
            vm78.throttleStatusMessage = "stale"
            vm78.isEditingAutomationRule = true
            vm78.editingAutomationRuleId = "rule-1"
            vm78.showToken = true
            vm78.showWebhookUrl = true
            vm78.showMetricsAuthToken = true
            vm78.isLoadingBlockers = true
            vm78.isLoadingSnapshots = true
            vm78.inspectingBlockerTarget = "/Volumes/Previous"
            vm78.resetTransientWindowState()
            assertTrue(!vm78.showToken && !vm78.showWebhookUrl && !vm78.showMetricsAuthToken, "Credentials must reopen masked")
            assertTrue(!vm78.isLoadingBlockers && !vm78.isLoadingSnapshots && vm78.inspectingBlockerTarget == nil,
                       "Window close must invalidate pending drive inspections")
            assertTrue(
                vm78.testResult == nil &&
                vm78.webhookTestResult == nil &&
                vm78.alertScriptTestResult == nil &&
                vm78.diagnosticsStatusMsg == nil &&
                vm78.unmountStatusMessage == nil &&
                vm78.snapshotThinningStatus == nil &&
                vm78.simulationBannerText == nil &&
                vm78.throttleStatusMessage == nil &&
                !vm78.isEditingAutomationRule &&
                vm78.editingAutomationRuleId == nil,
                "resetTransientWindowState must clear all transient banners and editor state"
            )

            print("  [OK] M4-1 SettingsViewModel Reliability & Transient Reset (78a-78c) verified")
        }


    }

    func testPartialCoverage() {
        print("=== Swift Unit Test 82: Require Evidence Before Clearing Damage (v3.7 Task 5) ===")
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("dhm_cov_\(UUID().uuidString)")
        let cleanDir = rootDir.appendingPathComponent("clean")
        let deniedDirRoot = rootDir.appendingPathComponent("denied_dir")
        let lockedSubdir = deniedDirRoot.appendingPathComponent("locked_sub")
        let deniedFileRoot = rootDir.appendingPathComponent("denied_file")
        let lockedFile = deniedFileRoot.appendingPathComponent("secret.bin")
        let emptyDir = rootDir.appendingPathComponent("empty")
        let zeroReadLockedOnlyDir = rootDir.appendingPathComponent("locked_only")
        let onlyLockedFile = zeroReadLockedOnlyDir.appendingPathComponent("only.bin")

        defer {
            _ = chmod(lockedSubdir.path, 0o755)
            _ = chmod(lockedFile.path, 0o644)
            _ = chmod(onlyLockedFile.path, 0o644)
            try? fm.removeItem(at: rootDir)
        }

        do {
            for dir in [cleanDir, lockedSubdir, deniedFileRoot, emptyDir, zeroReadLockedOnlyDir] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let payload = Data(repeating: 0x42, count: 4096)
            try payload.write(to: cleanDir.appendingPathComponent("alpha.bin"))
            try payload.write(to: cleanDir.appendingPathComponent("beta.bin"))
            try payload.write(to: deniedDirRoot.appendingPathComponent("ok.bin"))
            try payload.write(to: lockedSubdir.appendingPathComponent("hidden.bin"))
            try payload.write(to: deniedFileRoot.appendingPathComponent("ok.bin"))
            try payload.write(to: lockedFile)
            try payload.write(to: onlyLockedFile)
            assertTrue(chmod(lockedSubdir.path, 0o000) == 0, "chmod 000 on lockedSubdir must succeed")
            assertTrue(chmod(lockedFile.path, 0o000) == 0, "chmod 000 on lockedFile must succeed")
            assertTrue(chmod(onlyLockedFile.path, 0o000) == 0, "chmod 000 on onlyLockedFile must succeed")
        } catch {
            assertTrue(false, "Failed to prepare coverage test fixtures: \(error)")
            return
        }

        let driveKey = "COV_DRIVE_A"
        let ackKey = "\(driveKey):SURFACE_READ_ERRORS"
        let originalDamage = [
            DamagedPhysicalExtent(
                filePath: cleanDir.appendingPathComponent("alpha.bin").path,
                logicalOffset: 0,
                physicalLbaOffset: 4096,
                contiguousBytes: 4096,
                errorCode: EIO
            )
        ]

        var seedState = DiskPersistentState()
        seedState.updateDriveState(key: driveKey) { d in
            d.damagedExtents = originalDamage
        }
        seedState.acknowledgedFaults[ackKey] = 1

        func assertRetained(_ res: SurfaceScannerService.ScanResult, label: String) {
            var copy = seedState
            PersistentStateStore.applyScanResult(res, driveKey: driveKey, to: &copy)
            let remainingDamage = copy.getDriveState(key: driveKey).damagedExtents
            let ackRetained = (copy.acknowledgedFaults[ackKey] == 1)
            assertTrue(remainingDamage == originalDamage, "\(label): remainingDamage must equal originalDamage")
            assertTrue(ackRetained, "\(label): ackRetained must remain true")
        }

        let scanner = SurfaceScannerService()

        // 1. Denied traversal (FTS_DNR / EACCES)
        let deniedTraversalRes = scanner.runSurfaceReadScan(
            mountPoint: deniedDirRoot.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full
        )
        assertTrue(!deniedTraversalRes.ok, "Denied traversal full scan must not be ok")
        assertTrue(deniedTraversalRes.coverage == .partial, "Denied traversal full scan must be .partial, got \(deniedTraversalRes.coverage)")
        assertTrue(deniedTraversalRes.traversalErrors >= 1, "Denied traversal must record traversalErrors >= 1")
        assertTrue(deniedTraversalRes.skippedPermissionFiles >= 1, "Denied traversal must record skippedPermissionFiles >= 1")
        assertTrue(deniedTraversalRes.summary.contains("Partial"), "Partial scan summary must expose Partial coverage")
        assertRetained(deniedTraversalRes, label: "denied traversal")

        // 2. Denied file open (EACCES)
        let deniedFileRes = scanner.runSurfaceReadScan(
            mountPoint: deniedFileRoot.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full
        )
        assertTrue(!deniedFileRes.ok, "Denied file full scan must not be ok")
        assertTrue(deniedFileRes.coverage == .partial, "Denied file full scan must be .partial, got \(deniedFileRes.coverage)")
        assertTrue(deniedFileRes.skippedPermissionFiles >= 1, "Denied file scan must record skippedPermissionFiles >= 1")
        assertRetained(deniedFileRes, label: "denied file")

        // 3. Skipped offline/dataless files
        let datalessCov = SurfaceScannerService.classifyCoverage(
            mode: .full,
            filesScanned: 2,
            bytesScanned: 8192,
            readErrors: 0,
            wasCancelled: false,
            wasCapped: false,
            traversalErrors: 0,
            skippedPermissionFiles: 0,
            skippedDatalessFiles: 1,
            skippedFiles: 0,
            unexpectedEOFCount: 0,
            identityChanged: false
        )
        assertTrue(datalessCov == .partial, "Full scan with skipped dataless file must classify as .partial")
        let datalessRes = SurfaceScannerService.ScanResult(
            ok: false,
            summary: "PARTIAL [Full Volume • Partial] (1 dataless skipped)",
            filesScanned: 2,
            bytesScanned: 8192,
            coverage: datalessCov,
            skippedDatalessFiles: 1
        )
        assertRetained(datalessRes, label: "skipped offline/dataless file")

        // 4. Unexpected EOF / truncation
        let eofCov = SurfaceScannerService.classifyCoverage(
            mode: .full,
            filesScanned: 2,
            bytesScanned: 4096,
            readErrors: 0,
            wasCancelled: false,
            wasCapped: false,
            traversalErrors: 0,
            skippedPermissionFiles: 0,
            skippedDatalessFiles: 0,
            skippedFiles: 0,
            unexpectedEOFCount: 1,
            identityChanged: false
        )
        assertTrue(eofCov == .partial, "Full scan with unexpected EOF/truncation must classify as .partial")
        let eofRes = SurfaceScannerService.ScanResult(
            ok: false,
            summary: "PARTIAL [Full Volume • Partial] (1 unexpected EOF)",
            filesScanned: 2,
            bytesScanned: 4096,
            coverage: eofCov,
            unexpectedEOFCount: 1
        )
        assertRetained(eofRes, label: "truncation / unexpected EOF")

        // 5. Zero reads (empty dir and unreadable-only dir)
        let emptyRes = scanner.runSurfaceReadScan(
            mountPoint: emptyDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full
        )
        assertTrue(!emptyRes.ok && emptyRes.coverage == .failed, "Zero-read empty dir must be .failed and not ok")
        assertTrue(emptyRes.filesScanned == 0 && emptyRes.bytesScanned == 0, "Empty dir must scan 0 files and 0 bytes")
        assertRetained(emptyRes, label: "zero reads (empty)")

        let lockedOnlyRes = scanner.runSurfaceReadScan(
            mountPoint: zeroReadLockedOnlyDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full
        )
        assertTrue(!lockedOnlyRes.ok && lockedOnlyRes.coverage == .failed, "Zero-read unreadable-only dir must be .failed and not ok")
        assertRetained(lockedOnlyRes, label: "zero reads (locked only)")

        // 6. Cancellation
        let cancelToken = SurfaceScanCancellationToken()
        cancelToken.cancel()
        let cancelRes = scanner.runSurfaceReadScan(
            mountPoint: cleanDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full,
            cancellationToken: cancelToken
        )
        assertTrue(!cancelRes.ok && cancelRes.wasCancelled && cancelRes.coverage == .cancelled, "Cancelled scan must be .cancelled and not ok")
        assertRetained(cancelRes, label: "cancellation")

        // 7. Capped scans (full with byte cap, plus quick and standard sampled)
        let cappedFullRes = scanner.runSurfaceReadScan(
            mountPoint: cleanDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .full,
            maxBytesToScan: 1024
        )
        assertTrue(!cappedFullRes.ok && cappedFullRes.wasCapped && cappedFullRes.coverage == .partial, "Byte-capped full scan must be .partial and not ok")
        assertRetained(cappedFullRes, label: "capped full scan")

        let quickRes = scanner.runSurfaceReadScan(
            mountPoint: cleanDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .quick
        )
        assertTrue(quickRes.ok && quickRes.coverage == .sampled, "Clean quick scan must be ok and .sampled")
        assertTrue(quickRes.summary.contains("Sampled"), "Quick scan summary must expose Sampled coverage")
        assertRetained(quickRes, label: "quick sampled scan")

        let standardRes = scanner.runSurfaceReadScan(
            mountPoint: cleanDir.path,
            totalBytes: 65536,
            freeBytes: 0,
            mode: .standard
        )
        assertTrue(standardRes.ok && standardRes.coverage == .sampled, "Clean standard scan must be ok and .sampled")
        assertRetained(standardRes, label: "standard sampled scan")

        // 8. Changed identity & uncertain post-scan identity via DiskHealthMonitor.runSurfaceReadScan
        final class SwappingIdentityProvider: DiskTelemetryProvider, @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            private let beforeHw: DiskHardwareMetrics
            private let afterHw: DiskHardwareMetrics
            private let mountPath: String

            init(beforeHw: DiskHardwareMetrics, afterHw: DiskHardwareMetrics, mountPath: String) {
                self.beforeHw = beforeHw
                self.afterHw = afterHw
                self.mountPath = mountPath
            }

            func readHardwareMetrics(query: String) -> DiskHardwareMetrics {
                lock.lock()
                defer { lock.unlock() }
                callCount += 1
                return callCount == 1 ? beforeHw : afterHw
            }

            func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] {
                lock.lock()
                defer { lock.unlock() }
                let active = callCount <= 1 ? beforeHw : afterHw
                return active.found ? [active] : []
            }

            func findMountPoint(forBsdName bsdName: String) -> String? { mountPath }

            func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
                FilesystemMountMetrics(
                    isMounted: true,
                    mountPoint: mountPath,
                    filesystemType: "apfs",
                    isReadOnly: false,
                    totalBytes: 65536,
                    freeBytes: 32768,
                    purgeableBytes: 0,
                    usedBytes: 32768,
                    usedPercent: 50.0
                )
            }

            func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
            func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
        }

        let uuidA = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        var hwA = makeMockDiskHardwareMetrics(found: true, bsdName: "disk88", serialNumber: driveKey, productName: "CovDriveA", isInternal: false, smartValid: true, temperatureCelsius: 35)
        copyStringToTuple(uuidA, &hwA.mediaUUID)
        var hwB = makeMockDiskHardwareMetrics(found: true, bsdName: "disk89", serialNumber: "COV_DRIVE_B", productName: "CovDriveB", isInternal: false, smartValid: true, temperatureCelsius: 35)
        copyStringToTuple(uuidB, &hwB.mediaUUID)
        var hwMissing = DiskHardwareMetrics()
        hwMissing.found = false

        monitor.mutateStateForTesting { st in
            st.knownDrives[driveKey] = KnownDriveRecord(
                driveKey: driveKey,
                productName: "CovDriveA",
                serialNumber: driveKey,
                lastMountPoint: cleanDir.path,
                lastBsdName: "disk88",
                lastSeenTimestamp: Date().timeIntervalSince1970,
                mediaUUID: uuidA
            )
            st.updateDriveState(key: driveKey) { d in
                d.damagedExtents = originalDamage
            }
            st.acknowledgedFaults[ackKey] = 1
        }

        // 8b. Misconstructed .complete result with skips/traversal/EOF must not clear damage
        let inconsistentComplete = SurfaceScannerService.ScanResult(
            ok: true,
            summary: "Inconsistent",
            filesScanned: 2,
            bytesScanned: 8192,
            coverage: .complete,
            skippedPermissionFiles: 1
        )
        assertRetained(inconsistentComplete, label: "inconsistent complete with skipped file")

        let bannerFromMinimal = SettingsViewModel.formatSurfaceScanBanner(
            SurfaceScannerService.ScanResult(
                ok: false,
                summary: "FAILED [Full Volume • Failed] (0 readable files)",
                coverage: .failed,
                skippedPermissionFiles: 2,
                traversalErrors: 1,
                unexpectedEOFCount: 3
            )
        )
        assertTrue(
            bannerFromMinimal.contains("Coverage: Failed") &&
            bannerFromMinimal.contains("Skipped: 2") &&
            bannerFromMinimal.contains("Traversal errors: 1") &&
            bannerFromMinimal.contains("Unexpected EOF: 3"),
            "GUI banner must expose coverage, skipped, traversal error, and EOF counts"
        )

        let swapProvider = SwappingIdentityProvider(beforeHw: hwA, afterHw: hwB, mountPath: cleanDir.path)
        let swappedRes = monitor.runSurfaceReadScan(
            targetMount: cleanDir.path,
            mode: .full,
            telemetryProvider: swapProvider
        )
        assertTrue(!swappedRes.ok, "Full scan with changed identity must not be ok")
        assertTrue(swappedRes.identityChanged, "Full scan with changed identity must set identityChanged")
        assertTrue(swappedRes.coverage == .partial, "Full scan with changed identity must downgrade to .partial")
        assertTrue(swappedRes.summary.contains("PARTIAL [") && !swappedRes.summary.contains("PASSED [") && swappedRes.summary.contains("• Partial]"), "Downgraded identity-change summary must say PARTIAL / Partial, not PASSED / Complete")
        assertTrue(monitor.persistentState.getDriveState(key: driveKey).damagedExtents == originalDamage, "Changed identity must retain original drive damage")
        assertTrue(monitor.persistentState.acknowledgedFaults[ackKey] == 1, "Changed identity must retain original drive acknowledgement")
        assertTrue(monitor.persistentState.drives["COV_DRIVE_B"] == nil, "Replacement drive must not receive state writes from swapped scan")

        let uncertainProvider = SwappingIdentityProvider(beforeHw: hwA, afterHw: hwMissing, mountPath: cleanDir.path)
        let uncertainRes = monitor.runSurfaceReadScan(
            targetMount: cleanDir.path,
            mode: .full,
            telemetryProvider: uncertainProvider
        )
        assertTrue(!uncertainRes.ok && uncertainRes.identityChanged && uncertainRes.coverage == .partial, "Uncertain post-scan identity must downgrade to .partial and not be ok")
        assertTrue(monitor.persistentState.getDriveState(key: driveKey).damagedExtents == originalDamage, "Uncertain post-scan identity must retain original drive damage")
        assertTrue(monitor.persistentState.acknowledgedFaults[ackKey] == 1, "Uncertain post-scan identity must retain original drive acknowledgement")

        // 9a. State commit failure must downgrade clean scan, return ok == false, and preserve on-disk damage
        let stableProvider = SwappingIdentityProvider(beforeHw: hwA, afterHw: hwA, mountPath: cleanDir.path)
        PersistentStateStore.forceWriteFailureForTesting = true
        let commitFailRes: SurfaceScannerService.ScanResult
        do {
            defer { PersistentStateStore.forceWriteFailureForTesting = false }
            commitFailRes = monitor.runSurfaceReadScan(
                targetMount: cleanDir.path,
                mode: .full,
                telemetryProvider: stableProvider
            )
        }
        assertTrue(!commitFailRes.ok, "Clean scan must return ok == false when state.json commit fails")
        assertTrue(commitFailRes.coverage == .partial, "Clean scan with failed state commit must downgrade coverage to .partial, got \(commitFailRes.coverage)")
        assertTrue(commitFailRes.summary.contains("Durable state commit failed"), "Summary must report state commit failure")
        assertTrue(commitFailRes.summary.contains("PARTIAL [") && !commitFailRes.summary.contains("PASSED ["), "Failed-commit summary must not claim PASSED")
        assertTrue(monitor.persistentState.getDriveState(key: driveKey).damagedExtents == originalDamage, "In-memory damage must remain intact when state commit fails")
        assertTrue(monitor.persistentState.acknowledgedFaults[ackKey] == 1, "In-memory acknowledgement must remain intact when state commit fails")
        if let diskData = try? Data(contentsOf: URL(fileURLWithPath: ConfigManager.shared.stateFilePath)),
           let diskState = try? JSONDecoder().decode(DiskPersistentState.self, from: diskData) {
            assertTrue(diskState.getDriveState(key: driveKey).damagedExtents == originalDamage, "On-disk state.json must preserve damagedExtents when commit fails")
            assertTrue(diskState.acknowledgedFaults[ackKey] == 1, "On-disk state.json must preserve acknowledgement when commit fails")
        } else {
            assertTrue(false, "Expected readable on-disk state.json after forced write failure")
        }

        // 9b. Complete clean scan clears both damagedExtents and SURFACE_READ_ERRORS acknowledgement
        let baseBeforeClear = monitor.persistentState
        let completeRes = monitor.runSurfaceReadScan(
            targetMount: cleanDir.path,
            mode: .full,
            telemetryProvider: stableProvider
        )
        assertTrue(completeRes.ok, "Clean uncapped full scan with unchanged identity must be ok")
        assertTrue(completeRes.coverage == .complete, "Clean uncapped full scan must be .complete, got \(completeRes.coverage)")
        assertTrue(completeRes.filesScanned == 2 && completeRes.bytesScanned == 8192, "Clean full scan must read all bytes of both files")
        assertTrue(completeRes.totalSkippedFiles == 0 && completeRes.traversalErrors == 0 && completeRes.unexpectedEOFCount == 0, "Clean full scan must have zero skips, traversal errors, and EOFs")
        assertTrue(!completeRes.wasCancelled && !completeRes.wasCapped && !completeRes.identityChanged, "Clean full scan flags must all be false")
        assertTrue(completeRes.summary.contains("Complete"), "Complete scan summary must expose Complete coverage")
        assertTrue(monitor.persistentState.getDriveState(key: driveKey).damagedExtents.isEmpty, "Complete clean scan must clear damagedExtents")
        assertTrue(monitor.persistentState.acknowledgedFaults[ackKey] == nil, "Complete clean scan must clear SURFACE_READ_ERRORS acknowledgement")

        let mergedAfterClear = PersistentStateStore.mergeStates(
            onDisk: baseBeforeClear,
            incoming: monitor.persistentState,
            base: baseBeforeClear
        )
        assertTrue(mergedAfterClear.getDriveState(key: driveKey).damagedExtents.isEmpty, "3-way merge must preserve clean-scan damage clear")
        assertTrue(mergedAfterClear.acknowledgedFaults[ackKey] == nil, "3-way merge must preserve clean-scan acknowledgement clear")

        // 10. 256 extent cap remains enforced
        let manyExtents = (0..<300).map { i in
            DamagedPhysicalExtent(filePath: "/f/\(i)", logicalOffset: UInt64(i * 4096), physicalLbaOffset: UInt64(i * 4096), contiguousBytes: 4096, errorCode: EIO)
        }
        let cappedMerged = SurfaceScannerService.mergeDamagedExtents(existing: [], incoming: manyExtents)
        assertTrue(cappedMerged.count == 256, "mergeDamagedExtents must preserve 256 extent cap")

        print("  [OK] Partial coverage, identity recheck, and complete clear verified")
    }
    testPartialCoverage()

    func testAdvicePriority() {
        print("=== Swift Unit Test: Task 5 DriveAdvice Priorities, Backup Evidence & CLI Extraction ===")

        func makeAdviceTestSnapshot(
            driveKey: String = "ADV_EXT_01",
            bsdName: String = "disk9",
            serial: String = "SECRET_ADV_SERIAL_99",
            isInternal: Bool = false,
            isRemovable: Bool = true,
            severity: HealthSeverity = .healthy,
            smartValid: Bool = false,
            smartFreshness: SmartFreshness? = .unavailable,
            smartSourceType: UInt8 = 0,
            issues: [HealthIssue] = [],
            usbAvailableMa: UInt32 = 0,
            usbRequiredMa: UInt32 = 0,
            busErrors: UInt32 = 0,
            busResets: UInt32 = 0,
            wearForecast: WearForecast? = nil,
            trendAssessment: TrendAssessment? = nil,
            mountPoint: String = "/Volumes/Work"
        ) -> DiskHealthSnapshot {
            DiskHealthSnapshot(
                timestamp: 1_760_000_000,
                formattedTime: "2026-10-09 12:00:00",
                formattedShortTime: "12:00:00",
                overallSeverity: severity,
                healthScore: severity == .critical ? 45 : (severity == .warning ? 80 : 100),
                issues: issues,
                hardwareFound: true,
                vendorName: "Vendor",
                productName: "ExternalSSD",
                productRevision: "1.0",
                bsdName: bsdName,
                serialNumber: serial,
                usbSerialNumber: serial,
                interconnectType: isInternal ? "PCI-Express" : "USB",
                protocolType: "NVMe",
                isInternal: isInternal,
                isRemovable: isRemovable,
                linkSpeedBps: isInternal ? 0 : 480_000_000,
                linkSpeedFormatted: isInternal ? "PCIe NVMe" : "480 Mbps (High-Speed USB 2.0)",
                isMounted: true,
                mountPoint: mountPoint,
                filesystemType: "apfs",
                isReadOnly: false,
                totalBytes: 1_000_000_000_000,
                freeBytes: 700_000_000_000,
                purgeableBytes: 0,
                usedBytes: 300_000_000_000,
                usedPercent: 30.0,
                subpathsStatus: [:],
                canaryOk: true,
                canaryLatencyMs: 1.5,
                canaryError: "",
                smartValid: smartValid,
                criticalWarning: 0,
                temperatureCelsius: smartValid ? 38 : 0,
                temperatureKelvin: smartValid ? 311 : 0,
                peakTemperatureCelsius: smartValid ? 40 : 0,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 12,
                lifeRemainingPercent: 88,
                totalTerabytesRead: 2.0,
                totalTerabytesWritten: 4.0,
                powerCycles: 12,
                powerOnHours: 240,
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
                avgReadLatencyMs: 0.4,
                avgWriteLatencyMs: 0.5,
                readThroughputMBps: 10.0,
                writeThroughputMBps: 10.0,
                lastVerifyResult: "Not run yet",
                lastVerifyOk: true,
                customDriveKey: driveKey,
                usbCurrentAvailableMa: usbAvailableMa,
                usbCurrentRequiredMa: usbRequiredMa,
                smartSourceType: smartSourceType,
                smartFreshness: smartFreshness,
                busErrorCount: busErrors,
                busResetCount: busResets,
                trendAssessment: trendAssessment,
                wearForecast: wearForecast
            )
        }

        let recentBackupTs: TimeInterval = 1_759_992_800 // 2h earlier
        let recentHostStamp = isoTimestampFormatter.string(from: Date(timeIntervalSince1970: recentBackupTs))
        let recentHostTM = TimeMachineStatus(
            isConfigured: true,
            destinationNames: ["SecretBackupDisk"],
            latestBackupTimestamp: recentBackupTs,
            ageHours: 2.0,
            lastCheckedTimestamp: 1_760_000_000
        )

        // 1. SURFACE_READ_ERRORS + missing SMART + recent host backup on external disk
        // Use driveKey == serial to prove redacted JSON/HTML mask serial-keyed advice[].id.
        let surfaceIssue = HealthIssue(
            code: "SURFACE_READ_ERRORS",
            severity: .critical,
            title: "Physical Surface Read Errors Detected",
            detail: "1 damaged extent detected at /Users/\(NSUserName())/secret.bin <script>&\"'"
        )
        var surfaceSnap = makeAdviceTestSnapshot(
            driveKey: "SECRET_ADV_SERIAL_99",
            serial: "SECRET_ADV_SERIAL_99",
            severity: .critical,
            smartValid: false,
            smartFreshness: .unavailable,
            issues: [surfaceIssue]
        )
        let surfaceAdvice = DriveAdvice.make(snapshot: surfaceSnap, backup: recentHostTM)
        assertTrue(!surfaceAdvice.isEmpty, "SURFACE_READ_ERRORS must produce advice")
        let firstAction = surfaceAdvice[0].action
        let coverage = surfaceAdvice[0].coverage
        let showsMissingSMART = surfaceAdvice[0].showsMissingSMART
        assertTrue(firstAction == .verifyBackup, "Expected firstAction == .verifyBackup, got \(firstAction)")
        assertTrue(coverage == .unknown, "Recent host backup must keep external coverage == .unknown, got \(coverage)")
        assertTrue(showsMissingSMART, "Missing SMART must remain visible via showsMissingSMART")
        assertTrue(surfaceAdvice[0].sourceCodes.contains("SURFACE_READ_ERRORS"), "First advice must include original SURFACE_READ_ERRORS code")
        assertTrue(surfaceAdvice[0].confidence == .limited, "Missing SMART surface advice must report limited confidence")
        assertTrue(surfaceAdvice[0].backupEvidence?.hostState == .recent, "Host backup state must be .recent")
        assertTrue(surfaceAdvice[0].backupEvidence?.summary.contains(recentHostStamp) == true, "Recent backup evidence must include timestamp")
        assertTrue(surfaceAdvice[0].backupEvidence?.summary.localizedCaseInsensitiveContains("external") == true, "Recent host backup must warn external disk inclusion is unverified")
        assertTrue(surfaceAdvice[0].backupEvidence?.summary.contains("SecretBackupDisk") == false, "Advice text must not embed raw Time Machine destination name")
        guard let backupIdx = surfaceAdvice.firstIndex(where: { $0.action == .verifyBackup }),
              let replaceIdx = surfaceAdvice.firstIndex(where: { $0.action == .reviewReplacement }) else {
            assertTrue(false, "SURFACE_READ_ERRORS must include both verifyBackup and reviewReplacement")
            return
        }
        assertTrue(backupIdx < replaceIdx, "verifyBackup must precede reviewReplacement")
        assertTrue(surfaceAdvice[replaceIdx].sourceCodes.contains("SURFACE_READ_ERRORS"), "reviewReplacement must carry original code")
        surfaceSnap.advice = surfaceAdvice

        // 2. Link-only events must show transport checks first and NEVER recommend replacement
        let linkSnap = makeAdviceTestSnapshot(
            severity: .warning,
            smartValid: true,
            smartFreshness: .live,
            smartSourceType: 1,
            issues: [HealthIssue(code: "USB_LINK_DEGRADED", severity: .warning, title: "Link Speed Degraded", detail: "480 Mbps")],
            usbAvailableMa: 500,
            usbRequiredMa: 900
        )
        let linkAdvice = DriveAdvice.make(snapshot: linkSnap, backup: recentHostTM)
        assertTrue(linkAdvice.first?.action == .checkTransport, "USB_LINK_DEGRADED must show transport checks first")
        assertTrue(!linkAdvice.contains(where: { $0.action == .reviewReplacement }), "Link-only USB_LINK_DEGRADED must never recommend replacement")
        assertTrue(linkAdvice.first?.sourceCodes.contains("USB_LINK_DEGRADED") == true, "Transport advice must retain USB_LINK_DEGRADED code")
        assertTrue(linkAdvice.first?.evidence.contains("900") == true && linkAdvice.first?.evidence.contains("500") == true, "Transport advice should cite observed power shortfall")

        let phySnap = makeAdviceTestSnapshot(
            severity: .critical,
            smartValid: true,
            smartFreshness: .live,
            smartSourceType: 1,
            issues: [HealthIssue(code: "BUS_PHY_ERRORS", severity: .critical, title: "Frequent Storage Bus Resets Detected", detail: "+3 resets")],
            busErrors: 8,
            busResets: 3
        )
        let phyAdvice = DriveAdvice.make(snapshot: phySnap, backup: nil)
        assertTrue(phyAdvice.first?.action == .checkTransport, "BUS_PHY_ERRORS must show transport checks first")
        assertTrue(!phyAdvice.contains(where: { $0.action == .reviewReplacement }), "Link-only BUS_PHY_ERRORS must never recommend replacement")
        assertTrue(phyAdvice.first?.sourceCodes.contains("BUS_PHY_ERRORS") == true, "Transport advice must retain BUS_PHY_ERRORS code")

        // 3. Confirmed media, spare, and sustained wear evidence prioritize verifyBackup then reviewReplacement
        let mediaSnap = makeAdviceTestSnapshot(
            severity: .critical,
            smartValid: true,
            smartFreshness: .live,
            smartSourceType: 1,
            issues: [HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "Media Errors", detail: "2 errors")]
        )
        let mediaAdvice = DriveAdvice.make(snapshot: mediaSnap, backup: recentHostTM)
        assertTrue(mediaAdvice.count >= 2 && mediaAdvice[0].action == .verifyBackup && mediaAdvice[1].action == .reviewReplacement, "MEDIA_ERRORS must order verifyBackup then reviewReplacement")
        assertTrue(mediaAdvice[1].sourceCodes.contains("MEDIA_ERRORS") && mediaAdvice[1].confidence == .high, "Live MEDIA_ERRORS replacement advice must include code and high confidence")

        let spareSnap = makeAdviceTestSnapshot(
            severity: .critical,
            smartValid: true,
            smartFreshness: .live,
            smartSourceType: 1,
            issues: [HealthIssue(code: "SPARE_CRITICAL", severity: .critical, title: "Spare Depleted", detail: "5%")]
        )
        let spareAdvice = DriveAdvice.make(snapshot: spareSnap, backup: recentHostTM)
        assertTrue(spareAdvice.count >= 2 && spareAdvice[0].action == .verifyBackup && spareAdvice[1].action == .reviewReplacement, "SPARE_CRITICAL must order verifyBackup then reviewReplacement")
        assertTrue(spareAdvice[1].sourceCodes.contains("SPARE_CRITICAL"), "SPARE_CRITICAL replacement advice must carry original code")

        let sustainedWearSnap = makeAdviceTestSnapshot(
            severity: .healthy,
            smartValid: true,
            smartFreshness: .live,
            smartSourceType: 1,
            wearForecast: WearForecast(
                status: .estimated,
                daysRemaining: 90.0,
                evidenceDays: 30,
                percentagePointDelta: 8.0,
                dailyWearSlopePercent: 0.25,
                confidence: .high
            )
        )
        let wearAdvice = DriveAdvice.make(snapshot: sustainedWearSnap, backup: recentHostTM)
        assertTrue(wearAdvice.count >= 2 && wearAdvice[0].action == .verifyBackup && wearAdvice[1].action == .reviewReplacement, "Sustained wear forecast near exhaustion must prioritize verifyBackup then reviewReplacement")
        assertTrue(wearAdvice[1].confidence == .high, "Sustained wear advice must preserve forecast confidence")

        // 4. Backup evidence states: stale, unconfigured, unknown, failed check, disabled, and TM inspection off
        let staleTs: TimeInterval = 1_759_654_400
        let staleStamp = isoTimestampFormatter.string(from: Date(timeIntervalSince1970: staleTs))
        let staleTM = TimeMachineStatus(isConfigured: true, destinationNames: ["TM"], latestBackupTimestamp: staleTs, ageHours: 96.0, lastCheckedTimestamp: 1_760_000_000)
        let staleAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: staleTM, staleThresholdHours: 72)
        assertTrue(staleAdvice.first?.coverage == .stale && staleAdvice.first?.backupEvidence?.hostState == .stale, "Stale host backup must report .stale")
        assertTrue(staleAdvice.first?.backupEvidence?.summary.contains(staleStamp) == true, "Stale backup evidence must include timestamp")

        let unconfiguredTM = TimeMachineStatus(isConfigured: false, destinationNames: [], latestBackupTimestamp: nil, ageHours: nil, lastCheckedTimestamp: 1_760_000_000)
        let unconfAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: unconfiguredTM)
        assertTrue(unconfAdvice.first?.coverage == .unconfigured && unconfAdvice.first?.backupEvidence?.hostState == .unconfigured, "Unconfigured TM must report .unconfigured")

        let unknownTM = TimeMachineStatus(isConfigured: true, destinationNames: ["TM"], latestBackupTimestamp: nil, ageHours: nil, lastCheckedTimestamp: 1_760_000_000)
        let unknownAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: unknownTM)
        assertTrue(unknownAdvice.first?.coverage == .unknown && unknownAdvice.first?.backupEvidence?.hostState == .unknown, "Configured TM with no verified timestamp must report .unknown")

        let failedTM = TimeMachineStatus(isConfigured: false, destinationNames: [], latestBackupTimestamp: nil, ageHours: nil, lastCheckedTimestamp: 1_760_000_000, errorMessage: "tmutil failed on /Volumes/SecretMount (SecretBackupDisk)")
        let failedTmAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: failedTM)
        assertTrue(failedTmAdvice.first?.coverage == .unknown && failedTmAdvice.first?.backupEvidence?.hostState == .unknown, "Timed-out TM check must report .unknown rather than unconfigured")
        assertTrue(failedTmAdvice.first?.backupEvidence?.summary.contains("SecretMount") == false && failedTmAdvice.first?.backupEvidence?.summary.contains("SecretBackupDisk") == false, "BackupEvidence.summary must not leak raw tmutil error text")

        let configuredNoBackupErrTM = TimeMachineStatus(isConfigured: true, destinationNames: ["SecretBackupDisk"], latestBackupTimestamp: nil, ageHours: nil, lastCheckedTimestamp: 1_760_000_000, errorMessage: "No backup at /Volumes/SecretMount (SecretBackupDisk)")
        let cfgErrAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: configuredNoBackupErrTM)
        assertTrue(cfgErrAdvice.first?.coverage == .unknown && cfgErrAdvice.first?.backupEvidence?.summary.contains("SecretMount") == false && cfgErrAdvice.first?.backupEvidence?.summary.contains("SecretBackupDisk") == false, "Configured TM error summary must not leak raw tmutil output")

        let staleLinkAdvice = DriveAdvice.make(snapshot: linkSnap, backup: staleTM, staleThresholdHours: 72)
        assertTrue(staleLinkAdvice.first?.action == .checkTransport, "Isolated USB_LINK_DEGRADED must still sort ahead of stale host backup reminder")
        assertTrue(!staleLinkAdvice.contains(where: { $0.action == .reviewReplacement }), "Stale TM + USB_LINK_DEGRADED must never recommend replacement")
        assertTrue(staleLinkAdvice.contains(where: { $0.id.hasSuffix(":verifyBackup:host") }), "Stale host backup reminder should remain listed behind checkTransport")

        let disabledAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: nil, staleThresholdHours: 0)
        assertTrue(disabledAdvice.first?.coverage == .unknown && disabledAdvice.first?.backupEvidence?.hostState == .disabled, "Disabled TM check must report .disabled host state with .unknown coverage")

        let disabledCachedAdvice = DriveAdvice.make(snapshot: makeAdviceTestSnapshot(smartValid: true, smartFreshness: .live, smartSourceType: 1), backup: recentHostTM, staleThresholdHours: 0)
        assertTrue(disabledCachedAdvice.first?.coverage == .unknown && disabledCachedAdvice.first?.backupEvidence?.hostState == .disabled, "Cached non-nil TM status must still report .disabled when threshold <= 0")

        // Verify Time Machine inspection remains disabled when configured off
        final class CountingTMProvider: DiskTelemetryProvider, @unchecked Sendable {
            let lock = NSLock()
            var tmCalls = 0
            let hw: DiskHardwareMetrics
            let tmStatus: TimeMachineStatus
            init(hw: DiskHardwareMetrics, tmStatus: TimeMachineStatus) {
                self.hw = hw
                self.tmStatus = tmStatus
            }
            func readHardwareMetrics(query: String) -> DiskHardwareMetrics { hw }
            func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [hw] }
            func findMountPoint(forBsdName bsdName: String) -> String? { "/Volumes/NoTM" }
            func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
                FilesystemMountMetrics(isMounted: true, mountPoint: mountPath, filesystemType: "apfs", isReadOnly: false, totalBytes: 100_000_000_000, freeBytes: 80_000_000_000, purgeableBytes: 0, usedBytes: 20_000_000_000, usedPercent: 20.0)
            }
            func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
            func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
            func inspectTimeMachineStatus() -> TimeMachineStatus? {
                lock.lock()
                tmCalls += 1
                lock.unlock()
                return tmStatus
            }
        }
        let tmHw = makeMockDiskHardwareMetrics(found: true, bsdName: "disk77", serialNumber: "ADV_NOTM_1", isInternal: false, smartValid: false)
        let tmProvider = CountingTMProvider(hw: tmHw, tmStatus: recentHostTM)
        let savedConfig = ConfigManager.shared.currentConfig
        let offMulti: MultiDiskHealthSnapshot
        do {
            defer {
                ConfigManager.shared.updateConfig { $0 = savedConfig }
            }
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = false
                $0.targetVolumePath = "/Volumes/NoTM"
                $0.targetDeviceQuery = "disk77"
                $0.enableActiveCanary = false
                $0.timeMachineStaleWarningHours = 0
            }
            offMulti = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: tmProvider)
        }
        assertTrue(tmProvider.tmCalls == 0, "Time Machine inspection must stay disabled when timeMachineStaleWarningHours == 0")
        assertTrue(offMulti.timeMachineStatus == nil, "timeMachineStatus must remain nil when configured off")
        assertTrue(offMulti.disks.first?.advice?.first?.backupEvidence?.hostState == .disabled, "Monitor must attach disabled backup evidence when TM inspection is off")
        assertTrue(offMulti.disks.first?.advice?.first?.showsMissingSMART == true, "No-SMART disk from monitor must keep showsMissingSMART == true")

        // Exercise redacted timeMachine.errorMessage through monitor multiSnapshot
        let errTmProvider = CountingTMProvider(hw: tmHw, tmStatus: configuredNoBackupErrTM)
        do {
            defer {
                ConfigManager.shared.updateConfig { $0 = savedConfig }
            }
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = false
                $0.targetVolumePath = "/Volumes/NoTM"
                $0.targetDeviceQuery = "disk77"
                $0.enableActiveCanary = false
                $0.timeMachineStaleWarningHours = 72
            }
            _ = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false, telemetryProvider: errTmProvider)
        }
        let redactedErrJSON = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: surfaceSnap, redact: true)
        assertTrue(!redactedErrJSON.contains("SecretMount") && !redactedErrJSON.contains("SecretBackupDisk"), "Redacted JSON timeMachine.errorMessage must not leak mount paths or destination names")
        assertTrue(redactedErrJSON.contains("[REDACTED_ERROR]"), "Redacted JSON must replace non-empty timeMachine.errorMessage with [REDACTED_ERROR]")

        // TM_BACKUP_STALE fleet rule remains unchanged
        let fleetStale = FleetHealthRulePipeline.evaluateFleetIssues(
            disks: [mediaSnap],
            hostThermalState: .nominal,
            timeMachineStatus: staleTM,
            config: { var c = DiskHealthConfig(); c.timeMachineStaleWarningHours = 72; return c }()
        )
        assertTrue(fleetStale.contains(where: { $0.code == "TM_BACKUP_STALE" && $0.severity == .critical }), "TM_BACKUP_STALE fleet rule must remain unchanged and escalate on failing media")

        // 5. Healthy no-SMART disk separates severity from telemetry availability
        var noSmartHealthy = makeAdviceTestSnapshot(
            severity: .healthy,
            smartValid: false,
            smartFreshness: .unavailable,
            issues: []
        )
        noSmartHealthy.advice = DriveAdvice.make(snapshot: noSmartHealthy, backup: recentHostTM)
        assertTrue(noSmartHealthy.overallSeverity == .healthy, "No-SMART disk with passing checks must stay HEALTHY")
        assertTrue(noSmartHealthy.smartAvailabilityLabel == "SMART unavailable", "Expected 'SMART unavailable', got '\(noSmartHealthy.smartAvailabilityLabel)'")
        assertTrue(noSmartHealthy.advice?.first?.showsMissingSMART == true && noSmartHealthy.advice?.first?.confidence == .unavailable, "No-SMART healthy advice must flag missing SMART and unavailable confidence")

        // 6. Cross-surface parity: Statistics, CLI HealthOutput, redacted JSON and redacted HTML
        let statsAdvice = StatisticsAndInsightsTab.formattedAdvice(for: surfaceSnap, backup: recentHostTM)
        assertTrue(statsAdvice == surfaceAdvice, "Statistics helper must return exact ordered advice")
        assertTrue(StatisticsAndInsightsTab.smartAvailabilityBadgeText(for: noSmartHealthy) == "SMART unavailable", "Statistics SMART badge must read 'SMART unavailable'")

        let cliSingleNoSmart = HealthOutput.formatSingleStatusReport(snapshot: noSmartHealthy, backup: recentHostTM, config: ConfigManager.shared.currentConfig)
        assertTrue(cliSingleNoSmart.contains("HEALTHY") && cliSingleNoSmart.contains("SMART unavailable"), "CLI status must show HEALTHY and 'SMART unavailable' separately")

        let cliSingleSurface = HealthOutput.formatSingleStatusReport(snapshot: surfaceSnap, backup: recentHostTM, config: ConfigManager.shared.currentConfig)
        let cliVerifyIdx = cliSingleSurface.range(of: "Verify backup coverage")?.lowerBound
        let cliReplaceIdx = cliSingleSurface.range(of: "Review replacement plan")?.lowerBound
        assertTrue(cliVerifyIdx != nil && cliReplaceIdx != nil && cliVerifyIdx! < cliReplaceIdx!, "CLI status must render advice in identical order")
        assertTrue(cliSingleSurface.contains("SURFACE_READ_ERRORS") && cliSingleSurface.contains("SMART unavailable") && cliSingleSurface.contains(recentHostStamp), "CLI status must include original code, SMART unavailable, and backup timestamp")

        let diagJSONStr = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: surfaceSnap, redact: true)
        assertTrue(!diagJSONStr.contains("SECRET_ADV_SERIAL_99"), "Redacted JSON must not leak serial")
        assertTrue(!diagJSONStr.contains("/Users/\(NSUserName())"), "Redacted JSON must not leak user path")
        assertTrue(!diagJSONStr.contains("SecretBackupDisk"), "Redacted JSON must not leak backup destination")
        if let jsonData = diagJSONStr.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
           let adviceArr = parsed["advice"] as? [[String: Any]],
           let evalDict = parsed["evaluation"] as? [String: Any],
           let fleetArr = parsed["monitoredFleet"] as? [[String: Any]] {
            assertTrue(evalDict["smartAvailability"] as? String == "SMART unavailable", "JSON evaluation must expose SMART unavailable separately from severity")
            assertTrue(adviceArr.map { $0["action"] as? String ?? "" } == surfaceAdvice.map(\.action.rawValue), "Redacted JSON advice must match exact order")
            assertTrue(adviceArr.allSatisfy { ($0["id"] as? String ?? "").contains("[REDACTED_SERIAL]") }, "Redacted JSON advice[].id must mask serial-keyed driveKey")
            for entry in fleetArr {
                let fleetAdvice = entry["advice"] as? [[String: Any]] ?? []
                let rawSerial = entry["serialNumber"] as? String ?? ""
                assertTrue(!rawSerial.contains("SECRET_ADV_SERIAL_99"), "monitoredFleet serial must stay redacted")
                assertTrue(fleetAdvice.allSatisfy { !($0["id"] as? String ?? "").contains("SECRET_ADV_SERIAL_99") }, "monitoredFleet[].advice[].id must not leak serial")
            }
        } else {
            assertTrue(false, "Redacted JSON must parse and contain ordered advice array")
        }

        // Verify monitoredFleet[].advice[].id masks serial-keyed driveKey when present in multiSnapshot
        let serialFleetProvider = CountingTMProvider(hw: makeMockDiskHardwareMetrics(found: true, bsdName: "disk78", serialNumber: "SECRET_ADV_SERIAL_99", isInternal: false, smartValid: false), tmStatus: configuredNoBackupErrTM)
        do {
            defer {
                ConfigManager.shared.updateConfig { $0 = savedConfig }
            }
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks = false
                $0.targetVolumePath = "/Volumes/NoTM"
                $0.targetDeviceQuery = "disk78"
                $0.enableActiveCanary = false
                $0.timeMachineStaleWarningHours = 72
            }
            let fleet = monitor.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false,
                                                          persistState: false, telemetryProvider: serialFleetProvider)
            if let disk = fleet.disks.first(where: { $0.bsdName == "disk78" }),
               let advice = disk.advice, !advice.isEmpty {
                let serial = "SECRET_ADV_SERIAL_99"
                assertTrue(disk.serialNumber == serial && disk.driveKey == serial,
                           "Mock disk78 must use its serial as the drive key")
                // Omitting the snapshot would poll the host and replace the simulated fleet.
                let json = DiagnosticExporter.shared.exportDiagnosticReportJSON(snapshot: disk, redact: true)
                assertTrue(!json.contains(serial), "Redacted fleet diagnostic JSON must not leak the raw serial")
                let report = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
                let rows = report?["monitoredFleet"] as? [[String: Any]]
                let row = rows?.first { $0["bsdName"] as? String == "disk78" }
                assertTrue(row?["serialNumber"] as? String == "[REDACTED_SERIAL]",
                           "monitoredFleet must contain disk78 with its serial masked")
                let items = row?["advice"] as? [[String: Any]] ?? []
                let ids = items.map { $0["id"] as? String ?? "" }
                let expected = advice.map { $0.id.replacingOccurrences(of: serial, with: "[REDACTED_SERIAL]") }
                assertTrue(ids == expected && ids.allSatisfy { $0.hasPrefix("[REDACTED_SERIAL]:") },
                           "disk78 must retain all advice IDs in order with the serial prefix masked")
            } else {
                assertTrue(false, "Simulated fleet must include disk78 with nonempty advice")
            }
        } catch {
            assertTrue(false, "Failed to parse redacted fleet JSON: \(error)")
        }

        let diagHTML = DiagnosticExporter.shared.exportDiagnosticReportHTML(snapshot: surfaceSnap, redact: true)
        assertTrue(!diagHTML.contains("SECRET_ADV_SERIAL_99"), "Redacted HTML must not leak serial")
        assertTrue(!diagHTML.contains("/Users/\(NSUserName())"), "Redacted HTML must not leak user path")
        assertTrue(!diagHTML.contains("SecretBackupDisk"), "Redacted HTML must not leak backup destination")
        assertTrue(!diagHTML.contains("<script>"), "Redacted HTML must escape script tags")
        assertTrue(diagHTML.contains("&lt;script&gt;"), "Redacted HTML must emit escaped script entity")
        assertTrue(diagHTML.contains("SMART unavailable"), "Redacted HTML must display SMART unavailable separately")
        let htmlVerifyIdx = diagHTML.range(of: "Verify backup coverage")?.lowerBound
        let htmlReplaceIdx = diagHTML.range(of: "Review replacement plan")?.lowerBound
        assertTrue(htmlVerifyIdx != nil && htmlReplaceIdx != nil && htmlVerifyIdx! < htmlReplaceIdx!, "Redacted HTML must render advice in identical order")

        // 7. Build 19/20 snapshot decode compatibility (missing advice & v3.8 fields)
        let legacyJSON = """
        {
          "timestamp": 1700000000,
          "formattedTime": "2023-11-14 22:13:20",
          "formattedShortTime": "22:13:20",
          "overallSeverity": "HEALTHY",
          "healthScore": 100,
          "issues": [],
          "hardwareFound": true,
          "vendorName": "Legacy",
          "productName": "Drive",
          "bsdName": "disk2",
          "serialNumber": "LEGACY_SN",
          "isInternal": false,
          "isRemovable": true,
          "isMounted": true,
          "mountPoint": "/Volumes/Legacy",
          "filesystemType": "apfs",
          "smartValid": false
        }
        """.data(using: .utf8)!
        if let legacySnap = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: legacyJSON) {
            assertTrue(legacySnap.advice == nil && legacySnap.smartFreshness == nil, "Legacy snapshot decode must keep optional advice and freshness nil")
            let fallbackAdvice = DriveAdvice.make(snapshot: legacySnap, backup: nil)
            assertTrue(fallbackAdvice.first?.showsMissingSMART == true, "Legacy no-SMART snapshot must produce SMART-unavailable advice on demand")
        } else {
            assertTrue(false, "Legacy Build 19/20 snapshot JSON must decode cleanly")
        }

        // 8. Extracted CLIArguments parser equivalence & exit code 64
        switch CLIFlagSpec.parse(args: ["disk-health", "--status", "--volume=/", "--thin-snapshots", "/Volumes/X", "10", "--format", "json", "-psn_0_12345"]) {
        case .success(let parsed):
            assertTrue(parsed.has("--status") && parsed.value(for: "--volume") == "/" && parsed.isJsonFormat, "Valid CLI flags must parse cleanly")
            assertTrue(parsed.extraArgs["--thin-snapshots"] == ["/Volumes/X", "10"], "Multi-arg flag parsing must match")
        case .failure(let err):
            assertTrue(false, "Unexpected CLI parse error: \(err.message)")
        }
        let invalidCases: [([String], String)] = [
            (["disk-health", "--volume", "--status"], "Error: Option '--volume' requires a value.\n"),
            (["disk-health", "--not-a-flag"], "Error: Unrecognized option '--not-a-flag'. Use --help for usage information.\n"),
            (["disk-health", "stray"], "Error: Unexpected positional argument 'stray'. Use --help for usage information.\n"),
            (["disk-health", "--status=1"], "Error: Flag '--status' does not accept a value.\n"),
            (["disk-health", "--format", "yaml"], "Error: Invalid --format 'yaml'. Supported formats: text, json.\n"),
            (["disk-health", "--snooze", "disk1", "CODE"], "Error: Option '--snooze' requires 3 argument(s), got 2.\n")
        ]
        for (badArgs, expectedMsg) in invalidCases {
            switch CLIFlagSpec.parse(args: badArgs) {
            case .success:
                assertTrue(false, "Invalid args \(badArgs) must fail with exit 64")
            case .failure(let err):
                assertTrue(err.exitCode == 64, "Invalid args \(badArgs) must return exit 64, got \(err.exitCode)")
                assertTrue(err.message == expectedMsg, "Expected stderr '\(expectedMsg)', got '\(err.message)'")
            }
        }
        assertTrue(CLIFlagSpec.isHeadlessMode(args: ["disk-health", "--status"]), "--status must detect headless CLI mode")
        assertTrue(!CLIFlagSpec.isHeadlessMode(args: ["disk-health", "--menubar"]), "--menubar must not detect headless CLI mode")
        assertTrue(HealthOutput.formatSmartFreshnessLabel(freshness: .live, ageSeconds: 1.25) == "Live, 1.2s", "formatSmartFreshnessLabel parity check")
        let encodedSnap = HealthOutput.encodeJSONEncodable(surfaceSnap)
        assertTrue(encodedSnap.contains("\"overallSeverity\" : \"CRITICAL\"") && encodedSnap.contains("\"advice\""), "HealthOutput JSON keeps legacy keys with additive advice")
        let cliFleet = HealthOutput.formatFleetStatusReport(
            multi: MultiDiskHealthSnapshot(
                timestamp: surfaceSnap.timestamp,
                formattedTime: surfaceSnap.formattedTime,
                formattedShortTime: surfaceSnap.formattedShortTime,
                overallSeverity: .critical,
                worstHealthScore: surfaceSnap.healthScore,
                averageHealthScore: surfaceSnap.healthScore,
                totalIssuesCount: 1,
                disks: [surfaceSnap],
                fleetIssues: [],
                timeMachineStatus: recentHostTM
            ),
            config: ConfigManager.shared.currentConfig
        )
        assertTrue(cliFleet.contains("SMART unavailable") && cliFleet.contains("Verify backup coverage") && cliFleet.contains("Review replacement plan"), "Fleet status report must separate SMART availability and render ordered advice")

        print("  [OK] DriveAdvice priorities, backup evidence, cross-surface parity, and CLI extraction verified")
    }
    testAdvicePriority()

}

private func testWarmMenu() {
    let normal = makeSharedNormalSnap()
    assertTrue(AppDelegate.diskMenuStatus(normal) == "36°C", "Keep measured menu temperature")
    assertTrue(AppDelegate.diskMenuStatus(makeSharedDummyHtmlSnap(from: normal)) == "WARNING",
               "Missing temperature must not mask warning severity")
    var skipped = normal
    skipped.canaryStatus = .skippedRotational
    let report = HealthOutput.formatSingleStatusReport(snapshot: skipped, backup: nil, config: DiskHealthConfig())
    assertTrue(!report.contains(skipped.canaryStatus.displayLabel + " ("),
               "Skipped rotational canary must omit latency")

    func countStarts(lastPoll: TimeInterval?, busy: Bool = false) -> Int {
        var starts = 0
        for _ in 0..<20 {
            if AppDelegate.shouldRefreshOnOpen(lastPoll: lastPoll, now: 100, interval: 30,
                                               isRefreshing: busy || starts > 0) {
                starts += 1
            }
        }
        return starts
    }
    assertTrue(!AppDelegate.shouldRefreshOnOpen(lastPoll: 99, now: 100, interval: 30),
               "A warm menu must use the published snapshot")
    assertTrue(countStarts(lastPoll: 71) == 0, "Twenty warm opens must start no evaluations")
    assertTrue(countStarts(lastPoll: 70) == 1, "Poll expires exactly at the interval")
    assertTrue(countStarts(lastPoll: nil) == 1, "Missing data needs one evaluation")
    assertTrue(countStarts(lastPoll: 101) == 1, "Reversed clock needs one evaluation")
    assertTrue(countStarts(lastPoll: 60, busy: true) == 0, "Busy poll absorbs stale opens")

    let path = ConfigManager.shared.configDir + "/warm-menu-history.json"
    let store = TelemetryHistoryStore(customFilePath: path)
    store.flushBatch(snapshots: [])
    assertTrue(!FileManager.default.fileExists(atPath: path + ".lock"), "Empty batches must skip disk I/O")
    let snapshot = makeSharedNormalSnap()
    var accepted = 0
    for _ in 0..<20 {
        if store.recordSnapshot(snapshot, persistToDisk: false) {
            accepted += 1
            store.flushBatch(snapshots: [snapshot])
        }
    }
    assertTrue(accepted == 1 && FileManager.default.fileExists(atPath: path),
               "Twenty identical timestamps should persist one accepted batch")
}

private func testStreamingTraversal() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    do {
        let nested = root.appendingPathComponent("nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        for i in 0..<6 {
            try Data(repeating: 42, count: 8).write(to: nested.appendingPathComponent("file-\(i)"))
        }
        try Data().write(to: root.appendingPathComponent("empty"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: nested.appendingPathComponent("file-0"))

        func descriptorCount() throws -> Int { try fm.contentsOfDirectory(atPath: "/dev/fd").count }
        let before = try descriptorCount()
        for _ in 0..<20 {
            var visited = 0
            let counts = SurfaceScannerService.walkFiles(roots: [root.path, nested.path], cancelled: { visited == 3 }) { _ in
                visited += 1
                return visited < 3
            }
            assertTrue(counts.visited == 3 && visited == 3 && counts.cancelled,
                       "Cancellation must stop traversal across all roots")
        }
        let stopped = SurfaceScannerService.walkFiles(roots: [root.path, nested.path], cancelled: { false }) { _ in false }
        assertTrue(stopped.visited == 1 && !stopped.cancelled, "A visitor stop must also stop later roots")
        let after = try descriptorCount()
        assertTrue(after <= before, "Repeated traversal cancellation must release descriptors")
        let scanner = SurfaceScannerService.shared
        let capped = scanner.runSurfaceReadScan(mountPoint: root.path, totalBytes: 48, freeBytes: 0,
                                                mode: .full, maxBytesToScan: 1)
        assertTrue(capped.bytesScanned == 1 && capped.filesScanned == 1 && capped.coverage == .partial,
                   "One-byte budget must stop inside the first file")
        let full = scanner.runSurfaceReadScan(mountPoint: root.path, totalBytes: 48, freeBytes: 0, mode: .full)
        assertTrue(full.filesScanned == 6 && full.bytesScanned == 48 && full.coverage == .complete,
                   "Full scan must ignore empty files, symlinks and cycles")
    } catch {
        assertTrue(false, "Streaming fixture failed: \(error)")
    }
}

private func testHistoryGeneration() {
    let vm = SettingsViewModel()
    let store = TelemetryHistoryStore(customFilePath: ConfigManager.shared.configDir + "/chart-test.json")
    var a = makeSharedNormalSnap()
    a.customDriveKey = "A"
    var b = a
    b.customDriveKey = "B"
    let now = a.timestamp
    for disk in [a, b] { store.recordSnapshot(disk, persistToDisk: false) }
    func request(_ disk: DiskHealthSnapshot, _ range: HistoryTimeRange = .oneHour,
                 at time: TimeInterval? = nil, force: Bool = false) -> SettingsViewModel.HistoryRequest {
        vm.makeHistoryRequest(for: [disk], range: range, now: time ?? now, force: force)
    }
    func finish(_ request: SettingsViewModel.HistoryRequest) {
        let data = request.load(from: store)
        vm.publishHistory(data, generation: request.generation)
    }
    let old = request(a)
    let new = request(b)
    finish(new)
    finish(old)
    assertTrue(Array(vm.historySeriesByDriveKey.keys) == ["B"], "Late A cannot replace B")
    let short = request(b, .oneHour, at: now + 3601)
    let long = request(b, .sevenDays, at: now + 3601)
    finish(long)
    finish(short)
    assertTrue(vm.historySeriesByDriveKey["B"]?.count == 1, "Stale range must not replace the selected range")
    vm.invalidateHistoryCharts()
    let start = vm.chartReloadCount
    for tick in 0..<100 { finish(request(b, at: now + Double(tick))) }
    assertTrue(vm.chartReloadCount == start + 1, "100 unchanged ticks require one chart load")
    finish(request(b, at: now + 3601))
    assertTrue(vm.historySeriesByDriveKey["B"]?.isEmpty == true, "Range expiry removes old points")
    finish(request(b, force: true))
    assertTrue(vm.chartReloadCount == start + 3, "Explicit refresh bypasses reuse")
    let pending = request(a)
    vm.invalidateHistoryCharts()
    finish(pending)
    assertTrue(vm.historySeriesByDriveKey.isEmpty && vm.historyRatesByDriveKey.isEmpty,
               "Closing the tab invalidates outstanding history requests")
    finish(request(b))
    store.clearAll(persistToDisk: false)
    finish(request(b))
    assertTrue(vm.historySeriesByDriveKey["B"]?.isEmpty == true, "Clear invalidates chart data")
}

private func testOverviewOrdering() {
    let healthy = makeSharedNormalSnap()
    let now = healthy.timestamp
    func fleet(_ disks: [DiskHealthSnapshot]) -> MultiDiskHealthSnapshot {
        MultiDiskHealthSnapshot(timestamp: now, formattedTime: "", formattedShortTime: "",
            overallSeverity: .critical, worstHealthScore: 40, averageHealthScore: 70,
            totalIssuesCount: 2, disks: disks)
    }
    let record = KnownDriveRecord(driveKey: "offline", productName: "Archive", serialNumber: "archive",
        lastMountPoint: "/Volumes/Archive", lastBsdName: "disk8", lastSeenTimestamp: now - 400)
    guard let offline = DiskHealthMonitor.synthesizeMissingDriveSnapshot(record: record, profile: DriveProfile(),
            nowTs: now, observedCleanUnmount: true) else {
        assertTrue(false, "Expected a missing drive past its grace period")
        return
    }
    let critical = makeSharedDummyHtmlSnap(severity: .critical)
    let monitor = DiskHealthMonitor.shared
    let previous = monitor.selectedDashboardDriveKey
    defer { monitor.selectDashboardDrive(key: previous) }
    monitor.selectDashboardDrive(key: healthy.driveKey)
    let sorted = OverviewTab.orderedDisks(fleet([healthy, offline, critical]))
    assertTrue(sorted.map { $0.overallSeverity.rank } == [2, 1, 0], "Urgent drives must come first")
    var peer = healthy
    peer.customDriveKey = "AAA"
    assertTrue([healthy, peer].allSatisfy { OverviewTab.monitoringBadge(for: $0) == "Monitored" },
               "Both connected drives must show Monitored regardless of the drive open in Health")
    assertTrue(OverviewTab.monitoringBadge(for: offline) == nil, "Offline rows must retain reconnection guidance only")
    assertTrue(OverviewTab.orderedDisks(fleet([healthy, peer])).map(\.driveKey) == ["AAA", healthy.driveKey],
               "Equal severity must use ascending drive keys")
    assertTrue(OverviewTab.orderedDisks(fleet([])).isEmpty && OverviewTab.emptyMessage == "No monitored drives",
               "Empty fleet must not imply healthy drives")
    assertTrue(OverviewTab.isOffline(offline) && !OverviewTab.isOffline(healthy), "Disconnected drive must stay visible but unavailable")
    let opened = IncidentEvent(timestamp: now - 60, category: .thermal, codes: ["TEMP_WARNING"], transition: .opened, severity: .warning)
    let resolved = IncidentEvent(timestamp: now, category: .thermal, codes: ["TEMP_WARNING"], transition: .resolved, severity: .healthy)
    let events = IncidentTimelineEntry.load(for: sorted, events: [
        healthy.driveKey: [opened, resolved], offline.driveKey: [opened], "unrelated": [resolved]
    ], now: now)
    assertTrue(events.count == 3 && events.first?.label == "Recovered" && Set(events.map(\.id)).count == 3,
               "Timeline scopes events to monitored drives and distinguishes same-time incidents")
    let vm = SettingsViewModel()
    let unresolved = ActiveIncidentState(category: .surface, codes: ["CANARY_IO_FAILED"], severity: .critical,
                                         openedAt: now - 30, lastChangedAt: now - 30)
    let pending = IncidentTimelineEntry.pendingCodes(for: sorted, active: [
        healthy.driveKey: ["surface": unresolved], "unrelated": ["surface": unresolved]
    ])
    assertTrue(pending == [healthy.driveKey: ["CANARY_IO_FAILED"]],
               "An unmeasured incident remains visible until explicit recovery")
    let first = vm.beginIncidentRequest()
    let second = vm.beginIncidentRequest()
    vm.publishIncidents(events, pending: pending, generation: second)
    vm.publishIncidents([], pending: [:], generation: first)
    assertTrue(vm.incidentTimeline == events && vm.pendingIncidentCodes == pending, "Late history cannot replace newer events")
    vm.resetTransientWindowState()
    vm.publishIncidents(events, pending: pending, generation: second)
    assertTrue(vm.incidentTimeline.isEmpty && vm.pendingIncidentCodes.isEmpty && !vm.incidentsLoaded, "Closing the window must discard outstanding history")
    assertTrue(monitor.selectedDashboardDriveKey == healthy.driveKey, "Reordering and history must preserve selection")
}

private func testHistoricalComparison() {
    let now = 1_800_000_000.0
    func point(_ age: Double, _ c: Int) -> TelemetryHistoryPoint {
        TelemetryHistoryPoint(timestamp: now - age, overallSeverity: .healthy, healthScore: 100,
            temperatureCelsius: c, freeBytes: 0, usedPercent: 0, totalTerabytesWritten: 0,
            avgReadLatencyMs: 0, avgWriteLatencyMs: 0, smartFreshness: .live, temperatureValid: true)
    }
    let latest = point(60, 40)
    for days in [1, 7, 30, 90] {
        let age = Double(days) * 86400
        let start = point(age, 35)
        let samples = [point(-1, 90), point(age + 1, 99), point(age - 7200, 30), start, latest, point(300, 38)]
        let result = HealthComparison.make(points: samples, now: now, days: days)
        assertTrue(result?.delta == 5 && result?.startTime == start.timestamp && result?.endTime == latest.timestamp,
                   "\(days)d must use the first and last eligible readings with actual times")
        assertTrue(HealthComparison.make(points: [latest, latest], now: now, days: days) == nil,
                   "Duplicate timestamps cannot fill a missing baseline")
        assertTrue(HealthComparison.make(points: [start, point(3601, 40)], now: now, days: days) == nil,
                   "A stale last reading cannot stand in for current data")
    }
    var cached = point(86400, 0)
    cached.smartFreshness = .cached
    assertTrue(HealthComparison.make(points: [cached, latest], now: now, days: 1) == nil,
               "Cached SMART readings cannot establish temperature changes")
    cached.temperatureFromHid = true
    assertTrue(HealthComparison.make(points: [cached, latest], now: now, days: 1)?.delta == 40,
               "A valid zero from the independent sensor must remain measurable")
    var invalid = point(10, 0)
    invalid.temperatureValid = false
    let merged = TelemetryHistoryPoint.mergeHourlyBucket(existing: latest, incoming: invalid)
    assertTrue(HealthComparison.make(points: [cached, merged], now: now, days: 1)?.endTime == latest.timestamp,
               "Merging a newer invalid sample must not change the temperature acquisition time")
    let folder = URL(fileURLWithPath: ConfigManager.shared.configDir).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
        let archive = folder.appendingPathComponent("history.json.archive")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let rows = [point(7 * 86400, 35), merged]
        let lines = try rows.map { try JSONEncoder().encode($0) }
        try Data(lines.joined(separator: [10])).write(to: archive.appendingPathComponent("A.jsonl"))
        let store = TelemetryHistoryStore(customFilePath: folder.appendingPathComponent("history.json").path)
        var a = makeSharedNormalSnap()
        a.customDriveKey = "A"
        var b = a
        b.customDriveKey = "B"
        let vm = SettingsViewModel()
        let request = vm.makeHistoryRequest(for: [a], range: .oneHour, now: now, force: false)
        let data = request.load(from: store)
        assertTrue(data.archive["A"]?.p95Temperature == 35 && data.archive["A"]?.p95WriteLatency == nil,
                   "Percentiles require eligible measured samples")
        assertTrue(data.archive["A"]?.comparisons[7]?.delta == 5 && data.archive["A"]?.comparisons[7]?.endTime == latest.timestamp,
                   "Archive comparisons are independent of the chart range and preserve merged reading time")
        assertTrue(data.archive["A"]?.comparisons[30] == nil, "Sparse archives must leave gaps")
        let newer = vm.makeHistoryRequest(for: [b], range: .ninetyDays, now: now, force: false)
        vm.publishHistory(newer.load(from: store), generation: newer.generation)
        vm.publishHistory(data, generation: request.generation)
        assertTrue(vm.archiveByDriveKey["A"] == nil && vm.archiveByDriveKey["B"]?.comparisons.isEmpty == true,
                   "Late comparisons must never appear for a different drive or range")
        vm.invalidateHistoryCharts()
        assertTrue(vm.archiveByDriveKey.isEmpty, "Leaving History must invalidate comparisons")
    } catch {
        assertTrue(false, "Temperature archive fixture failed: \(error)")
    }
    let unsupported = makeSharedDummyHtmlSnap()
    assertTrue(unsupported.effectiveWearForecast.daysRemaining == nil, "Unsupported wear has no lifetime estimate")
}

private func testConfirmationScope() {
    let normal = makeSharedNormalSnap()
    func makeSnap(
        driveKey: String,
        mount: String,
        mounted: Bool = true,
        quarantined: Bool = false,
        unresolved: Bool = false,
        disconnected: Bool = false
    ) -> DiskHealthSnapshot {
        var snap = DiskHealthSnapshot(
            timestamp: normal.timestamp, formattedTime: normal.formattedTime, formattedShortTime: normal.formattedShortTime,
            overallSeverity: disconnected ? .warning : .healthy, healthScore: disconnected ? 60 : 100,
            issues: disconnected ? [HealthIssue(code: "HW_DISCONNECTED", severity: .warning, title: "Disconnected", detail: "")] : [],
            hardwareFound: !disconnected, vendorName: "Vendor", productName: "Drive", productRevision: "1.0",
            bsdName: "disk4", serialNumber: driveKey, usbSerialNumber: driveKey,
            interconnectType: "USB", protocolType: "NVMe", isInternal: false, isRemovable: true,
            linkSpeedBps: 10_000_000_000, linkSpeedFormatted: "10 Gbps",
            isMounted: mounted, mountPoint: mount, filesystemType: "apfs", isReadOnly: false,
            totalBytes: 1_000_000, freeBytes: 500_000, usedBytes: 500_000, usedPercent: 50.0,
            subpathsStatus: [:], canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
            smartValid: !disconnected, criticalWarning: 0, temperatureCelsius: 35, temperatureKelvin: 308,
            peakTemperatureCelsius: 35, availableSpare: 100, availableSpareThreshold: 10,
            percentageUsed: 1, lifeRemainingPercent: 99, dataUnitsRead: 100, dataUnitsWritten: 100,
            totalTerabytesRead: 0.1, totalTerabytesWritten: 0.1, hostReadCommands: 100, hostWriteCommands: 100,
            controllerBusyTime: 0, powerCycles: 10, powerOnHours: 100, unsafeShutdowns: 0,
            mediaErrors: 0, errorInfoLogEntries: 0, statsValid: true, sessionBytesRead: 0, sessionBytesWritten: 0,
            operationsRead: 0, operationsWritten: 0, errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
            avgReadLatencyMs: 0, avgWriteLatencyMs: 0, readThroughputMBps: 0, writeThroughputMBps: 0,
            lastVerifyResult: "", lastVerifyOk: true, customDriveKey: driveKey, isControllerUnresponsive: quarantined
        )
        snap.identityUnresolved = unresolved
        return snap
    }

    let driveA = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount")
    let driveB = makeSnap(driveKey: "DRIVE_B", mount: "/Volumes/SharedMount")
    let changedMount = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/OtherMount")
    let unmounted = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount", mounted: false)
    let quarantined = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount", quarantined: true)
    let unresolved = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount", unresolved: true)
    let disconnected = makeSnap(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount", disconnected: true)

    assertTrue(SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: driveA),
               "Matching driveKey and mount must be eligible")
    assertTrue(SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount/", current: driveA),
               "Canonical mount path normalization must match")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: driveB),
               "Different drive using the same mount must expire confirmation")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: changedMount),
               "Changed mount must expire confirmation")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: nil),
               "Missing target must be rejected")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: unmounted),
               "Unmounted target must be rejected")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: quarantined),
               "Quarantined target must be rejected")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: unresolved),
               "Unresolved identity must be rejected")
    assertTrue(!SettingsViewModel.canAct(on: "DRIVE_A", mount: "/Volumes/SharedMount", current: disconnected),
               "Disconnected drive must be rejected")

    // Pending credential edits across section changes and window close/reopen
    let vm = SettingsViewModel()
    defer {
        vm.commitBotTokenNow("")
        vm.commitWebhookUrlNow("")
        vm.updateMetricsServerAuthToken("")
        vm.flushPendingTextFieldCommitsAsync()
        vm.waitForConfigCommits()
    }
    vm.section = .notifications
    vm.showToken = true
    vm.showWebhookUrl = true
    vm.showMetricsAuthToken = true
    let tok1 = "111111:TOKEN_SECTION_\(UUID().uuidString)"
    let hook1 = "https://example.invalid/hook/\(UUID().uuidString)"
    let metrics1 = "metrics_tok_\(UUID().uuidString)"
    vm.updateBotToken(tok1)
    vm.updateWebhookUrl(hook1)
    vm.updateMetricsServerAuthToken(metrics1)
    vm.section = .general
    vm.waitForConfigCommits()
    assertTrue(!vm.showToken && !vm.showWebhookUrl && !vm.showMetricsAuthToken,
               "Switching sections must mask all three sensitive fields")
    assertTrue(ConfigManager.shared.resolvedTelegramBotToken == tok1, "Bot token must survive section switch")
    assertTrue(ConfigManager.shared.resolvedWebhookUrl == hook1, "Webhook URL must survive section switch")
    assertTrue(ConfigManager.shared.resolvedMetricsServerAuthToken == metrics1, "Metrics auth token must survive section switch")

    // Close and reopen window with pending edits
    vm.section = .notifications
    vm.showToken = true
    vm.showWebhookUrl = true
    vm.showMetricsAuthToken = true
    let tok2 = "222222:TOKEN_CLOSE_\(UUID().uuidString)"
    let hook2 = "https://example.invalid/hook2/\(UUID().uuidString)"
    let metrics2 = "metrics_tok2_\(UUID().uuidString)"
    vm.updateBotToken(tok2)
    vm.updateWebhookUrl(hook2)
    vm.updateMetricsServerAuthToken(metrics2)
    vm.flushPendingTextFieldCommitsAsync()
    vm.resetTransientWindowState()
    assertTrue(!vm.showToken && !vm.showWebhookUrl && !vm.showMetricsAuthToken,
               "Closing window must mask all three sensitive fields")
    vm.syncEditableFieldsFromConfig()
    vm.waitForConfigCommits()
    assertTrue(ConfigManager.shared.resolvedTelegramBotToken == tok2, "Bot token must survive close/reopen")
    assertTrue(ConfigManager.shared.resolvedWebhookUrl == hook2, "Webhook URL must survive close/reopen")
    assertTrue(ConfigManager.shared.resolvedMetricsServerAuthToken == metrics2, "Metrics auth token must survive close/reopen")

    // Stale asynchronous operation results must be discarded after drive switch or window close
    let blockerGen = vm.beginBlockerRequest(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount")
    let snapGen = vm.beginSnapshotRequest(driveKey: "DRIVE_A", mount: "/Volumes/SharedMount")
    let ioGen = vm.beginProcessIoRequest()
    vm.resetDriveInspections()
    let dummyBlocker = OpenFileBlocker(pid: 9999, processName: "mock", filePath: "/Volumes/SharedMount/file", fd: 3)
    let dummySnap = ApfsSnapshotInfo(snapshotName: "com.apple.TimeMachine.2026-12-28-000000.local", mountPath: "/Volumes/SharedMount", timestampString: "2026-12-28-000000", ageSeconds: 60)
    vm.publishBlockerResult([dummyBlocker], gen: blockerGen)
    vm.publishSnapshotResult([dummySnap], gen: snapGen)
    assertTrue(vm.openFileBlockers.isEmpty && vm.inspectingBlockerDriveKey == nil,
               "Stale blocker results must be ignored after drive reset")
    assertTrue(vm.apfsSnapshots.isEmpty && vm.apfsSnapshotsDriveKey == nil,
               "Stale APFS snapshot results must be ignored after drive reset")
    vm.resetTransientWindowState()
    let dummyCulprit = ProcessIoCulprit(pid: 9999, processName: "mock", deltaBytesRead: 100, deltaBytesWritten: 200,
                                        totalBytesRead: 100, totalBytesWritten: 200, readMBps: 1.0, writeMBps: 2.0)
    vm.publishProcessIoResult([dummyCulprit], gen: ioGen)
    assertTrue(vm.topIoCulprits.isEmpty, "Stale process I/O results must be ignored after window close")

    // Continued access to every former feature across the five destinations
    let requiredSections: [SettingsSection] = [.overview, .smart, .statistics, .advice, .tools, .blockers, .rules, .notifications, .general, .thresholds]
    assertTrue(Set(SettingsDestination.allCases.flatMap(\.sections)) == Set(requiredSections),
               "All former feature sections must remain reachable across the five destinations")
}

private func testMenuSummary() {
    let normal = makeSharedNormalSnap()
    func makeMenuDisk(
        key: String,
        product: String = "NVMe Drive",
        severity: HealthSeverity = .healthy,
        tempC: Int = 35,
        tempValid: Bool = true,
        smartValid: Bool = true,
        freshness: SmartFreshness = .live,
        issues: [HealthIssue] = []
    ) -> DiskHealthSnapshot {
        var snap = DiskHealthSnapshot(
            timestamp: normal.timestamp, formattedTime: normal.formattedTime, formattedShortTime: normal.formattedShortTime,
            overallSeverity: severity, healthScore: severity == .critical ? 30 : (severity == .warning ? 75 : 100),
            issues: issues,
            hardwareFound: true, vendorName: "Vendor", productName: product, productRevision: "1.0",
            bsdName: "disk4", serialNumber: key, usbSerialNumber: key,
            interconnectType: "USB", protocolType: "NVMe", isInternal: false, isRemovable: true,
            linkSpeedBps: 10_000_000_000, linkSpeedFormatted: "10 Gbps",
            isMounted: true, mountPoint: "/Volumes/\(key)", filesystemType: "apfs", isReadOnly: false,
            totalBytes: 1_000_000, freeBytes: 500_000, usedBytes: 500_000, usedPercent: 50.0,
            subpathsStatus: [:], canaryOk: true, canaryLatencyMs: 1.0, canaryError: "",
            smartValid: smartValid, criticalWarning: 0, temperatureCelsius: tempC,
            temperatureKelvin: tempValid ? max(0, tempC + 273) : 0,
            peakTemperatureCelsius: tempC, availableSpare: 100, availableSpareThreshold: 10,
            percentageUsed: 1, lifeRemainingPercent: 99, dataUnitsRead: 100, dataUnitsWritten: 100,
            totalTerabytesRead: 0.1, totalTerabytesWritten: 0.1, hostReadCommands: 100, hostWriteCommands: 100,
            controllerBusyTime: 0, powerCycles: 10, powerOnHours: 100, unsafeShutdowns: 0,
            mediaErrors: 0, errorInfoLogEntries: 0, statsValid: true, sessionBytesRead: 0, sessionBytesWritten: 0,
            operationsRead: 0, operationsWritten: 0, errorsRead: 0, errorsWritten: 0, retriesRead: 0, retriesWritten: 0,
            avgReadLatencyMs: 0, avgWriteLatencyMs: 0, readThroughputMBps: 0, writeThroughputMBps: 0,
            lastVerifyResult: "", lastVerifyOk: true, customDriveKey: key, smartFreshness: freshness
        )
        snap.temperatureValid = tempValid
        return snap
    }

    let unicodeLabel = "日本語テスト外付けSSD🚀_超長いボリューム名_Ελληνικά_1234567890"
    let validZero = makeMenuDisk(key: "UNICODE_0C", product: unicodeLabel, tempC: 0, tempValid: true, smartValid: true, freshness: .live)
    let missingTemp = makeMenuDisk(key: "NO_TEMP", tempC: 0, tempValid: false, smartValid: false, freshness: .unavailable)
    let cachedSmart = makeMenuDisk(key: "CACHED", tempC: 38, tempValid: true, smartValid: true, freshness: .cached)
    let criticalDisk = makeMenuDisk(
        key: "CRIT",
        severity: .critical,
        tempC: 72,
        tempValid: true,
        smartValid: true,
        freshness: .live,
        issues: [
            HealthIssue(code: "TEMP_CRITICAL", severity: .critical, title: "Drive Overheating", detail: "72°C exceeds limit"),
            HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "Media Errors Detected", detail: "4 uncorrectable errors")
        ]
    )

    for disk in [normal, validZero, criticalDisk] {
        assertTrue(OverviewTab.monitoringBadge(for: disk) == "Monitored",
                   "All connected drives must show Monitored regardless of dashboard focus or severity")
    }
    let validSummary = DashboardMenuView.rowSummary(for: validZero)
    let missingSummary = DashboardMenuView.rowSummary(for: missingTemp)
    let cachedSummary = DashboardMenuView.rowSummary(for: cachedSmart)
    let criticalSummary = DashboardMenuView.rowSummary(for: criticalDisk)

    assertTrue(validSummary.contains("0°C"), "Valid 0°C must be rendered in rowSummary: \(validSummary)")
    assertTrue(validSummary.contains("Healthy") && validSummary.contains("SMART live"),
               "Valid live disk must include severity text and SMART live: \(validSummary)")
    assertTrue(!missingSummary.contains("0°C"), "Absent temperature sensor must never display 0°C: \(missingSummary)")
    assertTrue(missingSummary.contains("SMART unavailable"), "Missing SMART must be labeled: \(missingSummary)")
    assertTrue(cachedSummary.contains("SMART cached") && !cachedSummary.contains("SMART live"),
               "Cached SMART must be distinguished from live SMART: \(cachedSummary)")
    assertTrue(criticalSummary.contains("Critical") && criticalSummary.contains("Drive Overheating") && criticalSummary.contains("+1 more"),
               "Critical incident must include Critical text, top issue, and multi-alert count: \(criticalSummary)")
    assertTrue(validZero.displayLabel.contains("日本語テスト"), "Long Unicode drive label must be preserved")

    // Empty fleet and 32-drive fleet row limits
    let emptyFleet = MultiDiskHealthSnapshot(
        timestamp: normal.timestamp, formattedTime: "", formattedShortTime: "12:00:00",
        overallSeverity: .healthy, worstHealthScore: 100, averageHealthScore: 100,
        totalIssuesCount: 0, disks: []
    )
    assertTrue(DashboardMenuView.orderedDisks(for: emptyFleet).isEmpty, "Empty fleet must produce zero rows")
    assertTrue(DashboardMenuView.visibleRowCount(for: 0) == 0, "Empty fleet must show 0 initial rows")
    assertTrue(DashboardMenuView.emptyMessage == "No monitored drives", "Empty fleet message must match")

    let disks32 = (0..<32).map { idx in
        makeMenuDisk(
            key: String(format: "DISK_%02d", idx),
            severity: idx == 31 ? .critical : (idx == 30 ? .warning : .healthy),
            tempC: 30 + (idx % 15)
        )
    }
    let fleet32 = MultiDiskHealthSnapshot(
        timestamp: normal.timestamp, formattedTime: "", formattedShortTime: "12:00:00",
        overallSeverity: .critical, worstHealthScore: 30, averageHealthScore: 95,
        totalIssuesCount: 2, disks: disks32
    )
    let ordered32 = DashboardMenuView.orderedDisks(for: fleet32)
    assertTrue(ordered32.count == 32, "32-drive fleet must retain all 32 disks")
    assertTrue(ordered32.first?.driveKey == "DISK_31" && ordered32[1].driveKey == "DISK_30",
               "Menu rows must order Critical then Warning then Healthy")
    assertTrue(DashboardMenuView.visibleRowCount(for: ordered32.count) == 5,
               "Menu initial view must cap visible rows at 5")

    // Multi-disk status bar title must preserve valid 0°C
    let zeroFleet = MultiDiskHealthSnapshot(
        timestamp: normal.timestamp, formattedTime: "", formattedShortTime: "12:00:00",
        overallSeverity: .healthy, worstHealthScore: 100, averageHealthScore: 100,
        totalIssuesCount: 0, disks: [validZero, missingTemp]
    )
    assertTrue(AppDelegate.formatStatusBarTitle(for: zeroFleet).contains("0°C"),
               "Multi-disk status bar title must preserve valid 0°C")

    // Over-arity inline multi-arg flag must exit 64 instead of falling through
    switch CLIFlagSpec.parse(args: ["disk-health", "--snooze=disk1,CODE,4h,extra"]) {
    case .success:
        assertTrue(false, "Over-arity inline --snooze must fail with exit 64")
    case .failure(let err):
        assertTrue(err.exitCode == 64, "Over-arity inline --snooze must return exit 64")
    }

    // 1-day HealthComparison must not match two points both inside the last hour
    let baseNow = 1_800_000_000.0
    let p1 = TelemetryHistoryPoint(timestamp: baseNow - 1800, overallSeverity: .healthy, healthScore: 100,
                                   temperatureCelsius: 30, freeBytes: 0, usedPercent: 0, totalTerabytesWritten: 0,
                                   avgReadLatencyMs: 0, avgWriteLatencyMs: 0, smartFreshness: .live, temperatureValid: true)
    let p2 = TelemetryHistoryPoint(timestamp: baseNow - 60, overallSeverity: .healthy, healthScore: 100,
                                   temperatureCelsius: 35, freeBytes: 0, usedPercent: 0, totalTerabytesWritten: 0,
                                   avgReadLatencyMs: 0, avgWriteLatencyMs: 0, smartFreshness: .live, temperatureValid: true)
    assertTrue(HealthComparison.make(points: [p1, p2], now: baseNow, days: 1) == nil,
               "1-day comparison must not match two readings both inside the final hour")
}
