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

    private static func wearForecastJSON(_ wf: WearForecast) -> [String: Any] {
        let daysObj: Any = {
            guard let days = wf.daysRemaining, days.isFinite, days >= 0 else { return NSNull() }
            return days
        }()
        let slopeObj: Any = {
            guard let slope = wf.dailyWearSlopePercent, slope.isFinite, slope > 0 else { return NSNull() }
            return slope
        }()
        return [
            "status": wf.status.rawValue,
            "statusLabel": wf.status.displayLabel,
            "formattedEstimate": wf.formattedEstimate,
            "daysRemaining": daysObj,
            "evidenceDays": wf.evidenceDays,
            "percentagePointDelta": safeJSONDouble(wf.percentagePointDelta),
            "dailyWearSlopePercent": slopeObj,
            "confidence": wf.confidence.rawValue,
            "confidenceLabel": wf.confidence.displayLabel
        ]
    }

    private static func backupEvidenceJSON(_ be: BackupEvidence?, maskPath: (String) -> String) -> Any {
        guard let be = be else { return NSNull() }
        let tsObj: Any = {
            guard let ts = be.latestBackupTimestamp, ts.isFinite else { return NSNull() }
            return ts
        }()
        let ageObj: Any = {
            guard let age = be.ageHours, age.isFinite, age >= 0 else { return NSNull() }
            return age
        }()
        return [
            "hostState": be.hostState.rawValue,
            "hostStateLabel": be.hostState.displayLabel,
            "coverage": be.coverage.rawValue,
            "coverageLabel": be.coverage.displayLabel,
            "latestBackupTimestamp": tsObj,
            "ageHours": ageObj,
            "isExternalTarget": be.isExternalTarget,
            "summary": maskPath(be.summary)
        ] as [String: Any]
    }

    private static func adviceItemJSON(
        _ item: DriveAdvice,
        driveKey: String,
        serial: String,
        bsdName: String,
        maskDriveKey: (String, String, String) -> String,
        scrubTokens: (String) -> String,
        maskPath: (String) -> String
    ) -> [String: Any] {
        let maskedDriveKey = maskDriveKey(driveKey, serial, bsdName)
        let rawId: String
        if !driveKey.isEmpty && maskedDriveKey != driveKey && item.id.contains(driveKey) {
            rawId = item.id.replacingOccurrences(of: driveKey, with: maskedDriveKey)
        } else {
            rawId = item.id
        }
        return [
            "id": maskPath(scrubTokens(rawId)),
            "priority": item.priority.rawValue,
            "priorityLabel": item.priority.displayLabel,
            "action": item.action.rawValue,
            "actionLabel": item.action.displayLabel,
            "title": maskPath(item.title),
            "reason": maskPath(item.reason),
            "evidence": maskPath(item.evidence),
            "uncertainty": maskPath(item.uncertainty),
            "sourceCodes": item.sourceCodes,
            "confidence": item.confidence.rawValue,
            "confidenceLabel": item.confidence.displayLabel,
            "coverage": item.coverage.rawValue,
            "coverageLabel": item.coverage.displayLabel,
            "showsMissingSMART": item.showsMissingSMART,
            "backupEvidence": backupEvidenceJSON(item.backupEvidence, maskPath: maskPath)
        ]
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
        let sanitizedWebhook = WebhookNotifier.redactWebhookUrl(sanitizedToken, webhookUrl: webhook)
        let sanitized = ConfigManager.redactSensitiveLogText(sanitizedWebhook)
        return sanitized.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    private static func redactUserPaths(_ text: String) -> String {
        let userName = NSUserName()
        var out = text
        if !userName.isEmpty {
            out = out.replacingOccurrences(of: "/Users/\(userName)", with: "/Users/[REDACTED]")
        }
        return out
    }

    private static func isBsdIdentifier(_ value: String) -> Bool {
        guard value.hasPrefix("disk"), value.count > 4 else { return false }
        let suffix = value.dropFirst(4)
        guard let first = suffix.first, first.isNumber else { return false }
        return suffix.allSatisfy { $0.isNumber || $0 == "s" }
    }

    func generateDiagnosticReport(snapshot: DiskHealthSnapshot? = nil, redact: Bool = false) -> [String: Any] {
        let snap = snapshot ?? DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
        let multi = DiskHealthMonitor.shared.currentMultiSnapshot
        let cfg = ConfigManager.shared.currentConfig
        let stateSnapshot = DiskHealthMonitor.shared.persistentState
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let hostName = redact ? "[REDACTED_HOST]" : ProcessInfo.processInfo.hostName

        // Enumerate all detected block storage devices for topology diagnostics
        let rawDevices = IOKitTelemetryProvider.shared.listAllDevices(maxCount: 32)

        let sensitiveTokens: [String] = {
            guard redact else { return [] }
            var tokens = Set<String>()
            let addToken: (String?) -> Void = { raw in
                guard let value = raw, !value.isEmpty else { return }
                tokens.insert(value)
            }
            let snapshots = [snap] + (multi?.disks ?? [])
            for d in snapshots {
                addToken(d.serialNumber)
                addToken(d.usbSerialNumber)
                addToken(d.mediaUUID)
                if !d.driveKey.isEmpty && d.driveKey != d.bsdName && !Self.isBsdIdentifier(d.driveKey) {
                    tokens.insert(d.driveKey)
                }
            }
            for d in rawDevices {
                addToken(cStringToSwift(d.serialNumber))
                addToken(cStringToSwift(d.usbSerialNumber))
                addToken(cStringToSwift(d.mediaUUID))
            }
            return tokens.sorted { $0.count > $1.count }
        }()

        let scrubTokens: (String) -> String = { text in
            guard redact, !text.isEmpty else { return text }
            var out = text
            for token in sensitiveTokens {
                out = out.replacingOccurrences(of: token, with: "[REDACTED_SERIAL]")
            }
            return out
        }

        let maskSerial: (String) -> String = { s in
            guard redact, !s.isEmpty else { return s }
            return "[REDACTED_SERIAL]"
        }
        let maskPath: (String) -> String = { p in
            redact ? Self.redactUserPaths(p) : p
        }
        let maskDriveKey: (String, String, String) -> String = { key, serial, bsdName in
            guard redact else { return key }
            if !serial.isEmpty && key.contains(serial) {
                return scrubTokens(key.replacingOccurrences(of: serial, with: "[REDACTED_SERIAL]"))
            }
            if !key.isEmpty && (key == bsdName || Self.isBsdIdentifier(key)) {
                return key
            }
            return bsdName.isEmpty ? "[REDACTED_DRIVE]" : bsdName
        }

        var detectedDevicesList: [[String: Any]] = []
        for d in rawDevices {
            let bsd = cStringToSwift(d.bsdName)
            let mountPath = IOKitTelemetryProvider.shared.findMountPoint(forBsdName: bsd) ?? ""
            detectedDevicesList.append([
                "bsdName": bsd,
                "vendorName": cStringToSwift(d.vendorName),
                "productName": cStringToSwift(d.productName),
                "serialNumber": maskSerial(cStringToSwift(d.serialNumber)),
                "interconnectType": cStringToSwift(d.interconnectType),
                "protocolType": cStringToSwift(d.protocolType),
                "isInternal": d.isInternal,
                "isRemovable": d.isRemovable,
                "isRotational": d.isRotational,
                "rotationRateRpm": d.rotationRateRpm,
                "linkSpeedBps": d.linkSpeedBps,
                "smartValid": d.smartValid,
                "temperatureValid": d.temperatureValid,
                "temperatureCelsius": d.temperatureCelsius,
                "mountPoint": maskPath(mountPath)
            ])
        }

        // Capture up to the last 100 lines of health.log
        let rawLogLines = DiagnosticExporter.readLastLogLines(path: ConfigManager.shared.logFilePath, maxLines: 100)
        let recentLogLines = redact ? rawLogLines.map { line in
            var cleaned = scrubTokens(Self.redactUserPaths(line))
            let realHost = ProcessInfo.processInfo.hostName
            if !realHost.isEmpty {
                cleaned = cleaned.replacingOccurrences(of: realHost, with: "[REDACTED_HOST]")
            }
            return cleaned
        } : rawLogLines

        let fleetIssuesList: [[String: Any]] = (multi?.fleetIssues ?? []).map { issue in
            let safeDetail: String
            if redact && issue.code == "TM_BACKUP_STALE" {
                safeDetail = "Time Machine backup status stale or unverified (destination and error details redacted)."
            } else {
                safeDetail = maskPath(issue.detail)
            }
            return [
                "code": issue.code,
                "title": issue.title,
                "detail": safeDetail,
                "severity": issue.severity.rawValue
            ]
        }

        let timeMachinePayload: Any = {
            guard let tm = multi?.timeMachineStatus else { return NSNull() }
            let errorMessageObj: Any
            if let err = tm.errorMessage {
                errorMessageObj = redact ? "[REDACTED_ERROR]" : err
            } else {
                errorMessageObj = NSNull()
            }
            return [
                "isConfigured": tm.isConfigured,
                "destinationNames": redact ? tm.destinationNames.map { _ in "[REDACTED_DEST]" } : tm.destinationNames,
                "latestBackupTimestamp": tm.latestBackupTimestamp ?? NSNull(),
                "ageHours": tm.ageHours ?? NSNull(),
                "lastCheckedTimestamp": tm.lastCheckedTimestamp,
                "errorMessage": errorMessageObj
            ] as [String: Any]
        }()

        let baselinesSummary: [String: Any] = {
            let ds = stateSnapshot.getDriveState(key: snap.driveKey)
            return [
                "peakTemperatureCelsius": ds.peakTemperatureCelsius,
                "baselineUnsafeShutdowns": ds.baselineUnsafeShutdowns ?? NSNull(),
                "baselineErrorLogEntries": ds.baselineErrorLogEntries ?? NSNull(),
                "baselineBusErrors": ds.baselineBusErrors ?? NSNull(),
                "baselineBusResets": ds.baselineBusResets ?? NSNull(),
                "firstSeenTimestamp": ds.firstSeenTimestamp,
                "lastVerifyOk": ds.lastVerifyOk,
                "lastVerifyResult": ds.lastVerifyResult
            ]
        }()

        let recentActionsList: [[String: Any]] = stateSnapshot.recentActionExecutions.prefix(20).map { rec in
            [
                "timestamp": rec.timestamp,
                "ruleName": rec.ruleName,
                "actionType": rec.actionType.rawValue,
                "status": rec.status.rawValue,
                "driveKey": redact ? "[REDACTED_DRIVE]" : rec.driveKey,
                "triggerReason": redact ? "[REDACTED]" : rec.triggerReason,
                "outputDetail": redact ? "[REDACTED]" : rec.outputDetail
            ]
        }

        let resolvedBackup = multi?.timeMachineStatus
        let snapAdvice = snap.advice ?? DriveAdvice.make(snapshot: snap, backup: resolvedBackup, staleThresholdHours: cfg.timeMachineStaleWarningHours)

        let report: [String: Any] = [
            "reportVersion": kAppVersion,
            "redacted": redact,
            "timestamp": isoTimestampFormatter.string(from: Date()),
            "system": [
                "osVersion": osVersion,
                "hostName": hostName,
                "appVersion": "\(kAppVersion) (Build \(kAppBuildNumber))",
                "architecture": kAppArchShort
            ],
            "target": [
                "volumePath": maskPath(cfg.targetVolumePath ?? "auto"),
                "deviceQuery": scrubTokens(maskPath(cfg.targetDeviceQuery ?? "auto")),
                "targetMode": cfg.targetMode.rawValue,
                "monitorAllDisks": cfg.monitorAllDisks,
                "monitoredTargets": cfg.monitoredTargets.map { scrubTokens(maskPath($0)) }
            ],
            "monitoredFleet": (multi?.disks ?? [snap]).map { d in
                let dAdvice = d.advice ?? DriveAdvice.make(snapshot: d, backup: resolvedBackup, staleThresholdHours: cfg.timeMachineStaleWarningHours)
                return [
                    "driveKey": maskDriveKey(d.driveKey, d.serialNumber, d.bsdName),
                    "bsdName": d.bsdName,
                    "vendorName": d.vendorName,
                    "productName": d.productName,
                    "serialNumber": maskSerial(d.serialNumber),
                    "mountPoint": maskPath(d.mountPoint),
                    "overallSeverity": d.overallSeverity.rawValue,
                    "healthScore": d.healthScore,
                    "hasTemperature": d.hasTemperature,
                    "temperatureCelsius": d.temperatureCelsius,
                    "lifeRemainingPercent": d.lifeRemainingPercent,
                    "totalTerabytesWritten": d.totalTerabytesWritten,
                    "smartSourceType": d.smartSourceTypeFormatted,
                    "smartAvailability": d.smartAvailabilityLabel,
                    "canaryStatus": d.canaryStatus.rawValue,
                    "busErrorCount": d.busErrorCount,
                    "busResetCount": d.busResetCount,
                    "damagedExtentsCount": d.damagedExtents.count,
                    "rolling7dTBPerDay": Self.safeJSONDouble(d.rolling7dTerabytesWrittenPerDay),
                    "rolling30dTBPerDay": Self.safeJSONDouble(d.rolling30dTerabytesWrittenPerDay),
                    "wearForecast": Self.wearForecastJSON(d.effectiveWearForecast),
                    "p95WriteLatencyMs": Self.safeJSONDouble(d.p95WriteLatencyMs),
                    "p95TemperatureCelsius": d.p95TemperatureCelsius,
                    "isControllerUnresponsive": d.isControllerUnresponsive,
                    "issuesCount": d.issues.count,
                    "advice": dAdvice.map { Self.adviceItemJSON($0, driveKey: d.driveKey, serial: d.serialNumber, bsdName: d.bsdName, maskDriveKey: maskDriveKey, scrubTokens: scrubTokens, maskPath: maskPath) }
                ]
            },
            "fleetIssues": fleetIssuesList,
            "timeMachine": timeMachinePayload,
            "detectedDevices": detectedDevicesList,
            "hardware": [
                "productName": snap.productName,
                "vendorName": snap.vendorName,
                "bsdName": snap.bsdName,
                "interconnectType": snap.interconnectType,
                "isInternal": snap.isInternal,
                "isRotational": snap.isRotational,
                "rotationRateRpm": snap.rotationRateRpm,
                "serialNumber": maskSerial(snap.serialNumber),
                "linkSpeedBps": snap.linkSpeedBps,
                "linkSpeedFormatted": snap.linkSpeedFormatted
            ],
            "filesystem": [
                "isMounted": snap.isMounted,
                "mountPoint": maskPath(snap.mountPoint),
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
                "availability": snap.smartAvailabilityLabel,
                "hasTemperature": snap.hasTemperature,
                "temperatureCelsius": snap.temperatureCelsius,
                "temperatureKelvin": snap.temperatureKelvin,
                "peakTemperatureCelsius": snap.peakTemperatureCelsius,
                "warningTempThresholdC": snap.warningTempThresholdC,
                "criticalTempThresholdC": snap.criticalTempThresholdC,
                "lifeRemainingPercent": snap.lifeRemainingPercent,
                "percentageUsed": snap.percentageUsed,
                "availableSpare": snap.availableSpare,
                "availableSpareThreshold": snap.availableSpareThreshold,
                "dataUnitsWritten": snap.dataUnitsWritten,
                "dataUnitsRead": snap.dataUnitsRead,
                "totalTerabytesWritten": snap.totalTerabytesWritten,
                "totalTerabytesRead": snap.totalTerabytesRead,
                "dailyTerabytesWritten": Self.safeJSONDouble(snap.dailyTerabytesWritten),
                "estimatedRemainingLife": snap.effectiveWearForecast.formattedEstimate,
                "wearForecast": Self.wearForecastJSON(snap.effectiveWearForecast),
                "hostReadCommands": snap.hostReadCommands,
                "hostWriteCommands": snap.hostWriteCommands,
                "controllerBusyTime": snap.controllerBusyTime,
                "powerOnHours": snap.powerOnHours,
                "powerCycles": snap.powerCycles,
                "unsafeShutdowns": snap.unsafeShutdowns,
                "mediaErrors": snap.mediaErrors,
                "errorInfoLogEntries": snap.errorInfoLogEntries,
                "criticalWarning": snap.criticalWarning,
                "ataReallocatedSectors": snap.ataReallocatedSectors,
                "ataPendingSectors": snap.ataPendingSectors,
                "ataUncorrectableSectors": snap.ataUncorrectableSectors,
                "ataThresholdExceeded": snap.ataThresholdExceeded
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
                "status": snap.canaryStatus.rawValue,
                "statusLabel": snap.canaryStatus.displayLabel,
                "latencyMs": snap.canaryLatencyMs,
                "error": snap.canaryError
            ],
            "evaluation": [
                "overallSeverity": snap.overallSeverity.rawValue,
                "healthScore": snap.healthScore,
                "smartAvailability": snap.smartAvailabilityLabel,
                "backupCoverage": snapAdvice.first?.coverage.rawValue ?? BackupCoverageStatus.unknown.rawValue,
                "issues": snap.issues.map { [
                    "code": $0.code,
                    "title": $0.title,
                    "detail": maskPath($0.detail),
                    "severity": $0.severity.rawValue
                ]}
            ],
            "advice": snapAdvice.map { Self.adviceItemJSON($0, driveKey: snap.driveKey, serial: snap.serialNumber, bsdName: snap.bsdName, maskDriveKey: maskDriveKey, scrubTokens: scrubTokens, maskPath: maskPath) },
            "baselines": baselinesSummary,
            "recentActionExecutions": recentActionsList,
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
                "timeMachineStaleWarningHours": cfg.timeMachineStaleWarningHours,
                "dailyDigestHour": cfg.dailyDigestHour,
                "redactSerialsInExternalAlerts": cfg.redactSerialsInExternalAlerts,
                "telegramBotToken": ConfigManager.shared.resolvedTelegramBotToken.isEmpty ? "None" : "•••••••• (Protected)",
                "telegramChatId": ConfigManager.shared.resolvedTelegramChatId.isEmpty ? "None" : "•••••••• (Protected)",
                "webhookUrl": ConfigManager.shared.resolvedWebhookUrl.isEmpty ? "None" : "•••••••• (Protected)",
                "alertScriptPath": ConfigManager.shared.resolvedAlertScriptPath.isEmpty ? "None" : maskPath(ConfigManager.shared.resolvedAlertScriptPath)
            ],
            "damagedExtents": snap.damagedExtents.map { ext in
                [
                    "logicalOffset": ext.logicalOffset,
                    "physicalOffset": ext.physicalLbaOffset,
                    "length": ext.contiguousBytes,
                    "errorCode": ext.errorCode,
                    "filePath": maskPath(ext.filePath)
                ]
            },
            "busIntegrity": [
                "busErrorCount": snap.busErrorCount,
                "busResetCount": snap.busResetCount,
                "smartSourceType": snap.smartSourceTypeFormatted,
                "isControllerUnresponsive": snap.isControllerUnresponsive
            ],
            "rollingForecasts": [
                "rolling7dTBPerDay": Self.safeJSONDouble(snap.rolling7dTerabytesWrittenPerDay),
                "rolling30dTBPerDay": Self.safeJSONDouble(snap.rolling30dTerabytesWrittenPerDay),
                "p95WriteLatencyMs": Self.safeJSONDouble(snap.p95WriteLatencyMs),
                "p95TemperatureCelsius": snap.p95TemperatureCelsius,
                "wearForecast": Self.wearForecastJSON(snap.effectiveWearForecast)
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
                            "usedBytes": v.usedBytes,
                            "freeBytes": v.freeBytes,
                            "isEncrypted": v.isEncrypted
                        ] as [String: Any]
                    }
                ] as [String: Any]
            }(),
            "recentLogLines": recentLogLines
        ]
        return report
    }

    func exportDiagnosticReportJSON(snapshot: DiskHealthSnapshot? = nil, redact: Bool = false) -> String {
        let rep = Self.sanitizeJSONObject(generateDiagnosticReport(snapshot: snapshot, redact: redact))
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

    func saveDiagnosticReportToFile(at path: String? = nil, snapshot: DiskHealthSnapshot? = nil, redact: Bool = false) -> String? {
        let jsonStr = exportDiagnosticReportJSON(snapshot: snapshot, redact: redact)
        return writeTimestampedReport(
            content: jsonStr,
            explicitPath: path,
            filePrefix: "diagnostic_report",
            fileExtension: "json",
            label: "diagnostic report"
        )
    }

    func exportDiagnosticReportHTML(snapshot: DiskHealthSnapshot? = nil, redact: Bool = false) -> String {
        let snap = snapshot ?? DiskHealthMonitor.shared.currentSnapshot ?? DiskHealthMonitor.shared.evaluateHealth(forceCanary: true, allowNotifications: false, persistState: false)
        let multi: MultiDiskHealthSnapshot? = (snapshot != nil)
            ? DiskHealthMonitor.shared.currentMultiSnapshot
            : (DiskHealthMonitor.shared.currentMultiSnapshot ?? DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false, persistState: false))
        let esc = DiagnosticExporter.escapeHTML
        let maskSerial: (String) -> String = { s in
            if redact && !s.isEmpty { return "[REDACTED_SERIAL]" }
            return s.isEmpty ? "N/A" : s
        }
        let maskPath: (String) -> String = { p in
            redact ? Self.redactUserPaths(p) : p
        }
        let wf = snap.effectiveWearForecast
        let safe7dTBW = Self.safeJSONDouble(snap.rolling7dTerabytesWrittenPerDay)
        let safe30dTBW = Self.safeJSONDouble(snap.rolling30dTerabytesWrittenPerDay)
        let safeP95WriteLat = Self.safeJSONDouble(snap.p95WriteLatencyMs)
        let canarySummaryHTML: String = {
            switch snap.canaryStatus {
            case .ok:
                return String(format: "PASSED (%.2f ms)", snap.canaryLatencyMs)
            case .fallbackReadDir:
                return String(format: "Read-Only Dir Probe (%.2f ms)", snap.canaryLatencyMs)
            case .disabled, .skippedReadOnly, .skippedSleep, .skippedBusy, .skippedRotational:
                return esc(snap.canaryStatus.displayLabel)
            case .failed:
                return "FAILED (\(esc(snap.canaryError)))"
            }
        }()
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
                  <td><code>\(esc(d.mountPoint.isEmpty ? "Unmounted" : maskPath(d.mountPoint)))</code></td>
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
            issuesRows = "<tr><td colspan='3' style='color:#10b981;font-weight:600;'>✅ All 16 hardware, thermal, and filesystem health checks passed.</td></tr>"
        } else {
            for issue in snap.issues {
                issuesRows += "<tr><td><b>\(esc(issue.severity.rawValue))</b></td><td><code>\(esc(issue.code))</code></td><td><b>\(esc(issue.title))</b>: \(esc(maskPath(issue.detail)))</td></tr>"
            }
        }

        let adviceItems = snap.advice ?? DriveAdvice.make(
            snapshot: snap,
            backup: multi?.timeMachineStatus,
            staleThresholdHours: ConfigManager.shared.currentConfig.timeMachineStaleWarningHours
        )
        let backupSummaryHTML: String = {
            if let be = adviceItems.first?.backupEvidence {
                return "<p><b>Backup Evidence:</b> \(esc(maskPath(be.summary))) • <b>Coverage:</b> <code>\(esc(be.coverage.displayLabel))</code></p>"
            }
            return "<p><b>Backup Evidence:</b> Unknown</p>"
        }()
        var adviceRows = ""
        for item in adviceItems {
            let codesHTML = item.sourceCodes.isEmpty
                ? "<span style='color:#94a3b8;'>—</span>"
                : item.sourceCodes.map { "<code>\(esc($0))</code>" }.joined(separator: " ")
            adviceRows += """
            <tr>
              <td><b>\(esc(item.priority.displayLabel))</b></td>
              <td><b>\(esc(item.action.displayLabel))</b></td>
              <td><b>\(esc(maskPath(item.title)))</b><br>\(esc(maskPath(item.reason)))<br><span style='color:#94a3b8;'>Evidence: \(esc(maskPath(item.evidence)))</span><br><span style='color:#94a3b8;'>Uncertainty: \(esc(maskPath(item.uncertainty)))</span></td>
              <td>\(codesHTML)</td>
              <td>\(esc(item.confidence.displayLabel))</td>
            </tr>
            """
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
                extRows += "<tr><td><code>\(esc(maskPath(ext.filePath)))</code></td><td>\(ext.logicalOffset)</td><td><code>0x\(String(ext.physicalLbaOffset, radix: 16))</code></td><td>\(ext.contiguousBytes) B</td><td>errno \(ext.errorCode)</td></tr>\n"
            }
            damagedExtentsSection = """
            <div class="card">
              <h2>5. Pinpointed Bad Extents (Physical LBA Mapping)</h2>
              <table>
                <tr><th>File Path</th><th>Logical Offset</th><th>Physical Byte Offset</th><th>Length</th><th>Error</th></tr>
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
          th { color: #94a3b8; }
          .kv-table th { width: 32%; }
          code { background: #0f172a; padding: 2px 6px; border-radius: 4px; color: #38bdf8; }
          @media print {
            body { background: #fff !important; color: #111 !important; }
            .card { background: #fff !important; border-color: #cbd5e1 !important; }
            h1, h2, p, td { color: #111 !important; }
            th { color: #334155 !important; }
            code { background: #f1f5f9 !important; color: #0f172a !important; }
            th, td { border-bottom-color: #cbd5e1 !important; }
          }
        </style>
        </head>
        <body>
          <div class="card">
            <h1>Universal Disk Health &amp; RMA Report</h1>
            <p>Generated: <code>\(esc(snap.formattedTime))</code> • Architecture: <code>\(esc(kAppArchitecture))</code> • Version: <code>v\(esc(kAppVersion))</code>\(redact ? " • <b>REDACTED</b>" : "")</p>
            <span class="badge">\(esc(snap.overallSeverity.rawValue)) — Score: \(snap.healthScore)/100</span>
          </div>
          \(fleetSection)
          <div class="card">
            <h2>1. Hardware &amp; Interconnect Identity</h2>
            <table class="kv-table">
              <tr><th>Device Model</th><td>\(esc(snap.vendorName)) \(esc(snap.productName)) (Rev: \(esc(snap.productRevision.isEmpty ? "N/A" : snap.productRevision)))</td></tr>
              <tr><th>Serial Number</th><td><code>\(esc(maskSerial(snap.serialNumber)))</code></td></tr>
              <tr><th>BSD Identifier &amp; Bus</th><td><code>\(esc(snap.bsdName.isEmpty ? "offline" : snap.bsdName))</code> • \(esc(snap.interconnectType)) (\(esc(snap.linkSpeedFormatted)))</td></tr>
              <tr><th>Volume Mount &amp; Capacity</th><td>\(snap.isMounted ? "<code>\(esc(maskPath(snap.mountPoint)))</code> (\(esc(snap.filesystemType)), \(snap.isReadOnly ? "Read-Only" : "R/W")) — \(formatBytes(snap.usedBytes)) used / \(formatBytes(snap.freeBytes)) available (Purgeable: \(formatBytes(snap.purgeableBytes)))" : "UNMOUNTED")</td></tr>
            </table>
          </div>
          <div class="card">
            <h2>2. NVMe S.M.A.R.T. &amp; Kernel Driver Telemetry</h2>
            <table class="kv-table">
              <tr><th>SMART Availability</th><td><code>\(esc(snap.smartAvailabilityLabel))</code></td></tr>
              <tr><th>Temperature</th><td>\(snap.hasTemperature ? (snap.smartValid ? "\(snap.temperatureCelsius)°C (Peak: \(snap.peakTemperatureCelsius)°C)" : "\(snap.temperatureCelsius)°C (Die Sensor)") : "N/A")</td></tr>
              <tr><th>SSD Wear &amp; Available Spare</th><td>\(snap.smartValid ? "\(snap.lifeRemainingPercent)% Life Remaining (Used: \(snap.percentageUsed)%, Available Spare: \(snap.availableSpare)% / Thresh: \(snap.availableSpareThreshold)%)" : "N/A")</td></tr>
              <tr><th>Lifetime Data Read / Written</th><td>\(snap.smartValid ? String(format: "%.2f TB Written (TBW) / %.2f TB Read", snap.totalTerabytesWritten, snap.totalTerabytesRead) : "N/A")</td></tr>
              <tr><th>Power Cycles / Hours / Unsafe</th><td>\(snap.smartValid ? "Cycles: \(snap.powerCycles) • POH: \(snap.powerOnHours)h • Unsafe Shutdowns: \(snap.unsafeShutdowns)" : "N/A")</td></tr>
              <tr><th>Media &amp; Driver I/O Errors</th><td>Media Errors: \(snap.mediaErrors) • Driver Errors: \(snap.errorsRead) R / \(snap.errorsWritten) W • Retries: \(snap.retriesRead) R / \(snap.retriesWritten) W</td></tr>
              <tr><th>Active Canary &amp; FS Verification</th><td>Canary: \(canarySummaryHTML) • Verify: \(esc(snap.lastVerifyResult))</td></tr>
            </table>
          </div>
          <div class="card">
            <h2>3. Bus Signal Integrity &amp; Endurance Forecasts</h2>
            <table class="kv-table">
              <tr><th>SMART Source Type</th><td>\(esc(snap.smartSourceTypeFormatted))</td></tr>
              <tr><th>Bus PHY Errors &amp; Resets</th><td>PHY Errors: \(snap.busErrorCount) • Resets: \(snap.busResetCount) • Controller Unresponsive: \(snap.isControllerUnresponsive ? "YES" : "NO")</td></tr>
              <tr><th>Recent TBW Burn (7d / 30d)</th><td>7-Day: \(String(format: "%.3f TB/day", safe7dTBW)) • 30-Day: \(String(format: "%.3f TB/day", safe30dTBW))</td></tr>
              <tr><th>Qualified Wear Forecast</th><td>\(esc(wf.qualifiedDisplaySummary))</td></tr>
              <tr><th>Wear Forecast Evidence</th><td>\(esc(wf.evidenceLabel)) • Confidence: \(esc(wf.confidence.displayLabel)) • Status: \(esc(wf.status.displayLabel))</td></tr>
              <tr><th>Bounded p95 Operating Metrics</th><td>Write Latency: \(String(format: "%.2f ms", safeP95WriteLat)) • Temperature: \(snap.p95TemperatureCelsius)°C</td></tr>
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
          <div class="card">
            <h2>7. Backup Coverage &amp; Recommended Next Actions</h2>
            \(backupSummaryHTML)
            <table>
              <tr><th>Priority</th><th>Next Action</th><th>Finding, Evidence &amp; Uncertainty</th><th>Codes</th><th>Confidence</th></tr>
              \(adviceRows)
            </table>
          </div>
        </body>
        </html>
        """
    }

    func saveDiagnosticReportHTMLToFile(at path: String? = nil, snapshot: DiskHealthSnapshot? = nil, redact: Bool = false) -> String? {
        let htmlStr = exportDiagnosticReportHTML(snapshot: snapshot, redact: redact)
        return writeTimestampedReport(
            content: htmlStr,
            explicitPath: path,
            filePrefix: "health_report",
            fileExtension: "html",
            label: "HTML health report"
        )
    }
}
