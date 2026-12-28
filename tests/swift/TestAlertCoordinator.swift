import Foundation
import Darwin
import AppKit

func runAlertCoordinatorTests() {
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    let normalSnap = makeSharedNormalSnap()
    _ = (cfgMgr, monitor, normalSnap)

    do {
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


    }

    do {
        print("=== Swift Unit Test 22: Daily Digest Toggle & State Synchronization (IMPROVE-V3-07) ===")
        let origDigest = monitor.dailySummaryEnabled
        monitor.dailySummaryEnabled = false
        assertTrue(!monitor.dailySummaryEnabled, "dailySummaryEnabled must toggle to false")
        monitor.dailySummaryEnabled = true
        assertTrue(monitor.dailySummaryEnabled, "dailySummaryEnabled must toggle to true")
        monitor.dailySummaryEnabled = origDigest
        assertTrue(monitor.dailySummaryEnabled == origDigest, "dailySummaryEnabled must restore original state")
        print("  [OK] Daily Digest state synchronization verified")


    }

    do {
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


    }

    do {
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


    }

    do {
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


    }

    do {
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

            // Another process can replace the payload while the sender runs outside the file lock.
            let writer = AlertOutboxStore(customFilePath: outboxPath72)
            func enqueueUpdate(_ text: String, at time: TimeInterval) {
                writer.enqueue(channel: .telegram, driveKey: "D1", issueCode: "MEDIA_ERRORS",
                               title: text, eventType: "health_alert", htmlText: text, snapshotJSON: nil, nowTs: time)
            }
            enqueueUpdate("Initial", at: t0 + 130)
            outbox72.drainDueItems(nowTs: t0 + 160) { _ in
                enqueueUpdate("Second", at: t0 + 161)
                return (true, nil, "")
            }
            assertTrue(writer.pendingItems(nowTs: t0 + 162).first?.htmlText == "Second",
                       "Successful delivery must not delete a newer alert with the same key")
            outbox72.drainDueItems(nowTs: t0 + 191) { _ in
                enqueueUpdate("Third", at: t0 + 192)
                return (false, 600, "Old failure")
            }
            let replacement = writer.pendingItems(nowTs: t0 + 193).first
            assertTrue(replacement?.htmlText == "Third" && replacement?.attemptCount == 0 &&
                       replacement?.nextAttemptAt == t0 + 222,
                       "Failed delivery must not overwrite a newer alert's retry schedule")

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
            assertTrue(AtomicFileWriter.writeRestricted(data: Data("{}".utf8), toPath: targetFile72, permissions: 0o600, enforceParentDirPermissions: true), "AtomicFileWriter must succeed")
            let dirPerms = (try? FileManager.default.attributesOfItem(atPath: looseDir72)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            assertTrue((dirPerms & 0o777) == 0o700, "AtomicFileWriter must tighten existing parentDir permissions to 0700, got \(String(dirPerms, radix: 8))")

            print("  [OK] M1-4 & M1-5 State Merge, Alert Outbox, Notifiers & Keychain-Only Mode (72a-72h) verified")
        } catch {
            assertTrue(false, "Test 72 threw unexpected error: \(error)")
        }


    }

    testWakeDrain()
    testLateProbeAfterRemount()
    testSemaphoreWaitTimeoutIsolation()
    testMixedIncident()
}

private func testWakeDrain() {
    print("=== Swift Unit Test: testWakeDrain (Lease Contention, Sleep Skip & Recovery) ===")
    let outboxPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_wake_drain_\(UUID().uuidString).jsonl")
    defer {
        try? FileManager.default.removeItem(atPath: outboxPath)
        try? FileManager.default.removeItem(atPath: "\(outboxPath).lock")
        try? FileManager.default.removeItem(atPath: "\(outboxPath).drain.lock")
    }

    let outbox = AlertOutboxStore(customFilePath: outboxPath)
    let contender = AlertOutboxStore(customFilePath: outboxPath)
    let t0: TimeInterval = 1_700_010_000.0

    final class WakeDrainTestState: @unchecked Sendable {
        let lock = NSLock()
        var sleeping = true
        var sends = 0
        var sendsDuringSleep = 0
        var deliveredTitles: [String] = []
        var blockFirstSend = true
    }

    let testState = WakeDrainTestState()
    let senderEntered = DispatchSemaphore(value: 0)
    let releaseSender = DispatchSemaphore(value: 0)

    let coordinator = AlertCoordinator(
        outbox: outbox,
        isSystemSleepingProvider: {
            testState.lock.lock(); defer { testState.lock.unlock() }
            return testState.sleeping
        },
        canAttemptItemProvider: { item, _ in
            return item.channel == .telegram
        },
        deliveryHandler: { item, _ in
            testState.lock.lock()
            testState.sends += 1
            if testState.sleeping { testState.sendsDuringSleep += 1 }
            let shouldBlock = testState.blockFirstSend
            testState.blockFirstSend = false
            testState.lock.unlock()

            if shouldBlock {
                senderEntered.signal()
                _ = releaseSender.wait(timeout: .now() + 5.0)
            }
            testState.lock.lock()
            testState.deliveredTitles.append(item.title)
            testState.lock.unlock()
            return (true, nil, "")
        }
    )

    outbox.enqueue(
        channel: .telegram,
        driveKey: "D_WAKE",
        issueCode: "TEMP_CRITICAL",
        title: "First",
        eventType: "health_alert",
        htmlText: "<b>First</b>",
        snapshotJSON: nil,
        nowTs: t0,
        retryAfterSeconds: nil,
        lastError: "Offline"
    )
    outbox.enqueue(
        channel: .webhook,
        driveKey: "D_WAKE",
        issueCode: "DISABLED_CH",
        title: "DisabledWebhook",
        eventType: "health_alert",
        htmlText: nil,
        snapshotJSON: Data("{}".utf8),
        nowTs: t0,
        retryAfterSeconds: nil,
        lastError: "Unconfigured"
    )

    // Sleep must suppress draining without advancing attempts
    coordinator.scheduleOutboxDrain(now: t0 + 35.0)
    coordinator.waitForPendingNotifications(timeout: 2.0)
    testState.lock.lock()
    let sleepSends = testState.sendsDuringSleep
    testState.lock.unlock()
    assertTrue(sleepSends == 0, "Drains scheduled during sleep must not send (got \(sleepSends))")
    assertTrue(outbox.pendingItems(nowTs: t0 + 35.0).first(where: { $0.channel == .telegram })?.attemptCount == 0, "Sleep-skipped item must keep attemptCount == 0")

    // Wake and start first drain; block inside fake sender
    testState.lock.lock()
    testState.sleeping = false
    testState.lock.unlock()
    coordinator.scheduleOutboxDrain(now: t0 + 35.0)
    assertTrue(senderEntered.wait(timeout: .now() + 3.0) == .success, "First awake drain must enter fake sender")

    // Second lease contention must fail nonblocking while first drain holds lease
    let secondLease = contender.acquireDrainLease()
    assertTrue(secondLease == nil, "Second drain lease must fail nonblocking while drain is active")
    let drainLockPerms = (try? FileManager.default.attributesOfItem(atPath: outbox.drainLockPath)[.posixPermissions] as? NSNumber)?.intValue ?? 0
    assertTrue((drainLockPerms & 0o777) == 0o600, "Drain lock file must have 0600 permissions, got \(String(drainLockPerms, radix: 8))")

    // Schedule a second refresh while first drain is blocked and replace same key (proves data lock is free)
    coordinator.scheduleOutboxDrain(now: t0 + 35.0)
    outbox.enqueue(
        channel: .telegram,
        driveKey: "D_WAKE",
        issueCode: "TEMP_CRITICAL",
        title: "Second",
        eventType: "health_alert",
        htmlText: "<b>Second</b>",
        snapshotJSON: nil,
        nowTs: t0 + 36.0,
        retryAfterSeconds: nil,
        lastError: "Newer"
    )

    // Unblock first sender and wait for drain completion
    releaseSender.signal()
    coordinator.waitForPendingNotifications(timeout: 3.0)

    testState.lock.lock()
    let sendsAfterFirst = testState.sends
    testState.lock.unlock()
    let itemsAfterFirst = outbox.pendingItems(nowTs: t0 + 37.0)
    let newerItem = itemsAfterFirst.first(where: { $0.channel == .telegram })
    let newerItemSurvived = (newerItem?.title == "Second" && newerItem?.attemptCount == 0)
    let disabledItem = itemsAfterFirst.first(where: { $0.channel == .webhook })
    assertTrue(sendsAfterFirst == 1, "Expected sends == 1 with contended lease and duplicate refresh, got \(sendsAfterFirst)")
    assertTrue(newerItemSurvived, "Same-key replacement enqueued during network send must survive intact")
    assertTrue(disabledItem?.title == "DisabledWebhook" && disabledItem?.attemptCount == 0, "Disabled channel item must stay pending without incrementing attemptCount")

    // Lease must be released after drain returns
    let postLease = contender.acquireDrainLease()
    assertTrue(postLease != nil, "Drain lease must be released when drain returns")
    postLease?.release()

    // Advance past due date for Second (t0 + 36 + 30 = t0 + 66) and verify recovery
    coordinator.scheduleOutboxDrain(now: t0 + 70.0)
    coordinator.waitForPendingNotifications(timeout: 3.0)
    testState.lock.lock()
    let finalSends = testState.sends
    let finalTitles = testState.deliveredTitles
    testState.lock.unlock()
    let remainingAfterRecovery = outbox.pendingItems(nowTs: t0 + 70.0)
    assertTrue(finalSends == 2 && finalTitles == ["First", "Second"], "Recovery drain must deliver Second once due (sends=\(finalSends), titles=\(finalTitles))")
    assertTrue(remainingAfterRecovery.count == 1 && remainingAfterRecovery.first?.channel == .webhook, "Only disabled webhook item should remain pending after recovery")
    print("  [OK] testWakeDrain verified")
}

