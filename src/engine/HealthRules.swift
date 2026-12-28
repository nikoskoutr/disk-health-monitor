// ============================================================================
// File: HealthRules.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Pure functional domain health rules evaluating storage reliability,
//          SMART metrics, thermal boundaries, driver latency, and canary I/O.
// Concurrency: Thread-safe, side-effect-free Sendable value types.
// ============================================================================

import Foundation

// MARK: - Health Evaluation Context & Outcome

/// Immutable snapshot of telemetry and environmental context passed to each HealthRule.
struct HealthEvaluationContext: Sendable {
    let nowTs: TimeInterval
    let config: DiskHealthConfig
    let hardware: DiskHardwareMetrics
    let linkSpeedFormatted: String
    let interconnect: String
    let mountToInspect: String
    let filesystem: FilesystemMountMetrics
    let subpathsStatus: [String: Bool]
    let canaryOk: Bool
    let canaryLatencyMs: Double
    let canaryError: String
    let avgReadLatMs: Double
    let avgWriteLatMs: Double
    var hasIntervalReadLatency: Bool = true
    var hasIntervalWriteLatency: Bool = true
    let inWakeGrace: Bool
    let hostThermalState: ProcessInfo.ThermalState
    var driveState: DriveBaselineState
    var recentTemperatureSamples: [(timestamp: TimeInterval, tempC: Int)]
    var apfsContainer: ApfsContainerFleetMetrics? = nil
    var isControllerUnresponsive: Bool = false
    var driveKey: String = ""
    var damagedExtents: [DamagedPhysicalExtent] = []
    var acknowledgedFaults: [String: UInt64] = [:]
}

struct HealthRuleOutcome: Sendable {
    var issues: [HealthIssue] = []
    var scorePenalty: Int = 0
    var updatedTemperatureSamples: [(timestamp: TimeInterval, tempC: Int)]? = nil
    var healVerifyFailureToSkipped: Bool = false
    var logMessages: [String] = []
}

protocol HealthRule: Sendable {
    var ruleId: String { get }
    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome
}

// MARK: - Rule 1: Hardware Presence

struct HardwarePresenceRule: HealthRule {
    let ruleId = "HardwarePresence"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard !context.hardware.found else { return outcome }

        if context.inWakeGrace {
            outcome.logMessages.append("Hardware presence not confirmed during wake grace period (8s); suppressing false alert.")
        } else {
            outcome.issues.append(HealthIssue(
                code: "HW_DISCONNECTED",
                severity: .critical,
                title: "Storage Hardware Disconnected",
                detail: "Target device was not detected on macOS IOKit storage buses."
            ))
            outcome.scorePenalty = 60
        }
        return outcome
    }
}

// MARK: - Rule 2: Volume Mount & Read-Only

struct VolumeMountAndReadOnlyRule: HealthRule {
    let ruleId = "VolumeMountAndReadOnly"

    static let naturallyReadOnlyFsTypes: Set<String> = [
        "ntfs", "cd9660", "udf", "iso9660", "cdda", "webdav", "devfs", "autofs"
    ]

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()

        if !context.mountToInspect.isEmpty && !context.filesystem.isMounted {
            if context.inWakeGrace {
                outcome.logMessages.append("Volume unmounted status during wake grace period (8s); suppressing false alert.")
            } else {
                outcome.issues.append(HealthIssue(
                    code: "VOLUME_UNMOUNTED",
                    severity: .critical,
                    title: "Volume Unmounted",
                    detail: "Volume \(context.mountToInspect) is not mounted."
                ))
                outcome.scorePenalty += 50
            }
        } else if context.filesystem.isMounted {
            // Read-Only Mount (excluding sealed macOS root filesystem "/")
            // Only flag VOLUME_READONLY when a previously writable volume transitioned to read-only,
            // preventing false CRITICAL alerts on Time Machine backup volumes or locked SD cards.
            if context.filesystem.isReadOnly && context.filesystem.mountPoint != "/" {
                let fsType = context.filesystem.filesystemType.lowercased()
                let isNaturallyReadOnly = Self.naturallyReadOnlyFsTypes.contains(fsType)
                if !isNaturallyReadOnly && context.driveState.wasWritable == true {
                    outcome.issues.append(HealthIssue(
                        code: "VOLUME_READONLY",
                        severity: .critical,
                        title: "Volume Mounted Read-Only",
                        detail: "Volume \(context.filesystem.mountPoint) transitioned from read-write to read-only mode (filesystem journal fault or hardware protection)."
                    ))
                    outcome.scorePenalty += 45
                }
            }
        }
        return outcome
    }
}

// MARK: - Rule 3: Required Subpaths

struct RequiredSubpathsRule: HealthRule {
    let ruleId = "RequiredSubpaths"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.filesystem.isMounted,
              context.filesystem.totalBytes > 0,
              !context.isControllerUnresponsive else { return outcome }

        for (subpath, exists) in context.subpathsStatus {
            if !exists {
                outcome.issues.append(HealthIssue(
                    code: "REQUIRED_PATH_MISSING",
                    severity: .critical,
                    title: "Required Subpath Inaccessible",
                    detail: "Configured path '\(subpath)' on \(context.filesystem.mountPoint) could not be accessed."
                ))
                outcome.scorePenalty += 35
            }
        }
        return outcome
    }
}

// MARK: - Rule 4: Active Canary Probe

struct CanaryProbeRule: HealthRule {
    let ruleId = "CanaryProbe"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        if context.isControllerUnresponsive {
            return outcome // Suppressed: ControllerQuarantineRule (-55) already accounts for hung controller circuit-open state.
        }
        guard context.filesystem.isMounted && context.config.enableActiveCanary else { return outcome }

        if context.inWakeGrace {
            if !context.canaryOk || context.canaryLatencyMs > 300.0 {
                outcome.logMessages.append("Canary probe issue suppressed during wake grace period (8s).")
            }
        } else if !context.canaryOk {
            if context.canaryError.contains("CIRCUIT_OPEN") ||
               context.canaryError.contains("TIMEOUT") ||
               context.canaryError.contains("CONTROLLER_") ||
               context.isControllerUnresponsive {
                // Handled specifically by ControllerQuarantineRule (CONC-03)
            } else {
                outcome.issues.append(HealthIssue(
                    code: "CANARY_IO_FAILED",
                    severity: .critical,
                    title: "Filesystem Canary Probe Failed",
                    detail: "Canary write/sync/read probe on \(context.filesystem.mountPoint) failed: \(context.canaryError)"
                ))
                outcome.scorePenalty += 40
            }
        } else if context.canaryLatencyMs > 300.0 {
            outcome.issues.append(HealthIssue(
                code: "CANARY_HIGH_LATENCY",
                severity: .warning,
                title: "High Filesystem Latency",
                detail: String(format: "Canary probe took %.1f ms (> 300 ms).", context.canaryLatencyMs)
            ))
            outcome.scorePenalty += 10
        }
        return outcome
    }
}

// MARK: - Rule 5: Free Space

struct DiskSpaceRule: HealthRule {
    let ruleId = "DiskSpace"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.filesystem.isMounted,
              context.filesystem.totalBytes > 0,
              !context.isControllerUnresponsive else { return outcome }

        let freeGB = Double(context.filesystem.freeBytes) / 1_000_000_000.0
        let totalGB = Double(context.filesystem.totalBytes) / 1_000_000_000.0
        let cfg = context.config
        let effectiveCriticalGB = totalGB > 0 ? min(cfg.minFreeSpaceCriticalGB, totalGB * 0.05) : cfg.minFreeSpaceCriticalGB
        let effectiveWarningGB = totalGB > 0 ? min(cfg.minFreeSpaceWarningGB, totalGB * 0.10) : cfg.minFreeSpaceWarningGB
        let wasSpaceUnhealthy: Bool
        if !context.driveState.activeIssueCodes.isEmpty {
            wasSpaceUnhealthy = context.driveState.activeIssueCodes.contains("DISK_SPACE_WARNING") ||
                                context.driveState.activeIssueCodes.contains("DISK_SPACE_CRITICAL")
        } else {
            wasSpaceUnhealthy = context.driveState.lastOverallSeverity != HealthSeverity.healthy.rawValue
        }
        let effectiveWarnPercent = wasSpaceUnhealthy ? max(10.0, cfg.diskUsedWarningPercent - 1.5) : cfg.diskUsedWarningPercent

        if context.filesystem.usedPercent >= cfg.diskUsedCriticalPercent || freeGB < effectiveCriticalGB {
            outcome.issues.append(HealthIssue(
                code: "DISK_SPACE_CRITICAL",
                severity: .critical,
                title: "Critically Low Disk Space",
                detail: String(format: "Only %.1f GB free (%.1f%% used on %@).", freeGB, context.filesystem.usedPercent, context.filesystem.mountPoint)
            ))
            outcome.scorePenalty += 25
        } else if context.filesystem.usedPercent >= effectiveWarnPercent || freeGB < effectiveWarningGB {
            outcome.issues.append(HealthIssue(
                code: "DISK_SPACE_WARNING",
                severity: .warning,
                title: "Low Disk Space Warning",
                detail: String(format: "%.1f GB free (%.1f%% used on %@).", freeGB, context.filesystem.usedPercent, context.filesystem.mountPoint)
            ))
            outcome.scorePenalty += 10
        }
        return outcome
    }
}

// MARK: - Rule 6: USB Link Speed

struct UsbLinkSpeedRule: HealthRule {
    let ruleId = "UsbLinkSpeed"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        let cfg = context.config
        let hw = context.hardware

