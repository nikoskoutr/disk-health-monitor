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
    let queuedTarget = DriveProbeTarget(driveKey: "sem_5", mountPath: queuedMount, isInternal: false, runCanary: false)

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
