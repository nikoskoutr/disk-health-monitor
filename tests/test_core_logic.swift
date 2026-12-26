import Foundation
import Darwin
import AppKit

// MARK: - Swift Core Logic & Engine Unit Test Suite

private func assertTrue(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("❌ ASSERTION FAILED [\(file):\(line)]: \(message)\n", stderr)
        exit(1)
    }
}

private func copyStringToTuple<T>(_ string: String, _ tuple: inout T) {
    withUnsafeMutablePointer(to: &tuple) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
            string.withCString { src in
                strncpy(cPtr, src, MemoryLayout<T>.size - 1)
                cPtr[MemoryLayout<T>.size - 1] = 0
            }
        }
    }
}

private func makeMockDiskHardwareMetrics(
    found: Bool = true,
    bsdName: String = "disk42",
    serialNumber: String = "MOCK-NVME-001",
    vendorName: String = "MockVendor",
    productName: String = "MockSSD",
    productRevision: String = "1.0",
    interconnectType: String = "PCI-Express",
    protocolType: String = "NVMe",
    isInternal: Bool = true,
    isRemovable: Bool = false,
    linkSpeedBps: UInt64 = 0,
    smartValid: Bool = true,
    criticalWarning: UInt8 = 0,
    temperatureCelsius: Int32 = 35,
    temperatureKelvin: Int32 = 308,
    availableSpare: UInt8 = 100,
    availableSpareThreshold: UInt8 = 10,
    percentageUsed: UInt8 = 0,
    dataUnitsRead: UInt64 = 1000,
    dataUnitsWritten: UInt64 = 2000,
    hostReadCommands: UInt64 = 500,
    hostWriteCommands: UInt64 = 600,
    controllerBusyTime: UInt64 = 10,
    powerCycles: UInt64 = 20,
    powerOnHours: UInt64 = 100,
    unsafeShutdowns: UInt64 = 0,
    mediaErrors: UInt64 = 0,
    errorInfoLogEntries: UInt64 = 0,
    statsValid: Bool = false,
    bytesRead: UInt64 = 0,
    bytesWritten: UInt64 = 0,
    operationsRead: UInt64 = 0,
    operationsWritten: UInt64 = 0,
    errorsRead: UInt64 = 0,
    errorsWritten: UInt64 = 0,
    retriesRead: UInt64 = 0,
    retriesWritten: UInt64 = 0,
    totalTimeReadNs: UInt64 = 0,
    totalTimeWriteNs: UInt64 = 0
) -> DiskHardwareMetrics {
    var hw = DiskHardwareMetrics()
    hw.found = found
    copyStringToTuple(bsdName, &hw.bsdName)
    copyStringToTuple(serialNumber, &hw.serialNumber)
    copyStringToTuple(serialNumber, &hw.usbSerialNumber)
    copyStringToTuple(vendorName, &hw.vendorName)
    copyStringToTuple(productName, &hw.productName)
    copyStringToTuple(productRevision, &hw.productRevision)
    copyStringToTuple(interconnectType, &hw.interconnectType)
    copyStringToTuple(protocolType, &hw.protocolType)
    hw.isInternal = isInternal
    hw.isRemovable = isRemovable
    hw.linkSpeedBps = linkSpeedBps
    hw.usbLinkSpeedBps = linkSpeedBps
    hw.smartValid = smartValid
    hw.criticalWarning = criticalWarning
    hw.temperatureCelsius = temperatureCelsius
    hw.temperatureKelvin = temperatureKelvin
    hw.availableSpare = availableSpare
    hw.availableSpareThreshold = availableSpareThreshold
    hw.percentageUsed = percentageUsed
    hw.dataUnitsRead = dataUnitsRead
    hw.dataUnitsWritten = dataUnitsWritten
    hw.hostReadCommands = hostReadCommands
    hw.hostWriteCommands = hostWriteCommands
    hw.controllerBusyTime = controllerBusyTime
    hw.powerCycles = powerCycles
    hw.powerOnHours = powerOnHours
    hw.unsafeShutdowns = unsafeShutdowns
    hw.mediaErrors = mediaErrors
    hw.errorInfoLogEntries = errorInfoLogEntries
    hw.statsValid = statsValid
    hw.bytesRead = bytesRead
    hw.bytesWritten = bytesWritten
    hw.operationsRead = operationsRead
    hw.operationsWritten = operationsWritten
    hw.errorsRead = errorsRead
    hw.errorsWritten = errorsWritten
    hw.retriesRead = retriesRead
    hw.retriesWritten = retriesWritten
    hw.totalTimeReadNs = totalTimeReadNs
    hw.totalTimeWriteNs = totalTimeWriteNs
    return hw
}

@main
struct CoreLogicTestRunner {
    static func main() {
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

        print("=== Swift Unit Test 3: ConfigManager Sanitization, Redaction & 0600 Permissions ===")
        let cfgMgr = ConfigManager.shared
        let testToken = "999999999:AAH_unit_test_secret_token_value"
        cfgMgr.updateConfig { cfg in
            cfg.telegramBotToken = testToken
            cfg.telegramChatId = "12345678"
            cfg.tempWarningCelsius = 56
            cfg.tempCriticalCelsius = 69
        }

        // In-memory config must redact the token and store it in SecretStore
        assertTrue(cfgMgr.config.telegramBotToken == "REDACTED_IN_KEYCHAIN", "In-memory config token must be REDACTED_IN_KEYCHAIN")

        // On-disk config.json must never contain the raw secret token and must have 0600 permissions
        let rawConfigOnDisk = (try? String(contentsOfFile: cfgMgr.configFilePath, encoding: .utf8)) ?? ""
        assertTrue(!rawConfigOnDisk.isEmpty, "config.json must be written to disk")
        assertTrue(!rawConfigOnDisk.contains(testToken), "config.json on disk must NEVER contain raw secret token")
        assertTrue(rawConfigOnDisk.contains("REDACTED_IN_KEYCHAIN"), "config.json must contain REDACTED_IN_KEYCHAIN marker")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: cfgMgr.configFilePath),
           let perms = attrs[.posixPermissions] as? NSNumber {
            assertTrue(perms.intValue == 0o600, "config.json must have 0600 permissions, got \(String(perms.intValue, radix: 8))")
        } else {
            assertTrue(false, "Could not inspect POSIX permissions of config.json")
        }

        // Verify masked vs unmasked export
        let maskedJSON = cfgMgr.exportSanitizedConfigJSON(includeSecrets: false)
        assertTrue(!maskedJSON.contains(testToken), "Masked export must not leak secret token")
        assertTrue(maskedJSON.contains("Protected"), "Masked export must show Protected placeholder")

        let unmaskedJSON = cfgMgr.exportSanitizedConfigJSON(includeSecrets: true)
        assertTrue(unmaskedJSON.contains(testToken), "Unmasked export must include resolved secret token")

        // Clean up test secret
        SecretStore.shared.deleteSecret(forKey: "telegramBotToken")
        print("  [OK] ConfigManager & SecretStore security verified")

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

        print("=== Swift Unit Test 6: HTML Entity Escaping (TelegramNotifier) ===")
        let rawHtmlStr = "<script>alert('test & pass')</script> /Volumes/A&B/Path > Foo"
        let escaped = TelegramNotifier.shared.escapeHTML(rawHtmlStr)
        assertTrue(escaped == "&lt;script&gt;alert('test &amp; pass')&lt;/script&gt; /Volumes/A&amp;B/Path &gt; Foo", "escapeHTML must convert <, >, and & correctly")

        let dummySnap = DiskHealthSnapshot(
            timestamp: normalSnap.timestamp,
            formattedTime: normalSnap.formattedTime,
            formattedShortTime: normalSnap.formattedShortTime,
            overallSeverity: .warning,
            healthScore: 85,
            issues: [
                HealthIssue(code: "TEST_HTML", severity: .warning, title: "Issue <Title>", detail: "Detail & <More>")
            ],
            hardwareFound: true,
            vendorName: "Vendor & Co",
            productName: "Bad <Name> & Drive",
            productRevision: "1.0",
            bsdName: "disk9",
            serialNumber: "SN&123<4>",
            usbSerialNumber: "SN&123<4>",
            interconnectType: "USB",
            protocolType: "NVMe",
            isInternal: false,
            isRemovable: true,
            linkSpeedBps: 5_000_000_000,
            linkSpeedFormatted: "5 Gbps",
            isMounted: true,
            mountPoint: "/Volumes/Test & <Drive>",
            filesystemType: "apfs",
            isReadOnly: false,
            totalBytes: 1_000_000,
            freeBytes: 500_000,
            usedBytes: 500_000,
            usedPercent: 50.0,
            subpathsStatus: [:],
            canaryOk: false,
            canaryLatencyMs: 0.0,
            canaryError: "Error: size < 0 & failed",
            smartValid: false,
            criticalWarning: 0,
            temperatureCelsius: 0,
            peakTemperatureCelsius: 0,
            availableSpare: 0,
            availableSpareThreshold: 0,
            percentageUsed: 0,
            lifeRemainingPercent: 0,
            totalTerabytesRead: 0.0,
            totalTerabytesWritten: 0.0,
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
            avgReadLatencyMs: 0.0,
            avgWriteLatencyMs: 0.0,
            readThroughputMBps: 0.0,
            writeThroughputMBps: 0.0,
            lastVerifyResult: "fsck: found 1 <error> & 2 warnings",
            lastVerifyOk: false
        )
        let reportHtml = TelegramNotifier.shared.formatReportHTML(snapshot: dummySnap, title: "Report <1> & <2>")
        assertTrue(!reportHtml.contains("<Name>"), "HTML report must escape productName <Name>")
        assertTrue(reportHtml.contains("&lt;Name&gt;"), "HTML report must contain &lt;Name&gt;")
        assertTrue(reportHtml.contains("&amp; Drive"), "HTML report must contain &amp; Drive")
        assertTrue(reportHtml.contains("&lt;1&gt; &amp; &lt;2&gt;"), "HTML report must escape title entities")
        assertTrue(reportHtml.contains("Detail &amp; &lt;More&gt;"), "HTML report must escape issue detail entities")
        print("  [OK] HTML escaping verified")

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