        let isUsbOrThunderbolt = context.interconnect.lowercased().contains("usb") || context.interconnect.lowercased().contains("thunderbolt")
        if hw.found && isUsbOrThunderbolt && cfg.minExpectedUsbSpeedBps > 0 && hw.linkSpeedBps > 0 && hw.linkSpeedBps < cfg.minExpectedUsbSpeedBps {
            outcome.issues.append(HealthIssue(
                code: "USB_LINK_DEGRADED",
                severity: .warning,
                title: "Link Speed Degraded",
                detail: "Drive negotiated at \(context.linkSpeedFormatted) instead of expected \(formatLinkSpeed(cfg.minExpectedUsbSpeedBps, interconnect: context.interconnect)). Check cable or port."
            ))
            outcome.scorePenalty += 15
        }
        return outcome
    }
}

// MARK: - Rule 7: NVMe Critical Warning Byte

struct NVMeCriticalWarningRule: HealthRule {
    let ruleId = "NVMeCriticalWarning"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.hardware.smartValid, context.hardware.smartSourceType != 2 else { return outcome }

        if context.hardware.criticalWarning != 0 {
            outcome.issues.append(HealthIssue(
                code: "SMART_CRITICAL_WARNING",
                severity: .critical,
                title: "NVMe S.M.A.R.T. Critical Warning",
                detail: String(format: "NVMe controller reported CRITICAL_WARNING = 0x%02X.", context.hardware.criticalWarning)
            ))
            outcome.scorePenalty += 50
        }
        return outcome
    }
}

// MARK: - Rule 8: Temperature & Thermal Spike

struct ThermalAndSpikeRule: HealthRule {
    let ruleId = "ThermalAndSpike"

    static func evaluateThermalSpike(
        samples: [(timestamp: TimeInterval, tempC: Int)],
        currentTempC: Int,
        nowTs: TimeInterval,
        tempWarningCelsius: Int = 58
    ) -> (updatedSamples: [(timestamp: TimeInterval, tempC: Int)], issue: HealthIssue?, scorePenalty: Int) {
        var window = samples.filter { (nowTs - $0.timestamp) <= 180.0 && $0.timestamp <= nowTs }
        if let last = window.last, (nowTs - last.timestamp) < 2.0 && last.tempC == currentTempC {
            // Avoid unbounded sample growth when evaluateHealth is invoked multiple times per second
        } else {
            window.append((timestamp: nowTs, tempC: currentTempC))
        }
        guard let minSample = window.min(by: { $0.tempC < $1.tempC }) else {
            return (window, nil, 0)
        }
        let delta = currentTempC - minSample.tempC
        let dt = max(1.0, nowTs - minSample.timestamp)
        // Require a realistic warm floor (>= max(50C, warn - 8)) so normal cold-plug NVMe warmup (e.g. 25C->46C) does not false-trigger
        let spikeTempFloor = max(50, tempWarningCelsius - 8)
        if delta >= 8 && currentTempC >= spikeTempFloor {
            let ratePerMin = Double(delta) / (dt / 60.0)
            let issue = HealthIssue(
                code: "TEMP_RAPID_RISE",
                severity: .warning,
                title: "Rapid Temperature Spike Detected",
                detail: String(format: "Drive temperature rose +%d°C in %.0fs (+%.1f°C/min to %d°C).", delta, dt, ratePerMin, currentTempC)
            )
            return (window, issue, 10)
        }
        return (window, nil, 0)
    }

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.hardware.smartValid || context.hardware.temperatureValid || context.hardware.temperatureCelsius > 0 else { return outcome }

        let tempC = Int(context.hardware.temperatureCelsius)
        let cfg = context.config
        let wasTempUnhealthy: Bool
        if !context.driveState.activeIssueCodes.isEmpty {
            wasTempUnhealthy = context.driveState.activeIssueCodes.contains("TEMP_WARNING") ||
                               context.driveState.activeIssueCodes.contains("TEMP_CRITICAL")
        } else {
            wasTempUnhealthy = context.driveState.lastOverallSeverity != HealthSeverity.healthy.rawValue
        }
        let effectiveWarnTemp = wasTempUnhealthy ? (cfg.tempWarningCelsius - 2) : cfg.tempWarningCelsius

        if tempC >= cfg.tempCriticalCelsius {
            outcome.issues.append(HealthIssue(
                code: "TEMP_CRITICAL",
                severity: .critical,
                title: "Drive Overheating (Critical)",
                detail: "Temperature is \(tempC)°C (>= \(cfg.tempCriticalCelsius)°C thermal damage threshold)."
            ))
            outcome.scorePenalty += 35
        } else if tempC >= effectiveWarnTemp {
            let thresholdNote = (effectiveWarnTemp < cfg.tempWarningCelsius && tempC < cfg.tempWarningCelsius)
                ? "hysteresis recovery threshold \(effectiveWarnTemp)°C, warning \(cfg.tempWarningCelsius)°C"
                : ">= \(cfg.tempWarningCelsius)°C warning threshold"
            outcome.issues.append(HealthIssue(
                code: "TEMP_WARNING",
                severity: .warning,
                title: "Elevated Drive Temperature",
                detail: "Temperature is \(tempC)°C (\(thresholdNote))."
            ))
            outcome.scorePenalty += 15
        }

        if !context.inWakeGrace && (context.hardware.temperatureValid || tempC > 0) {
            let (updatedSamples, spikeIssue, spikePenalty) = ThermalAndSpikeRule.evaluateThermalSpike(
                samples: context.recentTemperatureSamples,
                currentTempC: tempC,
                nowTs: context.nowTs,
                tempWarningCelsius: cfg.tempWarningCelsius
            )
            outcome.updatedTemperatureSamples = updatedSamples
            if let spikeIssue = spikeIssue {
                outcome.issues.append(spikeIssue)
                outcome.scorePenalty += spikePenalty
            }
        }
        return outcome
    }
}

// MARK: - Rule 9: Endurance & Available Spare

struct EnduranceAndSpareRule: HealthRule {
    let ruleId = "EnduranceAndSpare"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        // NVMe Available Spare & Percentage Used are NVMe-specific Log Page 02h fields;
        // SATA/ATA drives (smartSourceType == 2) report 0 here and must not falsely trigger SPARE_CRITICAL.
        guard context.hardware.smartValid, context.hardware.smartSourceType != 2 else { return outcome }

        let hw = context.hardware
        let spareThresh = Int(hw.availableSpareThreshold)
        let isSpareDepleted = (spareThresh <= 50 && hw.availableSpare <= hw.availableSpareThreshold) || hw.availableSpare < 10

        if isSpareDepleted {
            outcome.issues.append(HealthIssue(
                code: "SPARE_CRITICAL",
                severity: .critical,
                title: "Available Spare Blocks Depleted",
                detail: "Available spare (\(hw.availableSpare)%) is at or below threshold (\(hw.availableSpareThreshold)%)."
            ))
            outcome.scorePenalty += 40
        } else if hw.availableSpare < 25 {
            outcome.issues.append(HealthIssue(
                code: "SPARE_WARNING",
                severity: .warning,
                title: "Available Spare Blocks Low",
                detail: "Available spare blocks dropped to \(hw.availableSpare)%."
            ))
            outcome.scorePenalty += 15
        }

        if hw.percentageUsed >= 95 {
            outcome.issues.append(HealthIssue(
                code: "WEAR_CRITICAL",
                severity: .critical,
                title: "SSD Lifespan Critical",
                detail: "Percentage Used is \(hw.percentageUsed)% (only \(max(0, 100 - Int(hw.percentageUsed)))% life remaining)."
            ))
            outcome.scorePenalty += 30
        } else if hw.percentageUsed >= 80 {
            outcome.issues.append(HealthIssue(
                code: "WEAR_WARNING",
                severity: .warning,
                title: "SSD Wear Level High",
                detail: "NVMe Percentage Used has reached \(hw.percentageUsed)%."
            ))
            outcome.scorePenalty += 10
        }

        return outcome
    }
}

// MARK: - Rule 10: SMART Integrity & Shutdowns

struct SMARTIntegrityAndShutdownRule: HealthRule {
    let ruleId = "SMARTIntegrityAndShutdown"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.hardware.smartValid else { return outcome }

        let hw = context.hardware
        let driveState = context.driveState

        if hw.smartSourceType == 2 {
            // Dedicated Native SATA/ATA SMART rules (HDD-appropriate semantics)
            if hw.ataThresholdExceeded {
                outcome.issues.append(HealthIssue(
                    code: "ATA_SMART_FAILED",
                    severity: .critical,
                    title: "ATA S.M.A.R.T. Threshold Exceeded",
                    detail: "Drive firmware reported a failing S.M.A.R.T. status (SMARTReturnStatus threshold exceeded). Replace drive immediately."
                ))
                outcome.scorePenalty += 60
            }
            if hw.ataPendingSectors > 0 || hw.ataUncorrectableSectors > 0 {
                outcome.issues.append(HealthIssue(
                    code: "ATA_PENDING_UNCORRECTABLE",
                    severity: .critical,
                    title: "ATA Pending / Uncorrectable Sectors Detected",
                    detail: "Drive reported \(hw.ataPendingSectors) pending and \(hw.ataUncorrectableSectors) offline uncorrectable sector(s)."
                ))
                outcome.scorePenalty += 50
            }
            if hw.ataReallocatedSectors > 0 {
                let baseRealloc = driveState.baselineAtaReallocatedSectors ?? hw.ataReallocatedSectors
                if hw.ataReallocatedSectors > baseRealloc {
                    outcome.issues.append(HealthIssue(
                        code: "ATA_REALLOCATED_SECTORS",
                        severity: .critical,
                        title: "ATA Reallocated Sectors Increasing",
                        detail: "Reallocated sector count increased from \(baseRealloc) to \(hw.ataReallocatedSectors)."
                    ))
                    outcome.scorePenalty += 45
                } else {
                    outcome.issues.append(HealthIssue(
                        code: "ATA_REALLOCATED_SECTORS",
                        severity: .warning,
                        title: "Historical ATA Reallocated Sectors",
                        detail: "Drive has \(hw.ataReallocatedSectors) stable historical reallocated sector(s)."
                    ))
                    outcome.scorePenalty += 15
                }
            }
            return outcome
        }

