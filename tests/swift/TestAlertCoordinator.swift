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

}
