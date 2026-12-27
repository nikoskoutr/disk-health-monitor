// ============================================================================
// File: HealthOutput.swift
// Module: Layer 4 (Presentation / CLI Formatting)
// Purpose: Formats CLI usage manual, JSON output, SMART availability labels,
//          backup evidence, and ordered DriveAdvice summaries for status reports.
// Concurrency: Pure Sendable formatting functions; zero side effects.
// ============================================================================

import Foundation

enum HealthOutput {
    static let usageText = """
    Universal macOS Disk Health Monitor & Telemetry Agent [\(kAppArchitecture)]
    Version: \(kAppVersion) (Build \(kAppBuildNumber))
    Usage: disk-health [COMMAND] [OPTIONS]

    Inspection & Monitoring Commands:
      --status                      Print disk health summary and active issues
      --check                       Run a check cycle, persist state, dispatch alerts, and drain outbox
      --all                         Monitor and evaluate all connected physical disks simultaneously
      --watch-mounts                Run a mount-triggered health check cycle
      --deep                        Include filesystem verification (diskutil verifyVolume) in check
      --list-disks                  List all detected block storage devices, buses, and SMART/HID status
      --json                        Dump current telemetry snapshot as pretty-printed JSON
      --history [--since <range>]   Show historical telemetry trends (1h, 24h, 7d, 30d, 90d)
      --audit-log                   Display recent automation rule execution audit history

    Diagnostics, Maintenance & Alert Control:
      --surface-scan [mode]         Run non-destructive F_NOCACHE surface scan (quick, standard, full)
      --verify                      Run volume filesystem verification (diskutil verifyVolume; supports --all)
      --export-diagnostics [path]   Generate JSON diagnostic report (supports --redact)
      --export-html [path]          Generate standalone HTML health & RMA report (supports --redact)
      --who-blocks <path>           Inspect processes holding open files/CWDs preventing unmount
      --snapshots [path]            List APFS local Time Machine snapshots
      --thin-snapshots [path] [GB]  Thin APFS local snapshots by GB (default: 20; supports --dry-run)
      --container-info [bsd|mount]  Show APFS container volume pool and role breakdown
      --pre-sleep-shield [action]   Manage pre-sleep external drive shield (on|off|status|trigger)
      --snooze <drive> <code> <hrs> Suppress alerts for drive/issue code (or '*' for all) for N hours
      --acknowledge <drv> <code> <n> Acknowledge permanent fault (MEDIA_ERRORS/SURFACE_READ_ERRORS) at count n
      --reset-baselines             Reset recorded peak temps, error baselines, and alert cooldowns

    Configuration, Automation & Notification Testing:
      --validate-config             Validate ~/.config/disk-health-monitor/config.json syntax & ranges
      --export-config               Export configuration as sanitized JSON (--unmasked for secrets)
      --import-config <file>        Import configuration profile JSON (--local-secrets for headless Keychain fallback)
      --list-rules                  List all configured 'When X, Do Y' automation rules
      --simulate-rule [id|index]    Dry-run simulate an automation rule against live/synthetic telemetry
      --top-io                      Sample active processes performing disk I/O via Darwin libproc
      --test-telegram               Send a test notification to configured Telegram Bot & Chat ID
      --test-webhook                Send a test payload to configured Webhook URL
      --test-alert-script           Test execution of configured custom alert shell script
      --send-report                 Dispatch on-demand health report to Telegram (supports --all)

    Server & Daemon Modes:
      --metrics-server              Launch standalone OpenMetrics / Prometheus HTTP exporter
      --metrics-port <port>         Override OpenMetrics port (1024-65535, default: 9102)
      --metrics-bind <addr>         Override OpenMetrics bind address (default: loopback)
      --menubar                     Launch the macOS Menu Bar status item application (default)
      --version, -v                 Display application version and binary architecture
      --help, -h                    Show this help manual

    Modifiers & Output Controls:
      --volume <path>               Target mount path override (e.g., /Volumes/MyDrive or /)
      --device <query>              Target device override (BSD name, product name, or serial)
      --format <text|json>          Output format for inspection commands (text or json)
      --since <1h|24h|7d|30d|90d>   Time window for --history (default: 24h)
      --quiet, -q                   Suppress stdout summary on --status/--check (exit code only)
      --redact                      Mask serial numbers, hostname, and user paths in exports
      --dry-run                     Simulate mutating commands without making changes
      --notify                      Dispatch alerts on --status/--verify if unhealthy
      --no-alerts                   Suppress alert notifications during --check/--metrics-server
      --force-notify                Dispatch alerts even when Menu Bar agent holds menubar.lock
      --unmasked, --include-secrets Include resolved secrets in --export-config output
      --local-secrets               Allow headless --import-config to write secrets to local 0600 file
    """

    static func printUsage() {
        print(usageText)
    }