        if hw.mediaErrors > (driveState.baselineMediaErrors ?? 0) {
            let ackKey = "\(context.driveKey):MEDIA_ERRORS"
            if let ackCount = context.acknowledgedFaults[ackKey], hw.mediaErrors <= ackCount {
                outcome.issues.append(HealthIssue(
                    code: "MEDIA_ERRORS",
                    severity: .warning,
                    title: "NVMe Media / Data Integrity Errors (Acknowledged)",
                    detail: "Drive has \(hw.mediaErrors) permanent media/data integrity error(s) (Acknowledged at \(ackCount); re-escalates to CRITICAL on any increase)."
                ))
                outcome.scorePenalty += 15
            } else {
                outcome.issues.append(HealthIssue(
                    code: "MEDIA_ERRORS",
                    severity: .critical,
                    title: "NVMe Media / Data Integrity Errors",
                    detail: "Drive reported \(hw.mediaErrors) media/data integrity errors (baseline: \(driveState.baselineMediaErrors ?? 0))."
                ))
                outcome.scorePenalty += 45
            }
        }

        if let baseErr = driveState.baselineErrorLogEntries, hw.errorInfoLogEntries > baseErr {
            let errDelta = hw.errorInfoLogEntries - baseErr
            // Apple Silicon internal ANS2 controllers increment errorInfoLogEntries during routine telemetry
            // even when mediaErrors == 0 and criticalWarning == 0. Require >= 5 delta on healthy internal drives.
            let isHealthyInternal = hw.isInternal && hw.mediaErrors == 0 && hw.criticalWarning == 0
            if !isHealthyInternal || errDelta >= 5 {
                outcome.issues.append(HealthIssue(
                    code: "ERROR_LOG_INCREASED",
                    severity: .warning,
                    title: "NVMe Error Log Entries Increased",
                    detail: "Error log count increased from \(baseErr) to \(hw.errorInfoLogEntries)."
                ))
                outcome.scorePenalty += 15
            }
        }

        if let baseUnsafe = driveState.baselineUnsafeShutdowns, hw.unsafeShutdowns > baseUnsafe {
            let delta = hw.unsafeShutdowns - baseUnsafe
            outcome.issues.append(HealthIssue(
                code: "NEW_UNSAFE_SHUTDOWN",
                severity: .warning,
                title: "Unexpected Disconnect / Unsafe Shutdown",
                detail: "Unsafe shutdown counter increased by +\(delta) (from \(baseUnsafe) to \(hw.unsafeShutdowns))."
            ))
            outcome.scorePenalty += 15
        }

        return outcome
    }
}

// MARK: - Rule 11: Driver Stats & Latency

struct DriverStatsAndLatencyRule: HealthRule {
    let ruleId = "DriverStatsAndLatency"

    static func evaluateDriverLatency(
        statsValid: Bool,
        operationsRead: UInt64,
        operationsWritten: UInt64,
        avgReadLatMs: Double,
        avgWriteLatMs: Double,
        isRotational: Bool = false
    ) -> (issue: HealthIssue?, scorePenalty: Int) {
        guard statsValid else { return (nil, 0) }
        let warnMs = isRotational ? 150.0 : 50.0
        let critMs = isRotational ? 400.0 : 200.0
        let maxAvgLatMs = max(
            operationsRead >= 100 ? avgReadLatMs : 0.0,
            operationsWritten >= 100 ? avgWriteLatMs : 0.0
        )
        if maxAvgLatMs > critMs {
            return (HealthIssue(
                code: "IO_LATENCY_CRITICAL",
                severity: .critical,
                title: "Critical Storage I/O Latency",
                detail: String(format: "Average driver latency is %.1f ms R / %.1f ms W (> %.0f ms).", avgReadLatMs, avgWriteLatMs, critMs)
            ), 25)
        } else if maxAvgLatMs > warnMs {
            return (HealthIssue(
                code: "IO_LATENCY_WARNING",
                severity: .warning,
                title: "Elevated Storage I/O Latency",
                detail: String(format: "Average driver latency is %.1f ms R / %.1f ms W (> %.0f ms).", avgReadLatMs, avgWriteLatMs, warnMs)
            ), 10)
        }
        return (nil, 0)
    }

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.hardware.statsValid else { return outcome }

        let hw = context.hardware
        let driveState = context.driveState

        if hw.errorsRead > (driveState.baselineIoReadErrors ?? 0) || hw.errorsWritten > (driveState.baselineIoWriteErrors ?? 0) {
            outcome.issues.append(HealthIssue(
                code: "IO_DRIVER_ERRORS",
                severity: .critical,
                title: "Storage Driver I/O Errors",
                detail: "macOS driver recorded \(hw.errorsRead) Read errors and \(hw.errorsWritten) Write errors."
            ))
            outcome.scorePenalty += 40
        }

        if hw.retriesRead > (driveState.baselineIoReadRetries ?? 0) || hw.retriesWritten > (driveState.baselineIoWriteRetries ?? 0) {
            outcome.issues.append(HealthIssue(
                code: "IO_DRIVER_RETRIES",
                severity: .warning,
                title: "Storage Driver Retries Detected",
                detail: "macOS driver recorded \(hw.retriesRead) Read retries and \(hw.retriesWritten) Write retries."
            ))
            outcome.scorePenalty += 10
        }

        let (latIssue, latPenalty) = DriverStatsAndLatencyRule.evaluateDriverLatency(
            statsValid: hw.statsValid,
            operationsRead: context.hasIntervalReadLatency ? hw.operationsRead : 0,
            operationsWritten: context.hasIntervalWriteLatency ? hw.operationsWritten : 0,
            avgReadLatMs: context.hasIntervalReadLatency ? context.avgReadLatMs : 0.0,
            avgWriteLatMs: context.hasIntervalWriteLatency ? context.avgWriteLatMs : 0.0,
            isRotational: hw.isRotational
        )
        if let issue = latIssue {
            outcome.issues.append(issue)
            outcome.scorePenalty += latPenalty
        }

        return outcome
    }
}

// MARK: - Rule 12: Host Thermal & Volume Verify Status

struct HostThermalAndVerifyRule: HealthRule {
    let ruleId = "HostThermalAndVerify"

    static func evaluateHostThermal(thermalState: ProcessInfo.ThermalState) -> (issue: HealthIssue?, scorePenalty: Int) {
        if thermalState == .critical {
            return (HealthIssue(
                code: "HOST_THERMAL_CRITICAL",
                severity: .warning,
                title: "Host Mac Thermal Throttling",
                detail: "macOS reported critical system thermal pressure; storage controller may throttle."
            ), 10)
        }
        return (nil, 0)
    }

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()

        // Note: HOST_THERMAL_CRITICAL is evaluated once at the fleet level by FleetHealthRulePipeline
        // so multi-drive Macs do not duplicate host CPU thermal warnings on every drive.

        if !context.driveState.lastVerifyOk {
            if VolumeVerifierService.isNonCorruptionVerifyFailure(context.driveState.lastVerifyResult) {
                outcome.healVerifyFailureToSkipped = true
            } else {
                outcome.issues.append(HealthIssue(
                    code: "VOLUME_VERIFY_FAILED",
                    severity: .critical,
                    title: "File System Verification Failed",
                    detail: context.driveState.lastVerifyResult
                ))
                outcome.scorePenalty += 40
            }
        }

        return outcome
    }
}

// MARK: - Rule 13: Bus Signal & PHY Integrity (BRIDGE-08)

struct BusSignalIntegrityRule: HealthRule {
    let ruleId = "BusSignalIntegrity"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.hardware.found else { return outcome }

        let hw = context.hardware
        let driveState = context.driveState

        guard let baseErrors = driveState.baselineBusErrors,
              let baseResets = driveState.baselineBusResets else {
            return outcome
        }

        let deltaErrors = (hw.busErrorCount >= baseErrors) ? (hw.busErrorCount - baseErrors) : hw.busErrorCount
        let deltaResets = (hw.busResetCount >= baseResets) ? (hw.busResetCount - baseResets) : hw.busResetCount

        if deltaResets >= 3 {
            outcome.issues.append(HealthIssue(
                code: "BUS_PHY_ERRORS",
                severity: .critical,
                title: "Frequent Storage Bus Resets Detected",
                detail: "Hardware reported \(deltaResets) bus reset(s) (baseline: \(baseResets)). Inspect physical cable, port, or hub power."
            ))
            outcome.scorePenalty += 35
        } else if deltaErrors >= 5 || deltaResets >= 1 {
            outcome.issues.append(HealthIssue(
                code: "BUS_PHY_ERRORS",
                severity: .warning,
                title: "Storage Bus Signal / PHY Errors Detected",
                detail: "Hardware reported +\(deltaErrors) PHY link error(s) and +\(deltaResets) reset(s). Possible cable degradation or loose port."
            ))
            outcome.scorePenalty += 20
        }

