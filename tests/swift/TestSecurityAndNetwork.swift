import Foundation
import Darwin
import AppKit

func runSecurityAndNetworkTests() {
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    _ = (cfgMgr, monitor)

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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
            server.start(port: 19108, authTokenOverride: "initial-token")
            assertTrue(server.running, "Server must be running after start()")
            assertTrue(server.port == 19108, "Server port must match 19108")
            let protectedRequest = "GET /metrics HTTP/1.1\r\n\r\n"
            assertTrue(server.routeRequest(protectedRequest).contains("401 Unauthorized"),
                       "Requests must enforce the token validated at bind time")
            server.start(port: 19108, authTokenOverride: "rotated-token")
            assertTrue(server.routeRequest("GET /metrics HTTP/1.1\r\nAuthorization: Bearer initial-token\r\n\r\n").contains("401 Unauthorized"),
                       "Restarting on the same endpoint must revoke the previous token")
            assertTrue(server.routeRequest("GET /metrics HTTP/1.1\r\nAuthorization: Bearer rotated-token\r\n\r\n").contains("200 OK"),
                       "Restarting on the same endpoint must accept the new token")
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


    }

    do {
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

            // 77e. /status.json redaction preserves v3.8 fields while stripping raw serials and driveKey
            let trendMetric = MetricTrendResult(
                metric: .temperature,
                status: .degrading,
                confidence: .limited,
                baselineSampleCount: 30,
                baselineDayCount: 5,
                workloadBand: nil,
                median: 35.0,
                mad: 2.0,
                threshold: 43.0,
                recentValues: [44.0, 45.0, 46.0],
                detail: "3 consecutive hours above threshold"
            )
            let stableMetric = MetricTrendResult(
                metric: .readLatency,
                status: .stable,
                confidence: .limited,
                baselineSampleCount: 30,
                baselineDayCount: 5,
                workloadBand: "100-999 ops/s",
                median: 1.0,
                mad: 0.2,
                threshold: 6.0,
                recentValues: [1.1, 1.0, 1.2],
                detail: "Within baseline"
            )
            let trendFixture = TrendAssessment(
                temperature: trendMetric,
                readLatency: stableMetric,
                writeLatency: stableMetric,
                readThroughput: stableMetric,
                writeThroughput: stableMetric
            )
            let wearFixture = WearForecast(
                status: .estimated,
                daysRemaining: 1200.0,
                evidenceDays: 14,
                percentagePointDelta: 3.0,
                dailyWearSlopePercent: 0.08,
                confidence: .limited
            )
            let rawSerial77 = "SN_SECRET_77E_999"
            let rawUsbSerial77 = "USB_SECRET_77E_888"
            let incFixture = DriveIncident(
                id: "\(rawSerial77):media",
                driveKey: rawSerial77,
                category: .media,
                severity: .critical,
                codes: ["MEDIA_ERRORS"],
                title: "Media issue \(rawSerial77)",
                summary: "Possible media degradation on \(rawUsbSerial77)",
                suggestions: ["Back up data from \(rawSerial77)"]
            )
            let advFixture = DriveAdvice(
                id: "\(rawSerial77):verifyBackup:MEDIA_ERRORS",
                priority: .urgent,
                action: .verifyBackup,
                title: "Verify backup for \(rawSerial77)",
                reason: "Detected on \(rawUsbSerial77)",
                evidence: "MEDIA_ERRORS on \(rawSerial77)",
                uncertainty: "Per-drive backup coverage unknown",
                sourceCodes: ["MEDIA_ERRORS"],
                confidence: .high,
                coverage: .unknown,
                backupEvidence: BackupEvidence(
                    hostState: .unknown,
                    coverage: .unknown,
                    latestBackupTimestamp: nil,
                    ageHours: nil,
                    isExternalTarget: false,
                    summary: "Status unavailable for \(rawSerial77)"
                ),
                showsMissingSMART: false
            )
            let rawDisk77 = DiskHealthSnapshot(
                timestamp: 1_750_000_000.0,
                formattedTime: "2025-06-15 00:00:00 UTC",
                formattedShortTime: "00:00",
                overallSeverity: .critical,
                healthScore: 40,
                issues: [HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "Media Errors", detail: "3 errors on \(rawSerial77)")],
                hardwareFound: true,
                vendorName: "TestVendor",
                productName: "TestNVMe",
                productRevision: "1.0",
                bsdName: "disk77",
                serialNumber: rawSerial77,
                usbSerialNumber: rawUsbSerial77,
                interconnectType: "NVMe",
                protocolType: "NVMe",
                isInternal: true,
                isRemovable: false,
                linkSpeedBps: 0,
                linkSpeedFormatted: "N/A",
                isMounted: true,
                mountPoint: "/",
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
                temperatureCelsius: 45,
                peakTemperatureCelsius: 55,
                availableSpare: 100,
                availableSpareThreshold: 10,
                percentageUsed: 5,
                lifeRemainingPercent: 95,
                totalTerabytesRead: 10.0,
                totalTerabytesWritten: 20.0,
                powerCycles: 10,
                powerOnHours: 100,
                unsafeShutdowns: 0,
                mediaErrors: 3,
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
                avgWriteLatencyMs: 0.6,
                readThroughputMBps: 100.0,
                writeThroughputMBps: 100.0,
                lastVerifyResult: "OK",
                lastVerifyOk: true,
                customDriveKey: rawSerial77,
                smartSourceType: 1,
                smartFreshness: .live,
                smartAgeSeconds: 1.0,
                trendAssessment: trendFixture,
                wearForecast: wearFixture,
                incidents: [incFixture],
                advice: [advFixture]
            )
            let multiFixture = MultiDiskHealthSnapshot(
                timestamp: 1_750_000_000.0,
                formattedTime: "2025-06-15 00:00:00 UTC",
                formattedShortTime: "00:00",
                overallSeverity: .critical,
                worstHealthScore: 40,
                averageHealthScore: 40,
                totalIssuesCount: 1,
                disks: [rawDisk77],
                fleetIssues: [HealthIssue(code: "TM_BACKUP_STALE", severity: .critical, title: "Backup stale", detail: "At-risk drive \(rawSerial77)")]
            )
            do {
                let encoded = try JSONEncoder().encode(rawDisk77)
                var fields = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
                fields["serialNumber"] = ""
                fields["usbSerialNumber"] = ""
                fields["mediaUUID"] = "PRIVATE-UUID"
                fields["customDriveKey"] = "uuid:PRIVATE-UUID"
                let serialless = try JSONDecoder().decode(DiskHealthSnapshot.self, from: JSONSerialization.data(withJSONObject: fields))
                let fleet = MultiDiskHealthSnapshot(timestamp: 1, formattedTime: "", formattedShortTime: "",
                    overallSeverity: .critical, worstHealthScore: 40, averageHealthScore: 40, totalIssuesCount: 1, disks: [serialless])
                let sanitized = try JSONEncoder().encode(OpenMetricsServer.redactMultiSnapshotForStatusJSON(fleet))
                assertTrue(!String(decoding: sanitized, as: UTF8.self).contains("PRIVATE-UUID"), "Serialless status must hide UUIDs")
            } catch {
                assertTrue(false, "Serialless status fixture failed \(error)")
            }
            let redactedMulti = OpenMetricsServer.redactMultiSnapshotForStatusJSON(multiFixture)
            guard let redactedDisk = redactedMulti.disks.first,
                  let encodedRedacted = try? JSONEncoder().encode(redactedMulti),
                  let redactedJson = String(data: encodedRedacted, encoding: .utf8) else {
                assertTrue(false, "Redacted /status.json snapshot must encode cleanly")
                return
            }
            assertTrue(redactedDisk.trendAssessment == trendFixture, "Redacted /status.json must preserve trendAssessment")
            assertTrue(redactedDisk.wearForecast == wearFixture, "Redacted /status.json must preserve wearForecast")
            assertTrue(redactedDisk.incidents?.count == 1 && redactedDisk.incidents?[0].id == "disk77:media" && redactedDisk.incidents?[0].driveKey == "disk77", "Redacted /status.json must preserve incidents with redacted id and driveKey")
            assertTrue(redactedDisk.advice?.count == 1 && redactedDisk.advice?[0].id == "disk77:verifyBackup:MEDIA_ERRORS", "Redacted /status.json must preserve advice with redacted id")
            assertTrue(!redactedJson.contains(rawSerial77) && !redactedJson.contains(rawUsbSerial77), "Redacted /status.json JSON must never contain raw serial numbers")

            print("  [OK] M4-2 OpenMetrics Hardening (77a-77e) verified")
        }


    }

}
