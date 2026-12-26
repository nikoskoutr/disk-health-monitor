// ============================================================================
// File: DiagnosticExporter.swift
// Module: Layer 3 (Telemetry & Domain Engine / Diagnostics)
// Purpose: Compiles comprehensive sanitized JSON diagnostic bundles and standalone
//          styled HTML health/RMA reports with reverse-seek UTF-8 log tailing.
// Concurrency: Thread-safe Sendable singleton.
// ============================================================================

import Foundation

// MARK: - Diagnostic Exporter

/// Compiles system storage diagnostics into sanitized JSON bundles or standalone HTML reports.
final class DiagnosticExporter: @unchecked Sendable {
    static let shared = DiagnosticExporter()

    private static let reportStampFormatter: SynchronizedDateFormatter = {
        let df = SynchronizedDateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df
    }()

    /// Dedicated full HTML escaper covering &, <, >, ", and ' for standalone HTML documents and attributes.
    static func escapeHTML(_ raw: String) -> String {
        return raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func safeJSONDouble(_ val: Double) -> Double {
        val.isFinite ? val : 0.0
    }

    private static func sanitizeJSONObject(_ value: Any) -> Any {
        if let d = value as? Double {
            return d.isFinite ? d : 0.0
        }
        if let f = value as? Float {
            return f.isFinite ? f : 0.0
        }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = sanitizeJSONObject(v)
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map { sanitizeJSONObject($0) }
        }
        return value
    }