        return outcome
    }
}

// MARK: - Rule 14: APFS Swap & Container Space Pressure (APFS-03)

struct ApfsSwapPressureRule: HealthRule {
    let ruleId = "ApfsSwapPressure"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard context.filesystem.isMounted && context.filesystem.filesystemType.lowercased() == "apfs" else { return outcome }

        if let container = context.apfsContainer {
            for vol in container.volumes {
                if vol.role.uppercased() == "VM" {
                    // Check if VM swap volume exceeds 16 GB (17,179,869,184 bytes)
                    let vm16GB: UInt64 = 16 * 1024 * 1024 * 1024
                    if vol.usedBytes >= vm16GB && container.totalCapacityBytes > 0 {
                        let freeRatio = Double(container.freeSpaceBytes) / Double(container.totalCapacityBytes)
                        if freeRatio < 0.10 {
                            outcome.issues.append(HealthIssue(
                                code: "APFS_SWAP_PRESSURE",
                                severity: .warning,
                                title: "APFS Swap Volume Pressure",
                                detail: "VM swap volume has grown to \(ByteCountFormatter.string(fromByteCount: Int64(vol.usedBytes), countStyle: .file)) while shared container free space is under 10%."
                            ))
                            outcome.scorePenalty += 15
                            break
                        }
                    }
                }
            }
        }

        return outcome
    }
}

// MARK: - Rule 15: Controller Quarantine & Unresponsiveness (CONC-03)

struct ControllerQuarantineRule: HealthRule {
    let ruleId = "ControllerQuarantine"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()

        if context.isControllerUnresponsive || context.canaryError.contains("CIRCUIT_OPEN") || context.canaryError.contains("TIMEOUT") || context.canaryError.contains("CONTROLLER_") {
            outcome.issues.append(HealthIssue(
                code: "IO_CONTROLLER_UNRESPONSIVE",
                severity: .critical,
                title: "I/O Controller Unresponsive",
                detail: "Storage controller on \(context.filesystem.mountPoint) timed out after 3000ms. Quarantined."
            ))
            outcome.scorePenalty += 55
        }

        return outcome
    }
}

// MARK: - Rule 16: Persisted Surface Read Errors / Damaged Extents (SCAN-02)

struct DamagedExtentsRule: HealthRule {
    let ruleId = "DamagedExtents"

    func evaluate(context: HealthEvaluationContext) -> HealthRuleOutcome {
        var outcome = HealthRuleOutcome()
        guard !context.damagedExtents.isEmpty else { return outcome }

        let count = UInt64(context.damagedExtents.count)
        let first = context.damagedExtents[0]
        let lbaText = first.physicalLbaOffset > 0 ? "LBA byte \(first.physicalLbaOffset)" : "unmapped LBA"
        let ackKey = "\(context.driveKey):SURFACE_READ_ERRORS"

        if let ackCount = context.acknowledgedFaults[ackKey], count <= ackCount {
            outcome.issues.append(HealthIssue(
                code: "SURFACE_READ_ERRORS",
                severity: .warning,
                title: "Physical Surface Read Errors (Acknowledged)",
                detail: "\(count) damaged extent(s) recorded (first: \(first.filePath) @ \(lbaText)). Acknowledged at \(ackCount); re-escalates to CRITICAL on new read errors."
            ))
            outcome.scorePenalty += 20
        } else {
            outcome.issues.append(HealthIssue(
                code: "SURFACE_READ_ERRORS",
                severity: .critical,
                title: "Physical Surface Read Errors Detected",
                detail: "\(count) damaged extent(s) detected during file read verification (first: \(first.filePath) @ \(lbaText), errno \(first.errorCode))."
            ))
            outcome.scorePenalty += 55
        }

        return outcome
    }
}

// MARK: - Fleet-Level Health Rules (v3.5.0: Host Thermal & Time Machine Freshness)

struct FleetHealthRulePipeline: Sendable {
    private static let failingMediaIssueCodes: Set<String> = [
        "SPARE_WARNING",
        "SPARE_CRITICAL",
        "MEDIA_ERRORS",
        "SURFACE_READ_ERRORS",
        "ATA_SMART_FAILED",
        "ATA_REALLOCATED_SECTORS",
        "ATA_PENDING_UNCORRECTABLE",
        "ATA_PENDING_SECTORS",
        "ATA_UNCORRECTABLE_SECTORS",
        "ATA_SMART_THRESHOLD_EXCEEDED"
    ]

    static func evaluateFleetIssues(
        disks: [DiskHealthSnapshot],
        hostThermalState: ProcessInfo.ThermalState,
        timeMachineStatus: TimeMachineStatus?,
        config: DiskHealthConfig
    ) -> [HealthIssue] {
        var issues: [HealthIssue] = []

        if let thermalIssue = HostThermalAndVerifyRule.evaluateHostThermal(thermalState: hostThermalState).issue {
            issues.append(thermalIssue)
        }

        if config.timeMachineStaleWarningHours > 0,
           let tm = timeMachineStatus,
           tm.isConfigured {
            let thresholdHours = Double(config.timeMachineStaleWarningHours)
            let isStale: Bool
            let staleSummary: String
            if let age = tm.ageHours {
                isStale = age >= thresholdHours
                let days = age / 24.0
                staleSummary = days >= 1.0
                    ? String(format: "Last Time Machine backup was %.1f days (%.0fh) ago (threshold: %dh).", days, age, config.timeMachineStaleWarningHours)
                    : String(format: "Last Time Machine backup was %.1f hours ago (threshold: %dh).", age, config.timeMachineStaleWarningHours)
            } else {
                isStale = true
                staleSummary = tm.errorMessage ?? "Time Machine is configured (\(tm.destinationNames.joined(separator: ", "))) but no completed backup timestamp could be verified."
            }

            if isStale {
                let anyDriveFailing = disks.contains { snap in
                    snap.issues.contains { failingMediaIssueCodes.contains($0.code) }
                }
                issues.append(HealthIssue(
                    code: "TM_BACKUP_STALE",
                    severity: anyDriveFailing ? .critical : .warning,
                    title: anyDriveFailing ? "Time Machine Backup Stale While Drive Degrading" : "Time Machine Backup Overdue",
                    detail: anyDriveFailing
                        ? "\(staleSummary) Escalated to CRITICAL because at least one monitored drive reports active media/spare degradation."
                        : staleSummary
                ))
            }
        }

        return issues
    }
}

// MARK: - Standard Health Rule Pipeline

struct StandardHealthRulePipeline: Sendable {
    static let defaultRules: [any HealthRule] = [
        HardwarePresenceRule(),
        VolumeMountAndReadOnlyRule(),
        RequiredSubpathsRule(),
        CanaryProbeRule(),
        DiskSpaceRule(),
        UsbLinkSpeedRule(),
        NVMeCriticalWarningRule(),
        ThermalAndSpikeRule(),
        EnduranceAndSpareRule(),
        SMARTIntegrityAndShutdownRule(),
        DriverStatsAndLatencyRule(),
        HostThermalAndVerifyRule(),
        BusSignalIntegrityRule(),
        ApfsSwapPressureRule(),
        ControllerQuarantineRule(),
        DamagedExtentsRule()
    ]
}

// MARK: - Advisory Sustained Change Detection (v3.8)

extension TrendAssessment {
    static let minBaselineHours = 24
    static let minBaselineUtcDays = 3
    static let baselineWindowHours: Int64 = 30 * 24
    static let highConfidenceHours = 72
    static let highConfidenceUtcDays = 7
    static let temperatureFloorCelsius = 8.0
    static let latencyFloorMs = 5.0
    static let throughputDropFraction = 0.40

    private enum WorkloadBand: String {
        case low = "1-99 ops/s"
        case medium = "100-999 ops/s"
        case high = ">=1000 ops/s"

        static func classify(opsPerSecond: Double) -> WorkloadBand? {
            guard opsPerSecond.isFinite, opsPerSecond >= 1.0 else { return nil }
            if opsPerSecond < 100.0 { return .low }
            if opsPerSecond < 1000.0 { return .medium }
            return .high
        }
    }

    private enum ComparisonDirection {
        case higherIsWorse(floor: Double, unit: String)
        case lowerIsWorse(fraction: Double, unit: String)
    }