private func testLateProbeAfterRemount() {
    print("=== Swift Unit Test: testLateProbeAfterRemount (Generation Invalidation & Quarantine) ===")
    let mount = "/Volumes/RemountTest_\(UUID().uuidString)"
    let prober = ParallelDriveProber.shared
    prober.clearQuarantinedMount(mount)
    defer { prober.clearQuarantinedMount(mount) }

    final class RemountMockProvider: DiskTelemetryProvider, @unchecked Sendable {
        let mount: String
        private let lock = NSLock()
        private var callCount = 0
        let oldProbeEntered = DispatchSemaphore(value: 0)
        let oldProbeRelease = DispatchSemaphore(value: 0)
        let oldProbeFinished = DispatchSemaphore(value: 0)
        var thirdProbeDelaySec: TimeInterval = 0

        init(mount: String) { self.mount = mount }
        func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
        func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
        func findMountPoint(forBsdName bsdName: String) -> String? { mount }
        func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
            lock.lock()
            callCount += 1
            let n = callCount
            let delay = thirdProbeDelaySec
            lock.unlock()
            if n == 1 {
                oldProbeEntered.signal()
                _ = oldProbeRelease.wait(timeout: .now() + 5.0)
                oldProbeFinished.signal()
                return FilesystemMountMetrics(isMounted: true, mountPoint: mount, filesystemType: "apfs", totalBytes: 1_000_000_000, freeBytes: 500_000_000, usedBytes: 500_000_000, usedPercent: 50.0)
            }
            if n >= 3 && delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            return FilesystemMountMetrics(isMounted: true, mountPoint: mount, filesystemType: "apfs", totalBytes: 2_000_000_000, freeBytes: 1_000_000_000, usedBytes: 1_000_000_000, usedPercent: 50.0)
        }
        func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
        func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult {
            CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
        }
        func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
        func isDarkWakeActive() -> Bool { false }
        func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
    }

    let provider = RemountMockProvider(mount: mount)
    let target = DriveProbeTarget(driveKey: "rm_drv", mountPath: mount, isInternal: false, runCanary: false)

    // 1. Trigger timeout and quarantine on pre-remount generation
    let res1 = prober.probeAll(targets: [target], timeoutSeconds: 0.15, telemetry: provider)
    assertTrue(provider.oldProbeEntered.wait(timeout: .now() + 1.0) == .success, "Old probe must have entered provider")
    assertTrue(res1["rm_drv"]?.timedOut == true, "Hung pre-remount probe must time out")
    assertTrue(prober.isMountQuarantined(mount), "Timed-out external mount must be quarantined")

    // 2. Actual remount invalidates stale probe generation and clears quarantine
    prober.clearQuarantinedMount(mount)
    assertTrue(!prober.isMountQuarantined(mount), "Remount must clear quarantine immediately")

    // 3. Fresh probe runs and succeeds while delayed old probe is still blocked
    let res2 = prober.probeAll(targets: [target], timeoutSeconds: 1.0, telemetry: provider)
    assertTrue(res2["rm_drv"]?.timedOut == false, "Fresh post-remount probe must not time out")
    assertTrue(res2["rm_drv"]?.isQuarantined == false, "Fresh post-remount probe must not be quarantined")
    assertTrue(res2["rm_drv"]?.fsMetrics.totalBytes == 2_000_000_000, "Fresh post-remount probe must return post-remount filesystem metrics")
    assertTrue(!prober.isMountQuarantined(mount), "isMountQuarantined(mount) must be false after fresh success")

    // 4. Release delayed old result; must stay unquarantined and must not overwrite cached post-remount FS metrics
    provider.oldProbeRelease.signal()
    assertTrue(provider.oldProbeFinished.wait(timeout: .now() + 2.0) == .success, "Delayed old probe must finish cleanly")
    Thread.sleep(forTimeInterval: 0.05)
    assertTrue(!prober.isMountQuarantined(mount), "Delayed old completion must leave mount unquarantined")

    provider.thirdProbeDelaySec = 0.25
    let g = DispatchGroup()
    let capLock = NSLock()
    var overlapRes: DriveProbeResult?
    g.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        _ = prober.probeAll(targets: [target], timeoutSeconds: 1.0, telemetry: provider)
        g.leave()
    }
    Thread.sleep(forTimeInterval: 0.05)
    g.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        let r = prober.probeAll(targets: [target], timeoutSeconds: 1.0, telemetry: provider)
        capLock.lock(); overlapRes = r["rm_drv"]; capLock.unlock()
        g.leave()
    }
    g.wait()
    assertTrue(overlapRes?.fsMetrics.totalBytes == 2_000_000_000, "Delayed old probe must not overwrite cached post-remount FS metrics (got \(overlapRes?.fsMetrics.totalBytes ?? 0))")

    // 5. Remount fires BEFORE the old probe's deadline expires: fresh probe must not stick as alreadyInFlight,
    //    stale timeout must not re-quarantine, and late completion must not overwrite post-remount cache.
    let earlyMount = "/Volumes/EarlyRemountTest_\(UUID().uuidString)"
    prober.clearQuarantinedMount(earlyMount)
    defer { prober.clearQuarantinedMount(earlyMount) }

    final class EarlyRemountMockProvider: DiskTelemetryProvider, @unchecked Sendable {
        let mount: String
        private let lock = NSLock()
        private var callCount = 0
        let oldEntered = DispatchSemaphore(value: 0)
        let oldRelease = DispatchSemaphore(value: 0)
        let oldFinished = DispatchSemaphore(value: 0)
        var delayLaterCalls: TimeInterval = 0

        init(mount: String) { self.mount = mount }
        func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
        func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
        func findMountPoint(forBsdName bsdName: String) -> String? { mount }
        func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
            lock.lock()
            callCount += 1
            let n = callCount
            let delay = delayLaterCalls
            lock.unlock()
            if n == 1 {
                oldEntered.signal()
                _ = oldRelease.wait(timeout: .now() + 5.0)
                oldFinished.signal()
                return FilesystemMountMetrics(isMounted: true, mountPoint: mount, filesystemType: "apfs", totalBytes: 3_000_000_000, freeBytes: 1_500_000_000, usedBytes: 1_500_000_000, usedPercent: 50.0)
            }
            if n >= 3 && delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            return FilesystemMountMetrics(isMounted: true, mountPoint: mount, filesystemType: "apfs", totalBytes: 4_000_000_000, freeBytes: 2_000_000_000, usedBytes: 2_000_000_000, usedPercent: 50.0)
        }
        func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
        func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult {
            CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
        }
        func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
        func isDarkWakeActive() -> Bool { false }
        func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
    }

    final class EarlyProbeCapture: @unchecked Sendable {
        private let lock = NSLock()
        var firstResult: DriveProbeResult?
        var overlapResult: DriveProbeResult?
        func setFirst(_ r: DriveProbeResult?) { lock.lock(); firstResult = r; lock.unlock() }
        func getFirst() -> DriveProbeResult? { lock.lock(); defer { lock.unlock() }; return firstResult }
        func setOverlap(_ r: DriveProbeResult?) { lock.lock(); overlapResult = r; lock.unlock() }
        func getOverlap() -> DriveProbeResult? { lock.lock(); defer { lock.unlock() }; return overlapResult }
    }

    let earlyProvider = EarlyRemountMockProvider(mount: earlyMount)
    let earlyTarget = DriveProbeTarget(driveKey: "rm_early", mountPath: earlyMount, isInternal: false, runCanary: false)
    let earlyCapture = EarlyProbeCapture()
    let oldGroup = DispatchGroup()
    oldGroup.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        let r = prober.probeAll(targets: [earlyTarget], timeoutSeconds: 0.6, telemetry: earlyProvider)
        earlyCapture.setFirst(r["rm_early"])
        oldGroup.leave()
    }
    assertTrue(earlyProvider.oldEntered.wait(timeout: .now() + 1.0) == .success, "Pre-remount active probe must enter provider before deadline")

    // Remount occurs while old probe is still active and before its 0.6s deadline expires
    prober.clearQuarantinedMount(earlyMount)

    let earlyFresh = prober.probeAll(targets: [earlyTarget], timeoutSeconds: 1.0, telemetry: earlyProvider)
    assertTrue(earlyFresh["rm_early"]?.timedOut == false, "Post-remount probe after early remount must not time out")
    assertTrue(earlyFresh["rm_early"]?.isQuarantined == false, "Post-remount probe after early remount must not be quarantined")
    assertTrue(earlyFresh["rm_early"]?.fsMetrics.totalBytes == 4_000_000_000, "Post-remount probe must execute fresh instead of sticking as alreadyInFlight (got \(earlyFresh["rm_early"]?.fsMetrics.totalBytes ?? 0))")
    assertTrue(!prober.isMountQuarantined(earlyMount), "isMountQuarantined(earlyMount) must be false after fresh success")

    // Wait for old probe's deadline to expire; stale timeout must not re-quarantine or stick the slot
    oldGroup.wait()
    assertTrue(earlyCapture.getFirst()?.timedOut == true, "Pre-remount probe should time out on its own deadline")
    assertTrue(!prober.isMountQuarantined(earlyMount), "Stale pre-remount timeout after early remount must not re-quarantine mount")

    earlyProvider.oldRelease.signal()
    assertTrue(earlyProvider.oldFinished.wait(timeout: .now() + 2.0) == .success, "Delayed early pre-remount probe must finish cleanly")
    Thread.sleep(forTimeInterval: 0.05)
    assertTrue(!prober.isMountQuarantined(earlyMount), "Delayed early pre-remount completion must keep mount unquarantined")

    earlyProvider.delayLaterCalls = 0.25
    let gEarly = DispatchGroup()
    gEarly.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        _ = prober.probeAll(targets: [earlyTarget], timeoutSeconds: 1.0, telemetry: earlyProvider)
        gEarly.leave()
    }
    Thread.sleep(forTimeInterval: 0.05)
    gEarly.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        let r = prober.probeAll(targets: [earlyTarget], timeoutSeconds: 1.0, telemetry: earlyProvider)
        earlyCapture.setOverlap(r["rm_early"])
        gEarly.leave()
    }
    gEarly.wait()
    assertTrue(earlyCapture.getOverlap()?.fsMetrics.totalBytes == 4_000_000_000, "Late early-remount probe must not overwrite cached post-remount FS metrics (got \(earlyCapture.getOverlap()?.fsMetrics.totalBytes ?? 0))")
    print("  [OK] testLateProbeAfterRemount verified")
}