    static func readLastLogLines(path: String, maxLines: Int = 100, maxTailBytes: Int = 65_536) -> [String] {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        let fileSize = lseek(fd, 0, SEEK_END)
        guard fileSize > 0 else { return [] }

        // Read 1 extra leading byte when seeking mid-file to check if offset lands on a newline boundary
        let readSize = Int(min(off_t(maxTailBytes) + 1, fileSize))
        let offset = fileSize - off_t(readSize)
        var buffer = [UInt8](repeating: 0, count: readSize)
        let bytesRead = pread(fd, &buffer, readSize, offset)
        guard bytesRead > 0 else { return [] }

        let startsMidLine = (offset > 0) && (buffer[0] != UInt8(ascii: "\n"))
        let payloadSlice = (offset > 0) ? buffer.dropFirst().prefix(bytesRead - 1) : buffer.prefix(bytesRead)
        let tailStr = String(decoding: payloadSlice, as: UTF8.self)
        var rawLines = tailStr.components(separatedBy: .newlines)
        // Drop truncated leading fragment BEFORE filtering empty lines so a trailing '\n' at buffer[1] never shifts off the first complete line
        if startsMidLine && !rawLines.isEmpty {
            rawLines.removeFirst()
        }
        let lines = rawLines.filter { !$0.isEmpty }
        let suffixLines = lines.suffix(maxLines).joined(separator: "\n")
        let token = ConfigManager.shared.resolvedTelegramBotToken
        let webhook = ConfigManager.shared.resolvedWebhookUrl
        let sanitizedToken = TelegramNotifier.redactToken(suffixLines, token: token)
        let sanitized = WebhookNotifier.redactWebhookUrl(sanitizedToken, webhookUrl: webhook)
        return sanitized.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    func generateDiagnosticReport(snapshot: DiskHealthSnapshot? = nil) -> [String: Any] {
        let snap = snapshot ?? DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
        let cfg = ConfigManager.shared.currentConfig
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let hostName = ProcessInfo.processInfo.hostName

        // Enumerate all detected block storage devices for topology diagnostics
        let rawDevices = IOKitTelemetryProvider.shared.listAllDevices(maxCount: 32)
        var detectedDevicesList: [[String: Any]] = []
        for d in rawDevices {
            let bsd = cStringToSwift(d.bsdName)
            let mountPath = IOKitTelemetryProvider.shared.findMountPoint(forBsdName: bsd) ?? ""
            detectedDevicesList.append([
                "bsdName": bsd,
                "vendorName": cStringToSwift(d.vendorName),
                "productName": cStringToSwift(d.productName),
                "serialNumber": cStringToSwift(d.serialNumber),
                "interconnectType": cStringToSwift(d.interconnectType),
                "protocolType": cStringToSwift(d.protocolType),
                "isInternal": d.isInternal,
                "isRemovable": d.isRemovable,
                "linkSpeedBps": d.linkSpeedBps,
                "smartValid": d.smartValid,
                "temperatureCelsius": d.temperatureCelsius,
                "mountPoint": mountPath
            ])
        }

        // Capture up to the last 100 lines of health.log
        let recentLogLines = DiagnosticExporter.readLastLogLines(path: ConfigManager.shared.logFilePath, maxLines: 100)

        let report: [String: Any] = [
            "reportVersion": kAppVersion,
            "timestamp": isoTimestampFormatter.string(from: Date()),
            "system": [
                "osVersion": osVersion,
                "hostName": hostName,
                "appVersion": "\(kAppVersion) (Build \(kAppBuildNumber))",
                "architecture": kAppArchShort
            ],
            "target": [
                "volumePath": cfg.targetVolumePath ?? "auto",
                "deviceQuery": cfg.targetDeviceQuery ?? "auto",
                "monitorAllDisks": cfg.monitorAllDisks,
                "monitoredTargets": cfg.monitoredTargets
            ],
            "monitoredFleet": (DiskHealthMonitor.shared.currentMultiSnapshot?.disks ?? [snap]).map { d in
                [
                    "driveKey": d.driveKey,
                    "bsdName": d.bsdName,
                    "vendorName": d.vendorName,
                    "productName": d.productName,
                    "serialNumber": d.serialNumber,
                    "mountPoint": d.mountPoint,
                    "overallSeverity": d.overallSeverity.rawValue,
                    "healthScore": d.healthScore,
                    "temperatureCelsius": d.temperatureCelsius,
                    "lifeRemainingPercent": d.lifeRemainingPercent,
                    "totalTerabytesWritten": d.totalTerabytesWritten,
                    "smartSourceType": d.smartSourceTypeFormatted,
                    "busErrorCount": d.busErrorCount,
                    "busResetCount": d.busResetCount,
                    "damagedExtentsCount": d.damagedExtents.count,
                    "rolling7dTBPerDay": d.rolling7dTerabytesWrittenPerDay,
                    "rolling30dTBPerDay": d.rolling30dTerabytesWrittenPerDay,
                    "p95WriteLatencyMs": d.p95WriteLatencyMs,
                    "p95TemperatureCelsius": d.p95TemperatureCelsius,
                    "isControllerUnresponsive": d.isControllerUnresponsive,
                    "issuesCount": d.issues.count
                ]
            },
            "detectedDevices": detectedDevicesList,
            "hardware": [
                "productName": snap.productName,
                "vendorName": snap.vendorName,
                "bsdName": snap.bsdName,
                "interconnectType": snap.interconnectType,
                "isInternal": snap.isInternal,
                "serialNumber": snap.serialNumber,
                "linkSpeedBps": snap.linkSpeedBps,
                "linkSpeedFormatted": snap.linkSpeedFormatted
            ],
            "filesystem": [
                "isMounted": snap.isMounted,
                "mountPoint": snap.mountPoint,
                "filesystemType": snap.filesystemType,
                "isReadOnly": snap.isReadOnly,
                "totalBytes": snap.totalBytes,
                "usedBytes": snap.usedBytes,
                "freeBytes": snap.freeBytes,
                "purgeableBytes": snap.purgeableBytes,
                "usedPercent": snap.usedPercent,
                "lastVerifyResult": snap.lastVerifyResult
            ],
            "smart": [
                "valid": snap.smartValid,
                "temperatureCelsius": snap.temperatureCelsius,
                "temperatureKelvin": snap.temperatureKelvin,
                "peakTemperatureCelsius": snap.peakTemperatureCelsius,
                "lifeRemainingPercent": snap.lifeRemainingPercent,
                "percentageUsed": snap.percentageUsed,
                "availableSpare": snap.availableSpare,
                "availableSpareThreshold": snap.availableSpareThreshold,
                "dataUnitsWritten": snap.dataUnitsWritten,
                "dataUnitsRead": snap.dataUnitsRead,
                "totalTerabytesWritten": snap.totalTerabytesWritten,
                "totalTerabytesRead": snap.totalTerabytesRead,
                "dailyTerabytesWritten": snap.dailyTerabytesWritten,
                "estimatedRemainingLife": snap.estimatedRemainingLifeFormatted,
                "hostReadCommands": snap.hostReadCommands,
                "hostWriteCommands": snap.hostWriteCommands,
                "controllerBusyTime": snap.controllerBusyTime,
                "powerOnHours": snap.powerOnHours,
                "powerCycles": snap.powerCycles,
                "unsafeShutdowns": snap.unsafeShutdowns,
                "mediaErrors": snap.mediaErrors,
                "errorInfoLogEntries": snap.errorInfoLogEntries,
                "criticalWarning": snap.criticalWarning
            ],
            "driverStats": [
                "valid": snap.statsValid,
                "sessionBytesRead": snap.sessionBytesRead,
                "sessionBytesWritten": snap.sessionBytesWritten,
                "errorsRead": snap.errorsRead,
                "errorsWritten": snap.errorsWritten,
                "retriesRead": snap.retriesRead,
                "retriesWritten": snap.retriesWritten,
                "avgReadLatencyMs": snap.avgReadLatencyMs,
                "avgWriteLatencyMs": snap.avgWriteLatencyMs,
                "readThroughputMBps": snap.readThroughputMBps,
                "writeThroughputMBps": snap.writeThroughputMBps
            ],
            "canary": [
                "ok": snap.canaryOk,
                "latencyMs": snap.canaryLatencyMs,
                "error": snap.canaryError
            ],
            "evaluation": [
                "overallSeverity": snap.overallSeverity.rawValue,
                "healthScore": snap.healthScore,
                "issues": snap.issues.map { [
                    "code": $0.code,
                    "title": $0.title,
                    "detail": $0.detail,
                    "severity": $0.severity.rawValue
                ]}
            ],
            "configuration": [
                "pollIntervalSeconds": cfg.pollIntervalSeconds,
                "alertCooldownSeconds": cfg.alertCooldownSeconds,
                "tempWarningCelsius": cfg.tempWarningCelsius,
                "tempCriticalCelsius": cfg.tempCriticalCelsius,
                "diskUsedWarningPercent": cfg.diskUsedWarningPercent,
                "diskUsedCriticalPercent": cfg.diskUsedCriticalPercent,
                "minFreeSpaceWarningGB": cfg.minFreeSpaceWarningGB,
                "minFreeSpaceCriticalGB": cfg.minFreeSpaceCriticalGB,
                "minExpectedUsbSpeedBps": cfg.minExpectedUsbSpeedBps,
                "enableActiveCanary": cfg.enableActiveCanary,
                "enableNativeNotifications": cfg.enableNativeNotifications,
                "telegramBotToken": ConfigManager.shared.resolvedTelegramBotToken.isEmpty ? "None" : "•••••••• (Protected)",
                "telegramChatId": ConfigManager.shared.resolvedTelegramChatId.isEmpty ? "None" : "•••••••• (Protected)",
                "webhookUrl": ConfigManager.shared.resolvedWebhookUrl.isEmpty ? "None" : "•••••••• (Protected)",
                "alertScriptPath": ConfigManager.shared.resolvedAlertScriptPath.isEmpty ? "None" : ConfigManager.shared.resolvedAlertScriptPath
            ],
            "damagedExtents": snap.damagedExtents.map { ext in
                [
                    "logicalOffset": ext.logicalOffset,
                    "physicalOffset": ext.physicalLbaOffset,
                    "length": ext.contiguousBytes,
                    "filePath": ext.filePath
                ]
            },
            "busIntegrity": [
                "busErrorCount": snap.busErrorCount,
                "busResetCount": snap.busResetCount,
                "smartSourceType": snap.smartSourceTypeFormatted,
                "isControllerUnresponsive": snap.isControllerUnresponsive
            ],
            "rollingForecasts": [
                "rolling7dTBPerDay": snap.rolling7dTerabytesWrittenPerDay,
                "rolling30dTBPerDay": snap.rolling30dTerabytesWrittenPerDay,
                "p95WriteLatencyMs": snap.p95WriteLatencyMs,
                "p95TemperatureCelsius": snap.p95TemperatureCelsius
            ],
            "apfsContainer": { () -> Any in
                guard let c = snap.apfsContainer else { return NSNull() }
                return [
                    "containerBsd": c.containerBsd,
                    "totalBytes": c.totalCapacityBytes,
                    "freeBytes": c.freeSpaceBytes,
                    "volumes": c.volumes.map { v in
                        [
                            "bsdName": v.bsdName,
                            "volumeName": v.name,
                            "role": v.role,
                            "usedBytes": v.usedBytes
                        ] as [String: Any]
                    }
                ] as [String: Any]
            }(),
            "recentLogLines": recentLogLines
        ]
        return report
    }

    func exportDiagnosticReportJSON(snapshot: DiskHealthSnapshot? = nil) -> String {
        let rep = Self.sanitizeJSONObject(generateDiagnosticReport(snapshot: snapshot))
        if JSONSerialization.isValidJSONObject(rep),
           let data = try? JSONSerialization.data(withJSONObject: rep, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    private func writeTimestampedReport(content: String, explicitPath: String?, filePrefix: String, fileExtension: String, label: String) -> String? {
        let targetPath: String
        if let p = explicitPath, !p.isEmpty {
            targetPath = (p as NSString).standardizingPath
        } else {
            let stamp = Self.reportStampFormatter.string(from: Date())
            targetPath = "\(ConfigManager.shared.logsDir)/\(filePrefix)_\(stamp).\(fileExtension)"
        }
        guard let data = content.data(using: .utf8) else { return nil }
        if AtomicFileWriter.writeRestricted(data: data, toPath: targetPath, permissions: 0o600) {
            return targetPath
        }
        ConfigManager.shared.log("Failed to write \(label): could not write to \(targetPath)")
        return nil
    }

    func saveDiagnosticReportToFile(at path: String? = nil, snapshot: DiskHealthSnapshot? = nil) -> String? {
        let jsonStr = exportDiagnosticReportJSON(snapshot: snapshot)
        return writeTimestampedReport(
            content: jsonStr,
            explicitPath: path,
            filePrefix: "diagnostic_report",
            fileExtension: "json",
            label: "diagnostic report"
        )
    }

    func exportDiagnosticReportHTML(snapshot: DiskHealthSnapshot? = nil) -> String {
        let snap = snapshot ?? DiskHealthMonitor.shared.currentSnapshot ?? DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
        let multi: MultiDiskHealthSnapshot? = (snapshot != nil)
            ? DiskHealthMonitor.shared.currentMultiSnapshot
            : (DiskHealthMonitor.shared.currentMultiSnapshot ?? DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false, persistState: false))
        let esc = DiagnosticExporter.escapeHTML
        let badgeColor: String = {
            switch snap.overallSeverity {
            case .healthy: return "#10b981"
            case .warning: return "#f59e0b"
            case .critical: return "#ef4444"
            }
        }()

        var fleetSection = ""
        if let multi = multi, multi.disks.count > 1 {
            var fleetRows = ""
            for d in multi.disks {
                let statusColor = d.overallSeverity == .healthy ? "#10b981" : (d.overallSeverity == .warning ? "#f59e0b" : "#ef4444")
                fleetRows += """
                <tr>
                  <td><b>\(esc(d.vendorName)) \(esc(d.productName))</b></td>
                  <td><code>\(esc(d.bsdName))</code></td>
                  <td><code>\(esc(d.mountPoint.isEmpty ? "Unmounted" : d.mountPoint))</code></td>
                  <td>\(d.hasTemperature ? "\(d.temperatureCelsius)°C" : "N/A")</td>
                  <td>\(d.smartValid ? "\(d.lifeRemainingPercent)% Left" : "N/A")</td>
                  <td>\(d.smartValid ? String(format: "%.2f TBW", d.totalTerabytesWritten) : "N/A")</td>
                  <td><span style='color:\(statusColor);font-weight:700;'>\(esc(d.overallSeverity.rawValue)) (\(d.healthScore)%)</span></td>
                </tr>
                """
            }
            fleetSection = """
            <div class="card">
              <h2>Multi-Disk Monitored Fleet Overview (\(multi.disks.count) Devices)</h2>
              <table>
                <thead>
                  <tr style='border-bottom: 2px solid #475569;'>
                    <th style='width:auto;'>Device</th><th style='width:auto;'>BSD</th><th style='width:auto;'>Mount</th><th style='width:auto;'>Temp</th><th style='width:auto;'>Wear</th><th style='width:auto;'>TBW</th><th style='width:auto;'>Status</th>
                  </tr>
                </thead>
                <tbody>
                  \(fleetRows)
                </tbody>
              </table>
            </div>
            """
        }

        var issuesRows = ""
        if snap.issues.isEmpty {
            issuesRows = "<tr><td colspan='3' style='color:#10b981;font-weight:600;'>✅ All 15 hardware, thermal, and filesystem health checks passed.</td></tr>"
        } else {
            for issue in snap.issues {
                issuesRows += "<tr><td><b>\(esc(issue.severity.rawValue))</b></td><td><code>\(esc(issue.code))</code></td><td><b>\(esc(issue.title))</b>: \(esc(issue.detail))</td></tr>"
            }
        }

        var apfsContainerSection = ""
        if let container = snap.apfsContainer {
            var volRows = ""
            for v in container.volumes {
                volRows += "<tr><td><code>\(esc(v.bsdName))</code></td><td>\(esc(v.name))</td><td><span class='badge' style='background:#3b82f6;padding:2px 8px;font-size:11px;'>\(esc(v.role))</span></td><td>\(formatBytes(v.usedBytes))</td></tr>\n"
            }
            apfsContainerSection = """
            <div class="card">
              <h2>4. APFS Container Pool (\(esc(container.containerBsd)))</h2>
              <p>Pool Capacity: \(formatBytes(container.totalCapacityBytes)) • Free: \(formatBytes(container.freeSpaceBytes))</p>
              <table>
                <tr><th>BSD</th><th>Name</th><th>Role</th><th>Used</th></tr>
                \(volRows)
              </table>
            </div>
            """
        }

        var damagedExtentsSection = ""
        if !snap.damagedExtents.isEmpty {
            var extRows = ""
            for ext in snap.damagedExtents {
                extRows += "<tr><td><code>\(esc(ext.filePath))</code></td><td>\(ext.logicalOffset)</td><td><code>0x\(String(ext.physicalLbaOffset, radix: 16))</code></td><td>\(ext.contiguousBytes) B</td></tr>\n"
            }
            damagedExtentsSection = """
            <div class="card">
              <h2>5. Pinpointed Bad Extents (Physical LBA Mapping)</h2>
              <table>
                <tr><th>File Path</th><th>Logical Offset</th><th>Physical Byte Offset</th><th>Length</th></tr>
                \(extRows)
              </table>
            </div>
            """
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        <title>Disk Health &amp; RMA Report — \(esc(snap.vendorName)) \(esc(snap.productName))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #0f172a; color: #e2e8f0; margin: 24px; }
          .card { background: #1e293b; border: 1px solid #334155; border-radius: 12px; padding: 20px; margin-bottom: 18px; }
          h1, h2 { margin-top: 0; color: #f8fafc; }
          .badge { display: inline-block; padding: 6px 14px; border-radius: 999px; font-weight: 700; background: \(badgeColor); color: #fff; }
          table { width: 100%; border-collapse: collapse; margin-top: 8px; }
          th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #334155; font-size: 13px; }
          th { color: #94a3b8; width: 32%; }
          code { background: #0f172a; padding: 2px 6px; border-radius: 4px; color: #38bdf8; }
          @media print { body { background: #fff; color: #111; } .card { background: #fff; border-color: #ccc; } th { color: #444; } }
        </style>
        </head>
        <body>
          <div class="card">
            <h1>Universal Disk Health &amp; RMA Report</h1>
            <p>Generated: <code>\(esc(snap.formattedTime))</code> • Architecture: <code>\(esc(kAppArchitecture))</code> • Version: <code>v\(esc(kAppVersion))</code></p>
            <span class="badge">\(esc(snap.overallSeverity.rawValue)) — Score: \(snap.healthScore)/100</span>
          </div>
          \(fleetSection)
          <div class="card">
            <h2>1. Hardware &amp; Interconnect Identity</h2>
            <table>
              <tr><th>Device Model</th><td>\(esc(snap.vendorName)) \(esc(snap.productName)) (Rev: \(esc(snap.productRevision.isEmpty ? "N/A" : snap.productRevision)))</td></tr>
              <tr><th>Serial Number</th><td><code>\(esc(snap.serialNumber.isEmpty ? "N/A" : snap.serialNumber))</code></td></tr>
              <tr><th>BSD Identifier &amp; Bus</th><td><code>\(esc(snap.bsdName.isEmpty ? "offline" : snap.bsdName))</code> • \(esc(snap.interconnectType)) (\(esc(snap.linkSpeedFormatted)))</td></tr>
              <tr><th>Volume Mount &amp; Capacity</th><td>\(snap.isMounted ? "<code>\(esc(snap.mountPoint))</code> (\(esc(snap.filesystemType)), \(snap.isReadOnly ? "Read-Only" : "R/W")) — \(formatBytes(snap.usedBytes)) used / \(formatBytes(snap.freeBytes)) available (Purgeable: \(formatBytes(snap.purgeableBytes)))" : "UNMOUNTED")</td></tr>
            </table>
          </div>
          <div class="card">
            <h2>2. NVMe S.M.A.R.T. &amp; Kernel Driver Telemetry</h2>
            <table>
              <tr><th>Temperature</th><td>\(snap.hasTemperature ? (snap.smartValid ? "\(snap.temperatureCelsius)°C (Peak: \(snap.peakTemperatureCelsius)°C)" : "\(snap.temperatureCelsius)°C (Die Sensor)") : "N/A")</td></tr>
              <tr><th>SSD Wear &amp; Available Spare</th><td>\(snap.smartValid ? "\(snap.lifeRemainingPercent)% Life Remaining (Used: \(snap.percentageUsed)%, Available Spare: \(snap.availableSpare)% / Thresh: \(snap.availableSpareThreshold)%)" : "N/A")</td></tr>
              <tr><th>Lifetime Data Read / Written</th><td>\(snap.smartValid ? String(format: "%.2f TB Written (TBW) / %.2f TB Read", snap.totalTerabytesWritten, snap.totalTerabytesRead) : "N/A")</td></tr>
              <tr><th>Power Cycles / Hours / Unsafe</th><td>\(snap.smartValid ? "Cycles: \(snap.powerCycles) • POH: \(snap.powerOnHours)h • Unsafe Shutdowns: \(snap.unsafeShutdowns)" : "N/A")</td></tr>
              <tr><th>Media &amp; Driver I/O Errors</th><td>Media Errors: \(snap.mediaErrors) • Driver Errors: \(snap.errorsRead) R / \(snap.errorsWritten) W • Retries: \(snap.retriesRead) R / \(snap.retriesWritten) W</td></tr>
              <tr><th>Active Canary &amp; FS Verification</th><td>Canary: \(snap.canaryOk ? String(format: "PASSED (%.2f ms)", snap.canaryLatencyMs) : "FAILED (\(esc(snap.canaryError)))") • Verify: \(esc(snap.lastVerifyResult))</td></tr>
            </table>
          </div>
          <div class="card">
            <h2>3. Bus Signal Integrity &amp; Endurance Forecasts</h2>
            <table>
              <tr><th>SMART Source Type</th><td>\(esc(snap.smartSourceTypeFormatted))</td></tr>
              <tr><th>Bus PHY Errors &amp; Resets</th><td>PHY Errors: \(snap.busErrorCount) • Resets: \(snap.busResetCount) • Controller Unresponsive: \(snap.isControllerUnresponsive ? "YES" : "NO")</td></tr>
              <tr><th>Rolling TBW Forecasts</th><td>7-Day: \(String(format: "%.3f TB/day", snap.rolling7dTerabytesWrittenPerDay)) • 30-Day: \(String(format: "%.3f TB/day", snap.rolling30dTerabytesWrittenPerDay))</td></tr>
              <tr><th>Bounded p95 Operating Metrics</th><td>Write Latency: \(String(format: "%.2f ms", snap.p95WriteLatencyMs)) • Temperature: \(snap.p95TemperatureCelsius)°C</td></tr>
            </table>
          </div>
          \(apfsContainerSection)
          \(damagedExtentsSection)
          <div class="card">
            <h2>6. Active Health Findings</h2>
            <table>
              <tr><th>Severity</th><th>Rule Code</th><th>Description</th></tr>
              \(issuesRows)
            </table>
          </div>
        </body>
        </html>
        """
    }

    func saveDiagnosticReportHTMLToFile(at path: String? = nil, snapshot: DiskHealthSnapshot? = nil) -> String? {
        let htmlStr = exportDiagnosticReportHTML(snapshot: snapshot)
        return writeTimestampedReport(
            content: htmlStr,
            explicitPath: path,
            filePrefix: "health_report",
            fileExtension: "html",
            label: "HTML health report"
        )
    }
}