    /// Evaluates sustained 3-hour shifts across temperature, read/write latency, and read/write throughput.
    /// Strictly advisory: never mutates health score, issue arrays, severity, or automation inputs.
    static func evaluate(history: [TelemetryHistoryPoint], current: TelemetryHistoryPoint) -> TrendAssessment {
        let currentHour = TelemetryHistoryPoint.utcHourBucket(for: current.timestamp)
        let baselineStartHour = currentHour - baselineWindowHours
        let detectionStartHour = currentHour - 2

        var byHour: [Int64: TelemetryHistoryPoint] = [:]
        for point in history {
            let hour = TelemetryHistoryPoint.utcHourBucket(for: point.timestamp)
            guard hour >= baselineStartHour, hour < currentHour else { continue }
            if let existing = byHour[hour] {
                byHour[hour] = TelemetryHistoryPoint.mergeHourlyBucket(existing: existing, incoming: point)
            } else {
                byHour[hour] = point
            }
        }

        let baselinePoints = byHour.keys
            .filter { $0 < detectionStartHour }
            .sorted()
            .compactMap { byHour[$0] }
        let priorTwo = (byHour[currentHour - 2], byHour[currentHour - 1])

        let tempResult = evaluateMetric(
            metric: .temperature,
            baselinePoints: baselinePoints,
            priorTwo: priorTwo,
            current: current,
            sessionSensitive: false,
            direction: .higherIsWorse(floor: temperatureFloorCelsius, unit: "°C"),
            extract: { point in
                guard point.isTemperatureEligible else { return nil }
                let value = Double(point.temperatureCelsius)
                return value.isFinite ? (value, nil) : nil
            }
        )

        let readLatResult = evaluateMetric(
            metric: .readLatency,
            baselinePoints: baselinePoints,
            priorTwo: priorTwo,
            current: current,
            sessionSensitive: true,
            direction: .higherIsWorse(floor: latencyFloorMs, unit: "ms"),
            extract: { point in
                guard point.isReadLatencyEligible,
                      let ops = point.effectiveReadLatencyOpsPerSec,
                      let band = WorkloadBand.classify(opsPerSecond: ops) else { return nil }
                return (point.avgReadLatencyMs, band)
            }
        )

        let writeLatResult = evaluateMetric(
            metric: .writeLatency,
            baselinePoints: baselinePoints,
            priorTwo: priorTwo,
            current: current,
            sessionSensitive: true,
            direction: .higherIsWorse(floor: latencyFloorMs, unit: "ms"),
            extract: { point in
                guard point.isWriteLatencyEligible,
                      let ops = point.effectiveWriteLatencyOpsPerSec,
                      let band = WorkloadBand.classify(opsPerSecond: ops) else { return nil }
                return (point.avgWriteLatencyMs, band)
            }
        )

        let readThrResult = evaluateMetric(
            metric: .readThroughput,
            baselinePoints: baselinePoints,
            priorTwo: priorTwo,
            current: current,
            sessionSensitive: true,
            direction: .lowerIsWorse(fraction: throughputDropFraction, unit: "MB/s"),
            extract: { point in
                guard point.isReadThroughputEligible,
                      let mbps = point.readThroughputMBps,
                      let ops = point.effectiveReadThroughputOpsPerSec,
                      let band = WorkloadBand.classify(opsPerSecond: ops) else { return nil }
                return (mbps, band)
            }
        )

        let writeThrResult = evaluateMetric(
            metric: .writeThroughput,
            baselinePoints: baselinePoints,
            priorTwo: priorTwo,
            current: current,
            sessionSensitive: true,
            direction: .lowerIsWorse(fraction: throughputDropFraction, unit: "MB/s"),
            extract: { point in
                guard point.isWriteThroughputEligible,
                      let mbps = point.writeThroughputMBps,
                      let ops = point.effectiveWriteThroughputOpsPerSec,
                      let band = WorkloadBand.classify(opsPerSecond: ops) else { return nil }
                return (mbps, band)
            }
        )

        return TrendAssessment(
            temperature: tempResult,
            readLatency: readLatResult,
            writeLatency: writeLatResult,
            readThroughput: readThrResult,
            writeThroughput: writeThrResult
        )
    }

    private static func hasSessionConflict(in points: [TelemetryHistoryPoint]) -> Bool {
        let nonNilSessions = Set(points.compactMap(\.sessionId))
        return nonNilSessions.count > 1
    }

    private static func median(_ sorted: [Double]) -> Double {
        let n = sorted.count
        guard n > 0 else { return 0.0 }
        let mid = n / 2
        if n % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }

    private static func medianAndMAD(_ values: [Double]) -> (median: Double, mad: Double) {
        let med = median(values.sorted())
        let deviations = values.map { abs($0 - med) }.sorted()
        return (med, median(deviations))
    }

    private static func utcDay(for timestamp: TimeInterval) -> Int64 {
        Int64(floor(timestamp / 86_400.0))
    }

    private static func calibratingResult(
        metric: TrendMetric,
        sampleCount: Int = 0,
        dayCount: Int = 0,
        band: WorkloadBand? = nil,
        recentValues: [Double] = [],
        detail: String
    ) -> MetricTrendResult {
        MetricTrendResult(
            metric: metric,
            status: .calibrating,
            confidence: .calibrating,
            baselineSampleCount: sampleCount,
            baselineDayCount: dayCount,
            workloadBand: band?.rawValue,
            median: nil,
            mad: nil,
            threshold: nil,
            recentValues: recentValues,
            detail: detail
        )
    }

    private static func evaluateMetric(
        metric: TrendMetric,
        baselinePoints: [TelemetryHistoryPoint],
        priorTwo: (TelemetryHistoryPoint?, TelemetryHistoryPoint?),
        current: TelemetryHistoryPoint,
        sessionSensitive: Bool,
        direction: ComparisonDirection,
        extract: (TelemetryHistoryPoint) -> (Double, WorkloadBand?)?
    ) -> MetricTrendResult {
        if current.isProbeFailed {
            return calibratingResult(metric: metric, detail: "Current probe failed.")
        }
        guard let (curVal, curBand) = extract(current) else {
            return calibratingResult(
                metric: metric,
                detail: sessionSensitive ? "Idle or ineligible current I/O sample." : "Current sample is unavailable or stale."
            )
        }

        // Filter baseline points strictly to eligible observations matching the current workload band.
        var baselineValues: [Double] = []
        var baselineDays = Set<Int64>()
        for point in baselinePoints {
            guard let (val, band) = extract(point), band == curBand else { continue }
            baselineValues.append(val)
            baselineDays.insert(utcDay(for: point.timestamp))
        }
        let sampleCount = baselineValues.count
        let dayCount = baselineDays.count

        guard sampleCount >= minBaselineHours, dayCount >= minBaselineUtcDays else {
            return calibratingResult(
                metric: metric,
                sampleCount: sampleCount,
                dayCount: dayCount,
                band: curBand,
                recentValues: [curVal],
                detail: "Needs >= \(minBaselineHours)h across >= \(minBaselineUtcDays) UTC days (have \(sampleCount)h / \(dayCount)d)."
            )
        }

        guard let p2 = priorTwo.0, let p1 = priorTwo.1 else {
            return calibratingResult(
                metric: metric,
                sampleCount: sampleCount,
                dayCount: dayCount,
                band: curBand,
                recentValues: [curVal],
                detail: "Awaiting 3 consecutive hourly observations."
            )
        }

        if sessionSensitive && hasSessionConflict(in: [p2, p1, current]) {
            return calibratingResult(
                metric: metric,
                sampleCount: sampleCount,
                dayCount: dayCount,
                band: curBand,
                recentValues: [curVal],
                detail: "Session reset occurred within the 3-hour window."
            )
        }

        guard let (v2, b2) = extract(p2), b2 == curBand,
              let (v1, b1) = extract(p1), b1 == curBand else {
            return calibratingResult(
                metric: metric,
                sampleCount: sampleCount,
                dayCount: dayCount,
                band: curBand,
                recentValues: [curVal],
                detail: "Prior 2 hours lack matching valid observations."
            )
        }

        let recent = [v2, v1, curVal]
        let (med, mad) = medianAndMAD(baselineValues)
        let confidence: TrendConfidence = (sampleCount >= highConfidenceHours && dayCount >= highConfidenceUtcDays) ? .high : .limited

        switch direction {
        case .higherIsWorse(let floor, let unit):
            let threshold = med + max(4.0 * mad, floor)
            let isDegrading = threshold.isFinite && recent.allSatisfy { $0.isFinite && $0 >= threshold }
            let detail = String(
                format: "Median %.1f %@, MAD %.1f, threshold >= %.1f %@ (%dh / %dd).",
                med, unit, mad, threshold, unit, sampleCount, dayCount
            )
            return MetricTrendResult(
                metric: metric,
                status: isDegrading ? .degrading : .stable,
                confidence: confidence,
                baselineSampleCount: sampleCount,
                baselineDayCount: dayCount,
                workloadBand: curBand?.rawValue,
                median: med,
                mad: mad,
                threshold: threshold,
                recentValues: recent,
                detail: detail
            )

        case .lowerIsWorse(let fraction, let unit):
            guard med.isFinite, med > 0 else {
                return MetricTrendResult(
                    metric: metric,
                    status: .stable,
                    confidence: confidence,
                    baselineSampleCount: sampleCount,
                    baselineDayCount: dayCount,
                    workloadBand: curBand?.rawValue,
                    median: med,
                    mad: mad,
                    threshold: nil,
                    recentValues: recent,
                    detail: String(format: "Baseline median is %.1f %@ (%dh / %dd).", med, unit, sampleCount, dayCount)
                )
            }
            let threshold = med - max(4.0 * mad, fraction * med)
            let isDegrading = threshold.isFinite && recent.allSatisfy { $0.isFinite && $0 <= threshold }
            let detail = String(
                format: "Median %.1f %@, MAD %.1f, threshold <= %.1f %@ (%dh / %dd).",
                med, unit, mad, threshold, unit, sampleCount, dayCount
            )
            return MetricTrendResult(
                metric: metric,
                status: isDegrading ? .degrading : .stable,
                confidence: confidence,
                baselineSampleCount: sampleCount,
                baselineDayCount: dayCount,
                workloadBand: curBand?.rawValue,
                median: med,
                mad: mad,
                threshold: threshold,
                recentValues: recent,
                detail: detail
            )
        }
    }
}

// MARK: - Incident Grouping & Lifecycle Engine (v3.8)