private func testSemaphoreWaitTimeoutIsolation() {
    print("=== Swift Unit Test: testSemaphoreWaitTimeoutIsolation (5th Drive Timeout & Leak Count) ===")
    let prober = ParallelDriveProber.shared
    let runId = UUID().uuidString
    let hungMounts = (1...4).map { "/Volumes/SemHung_\(runId)_\($0)" }
    let queuedMount = "/Volumes/SemQueue_\(runId)"
    defer {
        for m in hungMounts { prober.clearQuarantinedMount(m) }
        prober.clearQuarantinedMount(queuedMount)
    }

    final class HungPoolProvider: DiskTelemetryProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var entered = 0
        private var finished = 0
        let allEntered = DispatchSemaphore(value: 0)
        let releaseAll = DispatchSemaphore(value: 0)
        let allFinished = DispatchSemaphore(value: 0)
        func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
        func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
        func findMountPoint(forBsdName bsdName: String) -> String? { nil }
        func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
            lock.lock()
            entered += 1
            if entered == 4 { allEntered.signal() }
            lock.unlock()
            _ = releaseAll.wait(timeout: .now() + 5.0)
            lock.lock()
            finished += 1
            if finished == 4 { allFinished.signal() }
            lock.unlock()
            return FilesystemMountMetrics(isMounted: true, mountPoint: mountPath, filesystemType: "apfs", totalBytes: 1_000_000_000, freeBytes: 500_000_000, usedBytes: 500_000_000, usedPercent: 50.0)
        }
        func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
        func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult { CanaryProbeResult(ok: true, latencyMs: 1.0, error: "") }
        func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
        func isDarkWakeActive() -> Bool { false }
        func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
    }

    final class FastQueuedProvider: DiskTelemetryProvider, @unchecked Sendable {
        func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
        func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
        func findMountPoint(forBsdName bsdName: String) -> String? { nil }
        func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
            FilesystemMountMetrics(isMounted: true, mountPoint: mountPath, filesystemType: "apfs", totalBytes: 5_000_000_000, freeBytes: 2_500_000_000, usedBytes: 2_500_000_000, usedPercent: 50.0)
        }
        func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
        func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult { CanaryProbeResult(ok: true, latencyMs: 1.0, error: "") }
        func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
        func isDarkWakeActive() -> Bool { false }
        func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
    }

    let baselineLeaks = prober.leakedWorkerCountForTesting()
    let hungProvider = HungPoolProvider()
    let hungTargets = hungMounts.enumerated().map { idx, m in
        DriveProbeTarget(driveKey: "sem_hung_\(idx + 1)", mountPath: m, isInternal: false, runCanary: false)
    }
    let queuedTarget = DriveProbeTarget(driveKey: "sem_5", mountPath: queuedMount, isInternal: false, runCanary: true)

    let hungBatchDone = DispatchGroup()
    hungBatchDone.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        _ = prober.probeAll(targets: hungTargets, timeoutSeconds: 0.6, telemetry: hungProvider)
        hungBatchDone.leave()
    }

    assertTrue(hungProvider.allEntered.wait(timeout: .now() + 2.0) == .success, "All 4 hung external workers must occupy semaphore slots")

    // 5th drive times out waiting on healthyExternalSemaphore while all 4 slots are held
    let queuedRes = prober.probeAll(targets: [queuedTarget], timeoutSeconds: 0.15, telemetry: FastQueuedProvider())
    assertTrue(queuedRes["sem_5"] != nil, "5th drive timing out on semaphore wait must be present in probeAll results (never omitted)")
    assertTrue(queuedRes["sem_5"]?.canaryStatus == .skippedBusy, "Pool timeout cannot report a passed canary")
    assertTrue(queuedRes["sem_5"]?.timedOut == true, "5th drive timing out on semaphore wait must report timedOut == true")
    assertTrue(queuedRes["sem_5"]?.isQuarantined == false, "5th drive waiting on busy pool must not be falsely quarantined")
    assertTrue(!prober.isMountQuarantined(queuedMount), "5th drive mount must remain unquarantined")

    hungBatchDone.wait()
    let leaksWhileHung = prober.leakedWorkerCountForTesting() - baselineLeaks
    assertTrue(leaksWhileHung == 4, "leakedWorkerCount must track only the 4 actually-hung workers, got \(leaksWhileHung)")

    for _ in 0..<4 { hungProvider.releaseAll.signal() }
    assertTrue(hungProvider.allFinished.wait(timeout: .now() + 2.0) == .success, "All 4 hung workers must exit after release")
    let drainDeadline = Date().addingTimeInterval(1.0)
    while prober.leakedWorkerCountForTesting() > baselineLeaks && Date() < drainDeadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    let leaksAfterDrain = prober.leakedWorkerCountForTesting() - baselineLeaks
    assertTrue(leaksAfterDrain == 0, "leakedWorkerCount must return to baseline after hung workers finish, got \(leaksAfterDrain)")
    print("  [OK] testSemaphoreWaitTimeoutIsolation verified")
}