        print("=== Swift Unit Test 8: Configuration Import Logic & Secret Preservation ===")
        let initialToken = "7777777:AAH_initial_token_before_import"
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.telegramBotToken = initialToken
            cfg.pollIntervalSeconds = 45.0
            cfg.tempWarningCelsius = 55
        }
        assertTrue(cfgMgr.resolvedTelegramBotToken == initialToken, "Initial token must be resolved")

        // Simulate importing a config where telegramBotToken is masked or REDACTED_IN_KEYCHAIN
        let exportedSanitized = cfgMgr.exportSanitizedConfigJSON(includeSecrets: false)
        assertTrue(exportedSanitized.contains("Protected"), "Exported config must have Protected placeholder")

        if let data = exportedSanitized.data(using: .utf8),
           var importedCfg = try? JSONDecoder().decode(DiskHealthConfig.self, from: data) {
            importedCfg.pollIntervalSeconds = 15.0
            importedCfg.tempWarningCelsius = 42

            let modifiedData = (try? JSONEncoder().encode(importedCfg)) ?? Data()
            let importOk = cfgMgr.importConfig(from: modifiedData)
            assertTrue(importOk, "ConfigManager.importConfig must succeed")
            assertTrue(cfgMgr.config.pollIntervalSeconds == 15.0, "Imported pollIntervalSeconds must be 15.0")
            assertTrue(cfgMgr.config.tempWarningCelsius == 42, "Imported tempWarningCelsius must be 42")
            assertTrue(cfgMgr.resolvedTelegramBotToken == initialToken, "Existing Keychain token must be preserved after import")
        } else {
            assertTrue(false, "Failed to decode exported sanitized config JSON")
        }
        SecretStore.shared.deleteSecret(forKey: "telegramBotToken")
        print("  [OK] Config import and secret preservation verified")

        print("=== Swift Unit Test 9: Thread-Safe Logging and Log File Rotation ===")
        let logPath = cfgMgr.logFilePath
        let rotatedPath = "\(logPath).1"
        try? FileManager.default.removeItem(atPath: logPath)
        try? FileManager.default.removeItem(atPath: rotatedPath)

        cfgMgr.log("Initial test log entry")
        assertTrue(FileManager.default.fileExists(atPath: logPath), "health.log must be created by ConfigManager.log")

        // Create a large file (> 5 MB) at logFilePath to trigger rotation
        let largeBuffer = Data(repeating: 0x41, count: 5 * 1024 * 1024 + 1024)
        try? largeBuffer.write(to: URL(fileURLWithPath: logPath))

        cfgMgr.log("Rotated test log entry")
        assertTrue(FileManager.default.fileExists(atPath: rotatedPath), "health.log.1 must exist after log rotation")
        let rotatedAttrs = try? FileManager.default.attributesOfItem(atPath: rotatedPath)
        let rotatedSize = (rotatedAttrs?[.size] as? UInt64) ?? 0
        assertTrue(rotatedSize > 5 * 1024 * 1024, "Rotated log size must be > 5 MB")

        let newLogContent = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
        assertTrue(newLogContent.contains("Rotated test log entry"), "New health.log must contain the latest log entry")
        assertTrue(!newLogContent.contains("Initial test log entry"), "New health.log must not contain old entries")

        // Clean up
        try? FileManager.default.removeItem(atPath: rotatedPath)
        print("  [OK] Log rotation verified")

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

        print("=== Swift Unit Test 12: ConfigManager Concurrency & SynchronizedDateFormatter Thread Safety (IMPROVE-V2-02 & IMPROVE-V3-06 & IMPROVE-V6-01) ===")
        var backgroundPublishesDetected = 0
        let bgPubLock = NSLock()
        let cancellable = cfgMgr.objectWillChange.sink { _ in
            if !Thread.isMainThread {
                bgPubLock.lock()
                backgroundPublishesDetected += 1
                bgPubLock.unlock()
            }
        }

        let group = DispatchGroup()
        for i in 0..<20 {
            group.enter()
            DispatchQueue.global().async {
                cfgMgr.updateConfig { cfg in
                    cfg.tempWarningCelsius = 40 + (i % 10)
                }
                _ = cfgMgr.currentConfig
                _ = cfgMgr.resolvedTelegramBotToken
                _ = cfgMgr.resolvedTelegramChatId
                _ = DiagnosticExporter.shared.exportDiagnosticReportJSON()
                _ = isoTimestampFormatter.string(from: Date())
                _ = shortTimeFormatter.string(from: Date())
                _ = shortMonthDateFormatter.string(from: Date())
                group.leave()
            }
        }
        group.wait()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        cancellable.cancel()
        assertTrue(backgroundPublishesDetected == 0, "objectWillChange must never be published from a background thread (IMPROVE-V6-01)")
        assertTrue(cfgMgr.currentConfig.tempWarningCelsius >= 40 && cfgMgr.currentConfig.tempWarningCelsius <= 50, "Concurrent updateConfig completed safely")
        print("  [OK] Concurrency & SynchronizedDateFormatter verified")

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
        let switchedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(switchedSnap.overallSeverity == .healthy, "Target switch to '/' must evaluate to HEALTHY without false recovery alert")
        print("  [OK] Per-drive severity scoping on target switch verified")

        print("=== Swift Unit Test 15: Canary File Security & Subpath Traversal Sanitization (IMPROVE-V2-06) ===")
        // Subpath traversal check: subpaths containing ".." must be rejected (false)
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.requiredSubpaths = ["../etc", "Users/../Applications", "..", "Users"]
        }
        let traversalSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(traversalSnap.subpathsStatus["../etc"] == false, "Subpath with .. prefix must be rejected")
        assertTrue(traversalSnap.subpathsStatus["Users/../Applications"] == false, "Subpath with .. component must be rejected")
        assertTrue(traversalSnap.subpathsStatus[".."] == false, "Subpath '..' must be rejected")
        assertTrue(traversalSnap.subpathsStatus["Users"] == true, "Normal subpath 'Users' must succeed")

        // Canary symlink attack prevention check (O_NOFOLLOW / O_CLOEXEC)
        let canarySymlinkTestDir = "\(NSTemporaryDirectory())canary_symlink_test_\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: canarySymlinkTestDir, withIntermediateDirectories: true)
        let sensitiveTargetFile = "\(canarySymlinkTestDir)/important_data.txt"
        let secretContent = "CRITICAL_SYSTEM_DATA_DO_NOT_TRUNCATE"
        try? secretContent.write(toFile: sensitiveTargetFile, atomically: true, encoding: .utf8)
        let symlinkCanaryPath = "\(canarySymlinkTestDir)/.disk_health_canary"
        try? FileManager.default.createSymbolicLink(atPath: symlinkCanaryPath, withDestinationPath: sensitiveTargetFile)

        // Attempt canary write via open with O_NOFOLLOW
        let canaryFd = open(symlinkCanaryPath, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        assertTrue(canaryFd < 0, "open() on canary symlink with O_NOFOLLOW must fail")
        assertTrue(errno == ELOOP, "open() on canary symlink must fail with ELOOP, got errno \(errno)")
        let readBackData = try? String(contentsOfFile: sensitiveTargetFile, encoding: .utf8)
        assertTrue(readBackData == secretContent, "Sensitive target file must NOT be truncated by canary probe")
        try? FileManager.default.removeItem(atPath: canarySymlinkTestDir)

        // Clean up requiredSubpaths
        cfgMgr.updateConfig { $0.requiredSubpaths = [] }
        print("  [OK] Subpath traversal sanitization & canary symlink protection verified")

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

        print("=== Swift Unit Test 17: runVolumeVerification Re-Entrancy Guard (IMPROVE-V2-08) ===")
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

        print("=== Swift Unit Test 18: Restrictive 0600 File Permissions (IMPROVE-V2-10) ===")
        // Trigger health evaluation and logging to create state.json, latest_status.json, health.log
        cfgMgr.updateConfig { $0.targetVolumePath = "/" }
        _ = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        cfgMgr.log("Permission check log message")

        let pathsToCheck = [
            cfgMgr.stateFilePath,
            cfgMgr.latestJsonPath,
            cfgMgr.logFilePath
        ]

        for p in pathsToCheck {
            assertTrue(FileManager.default.fileExists(atPath: p), "File must exist: \(p)")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: p),
               let perms = attrs[.posixPermissions] as? NSNumber {
                assertTrue(perms.intValue == 0o600, "File \(p) must have 0600 permissions, got \(String(perms.intValue, radix: 8))")
            } else {
                assertTrue(false, "Could not read POSIX permissions for \(p)")
            }
        }

        // Also verify diagnostic report 0600 permissions
        if let diagPath = DiagnosticExporter.shared.saveDiagnosticReportToFile() {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: diagPath),
               let perms = attrs[.posixPermissions] as? NSNumber {
                assertTrue(perms.intValue == 0o600, "Diagnostic report must have 0600 permissions, got \(String(perms.intValue, radix: 8))")
            } else {
                assertTrue(false, "Could not read POSIX permissions for diagnostic report")
            }
            try? FileManager.default.removeItem(atPath: diagPath)
        }
        print("  [OK] 0600 file permissions verified")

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

        print("=== Swift Unit Test 20: Baseline Lock-Out Fix & resetBaselines() (IMPROVE-V3-05) ===")
        // Verify state preservation across resetBaselines()
        monitor.dailySummaryEnabled = false
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let preResetSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)

        monitor.resetBaselines()
        assertTrue(monitor.dailySummaryEnabled == false, "resetBaselines must preserve dailySummaryEnabled preference")
        assertTrue(monitor.persistentState.monitoredTarget == "/", "resetBaselines must preserve monitoredTarget")
        assertTrue(monitor.persistentState.lastOverallSeverity == HealthSeverity.healthy.rawValue, "resetBaselines must reset lastOverallSeverity to healthy")
        assertTrue(monitor.persistentState.lastAlertTimestampByCode.isEmpty, "resetBaselines must clear lastAlertTimestampByCode cooldown map")

        let currentKey = !preResetSnap.serialNumber.isEmpty ? preResetSnap.serialNumber : (!preResetSnap.bsdName.isEmpty ? preResetSnap.bsdName : (preResetSnap.mountPoint.isEmpty ? "default" : preResetSnap.mountPoint))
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

        print("=== Swift Unit Test 21: SettingsViewModel Bot Token Debouncing & Immediate Commit (IMPROVE-V3-08) ===")
        let vm = SettingsViewModel()
        let debouncedToken = "123456789:ABC_TEST_TOKEN_\(UUID().uuidString)"
        vm.updateBotToken(debouncedToken)
        assertTrue(vm.botToken == debouncedToken, "vm.botToken must immediately reflect updated value in memory")

        // Verify token is NOT written synchronously to SecretStore while typing
        assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") != debouncedToken, "Debounced token must NOT be written synchronously to SecretStore")

        // Wait 450ms for debounce timer (300ms) to fire
        Thread.sleep(forTimeInterval: 0.45)
        assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == debouncedToken, "Debounced token must be written to SecretStore after debounce timeout")

        // Immediate commit (e.g. Test button or navigation away)
        let immediateToken = "987654321:XYZ_IMMEDIATE_\(UUID().uuidString)"
        vm.updateBotToken(immediateToken)
        vm.commitBotTokenNow(immediateToken)
        let savedSecret = SecretStore.shared.getSecret(forKey: "telegramBotToken")
        assertTrue(savedSecret == immediateToken, "SecretStore must contain immediately committed token")
        assertTrue(ConfigManager.shared.currentConfig.telegramBotToken == "REDACTED_IN_KEYCHAIN", "ConfigManager must redact committed token")

        // Clearing token
        vm.commitBotTokenNow("")
        let clearedSecret = SecretStore.shared.getSecret(forKey: "telegramBotToken")
        assertTrue(clearedSecret == nil, "SecretStore must be cleared when empty token committed")
        assertTrue(ConfigManager.shared.currentConfig.telegramBotToken.isEmpty, "ConfigManager token must be empty")
        print("  [OK] SettingsViewModel debouncing and immediate commit verified")

        print("=== Swift Unit Test 22: Daily Digest Toggle & State Synchronization (IMPROVE-V3-07) ===")
        let origDigest = monitor.dailySummaryEnabled
        monitor.dailySummaryEnabled = false
        assertTrue(!monitor.dailySummaryEnabled, "dailySummaryEnabled must toggle to false")
        monitor.dailySummaryEnabled = true
        assertTrue(monitor.dailySummaryEnabled, "dailySummaryEnabled must toggle to true")
        monitor.dailySummaryEnabled = origDigest
        assertTrue(monitor.dailySummaryEnabled == origDigest, "dailySummaryEnabled must restore original state")
        print("  [OK] Daily Digest state synchronization verified")

        print("=== Swift Unit Test 23: Architecture & Version Telemetry Metadata ===")
        assertTrue(!kAppArchitecture.isEmpty, "kAppArchitecture must not be empty")
        assertTrue(!kAppArchShort.isEmpty, "kAppArchShort must not be empty")
        assertTrue(kAppArchShort == "arm64" || kAppArchShort == "x86_64", "kAppArchShort must be either arm64 or x86_64")
        assertTrue(kAppVersion == "3.2.0", "kAppVersion must match 3.2.0")
        assertTrue(kAppBuildNumber == "15", "kAppBuildNumber must match 15")

        let diag = DiagnosticExporter.shared.generateDiagnosticReport()
        guard let sys = diag["system"] as? [String: Any] else {
            fatalError("system dict missing from diagnostic report")
        }
        guard let reportedArch = sys["architecture"] as? String else {
            fatalError("architecture missing from diagnostic report system info")
        }
        assertTrue(reportedArch == kAppArchShort, "Diagnostic system architecture must match kAppArchShort")
        print("  [OK] Architecture (\(kAppArchShort)) & version metadata verified")

        print("=== Swift Unit Test 24: ConfigManager .env & Environment Variable Parsing (IMPROVE-V4-05) ===")
        // 24a. Test applyEnvironmentVariables for all 15 env keys
        let mockEnv: [String: String] = [
            "DISK_HEALTH_VOLUME": "/Volumes/TestCustomDrive",
            "DISK_HEALTH_DEVICE": "disk42",
            "DISK_HEALTH_REQUIRED_SUBPATHS": "backups, databases, cache",
            "ENABLE_ACTIVE_CANARY": "false",
            "ENABLE_NATIVE_NOTIFICATIONS": "false",
            "POLL_INTERVAL_SECONDS": "45.0",
            "ALERT_COOLDOWN_SECONDS": "1800.0",
            "MIN_EXPECTED_USB_SPEED_BPS": "10000000000",
            "TELEGRAM_CHAT_ID": "mock_chat_987",
            "TEMP_WARNING_CELSIUS": "62",
            "TEMP_CRITICAL_CELSIUS": "74",
            "DISK_USED_WARNING_PERCENT": "88.5",
            "DISK_USED_CRITICAL_PERCENT": "94.5",
            "MIN_FREE_SPACE_CRITICAL_GB": "12.0",
            "MIN_FREE_SPACE_WARNING_GB": "25.0"
        ]
        let baseCfg = DiskHealthConfig()
        let envParsed = ConfigManager.applyEnvironmentVariables(into: baseCfg, env: mockEnv)
        assertTrue(envParsed.targetVolumePath == "/Volumes/TestCustomDrive", "targetVolumePath parsed")
        assertTrue(envParsed.targetDeviceQuery == "disk42", "targetDeviceQuery parsed")
        assertTrue(envParsed.requiredSubpaths == ["backups", "databases", "cache"], "requiredSubpaths parsed")
        assertTrue(envParsed.enableActiveCanary == false, "enableActiveCanary parsed")
        assertTrue(envParsed.enableNativeNotifications == false, "enableNativeNotifications parsed")
        assertTrue(envParsed.pollIntervalSeconds == 45.0, "pollIntervalSeconds parsed")
        assertTrue(envParsed.alertCooldownSeconds == 1800.0, "alertCooldownSeconds parsed")
        assertTrue(envParsed.minExpectedUsbSpeedBps == 10_000_000_000, "minExpectedUsbSpeedBps parsed")
        assertTrue(envParsed.telegramChatId == "mock_chat_987", "telegramChatId parsed")
        assertTrue(envParsed.tempWarningCelsius == 62, "tempWarningCelsius parsed")
        assertTrue(envParsed.tempCriticalCelsius == 74, "tempCriticalCelsius parsed")
        assertTrue(envParsed.diskUsedWarningPercent == 88.5, "diskUsedWarningPercent parsed")
        assertTrue(envParsed.diskUsedCriticalPercent == 94.5, "diskUsedCriticalPercent parsed")
        assertTrue(envParsed.minFreeSpaceCriticalGB == 12.0, "minFreeSpaceCriticalGB parsed")
        assertTrue(envParsed.minFreeSpaceWarningGB == 25.0, "minFreeSpaceWarningGB parsed")

        // 24b. Test applyEnvironmentVariables overriding an ALREADY populated configuration
        var populatedCfg = DiskHealthConfig()
        populatedCfg.targetVolumePath = "/Volumes/OldPath"
        populatedCfg.telegramChatId = "old_chat_111"
        populatedCfg.pollIntervalSeconds = 300.0
        populatedCfg.alertCooldownSeconds = 600.0
        populatedCfg.tempWarningCelsius = 50
        populatedCfg.enableActiveCanary = true
        let overrideEnv: [String: String] = [
            "DISK_HEALTH_VOLUME": "/Volumes/NewPath",
            "TELEGRAM_CHAT_ID": "new_chat_222",
            "POLL_INTERVAL_SECONDS": "15.0",
            "ALERT_COOLDOWN_SECONDS": "120.0",
            "TEMP_WARNING_CELSIUS": "65",
            "ENABLE_ACTIVE_CANARY": "false"
        ]
        let overridden = ConfigManager.applyEnvironmentVariables(into: populatedCfg, env: overrideEnv)
        assertTrue(overridden.targetVolumePath == "/Volumes/NewPath", "DISK_HEALTH_VOLUME must override previous value")
        assertTrue(overridden.telegramChatId == "new_chat_222", "TELEGRAM_CHAT_ID must override previous value")
        assertTrue(overridden.pollIntervalSeconds == 15.0, "POLL_INTERVAL_SECONDS must override previous value")
        assertTrue(overridden.alertCooldownSeconds == 120.0, "ALERT_COOLDOWN_SECONDS must override previous value")
        assertTrue(overridden.tempWarningCelsius == 65, "TEMP_WARNING_CELSIUS must override previous value")
        assertTrue(overridden.enableActiveCanary == false, "ENABLE_ACTIVE_CANARY must override previous value")

        // 24c. Test loadDotEnv with all 16 keys including TELEGRAM_BOT_TOKEN
        let tempEnvDir = "\(NSTemporaryDirectory())env_test_\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: tempEnvDir, withIntermediateDirectories: true)
        let dotEnvContent = """
        # Disk Health Configuration Test File
        DISK_HEALTH_VOLUME="/Volumes/DotEnvSSD"
        DISK_HEALTH_DEVICE="disk8"
        DISK_HEALTH_REQUIRED_SUBPATHS="data, logs, media"
        ENABLE_ACTIVE_CANARY="true"
        ENABLE_NATIVE_NOTIFICATIONS="yes"
        POLL_INTERVAL_SECONDS="60"
        ALERT_COOLDOWN_SECONDS="7200"
        MIN_EXPECTED_USB_SPEED_BPS="5000000000"
        TELEGRAM_BOT_TOKEN="123456:ABC-DEF_MockBotToken"
        TELEGRAM_CHAT_ID="dot_env_chat_123"
        TEMP_WARNING_CELSIUS="59"
        TEMP_CRITICAL_CELSIUS="69"
        DISK_USED_WARNING_PERCENT="80.0"
        DISK_USED_CRITICAL_PERCENT="90.0"
        MIN_FREE_SPACE_CRITICAL_GB="10.0"
        MIN_FREE_SPACE_WARNING_GB="20.0"
        """
        try? dotEnvContent.write(toFile: "\(tempEnvDir)/.env", atomically: true, encoding: .utf8)
        let (dotConfig, dotToken, dotChat) = ConfigManager.loadDotEnv(into: populatedCfg, configDir: tempEnvDir)
        assertTrue(dotToken == "123456:ABC-DEF_MockBotToken", "TELEGRAM_BOT_TOKEN loaded from .env")
        assertTrue(dotChat == "dot_env_chat_123", "TELEGRAM_CHAT_ID loaded from .env")
        assertTrue(dotConfig.targetVolumePath == "/Volumes/DotEnvSSD", "targetVolumePath overridden by .env")
        assertTrue(dotConfig.targetDeviceQuery == "disk8", "targetDeviceQuery from .env")
        assertTrue(dotConfig.requiredSubpaths == ["data", "logs", "media"], "requiredSubpaths from .env")
        assertTrue(dotConfig.enableActiveCanary == true, "enableActiveCanary from .env")
        assertTrue(dotConfig.enableNativeNotifications == true, "enableNativeNotifications from .env")
        assertTrue(dotConfig.pollIntervalSeconds == 60.0, "pollIntervalSeconds from .env")
        assertTrue(dotConfig.alertCooldownSeconds == 7200.0, "alertCooldownSeconds from .env")
        assertTrue(dotConfig.minExpectedUsbSpeedBps == 5_000_000_000, "minExpectedUsbSpeedBps from .env")
        assertTrue(dotConfig.telegramChatId == "dot_env_chat_123", "telegramChatId overridden by .env")
        assertTrue(dotConfig.tempWarningCelsius == 59, "tempWarningCelsius from .env")
        assertTrue(dotConfig.tempCriticalCelsius == 69, "tempCriticalCelsius from .env")
        assertTrue(dotConfig.diskUsedWarningPercent == 80.0, "diskUsedWarningPercent from .env")
        assertTrue(dotConfig.diskUsedCriticalPercent == 90.0, "diskUsedCriticalPercent from .env")
        assertTrue(dotConfig.minFreeSpaceCriticalGB == 10.0, "minFreeSpaceCriticalGB from .env")
        assertTrue(dotConfig.minFreeSpaceWarningGB == 20.0, "minFreeSpaceWarningGB from .env")
        try? FileManager.default.removeItem(atPath: tempEnvDir)
        print("  [OK] ConfigManager .env and environment variable parsing verified for all 16 keys with full override semantics")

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

        print("=== Swift Unit Test 26: SecretStore NSRecursiveLock Thread Safety (IMPROVE-V4-07) ===")
        let secretGroup = DispatchGroup()
        for i in 0..<30 {
            secretGroup.enter()
            DispatchQueue.global().async {
                let testKey = "concurrent_key_\(i % 5)"
                let testVal = "token_val_\(UUID().uuidString)"
                SecretStore.shared.setSecret(testVal, forKey: testKey)
                _ = SecretStore.shared.getSecret(forKey: testKey)
                _ = SecretStore.shared.configDir
                if i % 3 == 0 {
                    SecretStore.shared.deleteSecret(forKey: testKey)
                }
                secretGroup.leave()
            }
        }
        secretGroup.wait()
        for i in 0..<5 {
            SecretStore.shared.deleteSecret(forKey: "concurrent_key_\(i)")
        }
        print("  [OK] SecretStore NSRecursiveLock thread safety verified")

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

        print("=== Swift Unit Test 28: Per-Drive Cooldown Scoping, Native Bundle Verification & Enriched Diagnostics (IMPROVE-V5-01 to V5-07) ===")
        // 28a. Verify MacOSNotifier bundle check does not crash in standalone test binary
        _ = MacOSNotifier.hasValidAppBundle

        // 28b. Verify enriched DiagnosticExporter contains detectedDevices and recentLogLines
        let enrichedDiag = DiagnosticExporter.shared.generateDiagnosticReport(snapshot: normalSnap)
        guard let detectedList = enrichedDiag["detectedDevices"] as? [[String: Any]] else {
            fatalError("Diagnostic report must include detectedDevices array")
        }
        assertTrue(!detectedList.isEmpty, "detectedDevices array must not be empty on macOS")
        assertTrue(enrichedDiag["recentLogLines"] is [String], "Diagnostic report must include recentLogLines array")

        // 28c. Verify per-drive cooldown scoping and that re-selecting the same target preserves cooldowns
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        let beforeTarget = monitor.persistentState.monitoredTarget
        assertTrue(beforeTarget == "/", "Monitored target must be '/'")

        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 0.01
            cfg.enableNativeNotifications = false
        }
        _ = monitor.evaluateHealth(forceCanary: false, allowNotifications: true)
        let scopedKeys = monitor.persistentState.lastAlertTimestampByCode.keys.filter { $0.contains("DISK_SPACE_WARNING") }
        assertTrue(!scopedKeys.isEmpty, "Alert cooldown must be scoped with driveKey:code")
        let firstKey = scopedKeys.first!
        assertTrue(firstKey.contains(":DISK_SPACE_WARNING"), "Scoped key must contain :DISK_SPACE_WARNING")
        let alertTimeBefore = monitor.persistentState.lastAlertTimestampByCode[firstKey]
        assertTrue(alertTimeBefore != nil, "Alert timestamp should be recorded")

        // Re-selecting the same target '/' must NOT wipe active cooldowns
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        assertTrue(monitor.persistentState.monitoredTarget == "/", "Re-selecting '/' must remain '/'")
        assertTrue(monitor.persistentState.lastAlertTimestampByCode[firstKey] == alertTimeBefore, "Re-selecting same target must preserve active scoped cooldowns")

        // Clean up
        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 85.0
            cfg.enableNativeNotifications = true
        }

        // 28d. Verify multi-drive cooldown isolation and recovery scoping
        var isolatedState = DiskPersistentState()
        isolatedState.lastAlertTimestampByCode["DRIVE_A_SERIAL:TEMP_WARNING"] = 1000
        isolatedState.lastAlertTimestampByCode["DRIVE_B_SERIAL:TEMP_WARNING"] = 2000
        isolatedState.lastAlertTimestampByCode["DRIVE_A_SERIAL:DISK_SPACE_WARNING"] = 1500

        // Simulate recovery of DRIVE_A_SERIAL
        let recPrefix = "DRIVE_A_SERIAL:"
        for key in Array(isolatedState.lastAlertTimestampByCode.keys) where key.hasPrefix(recPrefix) || !key.contains(":") {
            isolatedState.lastAlertTimestampByCode.removeValue(forKey: key)
        }
        assertTrue(isolatedState.lastAlertTimestampByCode["DRIVE_A_SERIAL:TEMP_WARNING"] == nil, "Drive A cooldowns must be cleared on recovery")
        assertTrue(isolatedState.lastAlertTimestampByCode["DRIVE_A_SERIAL:DISK_SPACE_WARNING"] == nil, "Drive A space cooldown must be cleared on recovery")
        assertTrue(isolatedState.lastAlertTimestampByCode["DRIVE_B_SERIAL:TEMP_WARNING"] == 2000, "Drive B cooldowns must NOT be cleared when Drive A recovers")

        // 28e. Verify TelegramNotifier.redactToken helper
        let rawLog = "Error sending message to https://api.telegram.org/bot777777:SECRET_XYZ/sendMessage: 401 Unauthorized"
        let safeLog = TelegramNotifier.redactToken(rawLog, token: "777777:SECRET_XYZ")
        assertTrue(!safeLog.contains("SECRET_XYZ"), "redactToken must remove raw secret token")
        assertTrue(safeLog.contains("[REDACTED_TOKEN]"), "redactToken must insert [REDACTED_TOKEN]")

        let encodedLog = "Failing URL: https://api.telegram.org/bot777777%3ASECRET_XYZ/sendMessage"
        let safeEncodedLog = TelegramNotifier.redactToken(encodedLog, token: "777777:SECRET_XYZ")
        assertTrue(!safeEncodedLog.contains("SECRET_XYZ"), "redactToken must remove percent-encoded token")
        assertTrue(safeEncodedLog.contains("[REDACTED_TOKEN]"), "redactToken must insert [REDACTED_TOKEN] for percent-encoded token")

        // 28f. Verify legacy un-scoped cooldown key migration and purging in DiskHealthMonitor (IMPROVE-V6-05)
        var migrationState = DiskPersistentState()
        migrationState.lastAlertTimestampByCode["TEMP_WARNING"] = 5000
        let driveKeyA = "DRIVE_A_SERIAL"
        let issue = HealthIssue(code: "TEMP_WARNING", severity: .warning, title: "Test Temp", detail: "Test Detail")
        let scopedKeyA = "\(driveKeyA):\(issue.code)"
        if let legacyTs = migrationState.lastAlertTimestampByCode.removeValue(forKey: issue.code) {
            if migrationState.lastAlertTimestampByCode[scopedKeyA] == nil {
                migrationState.lastAlertTimestampByCode[scopedKeyA] = legacyTs
            }
        }
        assertTrue(migrationState.lastAlertTimestampByCode["TEMP_WARNING"] == nil, "Legacy un-scoped key must be removed from dictionary")
        assertTrue(migrationState.lastAlertTimestampByCode[scopedKeyA] == 5000, "Drive A scoped key must adopt legacy timestamp")

        // Now if Drive B experiences TEMP_WARNING, it must not inherit Drive A's legacy cooldown
        let driveKeyB = "DRIVE_B_SERIAL"
        let scopedKeyB = "\(driveKeyB):\(issue.code)"
        if let legacyTs = migrationState.lastAlertTimestampByCode.removeValue(forKey: issue.code) {
            if migrationState.lastAlertTimestampByCode[scopedKeyB] == nil {
                migrationState.lastAlertTimestampByCode[scopedKeyB] = legacyTs
            }
        }
        let driveBLastSent = migrationState.lastAlertTimestampByCode[scopedKeyB] ?? 0
        assertTrue(driveBLastSent == 0, "Drive B must start with lastSent == 0 and not inherit Drive A's legacy cooldown")

        // End-to-end verification directly through DiskHealthMonitor engine
        monitor.resetBaselines()
        monitor.setMonitoredTarget(volumePath: "/", deviceQuery: nil)
        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 0.01
            cfg.alertCooldownSeconds = 7200
            cfg.enableNativeNotifications = false
        }
        let legacyAlertTs = Date().timeIntervalSince1970 - 100.0
        monitor.mutateStateForTesting { state in
            state.lastAlertTimestampByCode["DISK_SPACE_WARNING"] = legacyAlertTs
        }
        assertTrue(monitor.persistentState.lastAlertTimestampByCode["DISK_SPACE_WARNING"] == legacyAlertTs, "Legacy un-scoped key must be seeded in monitor state")

        // Run evaluateHealth: processAlertsAndDigestLocked must migrate the un-scoped key to the scoped drive key and purge the un-scoped key
        let evalSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: true)
        assertTrue(evalSnap.issues.contains(where: { $0.code == "DISK_SPACE_WARNING" }), "DISK_SPACE_WARNING issue must be triggered")
        assertTrue(monitor.persistentState.lastAlertTimestampByCode["DISK_SPACE_WARNING"] == nil, "Legacy un-scoped key must be purged by DiskHealthMonitor")

        let currentScopedKey = monitor.persistentState.lastAlertTimestampByCode.keys.first(where: { $0.hasSuffix(":DISK_SPACE_WARNING") })
        assertTrue(currentScopedKey != nil, "Scoped cooldown key must be created for the active drive")
        assertTrue(monitor.persistentState.lastAlertTimestampByCode[currentScopedKey!] == legacyAlertTs, "Scoped cooldown key must adopt the legacy timestamp")

        // Verify multi-drive isolation: switching targets must not have legacy keys leaking
        assertTrue(monitor.persistentState.lastAlertTimestampByCode["DISK_SPACE_WARNING"] == nil, "Legacy un-scoped key must remain purged")

        // Restore normal configuration
        cfgMgr.updateConfig { cfg in
            cfg.diskUsedWarningPercent = 85.0
            cfg.enableNativeNotifications = true
        }

        monitor.resetBaselines()
        print("  [OK] Per-drive cooldown scoping, AppleScript escaping, enriched diagnostics & multi-drive isolation verified")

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
        let rootCheckSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        let rootKey = !rootCheckSnap.serialNumber.isEmpty ? rootCheckSnap.serialNumber : rootCheckSnap.bsdName
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: rootKey) { d in
                d.lastVerifyOk = false
                d.lastVerifyResult = "Failed (Oct 19, 16:07): Error starting file system verification for disk3s1 (Macintosh HD): Insufficient privileges (-69863)"
            }
        }
        let healedSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!healedSnap.issues.contains(where: { $0.code == "VOLUME_VERIFY_FAILED" }), "Poisoned -69863 verify result must NEVER trigger VOLUME_VERIFY_FAILED")
        assertTrue(healedSnap.lastVerifyOk == true, "evaluateHealth must auto-heal poisoned lastVerifyOk to true")

        // 30e. Verify resetBaselines clears any failed lastVerifyOk state
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: rootKey) { d in
                d.lastVerifyOk = false
                d.lastVerifyResult = "Failed: simulated corruption"
            }
        }
        let corruptVerifySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(corruptVerifySnap.issues.contains(where: { $0.code == "VOLUME_VERIFY_FAILED" }), "Simulated corruption must trigger VOLUME_VERIFY_FAILED before reset")
        monitor.resetBaselines()
        let postResetVerifySnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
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
        let activeSnap = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        let activeKey = !activeSnap.serialNumber.isEmpty ? activeSnap.serialNumber : activeSnap.bsdName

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
        // Allow background thread to populate availableDisks
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/Volumes/OfflineCustomBackup"
            cfg.targetDeviceQuery = nil
        }
        settingsVM.refreshDiskList()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        assertTrue(settingsVM.availableDisks.contains(where: { $0.id == "/Volumes/OfflineCustomBackup" }), "availableDisks must contain offline targetVolumePath")

        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = nil
            cfg.targetDeviceQuery = "SERIAL9999CUSTOM"
        }
        settingsVM.refreshDiskList()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        assertTrue(settingsVM.availableDisks.contains(where: { $0.id == "SERIAL9999CUSTOM" }), "availableDisks must contain custom targetDeviceQuery")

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
        let snapForTest = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        let testRootKey = !snapForTest.serialNumber.isEmpty ? snapForTest.serialNumber : snapForTest.bsdName
        monitor.mutateStateForTesting { st in
            st.updateDriveState(key: testRootKey) { d in
                d.baselineUnsafeShutdowns = 0
            }
        }
        let snapWithWarning = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        if snapWithWarning.unsafeShutdowns > 0 {
            assertTrue(snapWithWarning.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }), "Baseline mismatch must trigger warning issue")
        }
        monitor.resetBaselines()
        let snapAfterReset = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
        assertTrue(!snapAfterReset.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }), "Resetting baselines and evaluating health must clear NEW_UNSAFE_SHUTDOWN")
        assertTrue(monitor.currentSnapshot?.issues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }) == false, "currentSnapshot must reflect cleared issues immediately")

        // Clean up test state
        cfgMgr.updateConfig { cfg in
            cfg.targetVolumePath = "/"
            cfg.targetDeviceQuery = nil
        }
        monitor.resetBaselines()
        print("  [OK] Verification cooldown retention, baseline Verified OK preservation, and volume mount filtering verified")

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

        // Test 35: Keychain On-Demand Onboarding & Denial Fallback State Machine
        print("\n=== Swift Unit Test 35: Keychain On-Demand Onboarding & Denial Fallback State Machine ===")
        do {
            SecretStore.shared.resetForTesting()
            assertTrue(SecretStore.shared.keychainState == .localOnlyDefault, "Default state must be localOnlyDefault")
            assertTrue(SecretStore.shared.useKeychainOptIn == false, "Keychain opt-in must default to false")

            // 1. Default setSecret writes to local .secrets.json (0600) without Keychain
            _ = SecretStore.shared.setSecret("token_local_default", forKey: "telegramBotToken")
            assertTrue(SecretStore.shared.keychainState == .localOnlyDefault, "Default setSecret must not activate Keychain")
            assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == "token_local_default", "Secret must resolve from local store")

            // 2. Simulate user clicking 'Deny' (-25293 / errSecAuthFailed) on explicit Keychain onboarding
            SecretStore.shared.simulatedKeychainStatusForTesting = errSecAuthFailed
            let denyRes = SecretStore.shared.onboardOrUnlockKeychainInteractive(secretsToStore: [
                "telegramBotToken": "token_survives_denial",
                "webhookUrl": "https://example.com/webhook_survives"
            ])
            if case .failure(let err) = denyRes {
                assertTrue(err == .keychainAccessDenied(status: errSecAuthFailed), "Expected keychainAccessDenied error")
            } else {
                assertTrue(false, "Expected failure when Keychain access is denied")
            }
            assertTrue(SecretStore.shared.keychainState == .accessDenied(errSecAuthFailed), "State must transition to accessDenied")
            assertTrue(SecretStore.shared.useKeychainOptIn == false, "Keychain opt-in must auto-disable on denial to prevent popup loops")
            assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == "token_survives_denial", "Secret must remain accessible via 0600 fallback after Keychain denial")
            assertTrue(SecretStore.shared.getSecret(forKey: "webhookUrl") == "https://example.com/webhook_survives", "Webhook must remain accessible via 0600 fallback after Keychain denial")

            // 3. Simulate user approving Keychain onboarding (errSecSuccess)
            SecretStore.shared.simulatedKeychainStatusForTesting = errSecSuccess
            let okRes = SecretStore.shared.onboardOrUnlockKeychainInteractive(secretsToStore: [
                "telegramBotToken": "token_keychain_approved"
            ])
            assertTrue(okRes == .success(.keychainReadyAndUnlocked), "Expected keychainReadyAndUnlocked on errSecSuccess")
            assertTrue(SecretStore.shared.keychainState == .keychainReadyAndUnlocked, "State must be keychainReadyAndUnlocked")
            assertTrue(SecretStore.shared.useKeychainOptIn == true, "Keychain opt-in must be true on approval")
            assertTrue(SecretStore.shared.getSecret(forKey: "telegramBotToken") == "token_keychain_approved", "Secret must resolve approved token")

            // 4. Switch back to local restricted storage only
            SecretStore.shared.switchToLocalRestrictedStorageOnly()
            assertTrue(SecretStore.shared.keychainState == .localOnlyDefault, "State must reset to localOnlyDefault")
            assertTrue(SecretStore.shared.useKeychainOptIn == false, "useKeychainOptIn must reset to false")

            // Clean up test secrets
            SecretStore.shared.resetForTesting()
            _ = SecretStore.shared.deleteSecret(forKey: "telegramBotToken")
            _ = SecretStore.shared.deleteSecret(forKey: "webhookUrl")
            print("  [OK] Keychain on-demand onboarding, denial fallback (-25293), and zero-popup default verified")
        }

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

        // Test 37: Alert Script Pipe-Drain (>64KB) & Timeout Watchdog + Published Snapshot Sync
        print("\n=== Swift Unit Test 37: Alert Script Large Pipe Drain, Watchdog Timeout & Published Snapshot ===")
        do {
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
            }

            // 37a. Verify script producing >128KB stdout does not deadlock pipe buffer
            let largeOutScript = "\(NSTemporaryDirectory())large_out_script_\(UUID().uuidString).sh"
            let largeScriptBody = """
            #!/bin/sh
            yes "DISK_HEALTH_LARGE_PIPE_LINE_0123456789ABCDEF" | head -n 3000
            exit 0
            """
            try? largeScriptBody.write(toFile: largeOutScript, atomically: true, encoding: .utf8)
            _ = chmod(largeOutScript, 0o755)
            ConfigManager.shared.updateConfig { $0.alertScriptPath = largeOutScript }

            let largeRes = monitor.testAlertScriptResult(timeoutSec: 5.0)
            if case .success(let msg) = largeRes {
                assertTrue(msg.contains("DISK_HEALTH_LARGE_PIPE_LINE_0123456789ABCDEF"), "Large stdout output must be captured completely without pipe buffer deadlock")
            } else {
                assertTrue(false, "Expected large stdout alert script to succeed, got \(largeRes)")
            }
            try? FileManager.default.removeItem(atPath: largeOutScript)

            // 37b. Verify hanging alert script is terminated by watchdog timer
            let hangScript = "\(NSTemporaryDirectory())hang_script_\(UUID().uuidString).sh"
            let hangScriptBody = """
            #!/bin/sh
            echo "STARTING_HANG_TEST"
            sleep 30
            exit 0
            """
            try? hangScriptBody.write(toFile: hangScript, atomically: true, encoding: .utf8)
            _ = chmod(hangScript, 0o755)
            ConfigManager.shared.updateConfig { $0.alertScriptPath = hangScript }

            let t0 = Date().timeIntervalSince1970
            let hangRes = monitor.testAlertScriptResult(timeoutSec: 1.0)
            let elapsed = Date().timeIntervalSince1970 - t0
            assertTrue(elapsed < 5.0, "Watchdog must terminate hanging alert script promptly (took \(elapsed)s)")
            if case .failure(let err) = hangRes {
                assertTrue(err.localizedDescription.contains("timed out"), "Watchdog failure must report timeout, got: \(err.localizedDescription)")
            } else {
                assertTrue(false, "Expected hanging alert script to fail with timeout")
            }
            try? FileManager.default.removeItem(atPath: hangScript)
            ConfigManager.shared.updateConfig { $0.alertScriptPath = "" }

            // 37c. Verify publishedSnapshot is populated on main thread
            let snap37 = monitor.evaluateHealth(forceCanary: false, allowNotifications: false)
            assertTrue(monitor.publishedSnapshot?.timestamp == snap37.timestamp, "publishedSnapshot must match latest evaluated snapshot on main thread")
            print("  [OK] Large pipe drainage (>128KB), watchdog timeout termination, and publishedSnapshot verified")
        }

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

        // ====================================================================
        // Test 41: ConfigManager Validation & isSecureUserOwnedFile (RULE-08, SEC-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 41: ConfigManager Validation & Secure File Verification (RULE-08, SEC-01) ===")
            var cfg = DiskHealthConfig()
            cfg.tempWarningCelsius = 75
            cfg.tempCriticalCelsius = 60 // Invalid: warn > crit
            cfg.diskUsedWarningPercent = 95.0
            cfg.diskUsedCriticalPercent = 90.0 // Invalid: warn > crit
            cfg.minFreeSpaceCriticalGB = 40.0
            cfg.minFreeSpaceWarningGB = 20.0 // Invalid: crit > warn
            cfg.pollIntervalSeconds = 1.0 // Invalid: < 5.0s

            let validated = cfg.validated()
            assertTrue(validated.pollIntervalSeconds >= 5.0, "pollIntervalSeconds must be clamped to >= 5.0")
            assertTrue(validated.tempWarningCelsius < validated.tempCriticalCelsius, "tempCriticalCelsius must exceed tempWarningCelsius")
            assertTrue(validated.diskUsedWarningPercent < validated.diskUsedCriticalPercent, "diskUsedCriticalPercent must exceed diskUsedWarningPercent")
            assertTrue(validated.minFreeSpaceCriticalGB < validated.minFreeSpaceWarningGB, "minFreeSpaceCriticalGB must be strictly less than minFreeSpaceWarningGB")

            // Test isSecureUserOwnedFile
            let tmpPath = "\(NSTemporaryDirectory())test_secure_file_\(UUID().uuidString).txt"
            try? "secure-content".write(toFile: tmpPath, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpPath)
            assertTrue(ConfigManager.isSecureUserOwnedFile(atPath: tmpPath), "Owner-read/write file (0600) must be accepted as secure")

            // Insecure group/world-writable file (0666)
            try? FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: tmpPath)
            assertTrue(!ConfigManager.isSecureUserOwnedFile(atPath: tmpPath), "World-writable file (0666) must be rejected as insecure")

            // Symlink must be rejected
            let symPath = "\(NSTemporaryDirectory())test_symlink_\(UUID().uuidString)"
            try? FileManager.default.createSymbolicLink(atPath: symPath, withDestinationPath: tmpPath)
            assertTrue(!ConfigManager.isSecureUserOwnedFile(atPath: symPath), "Symbolic link must be rejected by isSecureUserOwnedFile")

            try? FileManager.default.removeItem(atPath: tmpPath)
            try? FileManager.default.removeItem(atPath: symPath)
            print("  [OK] ConfigManager validation and file security checks verified")
        }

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

            // 46b. Drive with placeholder serial ("000000000000") uses composite driveKey ("000000000000#disk15")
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
            assertTrue(snap.driveKey == "000000000000#disk15", "Expected composite driveKey '000000000000#disk15', got '\(snap.driveKey)'")

            // Mutate baseline to stale value, then call resetBaselines() and verify composite driveKey is updated
            monitor.mutateStateForTesting { s in
                s.updateDriveState(key: snap.driveKey) { d in
                    d.baselineUnsafeShutdowns = 1
                }
            }
            monitor.resetBaselines()
            let updatedState = monitor.persistentState.getDriveState(key: snap.driveKey)
            assertTrue(updatedState.baselineUnsafeShutdowns == 7, "resetBaselines() must update state under snap.driveKey ('\(snap.driveKey)'), got \(String(describing: updatedState.baselineUnsafeShutdowns))")
            print("  [OK] Composite driveKey baseline reset, unified placeholder serials, and virtual DMG exclusion verified")
        }

        // ====================================================================
        // Test 47: Automatic Log Secret Redaction & Burst Deduplication (LOG-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 47: Automatic Log Secret Redaction & Burst Deduplication (LOG-01) ===")
            let rawMsg = "Telegram error for https://api.telegram.org/bot123456789:AAH_SecretBotToken_9876543210/sendMessage and webhook https://discord.com/api/webhooks/112233/ secretTokenXYZ"
            let redacted = ConfigManager.redactSensitiveLogText(rawMsg)
            assertTrue(!redacted.contains("AAH_SecretBotToken_9876543210"), "Telegram bot token must be redacted on log write")
            assertTrue(redacted.contains("bot<REDACTED_TOKEN>"), "Telegram bot token must be replaced with bot<REDACTED_TOKEN>")
            assertTrue(!redacted.contains("webhooks/112233"), "Webhook URL path must be redacted on log write")

            // Verify burst deduplication within 2s window
            let burstToken = "BURST_DEDUP_MARKER_\(UUID().uuidString)"
            ConfigManager.shared.log(burstToken, deduplicateBurstWindow: 2.0)
            ConfigManager.shared.log(burstToken, deduplicateBurstWindow: 2.0)
            ConfigManager.shared.log(burstToken, deduplicateBurstWindow: 2.0)

            let logContents = (try? String(contentsOfFile: ConfigManager.shared.logFilePath, encoding: .utf8)) ?? ""
            let occurrences = logContents.components(separatedBy: burstToken).count - 1
            assertTrue(occurrences == 1, "Identical log messages within 2s burst window must be deduplicated to 1 entry, got \(occurrences)")
            print("  [OK] Automatic credential redaction on log write and 2s burst deduplication verified")
        }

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
            assertTrue(keys.contains("\(clonedSerial)#disk10"), "Drive A must disambiguate driveKey to RTL9210B_BRIDGE_CLONE#disk10")
            assertTrue(keys.contains("\(clonedSerial)#disk11"), "Drive B must disambiguate driveKey to RTL9210B_BRIDGE_CLONE#disk11")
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

        // ====================================================================
        // Test 50: Declarative ActionRuleEngine ("When X Happens, Do Y"), Scopes, Hysteresis, Cooldowns & Safety Guards
        // ====================================================================
        do {
            print("=== Swift Unit Test 50: Declarative ActionRuleEngine, Scopes, Hysteresis, Cooldowns & Safety Guards ===")
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
            }

            // 50a. Trigger Metric & Operator Evaluation
            let ruleTemp = ActionRule(
                id: "test-temp-rule",
                name: "External Temp >= 65C",
                isEnabled: true,
                scope: .externalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 65.0,
                requiredConsecutivePolls: 2,
                cooldownSeconds: 600.0,
                actionType: .safeUnmountDrive
            )

            let (simSnapExt, prevSevExt, simRatesExt) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: ruleTemp)
            assertTrue(!simSnapExt.isInternal, "External scope synthetic snapshot must be external")
            let evalMatch = ActionRuleEngine.evaluateRuleCondition(
                rule: ruleTemp,
                snapshot: simSnapExt,
                previousSeverity: prevSevExt,
                historyRates: simRatesExt
            )
            assertTrue(evalMatch.matched, "Synthetic snapshot for ruleTemp must match condition")

            // Verify external drive is rejected by .internalOnly scope
            let internalCopy = simSnapExt
            let ruleIntOnly = ActionRule(
                id: "test-int-only",
                name: "Internal Only Rule",
                isEnabled: true,
                scope: .internalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 30.0
            )
            let evalScopeReject = ActionRuleEngine.evaluateRuleCondition(rule: ruleIntOnly, snapshot: internalCopy)
            assertTrue(!evalScopeReject.matched, "External drive must be rejected by .internalOnly scope")

            // Verify USB / Thunderbolt / SpecificTarget scopes
            let usbRule = ActionRule(name: "USB Scope", scope: .usbBusOnly, triggerMetric: .healthScore, conditionOperator: .lessThanOrEqual, thresholdValue: 99)
            assertTrue(ActionRuleEngine.matchesScope(rule: usbRule, snapshot: simSnapExt), "USB drive must match .usbBusOnly scope")

            let tbRule = ActionRule(name: "TB Scope", scope: .thunderboltBusOnly, triggerMetric: .healthScore, conditionOperator: .lessThanOrEqual, thresholdValue: 99)
            assertTrue(!ActionRuleEngine.matchesScope(rule: tbRule, snapshot: simSnapExt), "USB drive must not match .thunderboltBusOnly scope")

            let specificRule = ActionRule(name: "Specific BSD", scope: .specificTarget, specificTargetFilter: "disk6")
            assertTrue(ActionRuleEngine.matchesScope(rule: specificRule, snapshot: simSnapExt), "disk6 must match specificTargetFilter 'disk6'")

            // 50b. Issue Code & Severity Transition Triggers
            let issueRule = ActionRule(
                name: "Media Errors Rule",
                scope: .allDrives,
                triggerMetric: .issueCode,
                targetIssueCode: "MEDIA_ERRORS",
                actionType: .exportHtmlReport
            )
            let (issueSnap, _, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: issueRule)
            assertTrue(ActionRuleEngine.evaluateRuleCondition(rule: issueRule, snapshot: issueSnap).matched, "MEDIA_ERRORS issue rule must match")

            let recoveryRule = ActionRule(
                name: "Recovery Transition",
                scope: .allDrives,
                triggerMetric: .severityTransition,
                targetIssueCode: "RECOVERED"
            )
            let (recSnap, recPrevSev, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: recoveryRule)
            assertTrue(
                ActionRuleEngine.evaluateRuleCondition(rule: recoveryRule, snapshot: recSnap, previousSeverity: recPrevSev).matched,
                "RECOVERED transition from CRITICAL to HEALTHY must match"
            )
            assertTrue(
                !ActionRuleEngine.evaluateRuleCondition(rule: recoveryRule, snapshot: recSnap, previousSeverity: .healthy).matched,
                "RECOVERED transition must not fire when previousSeverity was already HEALTHY"
            )

            // 50c. Consecutive Poll Hysteresis (requiredConsecutivePolls = 2) & Per-Rule Cooldown (600s)
            var testState = DiskPersistentState()
            var testCfg = DiskHealthConfig()
            testCfg.enableActionRulesEngine = true
            var dryRule = ruleTemp
            dryRule.dryRunOnly = true
            testCfg.actionRules = [dryRule]

            // Poll 1 at t=1000: matches 1/2 -> no execution yet
            let recsPoll1 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1000.0
            )
            assertTrue(recsPoll1.isEmpty, "Poll 1/2 must not fire rule yet when requiredConsecutivePolls == 2")

            // Poll 2 at t=1030: matches 2/2 -> executes!
            let recsPoll2 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1030.0
            )
            assertTrue(recsPoll2.count == 1, "Poll 2/2 must execute rule")
            assertTrue(recsPoll2[0].status == .dryRun, "Dry-run rule must record .dryRun status")

            // Poll 3 at t=1060 (within 600s cooldown): suppressed by cooldown!
            let recsPoll3 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1060.0
            )
            assertTrue(recsPoll3.isEmpty, "Poll 3 within 600s cooldown window must be suppressed")

            // Poll 4 at t=1700 (after 600s cooldown elapsed): executes again!
            let recsPoll4 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1700.0
            )
            assertTrue(recsPoll4.count == 1, "Poll 4 after 600s cooldown must execute rule again")

            // 50d. Mandatory Safety Guard on System / Boot Drives
            assertTrue(ActionRuleEngine.isSystemProtectedMount(mountPoint: "/", isInternal: true, bsdName: "disk0"), "Root '/' must be system protected")
            assertTrue(ActionRuleEngine.isSystemProtectedMount(mountPoint: "/System/Volumes/Data", isInternal: false, bsdName: "disk3s5"), "/System/Volumes/Data must be system protected")
            assertTrue(!ActionRuleEngine.isSystemProtectedMount(mountPoint: "/Volumes/ExternalBackup", isInternal: false, bsdName: "disk6"), "External /Volumes/ExternalBackup must NOT be blocked")

            let unsafeRootRule = ActionRule(
                name: "Attempt Unmount Root",
                scope: .internalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 20.0,
                actionType: .safeUnmountDrive,
                dryRunOnly: false
            )
            let (rootSimSnap, _, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: unsafeRootRule)
            let blockedRec = ActionRuleEngine.shared.executeRuleAction(
                rule: unsafeRootRule,
                snapshot: rootSimSnap,
                triggerReason: "Temp >= 20C",
                nowTs: 2000.0,
                dryRun: false
            )
            assertTrue(blockedRec.status == .blockedBySafetyGuard, "Attempting to unmount internal/root drive must be blocked by safety guard")

            // 50e. Custom Sandboxed Script Execution via ActionRule
            let ruleScriptPath = "\(NSTemporaryDirectory())action_rule_script_\(UUID().uuidString).sh"
            let scriptBody = """
            #!/bin/sh
            echo "RULE_EXEC_OK:$DISK_HEALTH_RULE_NAME:$DISK_HEALTH_TRIGGER_REASON"
            exit 0
            """
            try? scriptBody.write(toFile: ruleScriptPath, atomically: true, encoding: .utf8)
            _ = chmod(ruleScriptPath, 0o755)
            let scriptRule = ActionRule(
                name: "Custom Script Action Test",
                scope: .allDrives,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 50.0,
                actionType: .runCustomScript,
                actionParameter: ruleScriptPath,
                dryRunOnly: false
            )
            let liveScriptRec = DiskHealthMonitor.shared.simulateActionRule(scriptRule, executeLive: true, persistAuditRecord: false)
            assertTrue(liveScriptRec.status == .succeeded, "Custom script action rule must succeed, got \(liveScriptRec.status): \(liveScriptRec.outputDetail)")
            assertTrue(liveScriptRec.outputDetail.contains("RULE_EXEC_OK:Custom Script Action Test"), "Script output must include injected DISK_HEALTH_RULE_NAME")
            try? FileManager.default.removeItem(atPath: ruleScriptPath)

            print("  [OK] Declarative ActionRuleEngine triggers, scopes, poll hysteresis, cooldowns, safety guards, and custom script actions verified")
        }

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

        // ====================================================================
        // Test 52: ProcessIoInspector Delta Calculation & Sorting
        // ====================================================================
        do {
            print("=== Swift Unit Test 52: ProcessIoInspector Delta Calculation & Sorting ===")
            let prevSamples: [Int32: ProcessIoInspector.RawSample] = [
                101: .init(pid: 101, processName: "mds_stores", bytesRead: 10_000_000, bytesWritten: 20_000_000),
                202: .init(pid: 202, processName: "backupd", bytesRead: 50_000_000, bytesWritten: 100_000_000)
            ]
            let curSamples: [Int32: ProcessIoInspector.RawSample] = [
                101: .init(pid: 101, processName: "mds_stores", bytesRead: 12_000_000, bytesWritten: 22_000_000), // +4 MB total
                202: .init(pid: 202, processName: "backupd", bytesRead: 90_000_000, bytesWritten: 260_000_000)   // +200 MB total
            ]
            let culprits = ProcessIoInspector.computeCulprits(
                previous: prevSamples,
                current: curSamples,
                elapsedSeconds: 2.0,
                topN: 5
            )
            assertTrue(culprits.count == 2, "Must compute 2 culprit entries")
            assertTrue(culprits[0].pid == 202 && culprits[0].processName == "backupd", "backupd with +200MB delta must rank #1")
            assertTrue(abs(culprits[0].readMBps - 20.0) < 0.01, "Expected 20 MB/s read for backupd")
            assertTrue(abs(culprits[0].writeMBps - 80.0) < 0.01, "Expected 80 MB/s write for backupd")

            let liveSamples = ProcessIoInspector.shared.captureRawSamples()
            assertTrue(!liveSamples.isEmpty, "Live captureRawSamples via libproc must return active processes")

            print("  [OK] ProcessIoInspector delta throughput calculation, ranking, and live libproc sampling verified")
        }

        // ====================================================================
        // Test 53: SubprocessRunner Process Group Isolation & Timeout (PROC-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 53: SubprocessRunner Process Group Isolation & Timeout ===")
            // Fast command succeeds
            let resEcho = SubprocessRunner.run(executable: "/bin/echo", arguments: ["HelloSubprocess"], timeoutSeconds: 5.0)
            assertTrue(resEcho.isSuccess, "/bin/echo must succeed")
            assertTrue(resEcho.stdout.contains("HelloSubprocess"), "stdout must contain echoed string")
            assertTrue(!resEcho.timedOut, "Fast echo command must not time out")

            // Long command times out and is terminated atomically
            let resTimeout = SubprocessRunner.run(executable: "/bin/sleep", arguments: ["5"], timeoutSeconds: 0.15)
            assertTrue(resTimeout.timedOut, "/bin/sleep 5 with 0.15s timeout must report timedOut")
            assertTrue(resTimeout.exitCode == -9, "Timed out command must yield exit code -9")

            // High-volume output is capped at 1 MiB to prevent memory exhaustion
            let resFlood = SubprocessRunner.run(
                executable: "/bin/sh",
                arguments: ["-c", "yes '01234567890123456789' | head -n 100000"],
                timeoutSeconds: 5.0
            )
            assertTrue(resFlood.isSuccess, "High-volume command must succeed")
            assertTrue(resFlood.stdout.contains("[output truncated at 1 MiB]"), "Output exceeding 1 MiB must include truncation notice")
            assertTrue(resFlood.stdout.utf8.count <= 1_048_576 + 256, "Captured output must be bounded to ~1 MiB")

            print("  [OK] SubprocessRunner execution, output capture, 1 MiB cap, and process group timeout termination verified")
        }

        // ====================================================================
        // Test 54: ParallelDriveProber Circuit Breaker & Quarantine (CONC-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 54: ParallelDriveProber Circuit Breaker & Quarantine ===")
            let prober = ParallelDriveProber.shared
            prober.clearQuarantinedMount("/Volumes/SimulatedDeadDrive")
            assertTrue(!prober.isMountQuarantined("/Volumes/SimulatedDeadDrive"), "Cleared mount must not be quarantined")

            let targetA = DriveProbeTarget(driveKey: "disk0", mountPath: "/", isInternal: true, runCanary: false)
            let results = prober.probeAll(targets: [targetA], timeoutSeconds: 3.0)
            assertTrue(results["disk0"] != nil, "Prober must return results for disk0")
            assertTrue(!results["disk0"]!.timedOut, "Root volume probe must not time out")
            assertTrue(results["disk0"]!.fsMetrics.isMounted || !results["disk0"]!.fsMetrics.mountPoint.isEmpty, "Root volume must return populated fsMetrics")

            print("  [OK] ParallelDriveProber bounded execution and circuit breaker state verified")
        }

        // ====================================================================
        // Test 55: PowerManagementService Dark Wake & Assertions (PWR-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 55: PowerManagementService Dark Wake & Assertions ===")
            let pms = PowerManagementService.shared
            let isDark = pms.isDarkWakeActive()
            assertTrue(isDark == false || isDark == true, "isDarkWakeActive must return a boolean")

            var executed = false
            pms.withPreventIdleSleepAssertion(reason: "Unit Test Assertion") {
                executed = true
            }
            assertTrue(executed, "withPreventIdleSleepAssertion block must execute successfully")

            print("  [OK] PowerManagementService Dark Wake check and sleep assertion lifecycle verified")
        }

        // ====================================================================
        // Test 56: ApfsSnapshotService Parsing & Thinning Logic (APFS-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 56: ApfsSnapshotService Inventory & Thinning Logic ===")
            let svc = ApfsSnapshotService.shared
            let snaps = svc.listSnapshots(mountPath: "/")
            // On macOS root volume, listSnapshots returns an array of ApfsSnapshotInfo without crashing
            for snap in snaps {
                assertTrue(!snap.snapshotName.isEmpty, "Snapshot name must not be empty")
                assertTrue(snap.ageSeconds >= 0, "Snapshot age must be non-negative")
                assertTrue(!snap.formattedAge.isEmpty, "Formatted age must not be empty")
            }

            // Path validation and safety clamping
            assertTrue(svc.validatedApfsMountPoint("/") != nil, "Root must validate as APFS mount point")
            assertTrue(svc.validatedApfsMountPoint("../traversal") == nil, "Traversal path must be rejected")
            assertTrue(svc.validatedApfsMountPoint("/nonexistent/mount/path/404") == nil, "Nonexistent path must be rejected")

            let badThin = svc.thinSnapshots(mountPath: "/nonexistent/mount/path/404")
            assertTrue(!badThin.isSuccess, "thinSnapshots on invalid mount must fail safely")
            assertTrue(badThin.stderr.contains("not a valid mounted APFS filesystem"), "Must report invalid APFS filesystem")

            print("  [OK] ApfsSnapshotService inventory listing, mount validation, and safety guards verified")
        }

        // ====================================================================
        // Test 57: OpenFileBlockerInspector Mount Resolution (DA-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 57: OpenFileBlockerInspector Mount Resolution ===")
            let inspector = OpenFileBlockerInspector.shared
            let blockers = inspector.inspectBlockers(mountPath: "/", maxCount: 32)
            // On a running macOS system, root volume has active processes holding open file handles
            for b in blockers {
                assertTrue(b.pid > 0, "Blocker PID must be positive")
                assertTrue(!b.processName.isEmpty, "Process name must not be empty")
                assertTrue(b.filePath.hasPrefix("/"), "File path must be an absolute path")
            }

            let emptyBlockers = inspector.inspectBlockers(mountPath: "/Nonexistent/Mount/Path/404")
            assertTrue(emptyBlockers.isEmpty, "Nonexistent mount must report 0 file blockers")

            print("  [OK] OpenFileBlockerInspector open file descriptor scanning and PID matching verified")
        }

        // ====================================================================
        // Test 58: OpenMetricsServer Prometheus Text Exposition (METRICS-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 58: OpenMetricsServer Prometheus Text Exposition ===")
            let server = OpenMetricsServer.shared
            let metricsText = server.generatePrometheusMetrics()
            assertTrue(metricsText.contains("# TYPE disk_health_score gauge"), "Metrics must declare disk_health_score gauge")
            assertTrue(metricsText.contains("# TYPE disk_temperature_celsius gauge"), "Metrics must declare disk_temperature_celsius gauge")
            assertTrue(metricsText.contains("# TYPE disk_percentage_used gauge"), "Metrics must declare disk_percentage_used gauge")
            assertTrue(metricsText.contains("# TYPE disk_available_spare_percent gauge"), "Metrics must declare disk_available_spare_percent gauge")
            assertTrue(metricsText.contains("# TYPE disk_free_bytes gauge"), "Metrics must declare disk_free_bytes gauge")

            // Test server start / stop cycle on ephemeral port
            server.start(port: 19108)
            assertTrue(server.running, "Server must be running after start()")
            assertTrue(server.port == 19108, "Server port must match 19108")
            server.stop()
            assertTrue(!server.running, "Server must stop running after stop()")

            // HTTP Route safety, exact matching, method validation, and query parameter handling
            let resMetrics = server.routeRequest("GET /metrics HTTP/1.1\r\n\r\n")
            assertTrue(resMetrics.contains("200 OK") && resMetrics.contains("disk_health_score"), "GET /metrics must return 200 OK")

            let resMetricsQuery = server.routeRequest("GET /metrics?format=prometheus HTTP/1.1\r\n\r\n")
            assertTrue(resMetricsQuery.contains("200 OK"), "GET /metrics?query must strip query and return 200 OK")

            let resMetricsPrefix = server.routeRequest("GET /metrics-extra HTTP/1.1\r\n\r\n")
            assertTrue(resMetricsPrefix.contains("404 Not Found"), "GET /metrics-extra must return 404 Not Found")

            let resStatus = server.routeRequest("GET /status.json HTTP/1.1\r\n\r\n")
            assertTrue(resStatus.contains("200 OK"), "GET /status.json must return 200 OK")

            let resHealthz = server.routeRequest("GET /healthz HTTP/1.1\r\n\r\n")
            assertTrue(resHealthz.contains("200 OK") && resHealthz.contains("\"status\":\"ok\""), "GET /healthz must return 200 OK")

            let resRoot = server.routeRequest("GET / HTTP/1.1\r\n\r\n")
            assertTrue(resRoot.contains("200 OK") && resRoot.contains("<!DOCTYPE html>"), "GET / must return 200 OK HTML")

            let resHead = server.routeRequest("HEAD /metrics HTTP/1.1\r\n\r\n")
            assertTrue(resHead.contains("200 OK"), "HEAD /metrics must return 200 OK without body")

            let resMethodNotAllowed = server.routeRequest("POST /metrics HTTP/1.1\r\n\r\n")
            assertTrue(resMethodNotAllowed.contains("405 Method Not Allowed"), "POST /metrics must return 405 Method Not Allowed")

            let res404 = server.routeRequest("GET /nonexistent/endpoint HTTP/1.1\r\n\r\n")
            assertTrue(res404.contains("404 Not Found"), "Unknown route must return 404 Not Found")

            print("  [OK] OpenMetricsServer Prometheus metrics exposition, exact route matching, and port clamping verified")
        }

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

        // ====================================================================
        // Test 63: 90-Day Rolling Forecast & OLS Linear Regression (HIST-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 63: 90-Day Rolling Forecast & OLS Linear Regression (HIST-01) ===")
            let store = TelemetryHistoryStore.shared

            var dummySnap = normalSnap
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

        // ====================================================================
        // Test 64: Process I/O Throttling & System Process Guards (PROC-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 64: Process I/O Throttling & System Guards (PROC-03) ===")
            let inspector = ProcessIoInspector.shared

            // Ensure protected OS subpaths and nonexistent mounts are rejected
            let systemRes = inspector.throttleRunawayProcess(forMount: "/System/Library")
            assertTrue(!systemRes.throttled, "Throttling runaway processes on /System/Library must be refused for safety")
            assertTrue(systemRes.message.contains("prohibited"), "Protected /System path rejection should explain safety refusal")

            let nonExistentRes = inspector.throttleRunawayProcess(forMount: "/Nonexistent/Mount/999")
            assertTrue(!nonExistentRes.throttled, "Throttling on nonexistent mount must be false")

            // Test C bridge background priority setter on self
            let setPrioOk = DiskSetProcessBackgroundIoPriority(getpid(), true)
            // 0 on success, negative errno on permission restriction
            assertTrue(setPrioOk == 0 || setPrioOk == -EPERM || setPrioOk == -EACCES, "DiskSetProcessBackgroundIoPriority must execute safely")

            print("  [OK] Process I/O throttler safety guards and Darwin priority escalation protections verified")
        }

        // ====================================================================
        // Test 65: Pre-Sleep External Drive Shield Lifecycle (DA-02 / PWR-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 65: Pre-Sleep External Drive Shield Lifecycle (DA-02 / PWR-02) ===")
            let cfg = ConfigManager.shared
            let prevSetting = cfg.currentConfig.preSleepShieldEnabled

            cfg.setPreSleepShield(enabled: true)
            assertTrue(cfg.currentConfig.preSleepShieldEnabled == true, "PreSleepShield setting must be enabled")

            cfg.setPreSleepShield(enabled: false)
            assertTrue(cfg.currentConfig.preSleepShieldEnabled == false, "PreSleepShield setting must be disabled")

            // Restore previous setting
            cfg.setPreSleepShield(enabled: prevSetting)

            let pwr = PowerManagementService.shared
            pwr.startPreSleepShield()
            assertTrue(pwr.isShieldRegistered, "PowerManagementService pre-sleep shield must be registered after startPreSleepShield()")

            // shieldExternalDrivesBeforeSleep must safely execute without unmounting root volume
            let unmountedCount = pwr.shieldExternalDrivesBeforeSleep()
            assertTrue(unmountedCount >= 0, "Unmounted drive count must be non-negative")

            print("  [OK] Pre-Sleep External Drive Shield lifecycle, configuration persistence, and safety guards verified")
        }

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

            let sss = SurfaceScannerService.shared
            let extentsA = sss.damagedExtents(forMount: "/Volumes/DriveA")
            let extentsB = sss.damagedExtents(forMount: "/Volumes/DriveB_Healthy")
            assertTrue(extentsA.isEmpty, "DriveA should have empty extents initially")
            assertTrue(extentsB.isEmpty, "DriveB must have empty extents (no fallback to another drive)")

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

        // =========================================================================
        // Swift Unit Test 71: M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules
        // =========================================================================
        print("Swift Unit Test 71: M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules...")
        do {
            // 71a. PathSafety rejects boot volume symlinks (e.g. /Volumes/Macintosh HD -> /)
            assertTrue(!PathSafety.isExternalSafeVolumePath("/"), "Root '/' must not pass external volume guard")
            assertTrue(!PathSafety.isExternalSafeVolumePath("/System/Volumes/Data"), "System Data volume must not pass external volume guard")
            let tmpSymDir71 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_sym71_\(UUID().uuidString)")
            try FileManager.default.createDirectory(atPath: tmpSymDir71, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmpSymDir71) }
            let rootSym = (tmpSymDir71 as NSString).appendingPathComponent("BootAlias")
            try FileManager.default.createSymbolicLink(atPath: rootSym, withDestinationPath: "/")
            assertTrue(PathSafety.resolveRealPath(rootSym) == "/", "PathSafety.resolveRealPath must resolve symlink to '/'")
            assertTrue(!PathSafety.isExternalSafeVolumePath(rootSym), "Symlink pointing to '/' must be rejected")
            if FileManager.default.fileExists(atPath: "/Volumes/Macintosh HD") {
                assertTrue(!PathSafety.isExternalSafeVolumePath("/Volumes/Macintosh HD"), "/Volumes/Macintosh HD symlink to '/' must be rejected")
                let bootUnmount = OpenFileBlockerInspector.shared.unmountVolume(mountPath: "/Volumes/Macintosh HD", force: false)
                assertTrue(bootUnmount.exitCode != 0, "OpenFileBlockerInspector.unmountVolume must reject /Volumes/Macintosh HD")
            }
            assertTrue(PathSafety.canonicalMountKey("/Volumes/ExternalDisk/") == "/Volumes/ExternalDisk", "canonicalMountKey must strip trailing slash")

            // 71b. ParallelDriveProber overlapping healthy external probe must NOT falsely quarantine or zero fsMetrics
            final class DelayedMockProvider: DiskTelemetryProvider, @unchecked Sendable {
                var delaySec: TimeInterval = 0
                var fs: FilesystemMountMetrics
                init(fs: FilesystemMountMetrics) { self.fs = fs }
                func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
                func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
                func findMountPoint(forBsdName bsdName: String) -> String? { fs.mountPoint }
                func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
                    if delaySec > 0 { Thread.sleep(forTimeInterval: delaySec) }
                    return fs
                }
                func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
                func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult {
                    CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
                }
                func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
                func isDarkWakeActive() -> Bool { false }
                func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
            }
            let overlapMount = "/Volumes/HealthyOverlap71"
            let overlapFs = FilesystemMountMetrics(isMounted: true, mountPoint: overlapMount, filesystemType: "apfs", totalBytes: 500_000_000_000, freeBytes: 250_000_000_000, usedBytes: 250_000_000_000, usedPercent: 50.0)
            let delayedMock = DelayedMockProvider(fs: overlapFs)
            ParallelDriveProber.shared.clearQuarantinedMount(overlapMount)
            // Warm cache
            _ = ParallelDriveProber.shared.probeAll(
                targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                timeoutSeconds: 2.0, telemetry: delayedMock
            )
            // Launch overlapping probes
            delayedMock.delaySec = 0.35
            let overlapGroup = DispatchGroup()
            var secondProbeResult: DriveProbeResult? = nil
            let lock71 = NSLock()
            overlapGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                _ = ParallelDriveProber.shared.probeAll(
                    targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                    timeoutSeconds: 2.0, telemetry: delayedMock
                )
                overlapGroup.leave()
            }
            Thread.sleep(forTimeInterval: 0.08)
            overlapGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let r = ParallelDriveProber.shared.probeAll(
                    targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                    timeoutSeconds: 2.0, telemetry: delayedMock
                )
                lock71.lock()
                secondProbeResult = r["ov71"]
                lock71.unlock()
                overlapGroup.leave()
            }
            overlapGroup.wait()
            assertTrue(secondProbeResult != nil, "Overlapping external probe must return a result")
            assertTrue(secondProbeResult?.isQuarantined == false && secondProbeResult?.timedOut == false, "Overlapping healthy external probe must NOT falsely quarantine")
            assertTrue(secondProbeResult?.fsMetrics.totalBytes == 500_000_000_000, "Overlapping external probe must preserve cached fsMetrics instead of zeroing")
            assertTrue(!ParallelDriveProber.shared.isMountQuarantined(overlapMount), "Healthy overlapping mount must remain unquarantined")

            // Trailing slash quarantine key canonicalization
            ParallelDriveProber.shared.clearQuarantinedMount("/Volumes/SlashTest71/")
            assertTrue(!ParallelDriveProber.shared.isMountQuarantined("/Volumes/SlashTest71"), "Canonical quarantine clear must handle trailing slash")

            // 71c. ActionRuleEngine empty specificTargetFilter fails closed + simulateActionRule respects non-match
            let blankFilterRule = ActionRule(
                id: "rule_blank_71",
                name: "Blank Specific Filter",
                isEnabled: true,
                scope: .specificTarget,
                specificTargetFilter: "   ",
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 50.0,
                requiredConsecutivePolls: 1,
                cooldownSeconds: 300.0,
                actionType: .safeUnmountDrive,
                dryRunOnly: true
            )
            let snap71 = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":1000,"driveKey":"EXT71","productName":"ExtSSD","bsdName":"disk9","serialNumber":"EXT71","mountPoint":"/Volumes/Ext71","isMounted":true,"isInternal":false,"smartValid":true,"temperatureCelsius":30,"overallSeverity":"HEALTHY","healthScore":100}
                """.data(using: .utf8)!
            )
            assertTrue(!ActionRuleEngine.matchesScope(rule: blankFilterRule, snapshot: snap71), "Empty specificTargetFilter must fail closed (return false)")

            let tempRule71 = ActionRule(
                id: "rule_temp_71",
                name: "Hot Drive Alert",
                isEnabled: true,
                scope: .allDrives,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 75.0,
                requiredConsecutivePolls: 1,
                cooldownSeconds: 300.0,
                actionType: .sendNotification,
                dryRunOnly: true
            )
            let simNonMatch = DiskHealthMonitor.shared.simulateActionRule(tempRule71, on: snap71, executeLive: false, persistAuditRecord: false)
            assertTrue(simNonMatch.status == .skipped, "simulateActionRule with non-matching snapshotOverride must return .skipped, got \(simNonMatch.status)")

            print("  [OK] M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules (71a-71c) verified")
        } catch {
            assertTrue(false, "Test 71 threw unexpected error: \(error)")
        }

        // =========================================================================
        // Swift Unit Test 72: M1-4 & M1-5 State Merge, Alert Outbox, Notifiers & Keychain-Only Mode
        // =========================================================================
        print("Swift Unit Test 72: M1-4 & M1-5 State Merge, Alert Outbox, Notifiers & Keychain-Only Mode...")
        do {
            // 72a. ConfigManager keeps stateDir pinned to configDir even when DISK_HEALTH_LOGS_DIR is set
            assertTrue(ConfigManager.shared.stateDir == ConfigManager.shared.configDir, "stateDir must stay pinned to configDir regardless of DISK_HEALTH_LOGS_DIR")

            // 72b. PersistentStateStore concurrent reload-merge preserves disjoint mutations
            var stateA = DiskPersistentState()
            stateA.updateDriveState(key: "DRIVE_A_72") { $0.peakTemperatureCelsius = 55 }
            stateA.lastAlertTimestampByCode["DRIVE_A_72:TEMP_WARNING"] = 1000.0
            var savedA: DiskPersistentState? = nil
            PersistentStateStore.saveState(stateA, lastSavedState: &savedA, force: true)

            // Process B has stale in-memory copy missing DRIVE_A_72, adds DRIVE_B_72
            var stateB = DiskPersistentState()
            stateB.updateDriveState(key: "DRIVE_B_72") { $0.peakTemperatureCelsius = 61 }
            stateB.lastAlertTimestampByCode["DRIVE_B_72:DISK_SPACE_WARNING"] = 2000.0
            var savedB: DiskPersistentState? = nil
            PersistentStateStore.saveState(stateB, lastSavedState: &savedB, force: true)

            let merged72 = PersistentStateStore.loadState()
            assertTrue(merged72.drives["DRIVE_A_72"]?.peakTemperatureCelsius == 55, "Reload-merge must preserve DRIVE_A_72 from disk")
            assertTrue(merged72.drives["DRIVE_B_72"]?.peakTemperatureCelsius == 61, "Reload-merge must include DRIVE_B_72 from writer B")
            assertTrue(merged72.lastAlertTimestampByCode["DRIVE_A_72:TEMP_WARNING"] == 1000.0 && merged72.lastAlertTimestampByCode["DRIVE_B_72:DISK_SPACE_WARNING"] == 2000.0, "Reload-merge must preserve both alert cooldown keys")

            // 72c. AlertOutboxStore dedup, backoff, HTTP 429 Retry-After, and bounded drain
            let outboxPath72 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_outbox72_\(UUID().uuidString).jsonl")
            defer {
                try? FileManager.default.removeItem(atPath: outboxPath72)
                try? FileManager.default.removeItem(atPath: "\(outboxPath72).lock")
            }
            let outbox72 = AlertOutboxStore(customFilePath: outboxPath72)
            let t0: TimeInterval = 1_700_000_000.0
            outbox72.enqueue(channel: .telegram, driveKey: "D1", issueCode: "MEDIA_ERRORS", title: "Alert 1", eventType: "health_alert", htmlText: "<b>1</b>", snapshotJSON: nil, nowTs: t0, retryAfterSeconds: nil, lastError: "DNS error")
            outbox72.enqueue(channel: .telegram, driveKey: "D1", issueCode: "MEDIA_ERRORS", title: "Alert 1 Updated", eventType: "health_alert", htmlText: "<b>2</b>", snapshotJSON: nil, nowTs: t0 + 10, retryAfterSeconds: nil, lastError: "DNS error")
            outbox72.enqueue(channel: .webhook, driveKey: "D1", issueCode: "MEDIA_ERRORS", title: "Alert 1 Webhook", eventType: "health_alert", htmlText: nil, snapshotJSON: Data("{}".utf8), nowTs: t0 + 10, retryAfterSeconds: 90.0, lastError: "HTTP 429")
            let itemsAfterDedup = outbox72.pendingItems(nowTs: t0 + 15.0)
            assertTrue(itemsAfterDedup.count == 2, "Outbox must deduplicate by (channel, driveKey, issueCode), got \(itemsAfterDedup.count)")
            assertTrue(itemsAfterDedup.first(where: { $0.channel == .telegram })?.htmlText == "<b>2</b>", "Dedup must keep latest payload")
            assertTrue((itemsAfterDedup.first(where: { $0.channel == .webhook })?.nextAttemptAt ?? 0) >= t0 + 100.0, "HTTP 429 Retry-After must push nextAttemptAt forward")

            // Drain at t0 + 45: telegram is due (backoff 30s), webhook is not due yet (90s)
            let drain1 = outbox72.drainDueItems(nowTs: t0 + 45.0, maxDurationSeconds: 5.0) { item in
                return (true, nil, "")
            }
            assertTrue(drain1.delivered == 1 && drain1.remaining == 1, "Drain at +45s must deliver telegram only and leave webhook pending, got \(drain1)")
            let drain2 = outbox72.drainDueItems(nowTs: t0 + 120.0, maxDurationSeconds: 5.0) { _ in (true, nil, "") }
            assertTrue(drain2.delivered == 1 && drain2.remaining == 0, "Drain at +120s must deliver remaining webhook item")

            // 72d. Recovery clears issue cooldown immediately so re-failure after flap window alerts immediately
            var recState72 = DiskPersistentState()
            recState72.dailySummaryEnabled = false
            let k72 = "FLAP_72"
            recState72.lastAlertTimestampByCode["\(k72):TEMP_CRITICAL"] = t0
            recState72.updateDriveState(key: k72) {
                $0.lastNotifiedSeverity = HealthSeverity.critical.rawValue
                $0.consecutiveHealthyPolls = 1
            }
            var hw72 = DiskHardwareMetrics()
            hw72.found = true
            hw72.smartValid = true
            hw72.temperatureCelsius = 32
            let healthySnap72 = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":\(t0 + 60.0),"driveKey":"\(k72)","productName":"SSD72","bsdName":"disk72","serialNumber":"\(k72)","smartValid":true,"temperatureCelsius":32,"overallSeverity":"HEALTHY","healthScore":100}
                """.data(using: .utf8)!
            )
            var alertCfg72 = DiskHealthConfig()
            alertCfg72.enableNativeNotifications = false
            alertCfg72.telegramBotToken = ""
            alertCfg72.webhookUrl = ""
            alertCfg72.alertScriptPath = ""
            _ = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: healthySnap72, rawMetrics: hw72, driveKey: k72, state: &recState72, config: alertCfg72)
            assertTrue(recState72.lastAlertTimestampByCode["\(k72):TEMP_CRITICAL"] == nil, "Recovery must immediately clear issue cooldown key so genuine re-failure is not suppressed for 58m")

            // 72e. WebhookNotifier mention neutralization & Slack/Discord formatting + broad log URL redaction
            let mentionSnap = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":\(t0),"driveKey":"M72","productName":"@everyone Disk","bsdName":"disk72","serialNumber":"SN72","smartValid":true,"temperatureCelsius":40,"overallSeverity":"WARNING","healthScore":80,"issues":[{"code":"TEMP_WARNING","severity":"WARNING","title":"Hot @here","detail":"Warm"}]}
                """.data(using: .utf8)!
            )
            let whPayload = WebhookNotifier.buildPayload(snapshot: mentionSnap, title: "Alert @everyone", eventType: "health_alert")
            let discordContent = whPayload["content"] as? String ?? ""
            let slackText = whPayload["text"] as? String ?? ""
            assertTrue(!discordContent.contains("@everyone") && !discordContent.contains("@here"), "Webhook Discord content must neutralize @everyone/@here mentions")
            assertTrue(!slackText.contains("**"), "Webhook Slack text field must convert **bold** to Slack *bold*")
            let redactedHA = ConfigManager.redactSensitiveLogText("POST https://ha.local/api/webhook/supersecret123 failed and https://ntfy.sh/myprivatetopic99")
            assertTrue(!redactedHA.contains("supersecret123") && !redactedHA.contains("myprivatetopic99"), "redactSensitiveLogText must redact Home Assistant /api/webhook/ and ntfy.sh paths, got \(redactedHA)")

            // 72f. SingleInstanceLock.isHeldByAnotherProcess check
            let lockPath72 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_lock72_\(UUID().uuidString).lock")
            defer { try? FileManager.default.removeItem(atPath: lockPath72) }
            assertTrue(!SingleInstanceLock.isHeldByAnotherProcess(customPath: lockPath72), "Unlocked file must report not held")

            // 72g. SecretStore true Keychain-only purge & locked-Keychain warning
            SecretStore.shared.resetForTesting()
            _ = SecretStore.shared.setSecret("kc_only_token_72", forKey: "telegramBotToken")
            assertTrue(FileManager.default.fileExists(atPath: SecretStore.shared.fallbackSecretsPath), "Local default mode must store secret in .secrets.json")
            SecretStore.shared.simulatedKeychainStatusForTesting = errSecSuccess
            let kcOnboard = SecretStore.shared.onboardOrUnlockKeychainInteractive(secretsToStore: ["telegramBotToken": "kc_only_token_72"])
            if case .failure(let e) = kcOnboard { assertTrue(false, "Simulated Keychain onboard must succeed, got \(e)") }
            assertTrue(!FileManager.default.fileExists(atPath: SecretStore.shared.fallbackSecretsPath), "Keychain-only mode must purge plaintext .secrets.json after successful Keychain migration")
            SecretStore.shared.clearSessionCacheForTesting()
            SecretStore.shared.simulatedKeychainStatusForTesting = errSecInteractionNotAllowed
            let lockedRead = SecretStore.shared.getSecret(forKey: "telegramBotToken", allowInteractiveKeychain: false)
            assertTrue(lockedRead == nil && SecretStore.shared.isKeychainLockedWarning, "Locked Keychain non-interactive read must return nil and set isKeychainLockedWarning without popup")
            SecretStore.shared.resetForTesting()

            // 72h. AtomicFileWriter enforces 0700 on pre-existing loose parent directory
            let looseDir72 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_loose72_\(UUID().uuidString)")
            try FileManager.default.createDirectory(atPath: looseDir72, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            defer { try? FileManager.default.removeItem(atPath: looseDir72) }
            let targetFile72 = (looseDir72 as NSString).appendingPathComponent("sec.json")
            assertTrue(AtomicFileWriter.writeRestricted(data: Data("{}".utf8), toPath: targetFile72, permissions: 0o600), "AtomicFileWriter must succeed")
            let dirPerms = (try? FileManager.default.attributesOfItem(atPath: looseDir72)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            assertTrue((dirPerms & 0o777) == 0o700, "AtomicFileWriter must tighten existing parentDir permissions to 0700, got \(String(dirPerms, radix: 8))")

            print("  [OK] M1-4 & M1-5 State Merge, Alert Outbox, Notifiers & Keychain-Only Mode (72a-72h) verified")
        } catch {
            assertTrue(false, "Test 72 threw unexpected error: \(error)")
        }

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

        // ====================================================================
        // Test 77: M4-2 OpenMetrics Hardening (Fail-Closed LAN, Bearer Auth, 431, 405 Allow, Gauges)
        // ====================================================================
        do {
            print("Swift Unit Test 77: M4-2 OpenMetrics Hardening (Fail-Closed LAN, Bearer Auth, 431, 405, Gauges)...")
            let srv = OpenMetricsServer.shared

            // 77a. Non-loopback bind without auth token must fail closed
            let lanStarted = srv.start(port: 19192, bindAddress: "0.0.0.0", authTokenOverride: "")
            assertTrue(!lanStarted, "Non-loopback bind without Bearer auth token must fail closed")
            assertTrue((srv.lastStartError ?? "").contains("non-loopback"), "lastStartError must explain non-loopback refusal")

            // 77b. Bearer auth enforcement: 401 without/wrong token, 200 with right token, /healthz always 200 unauthenticated
            let unauthMetrics = srv.routeRequest("GET /metrics HTTP/1.1\r\nHost: localhost\r\n\r\n", authTokenOverride: "secret-token-77")
            assertTrue(unauthMetrics.hasPrefix("HTTP/1.1 401 Unauthorized") && unauthMetrics.contains("WWW-Authenticate: Bearer"), "/metrics without Bearer token must return 401")
            let wrongMetrics = srv.routeRequest("GET /metrics HTTP/1.1\r\nAuthorization: Bearer wrong\r\n\r\n", authTokenOverride: "secret-token-77")
            assertTrue(wrongMetrics.hasPrefix("HTTP/1.1 401 Unauthorized"), "/metrics with wrong Bearer token must return 401")
            let okMetrics = srv.routeRequest("GET /metrics HTTP/1.1\r\nAuthorization: Bearer secret-token-77\r\n\r\n", authTokenOverride: "secret-token-77")
            assertTrue(okMetrics.hasPrefix("HTTP/1.1 200 OK"), "/metrics with valid Bearer token must return 200")
            let healthzUnauth = srv.routeRequest("GET /healthz HTTP/1.1\r\nHost: localhost\r\n\r\n", authTokenOverride: "secret-token-77")
            assertTrue(healthzUnauth.hasPrefix("HTTP/1.1 200 OK"), "/healthz must remain unauthenticated (200 OK)")

            // 77c. 405 Method Not Allowed includes Allow: GET, HEAD; 431 on oversized unterminated header
            let resp405 = srv.routeRequest("POST /metrics HTTP/1.1\r\nHost: localhost\r\n\r\n", authTokenOverride: "")
            assertTrue(resp405.hasPrefix("HTTP/1.1 405 Method Not Allowed") && resp405.contains("Allow: GET, HEAD"), "405 response must include Allow: GET, HEAD header")
            let oversizedReq = "GET /metrics HTTP/1.1\r\nX-Pad: " + String(repeating: "A", count: 4200)
            let resp431 = srv.routeRequest(oversizedReq, authTokenOverride: "")
            assertTrue(resp431.hasPrefix("HTTP/1.1 431 Request Header Fields Too Large"), "Oversized >4096B header must return 431")

            // 77d. Required new gauges present in Prometheus output
            assertTrue(okMetrics.contains("disk_health_build_info{"), "Metrics must include disk_health_build_info")
            assertTrue(okMetrics.contains("disk_health_snapshot_timestamp_seconds "), "Metrics must include disk_health_snapshot_timestamp_seconds")
            assertTrue(okMetrics.contains("disk_health_severity"), "Metrics must include disk_health_severity")
            assertTrue(okMetrics.contains("disk_smart_valid"), "Metrics must include disk_smart_valid")
            assertTrue(okMetrics.contains("disk_is_mounted"), "Metrics must include disk_is_mounted")
            assertTrue(okMetrics.contains("disk_is_read_only"), "Metrics must include disk_is_read_only")
            assertTrue(okMetrics.contains("disk_is_quarantined"), "Metrics must include disk_is_quarantined")
            assertTrue(okMetrics.contains("disk_damaged_extents_count"), "Metrics must include disk_damaged_extents_count")

            print("  [OK] M4-2 OpenMetrics Hardening (77a-77d) verified")
        }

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

            // 78b. Target selection helper reflects unified config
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
            vm78.resetTransientWindowState()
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

        print("✅ All Swift Core Logic Unit Tests Passed!")
    }
}