extension DriveIncident {
    static func group(driveKey: String, issues: [HealthIssue]) -> [DriveIncident] {
        group(driveKey: driveKey, issues: issues, context: nil)
    }

    static func group(driveKey: String, issues: [HealthIssue], context: IncidentContext?) -> [DriveIncident] {
        guard !issues.isEmpty else { return [] }
        var buckets: [IncidentCategory: [HealthIssue]] = [:]
        for issue in issues {
            let category = IncidentCategory.classify(code: issue.code)
            buckets[category, default: []].append(issue)
        }

        let incidents: [DriveIncident] = buckets.map { category, members in
            let sortedCodes = Array(Set(members.map(\.code))).sorted()
            let maxSeverity = members.reduce(HealthSeverity.healthy) { best, issue in
                issue.severity.rank > best.rank ? issue.severity : best
            }
            let codeList = sortedCodes.joined(separator: ", ")
            let (summary, suggestions) = describeIncident(
                category: category,
                sortedCodes: sortedCodes,
                codeList: codeList,
                context: context
            )
            return DriveIncident(
                id: "\(driveKey):\(category.rawValue)",
                driveKey: driveKey,
                category: category,
                severity: maxSeverity,
                codes: sortedCodes,
                title: "\(category.displayLabel) Incident",
                summary: summary,
                suggestions: suggestions
            )
        }

        return incidents.sorted { lhs, rhs in
            if lhs.severity.rank != rhs.severity.rank {
                return lhs.severity.rank > rhs.severity.rank
            }
            return lhs.category.rawValue < rhs.category.rawValue
        }
    }

    private static func describeIncident(
        category: IncidentCategory,
        sortedCodes: [String],
        codeList: String,
        context: IncidentContext?
    ) -> (summary: String, suggestions: [String]) {
        switch category {
        case .connection:
            var suggestions: [String] = []
            if let ctx = context, ctx.hasPowerBudgetWarning {
                suggestions.append(
                    "Verify enclosure power supply or use a powered hub (observed USB draw \(ctx.usbCurrentRequiredMa) mA exceeds \(ctx.usbCurrentAvailableMa) mA available)."
                )
            }
            let hasLinkOrResetEvidence =
                sortedCodes.contains("BUS_PHY_ERRORS") ||
                sortedCodes.contains("USB_LINK_DEGRADED") ||
                (context?.busResetCount ?? 0) > 0 ||
                (context?.busErrorCount ?? 0) > 0
            if hasLinkOrResetEvidence {
                suggestions.append(
                    "Consider testing a shorter certified cable or connecting directly to a host port."
                )
            }
            let summary = "Grouped transport signals (\(codeList)). Possible causes include intermittent link instability, host controller stall, abrupt disconnect, sleep transition, or enclosure fault."
            return (summary, suggestions)

        case .media:
            let summary = "Grouped media/SMART signals (\(codeList)). Possible causes include flash wear, unrecoverable read errors, controller-reported media degradation, or aging storage media."
            let suggestions = ["Ensure backups are current and monitor for any further counter increases."]
            return (summary, suggestions)

        case .surface:
            let summary = "Grouped surface/filesystem signals (\(codeList)). Possible causes include filesystem metadata corruption, unreadable sectors, mount disruption, or stalled I/O probes."
            let suggestions = ["Run filesystem verification or a non-destructive surface scan once the volume is accessible."]
            return (summary, suggestions)

        case .thermal:
            let summary = "Grouped thermal signals (\(codeList)). Possible causes include sustained heavy writes, restricted airflow, elevated ambient temperature, or host thermal pressure."
            return (summary, [])

        case .capacity:
            let summary = "Grouped capacity signals (\(codeList)). Possible causes include large local files, APFS snapshots, or growing swap usage."
            return (summary, [])

        case .latency:
            let summary = "Grouped latency signals (\(codeList)). Possible causes include heavy concurrent I/O, controller throttling, background indexing, or early media slowdown."
            return (summary, [])

        case .other:
            let summary = "Grouped health signals (\(codeList)). Possible causes include configuration state, backup freshness, or unresolved device identity."
            return (summary, [])
        }
    }
}

struct IncidentResolutionEvidence: Sendable {
    var hardwareFound: Bool
    var smartFreshness: SmartFreshness
    var smartValid: Bool
    var temperatureValid: Bool
    var statsValid: Bool
    var hasIntervalLatency: Bool = false
    var isMounted: Bool
    var isControllerUnresponsive: Bool
    var inWakeGrace: Bool
    var canaryStatus: CanaryStatus = .ok
    var checkedRequiredPaths = false
    var checkedApfs = false

    func canResolve(category: IncidentCategory, activeCodes: [String]) -> Bool {
        guard hardwareFound, !isControllerUnresponsive, !inWakeGrace else {
            return false
        }
        if activeCodes.contains("REQUIRED_PATH_MISSING") && !checkedRequiredPaths { return false }
        if activeCodes.contains("APFS_SWAP_PRESSURE") && !checkedApfs { return false }
        switch category {
        case .connection:
            let hasDriverIoCode = activeCodes.contains("IO_DRIVER_RETRIES") || activeCodes.contains("IO_DRIVER_ERRORS")
            if hasDriverIoCode && !statsValid {
                return false
            }
            if activeCodes.contains("NEW_UNSAFE_SHUTDOWN") && !(smartValid && smartFreshness == .live) {
                return false
            }
            return true
        case .media:
            return smartValid && smartFreshness == .live
        case .surface:
            guard isMounted else { return false }
            let hasCanaryCode = activeCodes.contains("CANARY_IO_FAILED") || activeCodes.contains("CANARY_HIGH_LATENCY")
            if hasCanaryCode {
                return canaryStatus == .ok || canaryStatus == .fallbackReadDir
            }
            return true
        case .thermal:
            return smartFreshness != .cached && temperatureValid
        case .capacity:
            return isMounted
        case .latency:
            return statsValid && hasIntervalLatency
        case .other:
            return true
        }
    }
}

enum IncidentTransitionEngine {
    @discardableResult
    static func applyPoll(
        driveKey: String,
        incidents: [DriveIncident],
        evidence: IncidentResolutionEvidence,
        nowTs: TimeInterval,
        state: inout DiskPersistentState
    ) -> [IncidentEvent] {
        guard !driveKey.isEmpty else { return [] }

        var currentByCategory: [String: DriveIncident] = [:]
        for inc in incidents {
            currentByCategory[inc.category.rawValue] = inc
        }

        var active = state.activeIncidentsByDrive[driveKey] ?? [:]
        var events = state.incidentEventsByDrive[driveKey] ?? []
        var appended: [IncidentEvent] = []

        for catKey in currentByCategory.keys.sorted() {
            guard let inc = currentByCategory[catKey] else { continue }
            if var existing = active[catKey] {
                // A different fault in the same category does not prove recovery.
                let pending = existing.codes.filter { code in
                    !evidence.canResolve(category: inc.category, activeCodes: [code])
                }
                let codes = Set(inc.codes).union(pending).sorted()
                let nextSeverity = (!pending.isEmpty && inc.severity.rank < existing.severity.rank) ? existing.severity : inc.severity
                if existing.severity != nextSeverity {
                    let ev = IncidentEvent(
                        timestamp: nowTs,
                        category: inc.category,
                        codes: codes,
                        transition: .severityChanged,
                        severity: nextSeverity
                    )
                    existing.severity = nextSeverity
                    existing.lastChangedAt = nowTs
                    events.append(ev)
                    appended.append(ev)
                }
                existing.codes = codes
                active[catKey] = existing
            } else {
                let ev = IncidentEvent(
                    timestamp: nowTs,
                    category: inc.category,
                    codes: inc.codes,
                    transition: .opened,
                    severity: inc.severity
                )
                active[catKey] = ActiveIncidentState(
                    category: inc.category,
                    codes: inc.codes,
                    severity: inc.severity,
                    openedAt: nowTs,
                    lastChangedAt: nowTs
                )
                events.append(ev)
                appended.append(ev)
            }
        }

        for catKey in active.keys.sorted() where currentByCategory[catKey] == nil {
            guard let existing = active[catKey] else { continue }
            guard evidence.canResolve(category: existing.category, activeCodes: existing.codes) else {
                continue
            }
            let ev = IncidentEvent(
                timestamp: nowTs,
                category: existing.category,
                codes: existing.codes,
                transition: .resolved,
                severity: .healthy
            )
            active.removeValue(forKey: catKey)
            events.append(ev)
            appended.append(ev)
        }

        let pruned = IncidentEvent.pruneAndCap(events, nowTs: nowTs)
        if active.isEmpty {
            state.activeIncidentsByDrive.removeValue(forKey: driveKey)
        } else {
            state.activeIncidentsByDrive[driveKey] = active
        }
        if pruned.isEmpty {
            state.incidentEventsByDrive.removeValue(forKey: driveKey)
        } else {
            state.incidentEventsByDrive[driveKey] = pruned
        }
        return appended
    }
}

// MARK: - Actionable Backup & Replacement Advice Engine (v3.8)

extension DriveAdvice {
    private static let confirmedMediaOrSurfaceCodes: Set<String> = [
        "SURFACE_READ_ERRORS",
        "MEDIA_ERRORS",
        "SMART_CRITICAL_WARNING",
        "SPARE_CRITICAL",
        "SPARE_WARNING",
        "WEAR_CRITICAL",
        "WEAR_WARNING",
        "ATA_SMART_FAILED",
        "ATA_PENDING_UNCORRECTABLE",
        "ATA_REALLOCATED_SECTORS"
    ]