    static func formatSmartFreshnessLabel(freshness: SmartFreshness?, ageSeconds: Double?) -> String {
        let source = freshness?.displayLabel ?? "Unknown"
        if let age = ageSeconds, age.isFinite, age >= 0 {
            return "\(source), \(String(format: "%.1fs", age))"
        }
        return source
    }

    static func encodeJSONObject(_ obj: Any) -> String {
        if JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    static func encodeJSONEncodable<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    static func printJSONObject(_ obj: Any) {
        print(encodeJSONObject(obj))
    }

    static func printJSONEncodable<T: Encodable>(_ value: T) {
        print(encodeJSONEncodable(value))
    }

    static func formatAdviceLines(_ advice: [DriveAdvice], indent: String) -> [String] {
        var lines: [String] = []
        guard !advice.isEmpty else { return lines }
        if let backup = advice.first?.backupEvidence {
            lines.append("\(indent)Backup Evidence: \(backup.summary) [\(backup.coverage.displayLabel)]")
        }
        lines.append("\(indent)Recommended Actions:")
        for (idx, item) in advice.enumerated() {
            let codesSuffix = item.sourceCodes.isEmpty ? "" : " [\(item.sourceCodes.joined(separator: ", "))]"
            lines.append("\(indent)  \(idx + 1). [\(item.priority.displayLabel)] \(item.action.displayLabel) — \(item.title)\(codesSuffix) (Confidence: \(item.confidence.displayLabel))")
            lines.append("\(indent)     Evidence   : \(item.evidence)")
            lines.append("\(indent)     Uncertainty: \(item.uncertainty)")
        }
        return lines
    }

    static func formatSingleStatusReport(
        snapshot snap: DiskHealthSnapshot,
        backup: TimeMachineStatus?,
        config cfg: DiskHealthConfig
    ) -> String {
        let freshnessLabel = formatSmartFreshnessLabel(freshness: snap.smartFreshness, ageSeconds: snap.smartAgeSeconds)
        let advice = snap.advice ?? DriveAdvice.make(snapshot: snap, backup: backup, staleThresholdHours: cfg.timeMachineStaleWarningHours)
        var lines: [String] = [
            "============================================================",
            "  \(snap.overallSeverity.emoji) DISK HEALTH MONITOR — \(snap.overallSeverity.rawValue) (Score: \(snap.healthScore)/100) [\(kAppArchShort)]",
            "============================================================",
            "  Device         : \(snap.vendorName) \(snap.productName) (\(snap.bsdName.isEmpty ? "offline" : snap.bsdName))",
            "  Interconnect   : \(snap.interconnectType) (\(snap.isInternal ? "Internal" : "External")) • \(snap.linkSpeedFormatted)",
            "  Serial Number  : \(snap.serialNumber.isEmpty ? "N/A" : snap.serialNumber)",
            "  Mount Status   : \(snap.isMounted ? "Mounted at \(snap.mountPoint) (\(snap.isReadOnly ? "READ-ONLY" : "R/W")) [\(snap.filesystemType)]" : "UNMOUNTED")"
        ]
        if snap.isMounted {
            let purgeableSuffix = snap.purgeableBytes > 0 ? " [Purgeable: \(formatBytes(snap.purgeableBytes))]" : ""
            lines.append(String(format: "  Capacity       : %@ used / %@ free (%.1f%% of %@)%@",
                                formatBytes(snap.usedBytes), formatBytes(snap.freeBytes), snap.usedPercent, formatBytes(snap.totalBytes), purgeableSuffix))
        }
        if snap.hasTemperature {
            let sensorSuffix = snap.smartValid ? "Peak: \(snap.peakTemperatureCelsius)°C" : "Die Sensor"
            lines.append("  Temperature    : \(snap.temperatureCelsius)°C (\(sensorSuffix) | Warn: \(cfg.tempWarningCelsius)°C | Crit: \(cfg.tempCriticalCelsius)°C)")
        }
        lines.append("  SMART Status   : \(snap.smartAvailabilityLabel)")
        lines.append("  SMART Sample   : \(snap.smartSourceTypeFormatted) (\(freshnessLabel))")
        if snap.smartValid {
            lines.append("  SSD Lifespan   : \(snap.lifeRemainingPercent)% Remaining (Percentage Used: \(snap.percentageUsed)%, Spare: \(snap.availableSpare)% / Thresh: \(snap.availableSpareThreshold)%)")
            lines.append(String(format: "  Lifetime I/O   : %.2f TB Written (TBW) / %.2f TB Read", snap.totalTerabytesWritten, snap.totalTerabytesRead))
            lines.append("  SMART Counters : Power On: \(snap.powerOnHours)h (\(snap.powerOnHours / 24)d) | Cycles: \(snap.powerCycles) | Unsafe Shutdowns: \(snap.unsafeShutdowns)")
            lines.append("  SMART Errors   : Critical Warning: 0x\(String(format: "%02X", snap.criticalWarning)) | Media Errors: \(snap.mediaErrors) | Error Log: \(snap.errorInfoLogEntries)")
        }
        if snap.statsValid {
            lines.append(String(format: "  Driver Stats   : Errors: %llu R / %llu W | Retries: %llu R / %llu W | Avg Latency: %.2f ms R / %.2f ms W",
                                snap.errorsRead, snap.errorsWritten, snap.retriesRead, snap.retriesWritten, snap.avgReadLatencyMs, snap.avgWriteLatencyMs))
        }
        if snap.canaryStatus == .skippedSleep {
            lines.append("  I/O Canary     : \(snap.canaryStatus.displayLabel)")
        } else {
            lines.append("  I/O Canary     : \(snap.canaryStatus.displayLabel)\(snap.canaryOk ? String(format: " (%.2f ms)", snap.canaryLatencyMs) : (snap.canaryError.isEmpty ? "" : " (\(snap.canaryError))"))")
        }
        lines.append("  File System    : \(snap.lastVerifyResult)")
        if !snap.issues.isEmpty {
            lines.append("------------------------------------------------------------")
            lines.append("  Active Issues:")
            for issue in snap.issues {
                lines.append("   \(issue.severity.emoji) [\(issue.code)] \(issue.title): \(issue.detail)")
            }
        }
        lines.append("------------------------------------------------------------")
        lines.append(contentsOf: formatAdviceLines(advice, indent: "  "))
        lines.append("============================================================")
        return lines.joined(separator: "\n")
    }

    static func formatFleetStatusReport(
        multi: MultiDiskHealthSnapshot,
        config cfg: DiskHealthConfig
    ) -> String {
        var lines: [String] = [
            "============================================================",
            "  \(multi.overallSeverity.emoji) FLEET DISK HEALTH MONITOR — \(multi.overallSeverity.rawValue) (Worst: \(multi.worstHealthScore)/100, Avg: \(multi.averageHealthScore)/100) [\(multi.disks.count) Disks]",
            "============================================================"
        ]
        for (idx, snap) in multi.disks.enumerated() {
            lines.append("  [\(idx + 1)/\(multi.disks.count)] \(snap.overallSeverity.emoji) \(snap.vendorName) \(snap.productName) (\(snap.bsdName.isEmpty ? "offline" : snap.bsdName)) — Score: \(snap.healthScore)%")
            lines.append("      Mount    : \(snap.isMounted ? "\(snap.mountPoint) (\(snap.filesystemType), \(snap.isReadOnly ? "RO" : "RW"))" : "UNMOUNTED")")
            lines.append("      SMART    : \(snap.smartAvailabilityLabel)")
            let freshnessLabel = formatSmartFreshnessLabel(freshness: snap.smartFreshness, ageSeconds: snap.smartAgeSeconds)
            if snap.smartValid {
                lines.append(String(format: "      Telemetry: %d°C | Wear: %d%% Left | TBW: %.2f TB | Unsafe: %llu | %@ (%@)", snap.temperatureCelsius, snap.lifeRemainingPercent, snap.totalTerabytesWritten, snap.unsafeShutdowns, snap.smartSourceTypeFormatted, freshnessLabel))
            } else if snap.hasTemperature {
                lines.append("      Thermal  : \(snap.temperatureCelsius)°C (Die Sensor | Sample: \(freshnessLabel))")
            }
            if snap.statsValid {
                lines.append(String(format: "      IO Stats : Read: %@, Write: %@ | Latency: %.2f ms R / %.2f ms W", formatBytes(snap.sessionBytesRead), formatBytes(snap.sessionBytesWritten), snap.avgReadLatencyMs, snap.avgWriteLatencyMs))
            }
            if !snap.issues.isEmpty {
                for issue in snap.issues {
                    lines.append("      \(issue.severity.emoji) [\(issue.code)] \(issue.title): \(issue.detail)")
                }
            }
            let advice = snap.advice ?? DriveAdvice.make(snapshot: snap, backup: multi.timeMachineStatus, staleThresholdHours: cfg.timeMachineStaleWarningHours)
            lines.append(contentsOf: formatAdviceLines(advice, indent: "      "))
            if idx < multi.disks.count - 1 {
                lines.append("  ----------------------------------------------------------")
            }
        }
        if !multi.fleetIssues.isEmpty {
            lines.append("  ----------------------------------------------------------")
            lines.append("  Fleet Issues:")
            for issue in multi.fleetIssues {
                lines.append("   \(issue.severity.emoji) [\(issue.code)] \(issue.title): \(issue.detail)")
            }
        }
        lines.append("============================================================")
        return lines.joined(separator: "\n")
    }
}