private func testMixedIncident() {
    print("=== Swift Unit Test: testMixedIncident (Grouping, Lifecycle, Retention, Merge & Alert Suppression) ===")
    let t0: TimeInterval = 1_750_000_000.0
    let driveA = "INC_DRV_A"
    let driveB = "INC_DRV_B"

    let mixedIssues: [HealthIssue] = [
        HealthIssue(code: "BUS_PHY_ERRORS", severity: .warning, title: "Bus PHY Errors", detail: "2 resets on /Volumes/SecretMount SN_SECRET_999"),
        HealthIssue(code: "USB_LINK_DEGRADED", severity: .warning, title: "USB Link Degraded", detail: "Negotiated 480 Mbps on /Volumes/SecretMount"),
        HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "NVMe Media Errors", detail: "3 errors on /Volumes/SecretMount/private/file.txt SECRET_TOKEN_XYZ")
    ]

    // 1. Exact required grouping API: BUS_PHY_ERRORS + USB_LINK_DEGRADED -> 1 connection; MEDIA_ERRORS -> 1 media
    let groups = DriveIncident.group(driveKey: driveA, issues: mixedIssues)
    assertTrue(groups.count == 2, "Mixed bus/link + media issues must produce exactly 2 incidents, got \(groups.count)")
    guard let media = groups.first(where: { $0.category == .media }),
          let conn = groups.first(where: { $0.category == .connection }) else {
        assertTrue(false, "Expected both .media and .connection incidents")
        return
    }
    assertTrue(media.severity == .critical, "Media incident severity must be .critical")
    assertTrue(media.codes == ["MEDIA_ERRORS"], "Media incident codes must be [MEDIA_ERRORS]")
    assertTrue(conn.severity == .warning, "Connection incident severity must be .warning")
    assertTrue(conn.codes == ["BUS_PHY_ERRORS", "USB_LINK_DEGRADED"], "Connection incident must group sorted codes, got \(conn.codes)")
    assertTrue(groups.first?.category == .media, "Highest-severity incident must sort first")
    assertTrue(conn.summary.lowercased().contains("possible"), "Incident summary must use advisory possible-cause wording")
    assertTrue(!conn.summary.contains("/Volumes/SecretMount") && !conn.summary.contains("SN_SECRET_999"), "Incident summary must omit paths and serials")
    assertTrue(!media.summary.contains("file.txt") && !media.summary.contains("SECRET_TOKEN_XYZ"), "Media summary must omit file paths and secrets")

    // Surface fault must remain distinct from media and connection faults
    let withSurface = mixedIssues + [
        HealthIssue(code: "SURFACE_READ_ERRORS", severity: .critical, title: "Surface Read Errors", detail: "/Volumes/SecretMount/bad.bin")
    ]
    let threeGroups = DriveIncident.group(driveKey: driveA, issues: withSurface)
    assertTrue(threeGroups.count == 3, "Surface, media, and connection faults must remain distinct (got \(threeGroups.count))")
    assertTrue(threeGroups.contains(where: { $0.category == .surface && $0.codes == ["SURFACE_READ_ERRORS"] }), "Surface group must isolate SURFACE_READ_ERRORS")

    // 2. Power/cable suggestions gated strictly on observed power, link, or reset data
    let retryOnly = [HealthIssue(code: "IO_DRIVER_RETRIES", severity: .warning, title: "Retries", detail: "Retries observed")]
    let retryNoCtx = DriveIncident.group(driveKey: driveA, issues: retryOnly)
    assertTrue(retryNoCtx.count == 1 && retryNoCtx[0].suggestions.isEmpty, "IO_DRIVER_RETRIES without power/link/reset evidence must not suggest power or cable changes")

    let benignPowerCtx = IncidentContext(
        usbCurrentAvailableMa: 900,
        usbCurrentRequiredMa: 500,
        linkSpeedBps: 10_000_000_000,
        interconnectType: "USB",
        busErrorCount: 0,
        busResetCount: 0
    )
    let retryBenign = DriveIncident.group(driveKey: driveA, issues: retryOnly, context: benignPowerCtx)
    assertTrue(retryBenign[0].suggestions.isEmpty, "Sufficient power budget and zero bus errors/resets must not emit power/cable suggestions")

    let powerShortfallCtx = IncidentContext(
        usbCurrentAvailableMa: 500,
        usbCurrentRequiredMa: 900,
        linkSpeedBps: 10_000_000_000,
        interconnectType: "USB",
        busErrorCount: 0,
        busResetCount: 0
    )
    let retryShortfall = DriveIncident.group(driveKey: driveA, issues: retryOnly, context: powerShortfallCtx)
    assertTrue(retryShortfall[0].suggestions.contains(where: { $0.lowercased().contains("power") }), "Observed USB power shortfall must emit power suggestion")
    assertTrue(!retryShortfall[0].suggestions.contains(where: { $0.lowercased().contains("cable") }), "Power shortfall alone without link/PHY/reset data must not emit cable suggestion")

    let resetCtx = IncidentContext(
        usbCurrentAvailableMa: 0,
        usbCurrentRequiredMa: 0,
        linkSpeedBps: 0,
        interconnectType: "USB",
        busErrorCount: 0,
        busResetCount: 2
    )
    let retryWithReset = DriveIncident.group(driveKey: driveA, issues: retryOnly, context: resetCtx)
    assertTrue(retryWithReset[0].suggestions.contains(where: { $0.lowercased().contains("cable") || $0.lowercased().contains("port") }), "Observed bus resets must emit cable/port suggestion")
    assertTrue(!retryWithReset[0].suggestions.contains(where: { $0.lowercased().contains("power") }), "Bus resets without power shortfall must not emit power suggestion")

    assertTrue(conn.suggestions.contains(where: { $0.lowercased().contains("cable") || $0.lowercased().contains("port") }), "BUS_PHY_ERRORS/USB_LINK_DEGRADED must emit cable/port suggestion")

    // 3. Persisted IncidentEvent lifecycle transitions, non-duplication, valid recovery evidence
    var st = DiskPersistentState()
    let liveEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        hasIntervalLatency: true,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok, checkedRequiredPaths: true, checkedApfs: true
    )

    let firstEvents = IncidentTransitionEngine.applyPoll(
        driveKey: driveA,
        incidents: groups,
        evidence: liveEvidence,
        nowTs: t0,
        state: &st
    )
    assertTrue(firstEvents.count == 2, "First poll must append 2 opened events (got \(firstEvents.count))")
    assertTrue(firstEvents.allSatisfy { $0.transition == .opened }, "First poll transitions must be .opened")
    assertTrue(st.activeIncidentsByDrive[driveA]?.count == 2, "Active incidents must track both categories")

    // Privacy invariant on persisted events JSON
    let eventsJsonData = (try? JSONEncoder().encode(st.incidentEventsByDrive)) ?? Data()
    let eventsJson = String(data: eventsJsonData, encoding: .utf8) ?? ""
    assertTrue(!eventsJson.contains("/Volumes/SecretMount") && !eventsJson.contains("file.txt") && !eventsJson.contains("SN_SECRET_999") && !eventsJson.contains("SECRET_TOKEN_XYZ"), "IncidentEvent JSON must contain no paths, serials, or secrets")
    if let firstObj = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(firstEvents[0]))) as? [String: Any] {
        let allowedKeys: Set<String> = ["id", "timestamp", "category", "codes", "transition", "severity"]
        assertTrue(Set(firstObj.keys) == allowedKeys, "IncidentEvent must store only allowed metadata fields, got \(firstObj.keys)")
    } else {
        assertTrue(false, "IncidentEvent must serialize as JSON object")
    }

    // Repeated poll with identical incidents must not duplicate timeline entries
    let secondPollEvents = IncidentTransitionEngine.applyPoll(
        driveKey: driveA,
        incidents: groups,
        evidence: liveEvidence,
        nowTs: t0 + 60.0,
        state: &st
    )
    assertTrue(secondPollEvents.isEmpty, "Repeated poll must produce empty events (secondPoll.events.isEmpty)")
    assertTrue(st.incidentEventsByDrive[driveA]?.count == 2, "Repeated poll must not duplicate persisted events")

    // Severity change appends severityChanged transition
    let escalatedIssues = [
        HealthIssue(code: "BUS_PHY_ERRORS", severity: .critical, title: "Bus Resets", detail: "5 resets"),
        HealthIssue(code: "MEDIA_ERRORS", severity: .critical, title: "Media Errors", detail: "3 errors")
    ]
    let escalatedGroups = DriveIncident.group(driveKey: driveA, issues: escalatedIssues)
    let sevChangeEvents = IncidentTransitionEngine.applyPoll(
        driveKey: driveA,
        incidents: escalatedGroups,
        evidence: liveEvidence,
        nowTs: t0 + 120.0,
        state: &st
    )
    assertTrue(sevChangeEvents.count == 1 && sevChangeEvents[0].category == .connection && sevChangeEvents[0].transition == .severityChanged && sevChangeEvents[0].severity == .critical, "Escalation must append single severityChanged event")

    // Cached/missing SMART must NOT falsely resolve active media incident
    let cachedSmartEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .cached,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok
    )
    let connOnlyGroups = DriveIncident.group(driveKey: driveA, issues: [escalatedIssues[0]])
    let cachedEvents = IncidentTransitionEngine.applyPoll(
        driveKey: driveA,
        incidents: connOnlyGroups,
        evidence: cachedSmartEvidence,
        nowTs: t0 + 180.0,
        state: &st
    )
    assertTrue(cachedEvents.isEmpty, "Cached SMART must not resolve active media incident")
    assertTrue(st.activeIncidentsByDrive[driveA]?[IncidentCategory.media.rawValue] != nil, "Media incident must remain active when SMART is cached")

    // Valid live evidence clears both incidents with .resolved transitions
    let recoveryEvents = IncidentTransitionEngine.applyPoll(
        driveKey: driveA,
        incidents: [],
        evidence: liveEvidence,
        nowTs: t0 + 240.0,
        state: &st
    )
    assertTrue(recoveryEvents.count == 2 && recoveryEvents.allSatisfy { $0.transition == .resolved }, "Valid live evidence must resolve both active incidents")
    assertTrue((st.activeIncidentsByDrive[driveA] ?? [:]).isEmpty, "Resolved incidents must be removed from active map")

    // Surface/canary incident must not resolve when unmounted or canary deferred for sleep
    let canaryIssues = [HealthIssue(code: "CANARY_IO_FAILED", severity: .critical, title: "Canary Failed", detail: "EIO")]
    let canaryGroups = DriveIncident.group(driveKey: driveA, issues: canaryIssues)
    _ = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: canaryGroups, evidence: liveEvidence, nowTs: t0 + 300.0, state: &st)
    let sleepDeferEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .skippedSleep
    )
    let deferredRes = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: [], evidence: sleepDeferEvidence, nowTs: t0 + 360.0, state: &st)
    assertTrue(deferredRes.isEmpty && st.activeIncidentsByDrive[driveA]?[IncidentCategory.surface.rawValue] != nil, "Canary incident must not resolve when canary was deferred for sleep")

    var busyEvidence = sleepDeferEvidence
    busyEvidence.canaryStatus = .skippedBusy
    let busyRes = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: [], evidence: busyEvidence, nowTs: t0 + 361, state: &st)
    assertTrue(busyRes.isEmpty && st.activeIncidentsByDrive[driveA]?[IncidentCategory.surface.rawValue] != nil,
               "A busy probe provides no recovery evidence")

    // Unresolved critical code in pending must prevent severity downgrade when a warning fires in the same category
    var downgradeState = st
    let warnSurface = DriveIncident.group(driveKey: driveA, issues: [
        HealthIssue(code: "VOLUME_READONLY", severity: .warning, title: "Read-only", detail: "")
    ])
    let downgradeRes = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: warnSurface, evidence: busyEvidence, nowTs: t0 + 362, state: &downgradeState)
    assertTrue(downgradeRes.isEmpty && downgradeState.activeIncidentsByDrive[driveA]?[IncidentCategory.surface.rawValue]?.severity == .critical,
               "Unresolved critical code in pending must prevent severity downgrade")

    var deferredState = DiskPersistentState()
    let pendingIssues = canaryIssues + [
        HealthIssue(code: "REQUIRED_PATH_MISSING", severity: .critical, title: "Missing", detail: ""),
        HealthIssue(code: "APFS_SWAP_PRESSURE", severity: .warning, title: "Swap", detail: "")
    ]
    let pendingGroups = DriveIncident.group(driveKey: driveA, issues: pendingIssues)
    _ = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: pendingGroups,
                                          evidence: liveEvidence, nowTs: t0, state: &deferredState)
    deferredState.updateDriveState(key: driveA) { $0.lastNotifiedSeverity = HealthSeverity.critical.rawValue }
    var quiet = DiskHealthConfig()
    quiet.enableNativeNotifications = false
    quiet.enableActionRulesEngine = false
    var healthy = makeSharedNormalSnap()
    for status in [CanaryStatus.skippedSleep, .disabled] {
        healthy.canaryStatus = status
        var missing = sleepDeferEvidence
        missing.canaryStatus = status
        missing.checkedRequiredPaths = false
        missing.checkedApfs = false
        let changes = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: [], evidence: missing,
                                                         nowTs: t0 + 30, state: &deferredState)
        assertTrue(changes.isEmpty, "Deferred probes cannot resolve path or APFS incidents")
        _ = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: healthy, rawMetrics: DiskHardwareMetrics(),
            driveKey: driveA, state: &deferredState, config: quiet)
    }
    assertTrue(deferredState.getDriveState(key: driveA).consecutiveHealthyPolls == 0 &&
               deferredState.getDriveState(key: driveA).lastNotifiedSeverity == HealthSeverity.critical.rawValue,
               "Two deferred polls cannot trigger recovery")
    let resolvedAfterChecks = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: [], evidence: liveEvidence,
                                                                 nowTs: t0 + 90, state: &deferredState)
    assertTrue(resolvedAfterChecks.count == 2, "Fresh evidence resolves both pending categories")
    healthy.canaryStatus = .ok
    for _ in 0..<2 {
        _ = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: healthy, rawMetrics: DiskHardwareMetrics(),
            driveKey: driveA, state: &deferredState, config: quiet)
    }
    assertTrue(deferredState.getDriveState(key: driveA).lastNotifiedSeverity == HealthSeverity.healthy.rawValue,
               "Two genuinely healthy polls permit recovery")

    let unmountedEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        isMounted: false,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .disabled
    )
    let unmountRes = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: [], evidence: unmountedEvidence, nowTs: t0 + 420.0, state: &st)
    assertTrue(unmountRes.isEmpty && st.activeIncidentsByDrive[driveA]?[IncidentCategory.surface.rawValue] != nil, "Surface incident must not resolve when unmounted")

    // Thermal, latency, and connection resolution require signal-specific valid live evidence
    var sigState = DiskPersistentState()
    let sigDrive = "INC_SIG_EVIDENCE"
    let thermalInc = DriveIncident.group(driveKey: sigDrive, issues: [HealthIssue(code: "TEMP_WARNING", severity: .warning, title: "Hot", detail: "62C")])
    _ = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: thermalInc, evidence: liveEvidence, nowTs: t0, state: &sigState)
    let invalidTempEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: false,
        statsValid: true,
        hasIntervalLatency: true,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok
    )
    let thermalNoTempRes = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: invalidTempEvidence, nowTs: t0 + 60.0, state: &sigState)
    assertTrue(thermalNoTempRes.isEmpty && sigState.activeIncidentsByDrive[sigDrive]?[IncidentCategory.thermal.rawValue] != nil, "Thermal incident must not resolve when temperatureValid == false even with live SMART")
    let thermalValidRes = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: liveEvidence, nowTs: t0 + 120.0, state: &sigState)
    assertTrue(thermalValidRes.count == 1 && thermalValidRes[0].category == .thermal && thermalValidRes[0].transition == .resolved, "Thermal incident must resolve when live temperatureValid == true")

    let latencyInc = DriveIncident.group(driveKey: sigDrive, issues: [HealthIssue(code: "IO_LATENCY_WARNING", severity: .warning, title: "Slow", detail: "80ms")])
    _ = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: latencyInc, evidence: liveEvidence, nowTs: t0 + 180.0, state: &sigState)
    let noIntervalLatEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        hasIntervalLatency: false,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok
    )
    let latNoIntervalRes = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: noIntervalLatEvidence, nowTs: t0 + 240.0, state: &sigState)
    assertTrue(latNoIntervalRes.isEmpty && sigState.activeIncidentsByDrive[sigDrive]?[IncidentCategory.latency.rawValue] != nil, "Latency incident must not resolve without fresh interval latency measurement")
    let latValidRes = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: liveEvidence, nowTs: t0 + 300.0, state: &sigState)
    assertTrue(latValidRes.count == 1 && latValidRes[0].category == .latency && latValidRes[0].transition == .resolved, "Latency incident must resolve when statsValid && hasIntervalLatency")

    let drvIoConnInc = DriveIncident.group(driveKey: sigDrive, issues: [HealthIssue(code: "IO_DRIVER_RETRIES", severity: .warning, title: "Retries", detail: "retries")])
    _ = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: drvIoConnInc, evidence: liveEvidence, nowTs: t0 + 360.0, state: &sigState)
    let noStatsEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .live,
        smartValid: true,
        temperatureValid: true,
        statsValid: false,
        hasIntervalLatency: false,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok
    )
    let drvIoBlocked = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: noStatsEvidence, nowTs: t0 + 420.0, state: &sigState)
    assertTrue(drvIoBlocked.isEmpty && sigState.activeIncidentsByDrive[sigDrive]?[IncidentCategory.connection.rawValue] != nil, "Connection incident with IO_DRIVER_RETRIES must not resolve when !statsValid")
    let drvIoResolved = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: liveEvidence, nowTs: t0 + 480.0, state: &sigState)
    assertTrue(drvIoResolved.count == 1 && drvIoResolved[0].category == .connection && drvIoResolved[0].transition == .resolved, "Connection incident with IO_DRIVER_RETRIES must resolve when statsValid == true")

    let unsafeConnInc = DriveIncident.group(driveKey: sigDrive, issues: [HealthIssue(code: "NEW_UNSAFE_SHUTDOWN", severity: .warning, title: "Unsafe", detail: "+1")])
    _ = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: unsafeConnInc, evidence: liveEvidence, nowTs: t0 + 540.0, state: &sigState)
    let cachedSmartConnEvidence = IncidentResolutionEvidence(
        hardwareFound: true,
        smartFreshness: .cached,
        smartValid: true,
        temperatureValid: true,
        statsValid: true,
        hasIntervalLatency: true,
        isMounted: true,
        isControllerUnresponsive: false,
        inWakeGrace: false,
        canaryStatus: .ok
    )
    _ = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: drvIoConnInc, evidence: cachedSmartConnEvidence, nowTs: t0 + 570, state: &sigState)
    let unsafeBlocked = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: cachedSmartConnEvidence, nowTs: t0 + 600.0, state: &sigState)
    assertTrue(unsafeBlocked.isEmpty && sigState.activeIncidentsByDrive[sigDrive]?[IncidentCategory.connection.rawValue] != nil, "Connection incident with NEW_UNSAFE_SHUTDOWN must not resolve when SMART is not live")
    let unsafeResolved = IncidentTransitionEngine.applyPoll(driveKey: sigDrive, incidents: [], evidence: liveEvidence, nowTs: t0 + 660.0, state: &sigState)
    assertTrue(unsafeResolved.count == 1 && unsafeResolved[0].category == .connection && unsafeResolved[0].transition == .resolved, "Connection incident with NEW_UNSAFE_SHUTDOWN must resolve when SMART is valid and live")

    // 4. Dirty disconnect opens critical .connection incident without resolving existing .media
    let mediaOnlyGroups = DriveIncident.group(driveKey: driveA, issues: [mixedIssues[2]])
    _ = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: mediaOnlyGroups, evidence: liveEvidence, nowTs: t0 + 500.0, state: &st)
    let rec = KnownDriveRecord(driveKey: driveA, productName: "ExtSSD", serialNumber: "SN_DIRTY", lastMountPoint: "/Volumes/Ext", lastBsdName: "disk12", lastSeenTimestamp: t0 + 400.0)
    let profile = DriveProfile(expectedConnected: true, offlineGraceSeconds: 30.0, criticalIfMissing: true)
    guard let missingSnap = DiskHealthMonitor.synthesizeMissingDriveSnapshot(record: rec, profile: profile, nowTs: t0 + 520.0, observedCleanUnmount: false) else {
        assertTrue(false, "Dirty disconnect past grace must synthesize snapshot")
        return
    }
    let missingIncidents = missingSnap.incidents ?? []
    assertTrue(missingIncidents.count == 1 && missingIncidents[0].category == .connection && missingIncidents[0].severity == .critical, "Dirty disconnect snapshot must carry critical .connection incident")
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
    let dirtyEvents = IncidentTransitionEngine.applyPoll(driveKey: driveA, incidents: missingIncidents, evidence: offlineEvidence, nowTs: t0 + 520.0, state: &st)
    let openedCriticalConn = dirtyEvents.contains { ev in
        ev.category == .connection && ev.transition == .opened && ev.severity == .critical
    }
    let resolvedAny = dirtyEvents.contains { $0.transition == .resolved }
    assertTrue(openedCriticalConn, "Dirty disconnect must open critical connection incident")
    assertTrue(!resolvedAny, "Dirty disconnect must never falsely resolve active media/surface incidents")

    // 5. Non-persisted poll vs persisted poll via DiskHealthMonitor.evaluateHealthAt
    let monitor = DiskHealthMonitor.shared
    let origMonitorState = monitor.persistentState
    let statePath = ConfigManager.shared.stateFilePath
    let origStateFileData = try? Data(contentsOf: URL(fileURLWithPath: statePath))
    defer {
        monitor.mutateStateForTesting { $0 = origMonitorState }
        monitor.clearCurrentSnapshotForTesting()
        if let origStateFileData {
            _ = AtomicFileWriter.writeRestricted(data: origStateFileData, toPath: statePath, permissions: 0o600)
        } else {
            try? FileManager.default.removeItem(atPath: statePath)
        }
    }
    monitor.resetBaselines()
    let mockDrvKey = "INC_MOCK_PERSIST"
    var hwMock = DiskHardwareMetrics()
    hwMock.found = true
    hwMock.smartValid = true
    hwMock.smartSourceType = 1
    hwMock.mediaErrors = 2
    hwMock.temperatureValid = true
    hwMock.temperatureCelsius = 40
    hwMock.busErrorCount = 10
    hwMock.busResetCount = 2
    _ = "disk44".withCString { strlcpy(&hwMock.bsdName.0, $0, 32) }
    _ = mockDrvKey.withCString { strlcpy(&hwMock.serialNumber.0, $0, 64) }
    _ = "USB".withCString { strlcpy(&hwMock.interconnectType.0, $0, 32) }
    _ = "11111111-2222-3333-4444-555555555555".withCString { strlcpy(&hwMock.mediaUUID.0, $0, 64) }
    let mockProvider = MockTelemetryProvider()
    mockProvider.hardwareMetrics = hwMock
    mockProvider.allDevices = [hwMock]
    mockProvider.mountPointByBsd["disk44"] = "/Volumes/MockInc"
    mockProvider.filesystemMetrics = FilesystemMountMetrics(isMounted: true, mountPoint: "/Volumes/MockInc", filesystemType: "apfs", totalBytes: 1_000_000_000_000, freeBytes: 500_000_000_000, usedBytes: 500_000_000_000, usedPercent: 50.0)
    mockProvider.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
    let eventCountBeforeNonPersist = monitor.persistentState.incidentEventsByDrive[mockDrvKey]?.count ?? 0
    let nonPersistSnap = monitor.evaluateHealthAt(nowTs: t0 + 600.0, allowNotifications: false, persistState: false, telemetryProvider: mockProvider)
    assertTrue((nonPersistSnap.incidents ?? []).contains(where: { $0.category == .media }), "Snapshot should carry computed incidents even on non-persisted poll")
    assertTrue((monitor.persistentState.incidentEventsByDrive[mockDrvKey]?.count ?? 0) == eventCountBeforeNonPersist, "Non-persisted poll must NOT append IncidentEvent transitions")
    _ = monitor.evaluateHealthAt(nowTs: t0 + 605.0, allowNotifications: false, persistState: true, telemetryProvider: mockProvider)
    let countAfterFirstPersist = monitor.persistentState.incidentEventsByDrive[mockDrvKey]?.count ?? 0
    assertTrue(countAfterFirstPersist > eventCountBeforeNonPersist, "Persisted poll must append IncidentEvent transitions")
    _ = monitor.evaluateHealthAt(nowTs: t0 + 665.0, allowNotifications: false, persistState: true, telemetryProvider: mockProvider)
    assertTrue((monitor.persistentState.incidentEventsByDrive[mockDrvKey]?.count ?? 0) == countAfterFirstPersist, "Second persisted poll with unchanged state must not duplicate transitions")

    // 6. Retention (90 days) and per-drive cap (256 events)
    var capEvents: [IncidentEvent] = [
        IncidentEvent(timestamp: t0 - (91.0 * 86_400.0), category: .thermal, codes: ["TEMP_WARNING"], transition: .opened, severity: .warning),
        IncidentEvent(timestamp: t0 - (92.0 * 86_400.0), category: .thermal, codes: ["TEMP_WARNING"], transition: .resolved, severity: .healthy)
    ]
    for i in 0..<270 {
        capEvents.append(IncidentEvent(
            timestamp: t0 + Double(i),
            category: .connection,
            codes: ["BUS_PHY_ERRORS"],
            transition: (i % 2 == 0) ? .opened : .resolved,
            severity: (i % 2 == 0) ? .warning : .healthy
        ))
    }
    let pruned = IncidentEvent.pruneAndCap(capEvents, nowTs: t0 + 300.0)
    assertTrue(pruned.count == 256, "Per-drive event timeline must cap at 256 (got \(pruned.count))")
    assertTrue(pruned.allSatisfy { $0.timestamp >= t0 + 14.0 }, "Retention + cap must drop >90d and oldest events, keeping newest 256")

    // 7. Build 19/20 backward compatibility, restart reload, and 3-way merge by stable event identity
    let legacyStateJson = """
    {"schemaVersion":2,"monitoredTarget":"/","drives":{},"knownDrives":{},"lastAlertTimestampByCode":{},"lastOverallSeverity":"HEALTHY","dailySummaryEnabled":true,"lastDailySummaryDate":""}
    """.data(using: .utf8)!
    let decodedLegacyState = try? JSONDecoder().decode(DiskPersistentState.self, from: legacyStateJson)
    assertTrue(decodedLegacyState?.activeIncidentsByDrive.isEmpty == true && decodedLegacyState?.incidentEventsByDrive.isEmpty == true, "Legacy state JSON without incident keys must decode cleanly")

    let legacySnapJson = """
    {"timestamp":\(t0),"driveKey":"LEG1","productName":"OldSSD","bsdName":"disk1","serialNumber":"LEG1","overallSeverity":"HEALTHY","healthScore":100}
    """.data(using: .utf8)!
    let decodedLegacySnap = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: legacySnapJson)
    assertTrue(decodedLegacySnap != nil && decodedLegacySnap?.incidents == nil, "Legacy snapshot JSON without incidents must decode with nil")

    // Restart persistence round-trip
    var savedRt: DiskPersistentState? = nil
    _ = PersistentStateStore.saveState(st, lastSavedState: &savedRt, force: true)
    let reloaded = PersistentStateStore.loadState()
    assertTrue(reloaded.incidentEventsByDrive[driveA] == st.incidentEventsByDrive[driveA], "IncidentEvent timeline must persist across restart reload")
    assertTrue(reloaded.activeIncidentsByDrive[driveA] == st.activeIncidentsByDrive[driveA], "Active incidents must persist across restart reload")

    // 3-way merge by stable event identity (disjoint appends, dedup, pruning/removal preserved)
    let eOld = IncidentEvent(timestamp: t0, category: .thermal, codes: ["TEMP_WARNING"], transition: .opened, severity: .warning)
    let eDup = IncidentEvent(timestamp: t0 + 10, category: .media, codes: ["MEDIA_ERRORS"], transition: .opened, severity: .critical)
    let eA = IncidentEvent(timestamp: t0 + 20, category: .connection, codes: ["BUS_PHY_ERRORS"], transition: .opened, severity: .warning)
    let eB = IncidentEvent(timestamp: t0 + 30, category: .surface, codes: ["CANARY_IO_FAILED"], transition: .opened, severity: .critical)
    let eOther = IncidentEvent(timestamp: t0 + 40, category: .capacity, codes: ["DISK_SPACE_WARNING"], transition: .opened, severity: .warning)

    var baseMerge = DiskPersistentState()
    baseMerge.incidentEventsByDrive[driveA] = [eOld, eDup]
    var diskMerge = baseMerge
    diskMerge.incidentEventsByDrive[driveA] = [eDup, eA] // removed eOld (pruned), added eA
    var incMerge = baseMerge
    incMerge.incidentEventsByDrive[driveA] = [eOld, eDup, eB] // kept eOld, added eB
    incMerge.incidentEventsByDrive[driveB] = [eOther]

    let merged3 = PersistentStateStore.mergeStates(onDisk: diskMerge, incoming: incMerge, base: baseMerge)
    let mergedA = merged3.incidentEventsByDrive[driveA] ?? []
    assertTrue(mergedA.map(\.id) == [eDup.id, eA.id, eB.id], "3-way merge must deduplicate by stable id, keep disjoint appends, and preserve removal of base eOld (got \(mergedA.map(\.id)))")
    assertTrue(merged3.incidentEventsByDrive[driveB]?.map(\.id) == [eOther.id], "3-way merge must preserve disjoint drive timelines")

    // 8. AlertCoordinator grouping after ack/snooze/cooldown across two drives with same codes & one snoozed member
    let origCfg = ConfigManager.shared.currentConfig
    defer { ConfigManager.shared.updateConfig { $0 = origCfg } }
    let testRule = ActionRule(
        id: "rule_snoozed_raw",
        name: "Catch Raw USB Degraded",
        isEnabled: true,
        scope: .allDrives,
        triggerMetric: .issueCode,
        targetIssueCode: "USB_LINK_DEGRADED",
        requiredConsecutivePolls: 1,
        cooldownSeconds: 60,
        actionType: .sendNotification,
        dryRunOnly: true
    )
    ConfigManager.shared.updateConfig { cfg in
        cfg.enableNativeNotifications = false
        cfg.telegramBotToken = ""
        cfg.webhookUrl = ""
        cfg.alertScriptPath = ""
        cfg.alertCooldownSeconds = 3600
        cfg.enableActionRulesEngine = true
        cfg.actionRules = [testRule]
    }

    let makeSnap = { (key: String, product: String, bsd: String) -> DiskHealthSnapshot in
        let sData = """
        {"timestamp":\(t0 + 1000),"driveKey":"\(key)","productName":"\(product)","bsdName":"\(bsd)","serialNumber":"\(key)","hardwareFound":true,"smartValid":true,"smartSourceType":1,"mediaErrors":3,"busResetCount":2,"overallSeverity":"CRITICAL","healthScore":40,"issues":[{"code":"BUS_PHY_ERRORS","severity":"WARNING","title":"Bus PHY Errors","detail":"resets"},{"code":"USB_LINK_DEGRADED","severity":"WARNING","title":"USB Link Degraded","detail":"480Mbps"},{"code":"MEDIA_ERRORS","severity":"CRITICAL","title":"NVMe Media Errors","detail":"3 errors"}]}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(DiskHealthSnapshot.self, from: sData)
    }

    let snapA = makeSnap(driveA, "IncDriveAlpha_\(UUID().uuidString.prefix(6))", "disk51")
    let snapB = makeSnap(driveB, "IncDriveBravo_\(UUID().uuidString.prefix(6))", "disk52")
    var hwAlert = DiskHardwareMetrics()
    hwAlert.found = true
    hwAlert.smartValid = true
    hwAlert.smartSourceType = 1
    hwAlert.mediaErrors = 3
    hwAlert.busResetCount = 2

    var alertState = DiskPersistentState()
    alertState.dailySummaryEnabled = false
    alertState.snoozedAlerts["\(driveA):USB_LINK_DEGRADED"] = t0 + 5000.0

    let alertCfg = ConfigManager.shared.currentConfig
    // Preview eligible filtering + grouped text on Drive A without mutating raw snapshot.issues
    var previewStateA = alertState
    let eligibleA = AlertCoordinator.filterEligibleIssues(snapshot: snapA, rawMetrics: hwAlert, driveKey: driveA, state: &previewStateA, cooldown: alertCfg.alertCooldownSeconds, nowTs: snapA.timestamp)
    assertTrue(eligibleA.map(\.code).sorted() == ["BUS_PHY_ERRORS", "MEDIA_ERRORS"], "Drive A eligible issues must exclude snoozed USB_LINK_DEGRADED")
    let groupedA = AlertCoordinator.composeGroupedNotification(driveKey: driveA, eligibleIssues: eligibleA, context: IncidentContext.from(snapshot: snapA))
    assertTrue(groupedA.incidents.count == 2, "Drive A grouped notification must have 2 incidents")
    assertTrue(groupedA.body.contains("BUS_PHY_ERRORS") && groupedA.body.contains("MEDIA_ERRORS") && !groupedA.body.contains("USB_LINK_DEGRADED"), "Drive A notification body must group eligible codes only and exclude snoozed member")
    assertTrue(groupedA.htmlSection.contains("BUS_PHY_ERRORS") && groupedA.htmlSection.contains("MEDIA_ERRORS") && !groupedA.htmlSection.contains("USB_LINK_DEGRADED"), "Drive A HTML section must exclude snoozed member")
    let tgHtmlA = AlertCoordinator.formatTelegramAlertHTML(snapshot: snapA, title: "\(snapA.productName) CRITICAL HEALTH ALERT", grouped: groupedA)
    assertTrue(!tgHtmlA.contains("Active Health Findings:"), "Telegram alert HTML must omit raw Active Health Findings section")
    assertTrue(tgHtmlA.contains("Grouped Eligible Incidents:") && tgHtmlA.contains("BUS_PHY_ERRORS") && tgHtmlA.contains("MEDIA_ERRORS") && !tgHtmlA.contains("USB_LINK_DEGRADED"), "Telegram alert HTML must include only grouped eligible codes and exclude snoozed USB_LINK_DEGRADED")
    var longRawSnapA = snapA
    longRawSnapA.issues.append(HealthIssue(code: "USB_LINK_DEGRADED", severity: .warning, title: "Long Snoozed", detail: String(repeating: "X", count: 4500)))
    let tgHtmlLongA = AlertCoordinator.formatTelegramAlertHTML(snapshot: longRawSnapA, title: "\(snapA.productName) CRITICAL HEALTH ALERT", grouped: groupedA)
    assertTrue(tgHtmlLongA.utf16.count < 3980 && tgHtmlLongA.contains("Grouped Eligible Incidents:") && !tgHtmlLongA.contains("USB_LINK_DEGRADED"), "Long raw snoozed issue details must never bloat or truncate grouped Telegram eligible incidents")

    // Process Drive A and Drive B end-to-end
    let plannedA = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: snapA, rawMetrics: hwAlert, driveKey: driveA, state: &alertState, config: alertCfg)
    let plannedB = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: snapB, rawMetrics: hwAlert, driveKey: driveB, state: &alertState, config: alertCfg)

    assertTrue(snapA.issues.count == 3 && snapA.issues.contains(where: { $0.code == "USB_LINK_DEGRADED" }), "Raw snapshot.issues must remain untouched")
    assertTrue(alertState.lastAlertTimestampByCode["\(driveA):USB_LINK_DEGRADED"] == nil, "Snoozed member on Drive A must not record alert cooldown")
    assertTrue(alertState.lastAlertTimestampByCode["\(driveA):BUS_PHY_ERRORS"] != nil && alertState.lastAlertTimestampByCode["\(driveA):MEDIA_ERRORS"] != nil, "Eligible codes on Drive A must record cooldown")
    assertTrue(alertState.lastAlertTimestampByCode["\(driveB):USB_LINK_DEGRADED"] != nil && alertState.lastAlertTimestampByCode["\(driveB):BUS_PHY_ERRORS"] != nil && alertState.lastAlertTimestampByCode["\(driveB):MEDIA_ERRORS"] != nil, "Drive B must alert on all 3 codes including USB_LINK_DEGRADED")
    assertTrue(plannedA.contains(where: { $0.rule.id == "rule_snoozed_raw" }), "Automation rule matching raw snoozed USB_LINK_DEGRADED must still trigger")
    assertTrue(plannedB.contains(where: { $0.rule.id == "rule_snoozed_raw" }), "Automation rule must trigger for Drive B too")

    let logText = (try? String(contentsOfFile: ConfigManager.shared.logFilePath, encoding: .utf8)) ?? ""
    if let lineA = logText.components(separatedBy: "\n").last(where: { $0.contains(snapA.productName) }) {
        assertTrue(lineA.contains("BUS_PHY_ERRORS") && lineA.contains("MEDIA_ERRORS") && !lineA.contains("USB_LINK_DEGRADED"), "Drive A alert log must reflect grouped eligible codes only: \(lineA)")
    } else {
        assertTrue(false, "Expected alert log line for Drive A")
    }
    if let lineB = logText.components(separatedBy: "\n").last(where: { $0.contains(snapB.productName) }) {
        assertTrue(lineB.contains("BUS_PHY_ERRORS") && lineB.contains("USB_LINK_DEGRADED") && lineB.contains("MEDIA_ERRORS"), "Drive B alert log must include all 3 grouped eligible codes: \(lineB)")
    } else {
        assertTrue(false, "Expected alert log line for Drive B")
    }

    // 9. Snoozed CRITICAL + eligible WARNING must produce WARNING alert severity/title while preserving lastNotifiedSeverity
    let driveC = "INC_DRV_SNOOZED_CRIT"
    let prodC = "SnoozedCrit_\(UUID().uuidString.prefix(6))"
    let snapCData = """
    {"timestamp":\(t0 + 2000),"driveKey":"\(driveC)","productName":"\(prodC)","bsdName":"disk53","serialNumber":"\(driveC)","hardwareFound":true,"smartValid":true,"smartSourceType":1,"mediaErrors":4,"overallSeverity":"CRITICAL","healthScore":45,"issues":[{"code":"MEDIA_ERRORS","severity":"CRITICAL","title":"NVMe Media Errors","detail":"4 errors"},{"code":"USB_LINK_DEGRADED","severity":"WARNING","title":"USB Link Degraded","detail":"480Mbps"}]}
    """.data(using: .utf8)!
    let snapC = try! JSONDecoder().decode(DiskHealthSnapshot.self, from: snapCData)
    var hwC = DiskHardwareMetrics()
    hwC.found = true
    hwC.smartValid = true
    hwC.smartSourceType = 1
    hwC.mediaErrors = 4
    var stateC = DiskPersistentState()
    stateC.dailySummaryEnabled = false
    stateC.snoozedAlerts["\(driveC):MEDIA_ERRORS"] = t0 + 9000.0
    var previewStateC = stateC
    let eligibleC = AlertCoordinator.filterEligibleIssues(snapshot: snapC, rawMetrics: hwC, driveKey: driveC, state: &previewStateC, cooldown: alertCfg.alertCooldownSeconds, nowTs: snapC.timestamp)
    let groupedC = AlertCoordinator.composeGroupedNotification(driveKey: driveC, eligibleIssues: eligibleC, context: IncidentContext.from(snapshot: snapC))
    let effSevC = AlertCoordinator.effectiveAlertSeverity(eligibleIssues: eligibleC, grouped: groupedC)
    assertTrue(effSevC == .warning, "Snoozed CRITICAL + eligible WARNING must produce effectiveAlertSeverity .warning, got \(effSevC)")
    let tgTitleC = effSevC == .critical ? "\(snapC.productName) CRITICAL HEALTH ALERT" : "\(snapC.productName) HEALTH WARNING"
    let tgHtmlC = AlertCoordinator.formatTelegramAlertHTML(snapshot: snapC, title: tgTitleC, grouped: groupedC)
    assertTrue(tgHtmlC.contains("HEALTH WARNING") && !tgHtmlC.contains("CRITICAL HEALTH ALERT"), "Telegram HTML title must reflect eligible WARNING severity")
    _ = AlertCoordinator.shared.processAlertsAndDigestLocked(snapshot: snapC, rawMetrics: hwC, driveKey: driveC, state: &stateC, config: alertCfg)
    assertTrue(stateC.getDriveState(key: driveC).lastNotifiedSeverity == HealthSeverity.critical.rawValue, "lastNotifiedSeverity must continue tracking snapshot.overallSeverity for recovery notifications")
    assertTrue(stateC.lastAlertTimestampByCode["\(driveC):MEDIA_ERRORS"] == nil && stateC.lastAlertTimestampByCode["\(driveC):USB_LINK_DEGRADED"] != nil, "Only eligible WARNING issue should record cooldown")
    let logTextAfterC = (try? String(contentsOfFile: ConfigManager.shared.logFilePath, encoding: .utf8)) ?? ""
    if let lineC = logTextAfterC.components(separatedBy: "\n").last(where: { $0.contains(prodC) }) {
        assertTrue(lineC.contains("HEALTH WARNING") && !lineC.contains("CRITICAL HEALTH ALERT") && lineC.contains("USB_LINK_DEGRADED") && !lineC.contains("MEDIA_ERRORS"), "Alert log for snoozed CRITICAL + eligible WARNING must be WARNING only: \(lineC)")
    } else {
        assertTrue(false, "Expected alert log line for \(prodC)")
    }

    // Daily digest eligibility behavior must remain unchanged
    var digestCheckState = DiskPersistentState()
    digestCheckState.dailySummaryEnabled = true
    digestCheckState.lastDailySummaryDate = ""
    var digestCfg = DiskHealthConfig()
    digestCfg.dailyDigestHour = 0
    assertTrue(AlertCoordinator.shouldSendDailyDigest(state: digestCheckState, config: digestCfg, nowTs: t0), "Daily digest trigger behavior must remain unchanged")

    print("  [OK] testMixedIncident verified")
}