    private static let transportIssueCodes: Set<String> = [
        "BUS_PHY_ERRORS",
        "USB_LINK_DEGRADED",
        "IO_DRIVER_RETRIES",
        "IO_DRIVER_ERRORS",
        "IO_CONTROLLER_UNRESPONSIVE",
        "NEW_UNSAFE_SHUTDOWN",
        "HW_DISCONNECTED"
    ]

    private static let filesystemIssueCodes: Set<String> = [
        "VOLUME_VERIFY_FAILED",
        "CANARY_IO_FAILED",
        "CANARY_HIGH_LATENCY",
        "VOLUME_UNMOUNTED",
        "VOLUME_READONLY",
        "REQUIRED_PATH_MISSING"
    ]

    private static let thermalIssueCodes: Set<String> = [
        "TEMP_CRITICAL",
        "TEMP_WARNING",
        "TEMP_RAPID_RISE",
        "HOST_THERMAL_CRITICAL"
    ]

    private static let capacityIssueCodes: Set<String> = [
        "DISK_SPACE_CRITICAL",
        "DISK_SPACE_WARNING",
        "APFS_SWAP_PRESSURE"
    ]

    private static let latencyIssueCodes: Set<String> = [
        "IO_LATENCY_CRITICAL",
        "IO_LATENCY_WARNING"
    ]

    private static let telemetryNoteCodes: Set<String> = [
        "ERROR_LOG_INCREASED",
        "IDENTITY_UNRESOLVED"
    ]

    static func evaluateBackupEvidence(
        snapshot: DiskHealthSnapshot,
        backup: TimeMachineStatus?,
        staleThresholdHours: Int = 72
    ) -> BackupEvidence {
        let isExternal = !snapshot.isInternal || snapshot.isRemovable

        if staleThresholdHours <= 0 {
            return BackupEvidence(
                hostState: .disabled,
                coverage: .unknown,
                latestBackupTimestamp: nil,
                ageHours: nil,
                isExternalTarget: isExternal,
                summary: "Time Machine inspection is disabled (threshold 0h); backup coverage is unknown."
            )
        }

        guard let tm = backup else {
            return BackupEvidence(
                hostState: .unknown,
                coverage: .unknown,
                latestBackupTimestamp: nil,
                ageHours: nil,
                isExternalTarget: isExternal,
                summary: "Backup status unknown (Time Machine inspection unavailable or deferred)."
            )
        }

        if !tm.isConfigured {
            if let err = tm.errorMessage, !err.isEmpty {
                return BackupEvidence(
                    hostState: .unknown,
                    coverage: .unknown,
                    latestBackupTimestamp: nil,
                    ageHours: nil,
                    isExternalTarget: isExternal,
                    summary: "Backup status unknown (Time Machine check failed or timed out)."
                )
            }
            return BackupEvidence(
                hostState: .unconfigured,
                coverage: .unconfigured,
                latestBackupTimestamp: nil,
                ageHours: nil,
                isExternalTarget: isExternal,
                summary: "Host Time Machine backup is not configured."
            )
        }

        guard let latestTs = tm.latestBackupTimestamp,
              latestTs.isFinite,
              let ageHours = tm.ageHours,
              ageHours.isFinite,
              ageHours >= 0 else {
            return BackupEvidence(
                hostState: .unknown,
                coverage: .unknown,
                latestBackupTimestamp: nil,
                ageHours: nil,
                isExternalTarget: isExternal,
                summary: "Host Time Machine is configured, but no completed backup timestamp could be verified."
            )
        }

        let stamp = isoTimestampFormatter.string(from: Date(timeIntervalSince1970: latestTs))
        let ageText = ageHours >= 24.0
            ? String(format: "%.1f days (%.0fh)", ageHours / 24.0, ageHours)
            : String(format: "%.1f hours", ageHours)

        if staleThresholdHours > 0 && ageHours >= Double(staleThresholdHours) {
            let scopeNote = isExternal ? " External disk inclusion is not verified." : ""
            return BackupEvidence(
                hostState: .stale,
                coverage: .stale,
                latestBackupTimestamp: latestTs,
                ageHours: ageHours,
                isExternalTarget: isExternal,
                summary: "Host Time Machine backup is stale (last completed \(stamp), \(ageText) ago, threshold \(staleThresholdHours)h).\(scopeNote)"
            )
        }

        let summary = isExternal
            ? "Recent host Time Machine backup at \(stamp) (\(ageText) ago) does not verify inclusion of external disk."
            : "Recent host Time Machine backup at \(stamp) (\(ageText) ago); per-volume inclusion and exclusions are not verified."
        return BackupEvidence(
            hostState: .recent,
            coverage: .unknown,
            latestBackupTimestamp: latestTs,
            ageHours: ageHours,
            isExternalTarget: isExternal,
            summary: summary
        )
    }

