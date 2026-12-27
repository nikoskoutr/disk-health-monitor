// ============================================================================
// File: main.swift
// Module: Layer 4 (Presentation / CLI Router & Entrypoint)
// Purpose: Main Mach-O entrypoint providing dual-mode routing: synchronous headless
//          CLI command execution (uniform declarative flag parser) or
//          POSIX_SPAWN_SETSID terminal detachment into Menu Bar GUI.
// Concurrency: Main thread; signal handlers trap SIGINT and SIGTERM.
// ============================================================================

import Foundation
import AppKit
import SwiftUI
import Darwin

// MARK: - Command Dispatch

func parseCommandLine() {
    let cli = CLIFlagSpec.parseAndValidate(args: CommandLine.arguments)

    if cli.has("--all") {
        ConfigManager.shared.overrideMonitorAll(true)
    }
    if let vol = cli.value(for: "--volume") {
        ConfigManager.shared.overrideTarget(volumePath: vol, deviceQuery: nil)
    }
    if let dev = cli.value(for: "--device") {
        ConfigManager.shared.overrideTarget(volumePath: nil, deviceQuery: dev)
    }

    if cli.has("--version") || cli.has("-v") {
        print("Universal Disk Health Monitor v\(kAppVersion) (Build \(kAppBuildNumber)) [\(kAppArchitecture)]")
        exit(0)
    }

    if cli.has("--help") || cli.has("-h") {
        HealthOutput.printUsage()
        exit(0)
    }

    if cli.has("--validate-config") {
        let path = ConfigManager.shared.configFilePath
        guard FileManager.default.fileExists(atPath: path) else {
            print("Config file does not exist yet at \(path) (defaults will be used).")
            exit(0)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            fputs("Error: Unable to read configuration file at \(path).\n", stderr)
            exit(1)
        }
        do {
            let decoded = try JSONDecoder().decode(DiskHealthConfig.self, from: data)
            let validated = decoded.validated()
            var notes: [String] = []
            if decoded != validated {
                notes.append("Some out-of-range values were clamped during validation.")
            }
            if !OpenMetricsServer.isLoopbackBindAddress(validated.metricsServerBindAddress) &&
                ConfigManager.shared.resolvedMetricsServerAuthToken.isEmpty {
                notes.append("Warning: non-loopback metricsServerBindAddress '\(validated.metricsServerBindAddress)' requires a Bearer auth token.")
            }
            if cli.isJsonFormat {
                HealthOutput.printJSONObject([
                    "valid": true,
                    "path": path,
                    "schemaVersion": validated.schemaVersion,
                    "targetMode": validated.targetMode.rawValue,
                    "monitorAllDisks": validated.monitorAllDisks,
                    "profilesCount": validated.driveProfiles.count,
                    "actionRulesCount": validated.actionRules.count,
                    "notes": notes
                ])
            } else {
                print("✅ Configuration valid: \(path)")
                print("   Schema v\(validated.schemaVersion) • Mode: \(validated.targetMode.rawValue) • MonitorAll: \(validated.monitorAllDisks) • Profiles: \(validated.driveProfiles.count) • Rules: \(validated.actionRules.count)")
                for n in notes { print("   ⚠️ \(n)") }
            }
            exit(0)
        } catch {
            fputs("❌ Configuration JSON invalid (\(path)): \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    if cli.has("--export-config") {
        let unmasked = cli.has("--unmasked") || cli.has("--include-secrets")
        print(ConfigManager.shared.exportSanitizedConfigJSON(includeSecrets: unmasked))
        exit(0)
    }

    if cli.has("--import-config"), let path = cli.value(for: "--import-config") {
        let url = URL(fileURLWithPath: (path as NSString).standardizingPath)
        guard let rawData = try? Data(contentsOf: url),
              let imported = try? JSONDecoder().decode(DiskHealthConfig.self, from: rawData) else {
            fputs("Error: Failed to read or decode configuration from \(url.path)\n", stderr)
            exit(1)
        }
        let hasInlineSecrets = ConfigManager.isRealSecretToken(imported.telegramBotToken) || ConfigManager.isRealSecretToken(imported.webhookUrl)
        if hasInlineSecrets && (imported.useKeychainStorage || ConfigManager.shared.currentConfig.useKeychainStorage) && !cli.has("--local-secrets") {
            fputs("Error: Imported config contains secrets while macOS Keychain storage is enabled. Headless CLI will not silently downgrade to local file storage; re-run with --local-secrets or import from the GUI.\n", stderr)
            exit(1)
        }
        if cli.has("--dry-run") {
            print("[DRY-RUN] Validated configuration import from \(url.path) (schema v\(imported.schemaVersion), \(imported.actionRules.count) rules). No changes written.")
            exit(0)
        }
        if cli.has("--local-secrets") {
            SecretStore.shared.useKeychainOptIn = false
        }
        if ConfigManager.shared.importConfigFile(at: url) {
            print("Configuration imported successfully from: \(url.path)")
            exit(0)
        } else {
            fputs("Error: Failed to import configuration from \(url.path)\n", stderr)
            exit(1)
        }
    }

    if cli.has("--export-diagnostics") {
        let redact = cli.has("--redact")
        if let savedPath = DiagnosticExporter.shared.saveDiagnosticReportToFile(at: cli.value(for: "--export-diagnostics"), redact: redact) {
            print("Diagnostic report exported successfully: \(savedPath)\(redact ? " [REDACTED]" : "")")
            exit(0)
        } else {
            fputs("Failed to export diagnostic report.\n", stderr)
            exit(1)
        }
    }

    if cli.has("--export-html") {
        let redact = cli.has("--redact")
        if let savedPath = DiagnosticExporter.shared.saveDiagnosticReportHTMLToFile(at: cli.value(for: "--export-html"), redact: redact) {
            print("HTML health report exported successfully: \(savedPath)\(redact ? " [REDACTED]" : "")")
            exit(0)
        } else {
            fputs("Failed to export HTML health report.\n", stderr)
            exit(1)
        }
    }

    if cli.has("--reset-baselines") {
        if cli.has("--dry-run") {
            print("[DRY-RUN] Would reset peak temperatures, error baselines, acknowledged faults, and alert cooldowns.")
            exit(0)
        }
        _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false)
        DiskHealthMonitor.shared.resetBaselines()
        print("✅ Persistent baselines, damaged extents, and alert cooldowns reset.")
        exit(0)
    }

    if cli.has("--snooze"), let parts = cli.extraArgs["--snooze"], parts.count == 3 {
        let drive = parts[0]
        let code = parts[1]
        guard let hours = Double(parts[2]), hours > 0 && hours <= 8760 else {
            fputs("Error: Snooze duration must be a number of hours between 0.1 and 8760.\n", stderr)
            exit(64)
        }
        if cli.has("--dry-run") {
            print("[DRY-RUN] Would snooze \(drive):\(code) for \(hours)h.")
            exit(0)
        }
        DiskHealthMonitor.shared.snoozeAlert(driveKey: drive, issueCode: code, durationSeconds: hours * 3600.0)
        print("✅ Snoozed alerts for '\(drive):\(code)' for \(hours) hour(s).")
        exit(0)
    }

    if cli.has("--acknowledge"), let parts = cli.extraArgs["--acknowledge"], parts.count == 3 {
        let drive = parts[0]
        let code = parts[1].uppercased()
        guard let count = UInt64(parts[2]) else {
            fputs("Error: Acknowledge count must be an unsigned integer.\n", stderr)
            exit(64)
        }
        if cli.has("--dry-run") {
            print("[DRY-RUN] Would acknowledge \(drive):\(code) at count \(count).")
            exit(0)
        }
        DiskHealthMonitor.shared.acknowledgeFault(driveKey: drive, issueCode: code, count: count)
        print("✅ Acknowledged permanent fault '\(drive):\(code)' at count \(count) (remains WARNING until count increases).")
        exit(0)
    }

    if cli.has("--history") {
        let rangeRaw = (cli.value(for: "--since") ?? "24h").lowercased()
        guard let range = HistoryTimeRange(rawValue: rangeRaw) else {
            fputs("Error: Invalid --since range '\(rangeRaw)'. Valid ranges: 1h, 24h, 7d, 30d, 90d.\n", stderr)
            exit(64)
        }
        let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false)
        let nowTs = Date().timeIntervalSince1970
        if cli.isJsonFormat {
            var out: [String: Any] = [:]
            for d in multi.disks {
                let pts = TelemetryHistoryStore.shared.series(forDriveKey: d.driveKey, range: range, nowTs: nowTs)
                let rates = TelemetryHistoryStore.shared.computeRateMetrics(for: d)
                out[d.driveKey] = [
                    "productName": d.productName,
                    "bsdName": d.bsdName,
                    "range": range.rawValue,
                    "sampleCount": pts.count,
                    "terabytesWrittenLast24h": rates.terabytesWrittenLast24h,
                    "freeSpaceDropGBPerHour": rates.freeSpaceDropGBPerHour,
                    "points": pts.map { [
                        "timestamp": $0.timestamp,
                        "severity": $0.overallSeverity.rawValue,
                        "healthScore": $0.healthScore,
                        "temperatureCelsius": $0.temperatureCelsius,
                        "usedPercent": $0.usedPercent,
                        "totalTerabytesWritten": $0.totalTerabytesWritten
                    ] }
                ]
            }
            HealthOutput.printJSONObject(out)
            exit(0)
        }
        print("================================================================================")
        print("  HISTORICAL TELEMETRY SUMMARY (Window: \(range.rawValue))")
        print("================================================================================")
        for d in multi.disks {
            let pts = TelemetryHistoryStore.shared.series(forDriveKey: d.driveKey, range: range, nowTs: nowTs)
            let rates = TelemetryHistoryStore.shared.computeRateMetrics(for: d)
            let temps = pts.map(\.temperatureCelsius).filter { $0 > 0 }
            let scores = pts.map(\.healthScore)
            let tempSpan = temps.isEmpty ? "N/A" : "\(temps.min()!)–\(temps.max()!)°C"
            let scoreSpan = scores.isEmpty ? "N/A" : "\(scores.min()!)–\(scores.max()!)"
            print("  • \(d.productName) (\(d.bsdName)) [\(d.driveKey)]")
            print(String(format: "      Samples: %d | Temp: %@ | Score: %@ | 24h TBW: %.3f TB/d | 1h Drop: %.2f GB/hr",
                         pts.count, tempSpan, scoreSpan, rates.terabytesWrittenLast24h, rates.freeSpaceDropGBPerHour))
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--audit-log") {
        let records = DiskHealthMonitor.shared.persistentState.recentActionExecutions
        if cli.isJsonFormat {
            HealthOutput.printJSONEncodable(records)
            exit(0)
        }
        print("================================================================================")
        print("  AUTOMATION RULE EXECUTION AUDIT LOG (\(records.count) Records)")
        print("================================================================================")
        if records.isEmpty {
            print("  No automation rule executions recorded yet.")
        } else {
            for (idx, r) in records.prefix(30).enumerated() {
                print("  [\(idx + 1)] \(r.formattedTime) [\(r.status.rawValue)] \(r.ruleName) -> \(r.driveDisplayName)")
                print("      Trigger: \(r.triggerReason) | Detail: \(r.outputDetail)")
            }
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--test-telegram") {
        let token = ConfigManager.shared.resolvedTelegramBotToken
        let chatId = ConfigManager.shared.resolvedTelegramChatId
        guard !token.isEmpty && !chatId.isEmpty else {
            fputs("Error: Telegram Bot Token or Chat ID is not configured.\n", stderr)
            exit(1)
        }
        let sem = DispatchSemaphore(value: 0)
        var okOut = false
        var msgOut = ""
        TelegramNotifier.shared.sendTestMessage(token: token, chatId: chatId) { ok, msg in
            okOut = ok
            msgOut = msg
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 16.0)
        print(okOut ? "✅ \(msgOut)" : "❌ \(msgOut)")
        exit(okOut ? 0 : 1)
    }

    if cli.has("--test-webhook") {
        let url = ConfigManager.shared.resolvedWebhookUrl
        guard !url.isEmpty else {
            fputs("Error: Webhook URL is not configured.\n", stderr)
            exit(1)
        }
        let sem = DispatchSemaphore(value: 0)
        var okOut = false
        var msgOut = ""
        WebhookNotifier.shared.sendTestWebhook(webhookUrl: url) { ok, msg in
            okOut = ok
            msgOut = msg
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 16.0)
        print(okOut ? "✅ \(msgOut)" : "❌ \(msgOut)")
        exit(okOut ? 0 : 1)
    }

    if cli.has("--surface-scan") {
        var selectedMode: DiskHealthMonitor.SurfaceScanMode = .quick
        if let val = cli.value(for: "--surface-scan")?.lowercased(), !val.isEmpty {
            if let m = DiskHealthMonitor.SurfaceScanMode(rawValue: val) {
                selectedMode = m
            } else {
                fputs("Unknown surface scan mode '\(val)'. Valid modes: quick, standard, full\n", stderr)
                exit(64)
            }
        }
        let isTTY = isatty(STDERR_FILENO) != 0 && !cli.isQuiet
        let targetMount = ConfigManager.shared.currentConfig.targetVolumePath
        let res = DiskHealthMonitor.shared.runSurfaceReadScan(targetMount: targetMount, mode: selectedMode) { prog in
            guard isTTY && selectedMode != .quick else { return }
            let pct = Int((prog.fractionCompleted * 100.0).rounded())
            let skippedTotal = prog.skippedPermissionFiles + prog.skippedDatalessFiles + prog.skippedFiles
            let etaStr = prog.estimatedRemainingSec.map { $0.isFinite ? String(format: "ETA %.0fs", $0) : "ETA --" } ?? "ETA --"
            let line = String(
                format: "\r\u{1B}[KScanning [%@]: %3d%% | %d files | %@ | %.1f MB/s | Errors: %d | Skipped: %d | %@",
                selectedMode.shortLabel, pct, prog.filesScanned, formatBytes(prog.bytesScanned),
                prog.throughputMBps, prog.readErrors, skippedTotal, etaStr
            )
            fputs(line, stderr)
            fflush(stderr)
        }
        if isTTY && selectedMode != .quick {
            fputs("\r\u{1B}[K", stderr)
            fflush(stderr)
        }
        if !cli.isQuiet {
            print("Surface Read Validation: \(res.summary)")
            print("Scan Coverage: \(res.coverage.displayLabel) | Skipped: \(res.totalSkippedFiles) (permission: \(res.skippedPermissionFiles), dataless: \(res.skippedDatalessFiles), other: \(res.skippedFiles)) | Traversal Errors: \(res.traversalErrors) | Unexpected EOF: \(res.unexpectedEOFCount)")
        }
        let exitOk = (selectedMode == .full)
            ? (res.ok && res.coverage == .complete)
            : (res.ok && (res.coverage == .sampled || res.coverage == .complete))
        exit(exitOk ? 0 : 2)
    }

    if cli.has("--test-alert-script") {
        let (ok, summary) = DiskHealthMonitor.shared.testAlertScript()
        print(summary)
        exit(ok ? 0 : 1)
    }

    if cli.has("--list-rules") {
        let cfg = ConfigManager.shared.currentConfig
        if cli.isJsonFormat {
            HealthOutput.printJSONEncodable(cfg.actionRules)
            exit(0)
        }
        print("================================================================================")
        print("  DECLARATIVE AUTOMATION RULES (Engine: \(cfg.enableActionRulesEngine ? "ENABLED" : "DISABLED"))")
        print("================================================================================")
        if cfg.actionRules.isEmpty {
            print("  No automation rules configured.")
        }
        for (idx, rule) in cfg.actionRules.enumerated() {
            let statusStr = rule.isEnabled ? "ACTIVE" : "DISABLED"
            let dryStr = rule.dryRunOnly ? " [DRY-RUN]" : ""
            print("  [\(idx + 1)] \(rule.name) (id: \(rule.id)) — \(statusStr)\(dryStr)")
            print("      WHEN: \(rule.conditionSummary)")
            print("      ON:   \(rule.scope.displayName) • Sustained: \(rule.requiredConsecutivePolls) poll(s) • Cooldown: \(Int(rule.cooldownSeconds))s")
            print("      DO:   \(rule.actionType.displayName)")
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--simulate-rule") {
        let cfg = ConfigManager.shared.currentConfig
        guard !cfg.actionRules.isEmpty else {
            fputs("Error: No automation rules configured to simulate.\n", stderr)
            exit(1)
        }
        let query = cli.value(for: "--simulate-rule") ?? "1"
        var targetRule: ActionRule? = nil
        if let oneBasedIdx = Int(query), oneBasedIdx >= 1 && oneBasedIdx <= cfg.actionRules.count {
            targetRule = cfg.actionRules[oneBasedIdx - 1]
        } else {
            targetRule = cfg.actionRules.first(where: {
                $0.id.caseInsensitiveCompare(query) == .orderedSame ||
                $0.name.localizedCaseInsensitiveContains(query)
            })
        }
        guard let rule = targetRule else {
            fputs("Error: Rule '\(query)' not found. Use --list-rules to view available rule indices or IDs.\n", stderr)
            exit(1)
        }
        let rec = DiskHealthMonitor.shared.simulateActionRule(rule, executeLive: false, persistAuditRecord: false)
        if cli.isJsonFormat {
            HealthOutput.printJSONEncodable(rec)
            exit(0)
        }
        print("================================================================================")
        print("  AUTOMATION RULE DRY-RUN SIMULATION")
        print("================================================================================")
        print("  Rule:    \(rec.ruleName) (\(rec.ruleId))")
        print("  Target:  \(rec.driveDisplayName)")
        print("  Trigger: \(rec.triggerReason)")
        print("  Action:  \(rec.actionType.displayName)")
        print("  Status:  \(rec.status.rawValue)")
        print("  Result:  \(rec.outputDetail)")
        print("================================================================================")
        exit(0)
    }

    if cli.has("--top-io") {
        let culprits = ProcessIoInspector.shared.sampleActiveCulpritsWindow(durationSec: 0.35, topN: 8)
        if cli.isJsonFormat {
            HealthOutput.printJSONObject(culprits.map { [
                "pid": $0.pid,
                "processName": $0.processName,
                "readMBps": $0.readMBps,
                "writeMBps": $0.writeMBps,
                "totalBytesRead": $0.totalBytesRead,
                "totalBytesWritten": $0.totalBytesWritten
            ] })
            exit(0)
        }
        print("================================================================================")
        print("  TOP ACTIVE DISK I/O PROCESSES (Darwin libproc rusage_info_v4)")
        print("================================================================================")
        if culprits.isEmpty {
            print("  No active disk I/O processes detected.")
        } else {
            for (idx, p) in culprits.enumerated() {
                print("  [\(idx + 1)] \(p.formattedSummary)")
            }
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--who-blocks") {
        let targetMount = cli.value(for: "--who-blocks") ?? "/"
        let blockers = OpenFileBlockerInspector.shared.inspectBlockers(mountPath: targetMount)
        if cli.isJsonFormat {
            HealthOutput.printJSONObject(blockers.map { [
                "pid": $0.pid,
                "processName": $0.processName,
                "fd": $0.fd,
                "filePath": $0.filePath,
                "isTerminatable": $0.isTerminatable
            ] })
            exit(0)
        }
        print("================================================================================")
        print("  OPEN FILE BLOCKERS ON '\(targetMount)' (\(blockers.count) Found)")
        print("================================================================================")
        if blockers.isEmpty {
            print("  No processes holding open file handles found on \(targetMount). Safe to unmount.")
        } else {
            for (i, b) in blockers.prefix(25).enumerated() {
                print("  [\(i + 1)] PID \(b.pid) (\(b.processName)) -> fd \(b.fd): \(b.filePath)")
            }
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--snapshots") {
        let targetMount = cli.value(for: "--snapshots") ?? "/"
        let list = ApfsSnapshotService.shared.listSnapshots(mountPath: targetMount)
        if cli.isJsonFormat {
            HealthOutput.printJSONObject(list.map { [
                "snapshotName": $0.snapshotName,
                "timestampString": $0.timestampString,
                "formattedAge": $0.formattedAge
            ] })
            exit(0)
        }
        print("================================================================================")
        print("  APFS LOCAL SNAPSHOTS ON '\(targetMount)' (\(list.count) Found)")
        print("================================================================================")
        if list.isEmpty {
            print("  No APFS local snapshots found on \(targetMount).")
        } else {
            for (i, s) in list.enumerated() {
                print("  [\(i + 1)] \(s.snapshotName) (Created: \(s.timestampString), \(s.formattedAge))")
            }
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--thin-snapshots") {
        let parts = cli.extraArgs["--thin-snapshots"] ?? []
        let targetMount = parts.first ?? "/"
        let targetGB: UInt64 = (parts.count >= 2 ? UInt64(parts[1]) : nil) ?? 20
        let clampedGB = max(1, min(targetGB, 500))
        if cli.has("--dry-run") {
            let list = ApfsSnapshotService.shared.listSnapshots(mountPath: targetMount)
            print("[DRY-RUN] Would run `tmutil thinlocalsnapshots \(targetMount) \(clampedGB * 1_000_000_000) 4` (\(list.count) current snapshot(s)).")
            exit(0)
        }
        print("Thinning APFS local snapshots on '\(targetMount)' for up to \(clampedGB) GB...")
        let res = ApfsSnapshotService.shared.thinSnapshots(mountPath: targetMount, targetPurgeBytes: clampedGB * 1_000_000_000, urgency: 4)
        if res.isSuccess {
            print("Successfully thinned APFS local snapshots:")
            if !res.stdout.isEmpty { print(res.stdout) }
        } else {
            print("Thinning failed: exit \(res.exitCode)")
            if !res.stderr.isEmpty { print(res.stderr) }
        }
        exit(res.isSuccess ? 0 : 1)
    }

    if (cli.has("--metrics-port") || cli.has("--metrics-bind")) && !cli.has("--metrics-server") {
        fputs("Error: --metrics-port and --metrics-bind must be combined with --metrics-server.\n", stderr)
        exit(64)
    }

    if cli.has("--metrics-server") {
        var port = ConfigManager.shared.currentConfig.metricsServerPort
        if let rawPort = cli.value(for: "--metrics-port") {
            guard let parsed = Int(rawPort), parsed >= 1024 && parsed <= 65535 else {
                fputs("Error: Invalid --metrics-port '\(rawPort)'. Must be an integer between 1024 and 65535.\n", stderr)
                exit(64)
            }
            port = parsed
        }
        let bindAddr = cli.value(for: "--metrics-bind") ?? ConfigManager.shared.currentConfig.metricsServerBindAddress
        let allowMetricsAlerts = !cli.has("--no-alerts") && (cli.has("--force-notify") || !SingleInstanceLock.isHeldByAnotherProcess())

        _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: allowMetricsAlerts, persistState: allowMetricsAlerts)
        let started = OpenMetricsServer.shared.start(port: port, bindAddress: bindAddr)
        guard started && OpenMetricsServer.shared.running else {
            fputs("Error: \(OpenMetricsServer.shared.lastStartError ?? "Failed to bind OpenMetrics HTTP exporter on \(bindAddr):\(port).")\n", stderr)
            exit(1)
        }

        let interval = max(5.0, ConfigManager.shared.currentConfig.pollIntervalSeconds)
        let pollInFlightLock = NSLock()
        var pollInFlight = false
        let pollTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        pollTimer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
        pollTimer.setEventHandler {
            pollInFlightLock.lock()
            if pollInFlight {
                pollInFlightLock.unlock()
                return
            }
            pollInFlight = true
            pollInFlightLock.unlock()
            defer {
                pollInFlightLock.lock()
                pollInFlight = false
                pollInFlightLock.unlock()
            }
            _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: allowMetricsAlerts, persistState: allowMetricsAlerts)
            if allowMetricsAlerts {
                _ = AlertCoordinator.shared.drainOutbox(maxDurationSeconds: 5.0)
            }
        }
        metricsServerPollTimer = pollTimer
        pollTimer.resume()

        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let shutdownHandler: () -> Void = {
            pollTimer.cancel()
            OpenMetricsServer.shared.stop()
            DiskHealthMonitor.shared.waitForPendingNotifications(timeout: 3.0)
            exit(0)
        }
        let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: DispatchQueue.global(qos: .userInitiated))
        sigIntSrc.setEventHandler(handler: shutdownHandler)
        sigIntSrc.resume()
        let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue.global(qos: .userInitiated))
        sigTermSrc.setEventHandler(handler: shutdownHandler)
        sigTermSrc.resume()
        metricsServerSignalSources = [sigIntSrc, sigTermSrc]

        let displayHost = OpenMetricsServer.isLoopbackBindAddress(bindAddr) ? "127.0.0.1" : bindAddr
        print("================================================================================")
        print("  OPENMETRICS / PROMETHEUS HTTP EXPORTER RUNNING")
        print("================================================================================")
        print("  Bind: \(bindAddr) | Poll interval: \(Int(interval))s | Alerts: \(allowMetricsAlerts ? "ENABLED" : "SUPPRESSED")")
        print("  Endpoints:")
        print("    http://\(displayHost):\(port)/metrics       (Prometheus text format)")
        print("    http://\(displayHost):\(port)/status.json    (Full JSON telemetry)")
        print("    http://\(displayHost):\(port)/healthz        (Unauthenticated liveness)")
        print("  Press Ctrl+C to stop.")
        print("================================================================================")
        dispatchMain()
    }

    if cli.has("--container-info") {
        let dev = cli.value(for: "--container-info") ?? ""
        var cMetrics = DiskApfsContainerMetrics()
        var vMetrics = [DiskApfsVolumeMetrics](repeating: DiskApfsVolumeMetrics(), count: 16)
        let volCount = DiskListApfsContainerVolumes(dev.isEmpty ? nil : dev, &cMetrics, &vMetrics, 16)
        if cli.isJsonFormat {
            var vols: [[String: Any]] = []
            for i in 0..<Int(max(0, volCount)) {
                let v = vMetrics[i]
                vols.append([
                    "bsdName": cStringToSwift(v.bsdName),
                    "name": cStringToSwift(v.name),
                    "role": cStringToSwift(v.role),
                    "usedBytes": v.usedBytes,
                    "freeBytes": v.freeBytes,
                    "isEncrypted": v.isEncrypted
                ])
            }
            HealthOutput.printJSONObject([
                "containerBsd": cStringToSwift(cMetrics.containerBsd),
                "totalCapacityBytes": cMetrics.totalCapacityBytes,
                "freeSpaceBytes": cMetrics.freeSpaceBytes,
                "volumes": vols
            ])
            exit(volCount > 0 ? 0 : 1)
        }
        print("================================================================================")
        print("  APFS CONTAINER SPACE-SHARING & VOLUME ROLES (APFS-03)")
        print("================================================================================")
        if volCount > 0 {
            let containerBsd = cStringToSwift(cMetrics.containerBsd)
            print("  Container: \(containerBsd)")
            print("  Total Pool Capacity : \(formatBytes(cMetrics.totalCapacityBytes))")
            let freePct = cMetrics.totalCapacityBytes > 0 ? (Double(cMetrics.freeSpaceBytes) / Double(cMetrics.totalCapacityBytes) * 100.0) : 0.0
            print("  Free Pool Space     : \(formatBytes(cMetrics.freeSpaceBytes)) (\(String(format: "%.1f%%", freePct)) free)")
            print("  Volumes (\(volCount)):")
            for i in 0..<Int(volCount) {
                let v = vMetrics[i]
                let name = cStringToSwift(v.name)
                let bsd = cStringToSwift(v.bsdName)
                let role = cStringToSwift(v.role)
                let pct = cMetrics.totalCapacityBytes > 0 ? (Double(v.usedBytes) / Double(cMetrics.totalCapacityBytes) * 100.0) : 0.0
                print(String(format: "    [%d] %@ (%@) — Role: %@ | Used: %@ (%.1f%% pool)", i + 1, name.padding(toLength: 20, withPad: " ", startingAt: 0), bsd, role.padding(toLength: 10, withPad: " ", startingAt: 0), formatBytes(v.usedBytes), pct))
            }
        } else {
            print("  No APFS container volumes found for target '\(dev.isEmpty ? "default" : dev)'.")
        }
        print("================================================================================")
        exit(volCount > 0 ? 0 : 1)
    }

    if cli.has("--pre-sleep-shield") {
        let action = (cli.value(for: "--pre-sleep-shield") ?? "status").lowercased()
        print("================================================================================")
        print("  PRE-SLEEP EXTERNAL DRIVE SHIELD (DA-02 / PWR-02)")
        print("================================================================================")
        if action == "enable" || action == "on" || action == "true" || action == "1" {
            ConfigManager.shared.setPreSleepShield(enabled: true)
            print("  Pre-Sleep External Drive Shield has been ENABLED.")
        } else if action == "disable" || action == "off" || action == "false" || action == "0" {
            ConfigManager.shared.setPreSleepShield(enabled: false)
            print("  Pre-Sleep External Drive Shield has been DISABLED.")
        } else if action == "trigger" || action == "test" {
            if cli.has("--dry-run") {
                print("  [DRY-RUN] Would safely unmount external volumes before sleep.")
            } else {
                print("  Running pre-sleep external volume unmount sequence...")
                let shielded = PowerManagementService.shared.shieldExternalDrivesBeforeSleep()
                print("  Shield unmount sequence completed: \(shielded) volume(s) safely unmounted.")
            }
        } else if action == "status" {
            let enabled = ConfigManager.shared.currentConfig.preSleepShieldEnabled
            print("  Shield Status: \(enabled ? "ENABLED" : "DISABLED")")
            print("  Config File  : \(ConfigManager.shared.configFilePath)")
            var extDevices = [DiskHardwareMetrics](repeating: DiskHardwareMetrics(), count: 32)
            let devCount = DiskListAllDevices(&extDevices, 32)
            var extCount = 0
            for i in 0..<Int(devCount) {
                if !extDevices[i].isInternal {
                    extCount += 1
                    let bsd = cStringToSwift(extDevices[i].bsdName)
                    let prod = cStringToSwift(extDevices[i].productName)
                    var mount = [CChar](repeating: 0, count: 1024)
                    _ = DiskFindMountForBlockDevice(bsd, &mount, 1024)
                    let mPath = cStringToSwift(mount)
                    print("  External target [\(extCount)]: \(prod) (\(bsd)) -> \(mPath.isEmpty ? "not mounted" : mPath)")
                }
            }
            if extCount == 0 {
                print("  No external storage devices currently connected.")
            }
        } else {
            fputs("Error: Unknown --pre-sleep-shield action '\(action)'. Valid actions: on, off, status, trigger.\n", stderr)
            exit(64)
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--list-disks") {
        var devices = [DiskHardwareMetrics](repeating: DiskHardwareMetrics(), count: 32)
        let count = DiskListAllDevices(&devices, 32)
        if cli.isJsonFormat {
            var list: [[String: Any]] = []
            for i in 0..<Int(max(0, count)) {
                let d = devices[i]
                let bsd = cStringToSwift(d.bsdName)
                let freshness: SmartFreshness = d.smartValid ? (d.smartFromCache ? .cached : .live) : .unavailable
                var entry: [String: Any] = [
                    "bsdName": bsd,
                    "vendorName": cStringToSwift(d.vendorName),
                    "productName": cStringToSwift(d.productName),
                    "serialNumber": cli.has("--redact") ? "[REDACTED]" : cStringToSwift(d.serialNumber),
                    "interconnectType": cStringToSwift(d.interconnectType),
                    "isInternal": d.isInternal,
                    "isRotational": d.isRotational,
                    "rotationRateRpm": d.rotationRateRpm,
                    "smartValid": d.smartValid,
                    "smartSourceType": d.smartSourceType,
                    "smartFreshness": freshness.rawValue,
                    "temperatureValid": d.temperatureValid,
                    "temperatureCelsius": d.temperatureCelsius,
                    "mountPoint": IOKitTelemetryProvider.shared.findMountPoint(forBsdName: bsd) ?? ""
                ]
                if d.smartValid && d.smartReadUptimeNs > 0 {
                    entry["smartAgeSeconds"] = Double(d.smartSampleAgeNs) / 1_000_000_000.0
                }
                list.append(entry)
            }
            HealthOutput.printJSONObject(list)
            exit(0)
        }
        print("================================================================================")
        print("  DETECTED STORAGE DEVICES (\(count) Found)")
        print("================================================================================")
        if count == 0 {
            print("  No storage devices found.")
        }
        for i in 0..<Int(count) {
            let d = devices[i]
            let prod = cStringToSwift(d.productName)
            let vendor = cStringToSwift(d.vendorName)
            let bsd = cStringToSwift(d.bsdName)
            let bus = cStringToSwift(d.interconnectType)
            let loc = d.isInternal ? "Internal" : "External"
            let smart: String
            if d.smartValid {
                let src = (d.smartSourceType == 2) ? "ATA SMART" : "NVMe SMART"
                let fresh: SmartFreshness = d.smartFromCache ? .cached : .live
                let ageOpt: Double? = d.smartReadUptimeNs > 0 ? (Double(d.smartSampleAgeNs) / 1_000_000_000.0) : nil
                let freshTag = HealthOutput.formatSmartFreshnessLabel(freshness: fresh, ageSeconds: ageOpt)
                let tempPart = (d.temperatureValid || d.temperatureCelsius > 0) ? " (\(d.temperatureCelsius)°C)" : ""
                smart = "\(src) [\(freshTag)]\(tempPart)"
            } else if d.temperatureValid || d.temperatureCelsius > 0 {
                smart = "HID Die Sensor (\(d.temperatureCelsius)°C) [SMART Unavailable]"
            } else {
                smart = "No SMART [Unavailable]"
            }
            let tbw = d.smartValid ? String(format: "%.2f TBW", Double(d.dataUnitsWritten) * 512000.0 / 1e12) : (d.isRotational ? "HDD" : "N/A")
            let serial = cli.has("--redact") ? "[REDACTED]" : cStringToSwift(d.serialNumber)

            let name = "\(vendor) \(prod)".trimmingCharacters(in: .whitespaces).padding(toLength: 30, withPad: " ", startingAt: 0)
            let bsdPad = bsd.padding(toLength: 8, withPad: " ", startingAt: 0)
            let busPad = bus.padding(toLength: 12, withPad: " ", startingAt: 0)
            let locPad = loc.padding(toLength: 8, withPad: " ", startingAt: 0)
            let serPad = (serial.isEmpty ? "N/A" : serial).padding(toLength: 25, withPad: " ", startingAt: 0)
            let smartPad = smart.count >= 36 ? smart : smart.padding(toLength: 36, withPad: " ", startingAt: 0)

            print(" [\(String(format: "%02d", i))] \(name) | BSD: \(bsdPad) | \(busPad) | \(locPad)")
            print("      Serial: \(serPad) | SMART: \(smartPad) | Lifespan: \(tbw)")
        }
        print("================================================================================")
        exit(0)
    }

    if cli.has("--json") && !cli.has("--status") && !cli.has("--check") && !cli.has("--deep") && !cli.has("--watch-mounts") {
        let isMultiJson = cli.has("--all") || ConfigManager.shared.currentConfig.monitorAllDisks || ConfigManager.shared.currentConfig.monitoredTargets.count > 1
        if isMultiJson {
            let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false, persistState: false)
            HealthOutput.printJSONEncodable(multi)
            exit(Int32(multi.overallSeverity.rank))
        } else {
            let snap = DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
            HealthOutput.printJSONEncodable(snap)
            exit(Int32(snap.overallSeverity.rank))
        }
    }

    let isCheckMode = cli.has("--cli") || cli.has("--status") || cli.has("--check") || cli.has("--watch-mounts") || cli.has("--deep") || cli.has("--all")
    if isCheckMode && !cli.has("--verify") && !cli.has("--verify-volume") && !cli.has("--verify-apfs") && !cli.has("--send-report") {
        let requestedNotify = !cli.has("--no-alerts") && (cli.has("--notify") || cli.has("--notify-if-unhealthy") || cli.has("--check") || cli.has("--watch-mounts"))
        let forceNotify = cli.has("--force-notify")
        let guiOwnsAlerts = !forceNotify && SingleInstanceLock.isHeldByAnotherProcess()
        let notify = requestedNotify && !guiOwnsAlerts
        if requestedNotify && guiOwnsAlerts {
            ConfigManager.shared.log("Headless CLI check skipping duplicate alert dispatch because Menu Bar agent holds menubar.lock (pass --force-notify to override).")
        }
        let ranDeepVerify = cli.has("--deep")
        let isMulti = cli.has("--all") || ConfigManager.shared.currentConfig.monitorAllDisks || ConfigManager.shared.currentConfig.monitoredTargets.count > 1

        // Single clean pass: run verifyVolume first if --deep without redundant pre-evaluation
        if ranDeepVerify {
            let sem = DispatchSemaphore(value: 0)
            DiskHealthMonitor.shared.runVolumeVerification(sendTelegram: false) { _, _ in
                sem.signal()
            }
            sem.wait()
        }

        if isMulti {
            let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: notify, persistState: notify)
            if cli.isJsonFormat {
                HealthOutput.printJSONEncodable(multi)
            } else if !cli.isQuiet {
                print(HealthOutput.formatFleetStatusReport(multi: multi, config: ConfigManager.shared.currentConfig))
            }
            if notify {
                DiskHealthMonitor.shared.waitForPendingNotifications(timeout: 16.0)
                _ = AlertCoordinator.shared.drainOutbox(maxDurationSeconds: 10.0)
            }
            exit(Int32(multi.overallSeverity.rank))
        } else {
            let snap = DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: notify, persistState: notify)
            let backup = DiskHealthMonitor.shared.currentMultiSnapshot?.timeMachineStatus
            if cli.isJsonFormat {
                HealthOutput.printJSONEncodable(snap)
            } else if !cli.isQuiet {
                print(HealthOutput.formatSingleStatusReport(snapshot: snap, backup: backup, config: ConfigManager.shared.currentConfig))
            }
            if notify {
                DiskHealthMonitor.shared.waitForPendingNotifications(timeout: 16.0)
                _ = AlertCoordinator.shared.drainOutbox(maxDurationSeconds: 10.0)
            }
            exit(Int32(snap.overallSeverity.rank))
        }
    }

    if cli.has("--send-report") {
        let isMultiReport = cli.has("--all") || ConfigManager.shared.currentConfig.monitorAllDisks
        let html: String
        if isMultiReport {
            let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false, persistState: false)
            html = TelegramNotifier.shared.formatFleetDigestHTML(multiSnapshot: multi, title: "Disk Health Monitor — Fleet Status Report")
        } else {
            let snap = DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
            html = TelegramNotifier.shared.formatReportHTML(snapshot: snap, title: "Disk Health Monitor Status Report")
        }
        let ok = TelegramNotifier.shared.sendMessage(htmlText: html, disableNotification: false)
        print(ok ? "Telegram health report sent successfully." : "Failed to send Telegram health report.")
        exit(ok ? 0 : 1)
    }

    if cli.has("--verify") || cli.has("--verify-volume") || cli.has("--verify-apfs") {
        let shouldNotify = cli.has("--notify") && !cli.has("--no-alerts")
        if cli.has("--all") {
            let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false, persistState: false)
            let targets = multi.disks.filter { $0.isMounted && !$0.mountPoint.isEmpty && !$0.isControllerUnresponsive }
            guard !targets.isEmpty else {
                fputs("Verification aborted: No responsive mounted volumes.\n", stderr)
                exit(2)
            }
            var anyFailed = false
            for d in targets {
                let sem = DispatchSemaphore(value: 0)
                var ok = true
                DiskHealthMonitor.shared.runVolumeVerification(targetMountOverride: d.mountPoint, driveKeyOverride: d.driveKey, sendTelegram: shouldNotify) { resOk, summary in
                    print("Volume Verification [\(d.mountPoint)]: \(summary)")
                    ok = resOk
                    sem.signal()
                }
                sem.wait()
                if !ok { anyFailed = true }
            }
            if shouldNotify {
                DiskHealthMonitor.shared.waitForPendingNotifications(timeout: 16.0)
            }
            exit(anyFailed ? 2 : 0)
        } else {
            let sem = DispatchSemaphore(value: 0)
            var verifyOk = false
            DiskHealthMonitor.shared.runVolumeVerification(sendTelegram: shouldNotify) { ok, summary in
                print("Volume Verification: \(summary)")
                verifyOk = ok
                sem.signal()
            }
            sem.wait()
            if shouldNotify {
                DiskHealthMonitor.shared.waitForPendingNotifications(timeout: 16.0)
            }
            exit(verifyOk ? 0 : 2)
        }
    }

    // Default: Run macOS Menu Bar GUI App
    signal(SIGHUP, SIG_IGN)

    if SingleInstanceLock.isHeldByAnotherProcess() {
        fputs("Disk Health Monitor is already running in the Menu Bar.\n", stderr)
        exit(0)
    }

    detachFromControllingTerminalIfNeeded()

    if !SingleInstanceLock.shared.tryAcquire() {
        ConfigManager.shared.log("Another Menu Bar instance of Disk Health Monitor is already running; exiting duplicate instance cleanly.")
        exit(0)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

func isHeadlessCLIMode(args: [String]) -> Bool {
    CLIFlagSpec.isHeadlessMode(args: args)
}

func resolveAppBundleExecutableURL() -> (bundleURL: URL, executableURL: URL)? {
    let rawArg0 = CommandLine.arguments.first ?? ""
    var candidateExecURL: URL? = nil

    if !rawArg0.isEmpty {
        if rawArg0.hasPrefix("/") {
            candidateExecURL = URL(fileURLWithPath: rawArg0)
        } else {
            let cwd = FileManager.default.currentDirectoryPath
            candidateExecURL = URL(fileURLWithPath: cwd).appendingPathComponent(rawArg0)
        }
    }
    if let cand = candidateExecURL, !FileManager.default.fileExists(atPath: cand.path) {
        candidateExecURL = Bundle.main.executableURL
    }

    guard let execURL = candidateExecURL else { return nil }
    let resolvedExec = execURL.resolvingSymlinksInPath().standardizedFileURL
    let path = resolvedExec.path
    if let range = path.range(of: ".app/Contents/MacOS/") {
        let bundlePath = String(path[..<range.upperBound]).replacingOccurrences(of: "/Contents/MacOS/", with: "")
        let bundleURL = URL(fileURLWithPath: bundlePath)
        if FileManager.default.isExecutableFile(atPath: path) {
            return (bundleURL, resolvedExec)
        }
    }
    return nil
}

private var metricsServerPollTimer: DispatchSourceTimer?
private var metricsServerSignalSources: [DispatchSourceSignal] = []

func makeDetachedGuiEnvironment(from env: [String: String]) -> [String: String] {
    var clean: [String: String] = [:]
    let allowlist = [
        "HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "LC_ALL",
        "__CF_USER_TEXT_ENCODING", "XPC_FLAGS", "XPC_SERVICE_NAME"
    ]
    for key in allowlist {
        if let val = env[key] {
            clean[key] = val
        }
    }
    for (key, val) in env where key.hasPrefix("DISK_HEALTH_") {
        clean[key] = val
    }
    clean["DISK_HEALTH_DETACHED"] = "1"
    clean["DISK_HEALTH_REEXEC"] = "1"
    return clean
}

func spawnDetachedSessionProcess(executablePath: String, arguments: [String], environment: [String: String]) -> Bool {
    var fileActions: posix_spawn_file_actions_t? = nil
    var attr: posix_spawnattr_t? = nil
    guard posix_spawn_file_actions_init(&fileActions) == 0 else { return false }
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    guard posix_spawnattr_init(&attr) == 0 else { return false }
    defer { posix_spawnattr_destroy(&attr) }

    _ = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

    _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    _ = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    _ = posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

    var argvStrings = [executablePath]
    if arguments.count > 1 {
        argvStrings.append(contentsOf: arguments.dropFirst())
    }
    var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
    cArgs.append(nil)
    defer {
        for ptr in cArgs {
            if let ptr = ptr { free(ptr) }
        }
    }

    var envStrings: [String] = []
    for (k, v) in environment {
        envStrings.append("\(k)=\(v)")
    }
    var cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
    cEnv.append(nil)
    defer {
        for ptr in cEnv {
            if let ptr = ptr { free(ptr) }
        }
    }

    var childPid: pid_t = 0
    let spawnRes = executablePath.withCString { execCStr in
        posix_spawn(&childPid, execCStr, &fileActions, &attr, &cArgs, &cEnv)
    }
    return (spawnRes == 0 && childPid > 0)
}

func detachFromControllingTerminalIfNeeded() {
    let env = ProcessInfo.processInfo.environment
    if env["DISK_HEALTH_DETACHED"] == "1" || env["DISK_HEALTH_NO_DETACH"] == "1" {
        return
    }
    if env["DISK_HEALTH_CONFIG_DIR"] != nil && env["DISK_HEALTH_FORCE_DETACH_TEST"] != "1" {
        return
    }

    let hasTTY = (isatty(STDIN_FILENO) == 1 || isatty(STDOUT_FILENO) == 1 || isatty(STDERR_FILENO) == 1)
    let hasTermEnv = (env["TERM_PROGRAM"] != nil || env["TERM"] != nil || env["SSH_TTY"] != nil)
    guard hasTTY || hasTermEnv else { return }

    let targetExecPath: String
    if let (_, execURL) = resolveAppBundleExecutableURL() {
        targetExecPath = execURL.path
    } else if let bundleExec = Bundle.main.executableURL?.resolvingSymlinksInPath().path {
        targetExecPath = bundleExec
    } else {
        targetExecPath = CommandLine.arguments.first ?? ""
    }

    if !targetExecPath.isEmpty && FileManager.default.isExecutableFile(atPath: targetExecPath) {
        let childEnv = makeDetachedGuiEnvironment(from: env)
        if spawnDetachedSessionProcess(executablePath: targetExecPath, arguments: CommandLine.arguments, environment: childEnv) {
            _exit(0)
        }
    }

    _ = setsid()
    let devNull = open("/dev/null", O_RDWR)
    if devNull >= 0 {
        dup2(devNull, STDIN_FILENO)
        dup2(devNull, STDOUT_FILENO)
        dup2(devNull, STDERR_FILENO)
        if devNull > STDERR_FILENO {
            close(devNull)
        }
    }
}

func ensureRunningFromAppBundleIfAvailable() {
    let env = ProcessInfo.processInfo.environment
    guard env["DISK_HEALTH_REEXEC"] == nil else { return }
    guard let (_, execURL) = resolveAppBundleExecutableURL() else { return }

    let resolvedPath = execURL.path
    let rawArg0 = CommandLine.arguments.first ?? ""
    let arg0Standardized = URL(fileURLWithPath: rawArg0.hasPrefix("/") ? rawArg0 : "\(FileManager.default.currentDirectoryPath)/\(rawArg0)").standardizedFileURL.path
    let isInvokedViaSymlinkOrNonBundlePath = (arg0Standardized != resolvedPath)

    let isHeadless = isHeadlessCLIMode(args: CommandLine.arguments)
    let hasTTY = (isatty(STDIN_FILENO) == 1 || isatty(STDOUT_FILENO) == 1 || isatty(STDERR_FILENO) == 1)
    let hasTermEnv = (env["TERM_PROGRAM"] != nil || env["TERM"] != nil)

    if !isHeadless && env["DISK_HEALTH_NO_DETACH"] != "1" &&
       (hasTTY || hasTermEnv || isInvokedViaSymlinkOrNonBundlePath) &&
       (env["DISK_HEALTH_CONFIG_DIR"] == nil || env["DISK_HEALTH_FORCE_DETACH_TEST"] == "1") {
        if SingleInstanceLock.isHeldByAnotherProcess() {
            fputs("Disk Health Monitor is already running in the Menu Bar.\n", stderr)
            _exit(0)
        }
        let childEnv = makeDetachedGuiEnvironment(from: env)
        if spawnDetachedSessionProcess(executablePath: resolvedPath, arguments: CommandLine.arguments, environment: childEnv) {
            _exit(0)
        }
    }

    if Bundle.main.bundleIdentifier == nil || isInvokedViaSymlinkOrNonBundlePath {
        setenv("DISK_HEALTH_REEXEC", "1", 1)
        var cArgs: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.enumerated().map { idx, arg in
            strdup(idx == 0 ? resolvedPath : arg)
        }
        cArgs.append(nil)
        execv(resolvedPath, &cArgs)
        for ptr in cArgs {
            if let ptr = ptr { free(ptr) }
        }
    }
}

_ = CLIFlagSpec.parseAndValidate(args: CommandLine.arguments)
ensureRunningFromAppBundleIfAvailable()
parseCommandLine()