    static func make(
        snapshot: DiskHealthSnapshot,
        backup: TimeMachineStatus?,
        staleThresholdHours: Int = 72
    ) -> [DriveAdvice] {
        let backupEv = evaluateBackupEvidence(
            snapshot: snapshot,
            backup: backup,
            staleThresholdHours: staleThresholdHours
        )
        let missingSMART = !snapshot.smartValid || snapshot.smartFreshness == .unavailable
        let cachedSMART = snapshot.smartValid && snapshot.smartFreshness == .cached
        let smartNote: String = {
            if missingSMART {
                return "SMART unavailable; controller-level media, wear, and spare counters could not be inspected."
            }
            if cachedSMART {
                if let age = snapshot.smartAgeSeconds, age.isFinite, age >= 0 {
                    return String(format: "SMART telemetry is cached (age %.1fs).", age)
                }
                return "SMART telemetry is cached; age could not be confirmed."
            }
            return "Backup coverage per volume is not verified automatically."
        }()

        let baseSmartConfidence: AdviceConfidence = {
            if missingSMART || cachedSMART { return .limited }
            return .high
        }()

        var items: [DriveAdvice] = []
        let driveKey = snapshot.driveKey

        let mediaIssues = snapshot.issues.filter { confirmedMediaOrSurfaceCodes.contains($0.code) }
        let transportIssues = snapshot.issues.filter { transportIssueCodes.contains($0.code) }
        let fsIssues = snapshot.issues.filter { filesystemIssueCodes.contains($0.code) }
        let thermalIssues = snapshot.issues.filter { thermalIssueCodes.contains($0.code) }
        let capacityIssues = snapshot.issues.filter { capacityIssueCodes.contains($0.code) }
        let latencyIssues = snapshot.issues.filter { latencyIssueCodes.contains($0.code) }
        let noteIssues = snapshot.issues.filter { telemetryNoteCodes.contains($0.code) }

        let wf = snapshot.effectiveWearForecast
        let isWearDepleted = (wf.status == .depleted)
        let isWearNearLimit = (wf.status == .estimated && (wf.daysRemaining ?? .infinity) <= 180.0 && wf.confidence != .none)
        let hasSustainedWearEvidence = isWearDepleted || isWearNearLimit

        if !mediaIssues.isEmpty || hasSustainedWearEvidence {
            var codes = Array(Set(mediaIssues.map(\.code))).sorted()
            if isWearDepleted {
                codes.append("WEAR_FORECAST_DEPLETED")
            } else if isWearNearLimit {
                codes.append("WEAR_FORECAST_NEAR_LIMIT")
            }
            let codeList = codes.joined(separator: ", ")

            let hasSurfaceReadErrors = mediaIssues.contains { $0.code == "SURFACE_READ_ERRORS" }
            let hasCriticalIssue = mediaIssues.contains { $0.severity == .critical } || isWearDepleted

            let mediaConfidence: AdviceConfidence
            if hasSustainedWearEvidence && mediaIssues.isEmpty {
                switch wf.confidence {
                case .high: mediaConfidence = .high
                case .limited: mediaConfidence = .limited
                case .none: mediaConfidence = (isWearDepleted && !missingSMART && !cachedSMART) ? .limited : .unavailable
                }
            } else if hasSurfaceReadErrors && missingSMART {
                mediaConfidence = .limited
            } else if !mediaIssues.isEmpty {
                mediaConfidence = baseSmartConfidence
            } else {
                mediaConfidence = .limited
            }

            let wearEvidencePart: String = hasSustainedWearEvidence
                ? " Qualified wear forecast: \(wf.qualifiedDisplaySummary)."
                : ""
            let mediaEvidence = "Observed codes: \(codeList).\(wearEvidencePart) \(backupEv.summary)"
            let mediaUncertainty: String = {
                var parts: [String] = []
                if missingSMART {
                    parts.append("SMART unavailable; controller-level media, wear, and spare counters could not be inspected.")
                } else if cachedSMART {
                    parts.append(smartNote)
                }
                if backupEv.coverage == .unknown {
                    parts.append("Host backup evidence does not confirm this disk's files are included.")
                }
                if hasSustainedWearEvidence {
                    parts.append("Wear forecasts are advisory estimates, not exact failure dates.")
                }
                return parts.isEmpty ? "Monitor counters after confirming backups." : parts.joined(separator: " ")
            }()

            items.append(DriveAdvice(
                id: "\(driveKey):verifyBackup:\(codeList)",
                priority: hasCriticalIssue ? .urgent : .high,
                action: .verifyBackup,
                title: hasCriticalIssue ? "Verify backup coverage immediately" : "Verify backup coverage",
                reason: "Confirmed media, surface, spare, or sustained wear evidence increases data-loss risk.",
                evidence: mediaEvidence,
                uncertainty: mediaUncertainty,
                sourceCodes: codes,
                confidence: mediaConfidence,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))

            items.append(DriveAdvice(
                id: "\(driveKey):reviewReplacement:\(codeList)",
                priority: hasCriticalIssue ? .high : .advisory,
                action: .reviewReplacement,
                title: "Review drive replacement plan",
                reason: "Confirmed media, spare, surface, or sustained wear evidence warrants planning replacement after confirming backups.",
                evidence: "Observed codes: \(codeList).\(wearEvidencePart)",
                uncertainty: mediaUncertainty,
                sourceCodes: codes,
                confidence: mediaConfidence,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !transportIssues.isEmpty {
            let codes = Array(Set(transportIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            let hasSevereTransport = transportIssues.contains { $0.severity == .critical }
            var evidenceParts = ["Observed transport codes: \(codeList)."]
            if snapshot.usbCurrentAvailableMa > 0 && snapshot.usbCurrentRequiredMa > 0 && snapshot.usbCurrentRequiredMa > snapshot.usbCurrentAvailableMa {
                evidenceParts.append("Observed USB power draw \(snapshot.usbCurrentRequiredMa) mA exceeds \(snapshot.usbCurrentAvailableMa) mA available.")
            }
            if snapshot.busErrorCount > 0 || snapshot.busResetCount > 0 {
                evidenceParts.append("PHY errors: \(snapshot.busErrorCount), resets: \(snapshot.busResetCount).")
            }
            let transportUncertainty = missingSMART
                ? "SMART unavailable; transport symptoms alone do not prove media failure. Check cable, port, and power first."
                : "Transport symptoms alone do not prove media failure; rule out cable, port, hub, or power faults before replacing hardware."
            items.append(DriveAdvice(
                id: "\(driveKey):checkTransport:\(codeList)",
                priority: hasSevereTransport ? .high : .advisory,
                action: .checkTransport,
                title: "Check cable, port, and enclosure power",
                reason: "Isolated link or bus symptoms point to transport instability rather than confirmed media failure.",
                evidence: evidenceParts.joined(separator: " "),
                uncertainty: transportUncertainty,
                sourceCodes: codes,
                confidence: missingSMART ? .limited : .high,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !fsIssues.isEmpty {
            let codes = Array(Set(fsIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            let hasCriticalFs = fsIssues.contains { $0.severity == .critical }
            if hasCriticalFs && !items.contains(where: { $0.action == .verifyBackup }) {
                items.append(DriveAdvice(
                    id: "\(driveKey):verifyBackup:fs:\(codeList)",
                    priority: .urgent,
                    action: .verifyBackup,
                    title: "Verify backup coverage before volume repair",
                    reason: "Filesystem or mount faults put data accessibility at risk.",
                    evidence: "Observed codes: \(codeList). \(backupEv.summary)",
                    uncertainty: smartNote,
                    sourceCodes: codes,
                    confidence: .limited,
                    coverage: backupEv.coverage,
                    backupEvidence: backupEv,
                    showsMissingSMART: missingSMART
                ))
            }
            items.append(DriveAdvice(
                id: "\(driveKey):verifyFilesystem:\(codeList)",
                priority: hasCriticalFs ? .high : .advisory,
                action: .verifyFilesystem,
                title: "Inspect volume and filesystem state",
                reason: "Mount, read-only, canary, or verification issues require manual inspection.",
                evidence: "Observed codes: \(codeList).",
                uncertainty: "Automated monitoring does not run repairs. \(smartNote)",
                sourceCodes: codes,
                confidence: hasCriticalFs ? .high : .limited,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !thermalIssues.isEmpty {
            let codes = Array(Set(thermalIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            let hasCritical = thermalIssues.contains { $0.severity == .critical }
            items.append(DriveAdvice(
                id: "\(driveKey):checkThermal:\(codeList)",
                priority: hasCritical ? .high : .advisory,
                action: .checkThermal,
                title: "Monitor temperature and airflow",
                reason: "Elevated drive temperature can cause throttling or accelerate wear.",
                evidence: "Observed codes: \(codeList).",
                uncertainty: missingSMART ? "Reading comes from non-SMART thermal telemetry." : "Ambient load and sustained writes affect temperature.",
                sourceCodes: codes,
                confidence: cachedSMART ? .limited : (snapshot.hasTemperature ? .high : .limited),
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !capacityIssues.isEmpty {
            let codes = Array(Set(capacityIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            let hasCritical = capacityIssues.contains { $0.severity == .critical }
            items.append(DriveAdvice(
                id: "\(driveKey):checkCapacity:\(codeList)",
                priority: hasCritical ? .high : .advisory,
                action: .checkCapacity,
                title: "Review capacity and purgeable space",
                reason: "Low free space increases APFS snapshot, swap, and write pressure.",
                evidence: "Observed codes: \(codeList).",
                uncertainty: "Purgeable space and snapshots can affect reported free capacity.",
                sourceCodes: codes,
                confidence: .high,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !latencyIssues.isEmpty {
            let codes = Array(Set(latencyIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            let hasCritical = latencyIssues.contains { $0.severity == .critical }
            items.append(DriveAdvice(
                id: "\(driveKey):checkLatency:\(codeList)",
                priority: hasCritical ? .high : .advisory,
                action: .checkLatency,
                title: "Review active I/O workload and latency",
                reason: "Elevated driver latency may reflect heavy workload, throttling, or early slowdown.",
                evidence: "Observed codes: \(codeList).",
                uncertainty: "Short latency spikes do not prove drive failure.",
                sourceCodes: codes,
                confidence: .limited,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if !noteIssues.isEmpty {
            let codes = Array(Set(noteIssues.map(\.code))).sorted()
            let codeList = codes.joined(separator: ", ")
            items.append(DriveAdvice(
                id: "\(driveKey):checkTelemetry:\(codeList)",
                priority: .advisory,
                action: .checkTelemetry,
                title: "Review telemetry and identity notes",
                reason: "Additional diagnostic counters or unresolved identity need operator review.",
                evidence: "Observed codes: \(codeList).",
                uncertainty: "These signals alone do not justify drive replacement.",
                sourceCodes: codes,
                confidence: .limited,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if let degrading = snapshot.trendAssessment?.degradingMetrics, !degrading.isEmpty {
            let labels = degrading.map { "\($0.metric.displayLabel) (\($0.confidence.displayLabel))" }.joined(separator: ", ")
            let worstConfidence: AdviceConfidence = degrading.contains(where: { $0.confidence == .limited }) ? .limited : .high
            items.append(DriveAdvice(
                id: "\(driveKey):trend:degrading",
                priority: .advisory,
                action: .monitor,
                title: "Advisory sustained baseline shift",
                reason: "Recent 3-hour observations deviated from the prior 30-day baseline.",
                evidence: "Metrics: \(labels).",
                uncertainty: "Advisory trend only; does not alter severity or justify replacement by itself.",
                sourceCodes: degrading.map { "TREND_\($0.metric.rawValue.uppercased())" },
                confidence: worstConfidence,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if (backupEv.hostState == .stale || backupEv.hostState == .unconfigured) &&
            !items.contains(where: { $0.action == .verifyBackup }) {
            let codes = backupEv.hostState == .stale ? ["TM_BACKUP_STALE"] : []
            items.append(DriveAdvice(
                id: "\(driveKey):verifyBackup:host",
                priority: .advisory,
                action: .verifyBackup,
                title: backupEv.hostState == .stale ? "Verify host backup freshness" : "Review backup configuration",
                reason: backupEv.hostState == .stale
                    ? "Host backup exceeds the configured freshness threshold."
                    : "No host Time Machine destination is configured.",
                evidence: backupEv.summary,
                uncertainty: backupEv.isExternalTarget
                    ? "External disk backup inclusion cannot be verified automatically."
                    : "Per-volume backup inclusion and exclusions are not inspected.",
                sourceCodes: codes,
                confidence: .high,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        if missingSMART && items.isEmpty {
            items.append(DriveAdvice(
                id: "\(driveKey):smartUnavailable",
                priority: .info,
                action: .checkTelemetry,
                title: "SMART unavailable",
                reason: "SMART unavailable — remaining checks passed (\(snapshot.overallSeverity.rawValue)).",
                evidence: "Telemetry source: \(snapshot.smartSourceTypeFormatted). \(backupEv.summary)",
                uncertainty: "Controller-level media, wear, and spare counters could not be inspected; severity reflects only available checks.",
                sourceCodes: [],
                confidence: .unavailable,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: true
            ))
        } else if items.isEmpty {
            items.append(DriveAdvice(
                id: "\(driveKey):monitor",
                priority: .info,
                action: .monitor,
                title: "No immediate action required",
                reason: "No active disk fault rules triggered.",
                evidence: "SMART status: \(snapshot.smartAvailabilityLabel). \(backupEv.summary)",
                uncertainty: smartNote,
                sourceCodes: [],
                confidence: cachedSMART ? .limited : .high,
                coverage: backupEv.coverage,
                backupEvidence: backupEv,
                showsMissingSMART: missingSMART
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            let lhsRank = sortRank(for: lhs)
            let rhsRank = sortRank(for: rhs)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.id < rhs.id
        }
    }

    private static func sortRank(for item: DriveAdvice) -> Int {
        // Keep advisory host-backup reminders behind active drive fault checks (e.g. transport warnings).
        if item.id.hasSuffix(":verifyBackup:host") {
            return 8
        }
        if item.action == .monitor {
            return 9
        }
        return item.action.sortOrder
    }
}
