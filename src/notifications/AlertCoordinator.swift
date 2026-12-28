// ============================================================================
// File: AlertCoordinator.swift
// Module: Layer 3 (Notifications & Alerting)
// Purpose: Coordinates alert hysteresis, cooldown enforcement, baseline advancement,
//          recovery notifications, daily digests, sandboxed alert scripts, and
//          asynchronous dispatch across macOS, Telegram, and Webhooks.
// Concurrency: Thread-safe DispatchGroup synchronization; mutates state under caller lock.
// ============================================================================

import Foundation
import AppKit

/// Synchronized ISO 8601 date formatter for daily summary digest comparisons.
private let dailyDigestDateFormatter: SynchronizedDateFormatter = {
    let df = SynchronizedDateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "yyyy-MM-dd"
    return df
}()

/// Coordinates alert cooldowns, transient hysteresis, daily digests, and notification channels.
final class AlertCoordinator: @unchecked Sendable {
    static let shared = AlertCoordinator()

    private static let transientWarningCodes: Set<String> = [
        "IO_LATENCY_WARNING",
        "CANARY_HIGH_LATENCY",
        "TEMP_RAPID_RISE"
    ]

    private let notificationGroup = DispatchGroup()
    private let drainStateLock = NSLock()
    private var isDrainInFlight = false
    private let outbox: AlertOutboxStore
    private let isSystemSleepingProvider: @Sendable () -> Bool
    private let allowNotificationsProvider: @Sendable () -> Bool
    private let canAttemptItemProvider: (@Sendable (AlertOutboxItem, TimeInterval) -> Bool)?
    private let deliveryHandler: (@Sendable (AlertOutboxItem, TimeInterval) -> (ok: Bool, retryAfterSeconds: TimeInterval?, error: String))?

    init(
        outbox: AlertOutboxStore = .shared,
        isSystemSleepingProvider: @escaping @Sendable () -> Bool = { DiskHealthMonitor.shared.isSystemSleeping },
        allowNotificationsProvider: @escaping @Sendable () -> Bool = { true },
        canAttemptItemProvider: (@Sendable (AlertOutboxItem, TimeInterval) -> Bool)? = nil,
        deliveryHandler: (@Sendable (AlertOutboxItem, TimeInterval) -> (ok: Bool, retryAfterSeconds: TimeInterval?, error: String))? = nil
    ) {
        self.outbox = outbox
        self.isSystemSleepingProvider = isSystemSleepingProvider
        self.allowNotificationsProvider = allowNotificationsProvider
        self.canAttemptItemProvider = canAttemptItemProvider
        self.deliveryHandler = deliveryHandler
    }

    /// Returns true if an issue is currently snoozed (per-issue or drive-wide wildcard).
    static func isIssueSnoozed(driveKey: String, issueCode: String, in state: DiskPersistentState, nowTs: TimeInterval) -> Bool {
        if let until = state.snoozedAlerts["\(driveKey):\(issueCode)"], until > nowTs {
            return true
        }
        if let untilAll = state.snoozedAlerts["\(driveKey):*"], untilAll > nowTs {
            return true
        }
        return false
    }

    func waitForPendingNotifications(timeout: TimeInterval = 16.0) {
        _ = notificationGroup.wait(timeout: .now() + timeout)
    }

    func dispatchTelegramAsync(htmlText: String, disableNotification: Bool) {
        let group = self.notificationGroup
        group.enter()
        TelegramNotifier.shared.sendMessageAsync(htmlText: htmlText, disableNotification: disableNotification) { _ in
            group.leave()
        }
    }

    func dispatchWebhookAsync(snapshot: DiskHealthSnapshot, title: String, eventType: String) {
        let group = self.notificationGroup
        group.enter()
        WebhookNotifier.shared.sendWebhookAsync(snapshot: snapshot, title: title, eventType: eventType) { _ in
            group.leave()
        }
    }

    /// Filters per-drive issues by acknowledgement, snooze, and cooldown gates before grouping.
    static func filterEligibleIssues(
        snapshot: DiskHealthSnapshot,
        rawMetrics hw: DiskHardwareMetrics,
        driveKey: String,
        state: inout DiskPersistentState,
        cooldown: TimeInterval,
        nowTs: TimeInterval
    ) -> [HealthIssue] {
        let prevAlertedMedia = state.getDriveState(key: driveKey).lastAlertedMediaErrors
        let hasNewMediaErrorIncrement = hw.smartValid && hw.mediaErrors > 0 && (prevAlertedMedia == nil || hw.mediaErrors > prevAlertedMedia!)
        var eligible: [HealthIssue] = []

        for issue in snapshot.issues {
            // Suppress repeat alerts for acknowledged permanent faults while at acknowledged count
            if (issue.code == "MEDIA_ERRORS" || issue.code == "SURFACE_READ_ERRORS") &&
                issue.severity == .warning &&
                issue.detail.contains("Acknowledged") {
                continue
            }
            // Suppress alerts while issue or drive is actively snoozed
            if Self.isIssueSnoozed(driveKey: driveKey, issueCode: issue.code, in: state, nowTs: nowTs) {
                continue
            }
            let scopedKey = "\(driveKey):\(issue.code)"
            if let legacyTs = state.lastAlertTimestampByCode.removeValue(forKey: issue.code) {
                if state.lastAlertTimestampByCode[scopedKey] == nil {
                    state.lastAlertTimestampByCode[scopedKey] = legacyTs
                }
            }
            let lastSent = state.lastAlertTimestampByCode[scopedKey] ?? 0
            let forceMediaRealert = (issue.code == "MEDIA_ERRORS" && hasNewMediaErrorIncrement)
            if forceMediaRealert || (nowTs - lastSent) >= cooldown {
                eligible.append(issue)
                state.lastAlertTimestampByCode[scopedKey] = nowTs
            }
        }
        return eligible
    }

    /// Groups already-filtered eligible issues into incident notification text for log, native, and HTML channels.
    static func composeGroupedNotification(
        driveKey: String,
        eligibleIssues: [HealthIssue],
        context: IncidentContext?
    ) -> (incidents: [DriveIncident], body: String, htmlSection: String, logSummary: String) {
        let incidents = DriveIncident.group(driveKey: driveKey, issues: eligibleIssues, context: context)
        guard !incidents.isEmpty else {
            return ([], "", "", "")
        }

        let logSummary = incidents.map { incident in
            "\(incident.title) [\(incident.codes.joined(separator: ", "))]"
        }.joined(separator: "; ")

        let bodyLines = incidents.map { incident -> String in
            let header = "• \(incident.title) [\(incident.severity.rawValue)] (\(incident.codes.joined(separator: ", "))): \(incident.summary)"
            if incident.suggestions.isEmpty {
                return header
            }
            return "\(header) \(incident.suggestions.joined(separator: " "))"
        }

        let esc = TelegramNotifier.shared.escapeHTML
        var htmlLines: [String] = ["🧩 <b>Grouped Eligible Incidents:</b>"]
        for incident in incidents {
            let codesText = esc(incident.codes.joined(separator: ", "))
            htmlLines.append("  \(incident.severity.emoji) <b>\(esc(incident.title))</b> (<code>\(codesText)</code>): \(esc(incident.summary))")
            for suggestion in incident.suggestions {
                htmlLines.append("     ↳ \(esc(suggestion))")
            }
        }

        return (incidents, bodyLines.joined(separator: "\n"), htmlLines.joined(separator: "\n"), logSummary)
    }

    /// Computes the highest severity across eligible (post-snooze/ack/cooldown) incidents or issues.
    static func effectiveAlertSeverity(
        eligibleIssues: [HealthIssue],
        grouped: (incidents: [DriveIncident], body: String, htmlSection: String, logSummary: String)
    ) -> HealthSeverity {
        if let topIncident = grouped.incidents.first {
            return topIncident.severity
        }
        return eligibleIssues.reduce(HealthSeverity.healthy) { acc, issue in
            issue.severity.rank > acc.rank ? issue.severity : acc
        }
    }

    /// Formats Telegram alert HTML using only grouped eligible incidents while leaving raw `snapshot.issues` intact.
    static func formatTelegramAlertHTML(
        snapshot: DiskHealthSnapshot,
        title: String,
        grouped: (incidents: [DriveIncident], body: String, htmlSection: String, logSummary: String)
    ) -> String {
        var tgSnapshot = snapshot
        tgSnapshot.issues = []
        let headerHtml = TelegramNotifier.shared.formatReportHTML(snapshot: tgSnapshot, title: title)
        guard !grouped.htmlSection.isEmpty else {
            return headerHtml
        }
        return "\(headerHtml)\n\n\(grouped.htmlSection)"
    }

    /// Evaluates alert hysteresis, dispatches multi-channel notifications, plans declarative automation rules
    /// (returned to caller for execution outside `engineLock`), and schedules the daily digest for one drive.
    @discardableResult
    func processAlertsAndDigestLocked(
        snapshot: DiskHealthSnapshot,
        rawMetrics hw: DiskHardwareMetrics,
        driveKey: String,
        state: inout DiskPersistentState,
        config cfg: DiskHealthConfig
    ) -> [PlannedActionExecution] {
        let nowTs = snapshot.timestamp
        let cooldown = cfg.alertCooldownSeconds
        var shouldSendAlert = false
        var eligibleIssues: [HealthIssue] = []
        var deferSeverityUpdateForHysteresis = false
        let group = self.notificationGroup

        if snapshot.overallSeverity != .healthy && !snapshot.issues.isEmpty {
            var currentUnhealthyPolls = 1
            state.updateDriveState(key: driveKey) {
                $0.consecutiveUnhealthyPolls += 1
                $0.consecutiveHealthyPolls = 0
                currentUnhealthyPolls = $0.consecutiveUnhealthyPolls
            }

            let isPurelyTransientSpike = snapshot.overallSeverity == .warning &&
                snapshot.issues.allSatisfy { Self.transientWarningCodes.contains($0.code) }

            if isPurelyTransientSpike && currentUnhealthyPolls < 2 {
                deferSeverityUpdateForHysteresis = true
            } else {
                eligibleIssues = Self.filterEligibleIssues(
                    snapshot: snapshot,
                    rawMetrics: hw,
                    driveKey: driveKey,
                    state: &state,
                    cooldown: cooldown,
                    nowTs: nowTs
                )
                shouldSendAlert = !eligibleIssues.isEmpty
            }
        }

        if shouldSendAlert {
            let grouped = Self.composeGroupedNotification(
                driveKey: driveKey,
                eligibleIssues: eligibleIssues,
                context: IncidentContext.from(snapshot: snapshot)
            )
            let eligibleSeverity = Self.effectiveAlertSeverity(eligibleIssues: eligibleIssues, grouped: grouped)
            let isEligibleCritical = (eligibleSeverity == .critical)
            let alertTitle = isEligibleCritical
                ? "\(snapshot.productName) CRITICAL HEALTH ALERT"
                : "\(snapshot.productName) HEALTH WARNING"
            let primaryIssueCode = grouped.incidents.first?.codes.first ?? eligibleIssues.first?.code ?? "HEALTH_ALERT"

            ConfigManager.shared.log("Alert triggered: \(alertTitle) — \(grouped.logSummary)")

            if cfg.enableCriticalSoundAlert && isEligibleCritical && MacOSNotifier.hasValidAppBundle {
                DispatchQueue.main.async {
                    NSSound.beep()
                }
            }

            if cfg.enableNativeNotifications {
                group.enter()
                MacOSNotifier.shared.postNotification(
                    title: alertTitle,
                    subtitle: "Score: \(snapshot.healthScore)/100 (\(eligibleSeverity.rawValue))",
                    body: grouped.body,
                    identifier: "disk-health-alert-\(driveKey)",
                    isCritical: isEligibleCritical,
                    playSound: true,
                    driveKey: driveKey,
                    issueCode: primaryIssueCode
                ) {
                    group.leave()
                }
            }

            // Advance persistent baselines only for eligible alerting issues so snoozed/suppressed events are not silenced
            if eligibleIssues.contains(where: { $0.code == "NEW_UNSAFE_SHUTDOWN" }) && hw.smartValid {
                state.updateDriveState(key: driveKey) { $0.baselineUnsafeShutdowns = hw.unsafeShutdowns }
            }
            if eligibleIssues.contains(where: { $0.code == "ERROR_LOG_INCREASED" }) && hw.smartValid {
                state.updateDriveState(key: driveKey) { $0.baselineErrorLogEntries = hw.errorInfoLogEntries }
            }
            if eligibleIssues.contains(where: { $0.code == "IO_DRIVER_RETRIES" }) && hw.statsValid {
                state.updateDriveState(key: driveKey) {
                    $0.baselineIoReadRetries = hw.retriesRead
                    $0.baselineIoWriteRetries = hw.retriesWritten
                }
            }
            if eligibleIssues.contains(where: { $0.code == "IO_DRIVER_ERRORS" }) && hw.statsValid {
                state.updateDriveState(key: driveKey) {
                    $0.baselineIoReadErrors = hw.errorsRead
                    $0.baselineIoWriteErrors = hw.errorsWritten
                }
            }
            if eligibleIssues.contains(where: { $0.code == "MEDIA_ERRORS" }) && hw.smartValid {
                // Never advance baselineMediaErrors to silence permanent NAND media errors;
                // only record lastAlertedMediaErrors to detect future increments.
                state.updateDriveState(key: driveKey) {
                    $0.lastAlertedMediaErrors = hw.mediaErrors
                }
            }
            if eligibleIssues.contains(where: { $0.code == "BUS_PHY_ERRORS" }) && hw.found {
                state.updateDriveState(key: driveKey) {
                    $0.baselineBusErrors = hw.busErrorCount
                    $0.baselineBusResets = hw.busResetCount
                }
            }

            state.updateDriveState(key: driveKey) {
                $0.lastNotifiedSeverity = snapshot.overallSeverity.rawValue
            }

            let htmlMsg = Self.formatTelegramAlertHTML(snapshot: snapshot, title: alertTitle, grouped: grouped)
            let snapData = try? JSONEncoder().encode(snapshot)

            // Telegram dispatch with per-channel outbox fallback (including locked Keychain deferral)
            let tgToken = ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let tgChatId = ConfigManager.shared.resolvedTelegramChatId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tgToken.isEmpty && !tgChatId.isEmpty {
                group.enter()
                TelegramNotifier.shared.sendMessageDetailedAsync(htmlText: htmlMsg, disableNotification: false) { ok, retryAfter, err in
                    if !ok {
                        AlertOutboxStore.shared.enqueue(
                            channel: .telegram,
                            driveKey: driveKey,
                            issueCode: primaryIssueCode,
                            title: alertTitle,
                            eventType: "health_alert",
                            htmlText: htmlMsg,
                            snapshotJSON: snapData,
                            nowTs: nowTs,
                            retryAfterSeconds: retryAfter,
                            lastError: err
                        )
                    }
                    group.leave()
                }
            } else if SecretStore.shared.isKeychainLockedWarning && cfg.telegramBotToken == "REDACTED_IN_KEYCHAIN" && !tgChatId.isEmpty {
                AlertOutboxStore.shared.enqueue(
                    channel: .telegram,
                    driveKey: driveKey,
                    issueCode: primaryIssueCode,
                    title: alertTitle,
                    eventType: "health_alert",
                    htmlText: htmlMsg,
                    snapshotJSON: snapData,
                    nowTs: nowTs,
                    retryAfterSeconds: 120.0,
                    lastError: "Keychain locked — queued until unlocked"
                )
            }

            // Webhook dispatch with per-channel outbox fallback (including locked Keychain deferral)
            let whUrl = ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !whUrl.isEmpty {
                group.enter()
                WebhookNotifier.shared.sendWebhookDetailedAsync(snapshot: snapshot, title: alertTitle, eventType: "health_alert") { ok, retryAfter, err in
                    if !ok {
                        AlertOutboxStore.shared.enqueue(
                            channel: .webhook,
                            driveKey: driveKey,
                            issueCode: primaryIssueCode,
                            title: alertTitle,
                            eventType: "health_alert",
                            htmlText: nil,
                            snapshotJSON: snapData,
                            nowTs: nowTs,
                            retryAfterSeconds: retryAfter,
                            lastError: err
                        )
                    }
                    group.leave()
                }
            } else if SecretStore.shared.isKeychainLockedWarning && cfg.webhookUrl == "REDACTED_IN_KEYCHAIN" {
                AlertOutboxStore.shared.enqueue(
                    channel: .webhook,
                    driveKey: driveKey,
                    issueCode: primaryIssueCode,
                    title: alertTitle,
                    eventType: "health_alert",
                    htmlText: nil,
                    snapshotJSON: snapData,
                    nowTs: nowTs,
                    retryAfterSeconds: 120.0,
                    lastError: "Keychain locked — queued until unlocked"
                )
            }
            executeAlertScriptAsync(snapshot: snapshot, title: alertTitle, eventType: "health_alert")
        } else if snapshot.overallSeverity == .healthy,
                  state.activeIncidentsByDrive[driveKey]?.isEmpty == false {
            // An absent issue is not recovery evidence while the incident is still unresolved.
            deferSeverityUpdateForHysteresis = true
        } else if snapshot.overallSeverity == .healthy {
            var driveState = state.getDriveState(key: driveKey)
            driveState.consecutiveHealthyPolls += 1
            driveState.consecutiveUnhealthyPolls = 0

            let previouslyAlerted = driveState.lastNotifiedSeverity != HealthSeverity.healthy.rawValue
            if previouslyAlerted && driveState.consecutiveHealthyPolls >= 2 {
                let recoveryTitle = "\(snapshot.productName) RECOVERED — HEALTHY"
                ConfigManager.shared.log("Drive \(driveKey) recovered to HEALTHY state.")
                driveState.lastNotifiedSeverity = HealthSeverity.healthy.rawValue
                driveState.lastRecoveryTimestamp = nowTs

                // Immediately clear per-drive issue cooldowns on recovery (preserving DAILY_DIGEST)
                // so a genuine re-failure after recovery is never silently suppressed for 58 minutes.
                let prefix = "\(driveKey):"
                let digestScopedKey = "\(driveKey):DAILY_DIGEST"
                for key in Array(state.lastAlertTimestampByCode.keys)
                where key != digestScopedKey && (key.hasPrefix(prefix) || !key.contains(":")) {
                    state.lastAlertTimestampByCode.removeValue(forKey: key)
                }

                if cfg.enableNativeNotifications {
                    group.enter()
                    MacOSNotifier.shared.postNotification(
                        title: recoveryTitle,
                        subtitle: "Score: \(snapshot.healthScore)/100",
                        body: "All storage and filesystem health checks passed.",
                        identifier: "disk-health-alert-\(driveKey)",
                        isCritical: false,
                        playSound: false,
                        driveKey: driveKey,
                        issueCode: "RECOVERED"
                    ) {
                        group.leave()
                    }
                }

                let msg = TelegramNotifier.shared.formatReportHTML(snapshot: snapshot, title: recoveryTitle)
                if !ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    group.enter()
                    TelegramNotifier.shared.sendMessageAsync(htmlText: msg, disableNotification: true) { _ in
                        group.leave()
                    }
                }
                if !ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    group.enter()
                    WebhookNotifier.shared.sendWebhookAsync(snapshot: snapshot, title: recoveryTitle, eventType: "health_recovered") { _ in
                        group.leave()
                    }
                }
                executeAlertScriptAsync(snapshot: snapshot, title: recoveryTitle, eventType: "health_recovered")
            }
            state.drives[driveKey] = driveState
        }

        let prevOverallSeverity = HealthSeverity(rawValue: state.getDriveState(key: driveKey).lastOverallSeverity)
        if !deferSeverityUpdateForHysteresis {
            state.updateDriveState(key: driveKey) {
                $0.lastOverallSeverity = snapshot.overallSeverity.rawValue
            }
        }

        let historyRates = TelemetryHistoryStore.shared.computeRateMetrics(for: snapshot)
        let plannedRules = ActionRuleEngine.shared.planMatchingRulesLocked(
            for: snapshot,
            previousSeverity: prevOverallSeverity,
            state: &state,
            config: cfg,
            historyRates: historyRates,
            nowTs: nowTs,
            forceDryRun: false
        )

        return plannedRules
    }

    /// Determines whether the consolidated daily fleet digest is due at `nowTs`.
    static func shouldSendDailyDigest(state: DiskPersistentState, config cfg: DiskHealthConfig, nowTs: TimeInterval) -> Bool {
        guard state.dailySummaryEnabled else { return false }
        let nowDate = Date(timeIntervalSince1970: nowTs)
        let currentHour = Calendar.current.component(.hour, from: nowDate)
        guard currentHour >= cfg.dailyDigestHour else { return false }
        let todayStr = dailyDigestDateFormatter.string(from: nowDate)
        return state.lastDailySummaryDate != todayStr
    }

    /// Evaluates fleet-level alerts (HOST_THERMAL_CRITICAL, TM_BACKUP_STALE) and dispatches ONE consolidated
    /// Daily Fleet Digest across Telegram, Webhook, and Alert Script when due.
    func processFleetAlertsAndDigestLocked(
        multiSnapshot: MultiDiskHealthSnapshot,
        state: inout DiskPersistentState,
        config cfg: DiskHealthConfig,
        nowTs: TimeInterval
    ) {
        let group = self.notificationGroup
        let cooldown = cfg.alertCooldownSeconds
        let representativeSnap = multiSnapshot.primarySnapshot ?? multiSnapshot.disks.first

        // 1. Fleet-level issues (deduplicated once across entire host/fleet)
        if !multiSnapshot.fleetIssues.isEmpty {
            var dueFleetIssues: [HealthIssue] = []
            for issue in multiSnapshot.fleetIssues {
                if Self.isIssueSnoozed(driveKey: "fleet", issueCode: issue.code, in: state, nowTs: nowTs) {
                    continue
                }
                let key = "fleet:\(issue.code)"
                let lastSent = state.lastAlertTimestampByCode[key] ?? 0
                if (nowTs - lastSent) >= cooldown {
                    state.lastAlertTimestampByCode[key] = nowTs
                    dueFleetIssues.append(issue)
                }
            }
            if !dueFleetIssues.isEmpty {
                let isCrit = dueFleetIssues.contains { $0.severity == .critical }
                let alertTitle = isCrit ? "Fleet Health CRITICAL Alert" : "Fleet Health Warning"
                let body = dueFleetIssues.map { "• \($0.title): \($0.detail)" }.joined(separator: "\n")
                ConfigManager.shared.log("Fleet alert triggered: \(alertTitle) — \(dueFleetIssues.map(\.code).joined(separator: ", "))")

                if cfg.enableNativeNotifications {
                    group.enter()
                    MacOSNotifier.shared.postNotification(
                        title: alertTitle,
                        subtitle: "Fleet Status: \(multiSnapshot.overallSeverity.rawValue)",
                        body: body,
                        identifier: "disk-health-fleet-alert",
                        isCritical: isCrit,
                        playSound: true,
                        driveKey: "fleet",
                        issueCode: dueFleetIssues.first?.code
                    ) {
                        group.leave()
                    }
                }
                let html = TelegramNotifier.shared.formatFleetDigestHTML(multiSnapshot: multiSnapshot, title: alertTitle)
                if !ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dispatchTelegramAsync(htmlText: html, disableNotification: !isCrit)
                }
                if let rep = representativeSnap {
                    if !ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        dispatchWebhookAsync(snapshot: rep, title: alertTitle, eventType: "fleet_alert")
                    }
                    executeAlertScriptAsync(snapshot: rep, title: alertTitle, eventType: "fleet_alert")
                }
            }
        }

        // 2. Consolidated single Fleet Daily Digest across all configured channels
        if Self.shouldSendDailyDigest(state: state, config: cfg, nowTs: nowTs) {
            let todayStr = dailyDigestDateFormatter.string(from: Date(timeIntervalSince1970: nowTs))
            state.lastDailySummaryDate = todayStr
            state.lastAlertTimestampByCode["fleet:DAILY_DIGEST"] = nowTs

            let digestTitle = "Disk Health Monitor — Daily Fleet Digest"
            let html = TelegramNotifier.shared.formatFleetDigestHTML(multiSnapshot: multiSnapshot, title: digestTitle)
            if !ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                dispatchTelegramAsync(htmlText: html, disableNotification: true)
            }
            if let rep = representativeSnap {
                if !ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dispatchWebhookAsync(snapshot: rep, title: digestTitle, eventType: "daily_digest")
                }
                executeAlertScriptAsync(snapshot: rep, title: digestTitle, eventType: "daily_digest")
            }
        }
    }

    static func makeCleanAlertScriptEnvironment(snapshot: DiskHealthSnapshot, title: String, eventType: String) -> [String: String] {
        var env: [String: String] = [:]
        let safeKeys = ["PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "SHELL", "TMPDIR"]
        let currentEnv = ProcessInfo.processInfo.environment
        for k in safeKeys {
            if let val = currentEnv[k] { env[k] = val }
        }
        if env["PATH"] == nil {
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        }
        env["DISK_HEALTH_EVENT"] = eventType
        env["DISK_HEALTH_TITLE"] = title
        env["DISK_HEALTH_SEVERITY"] = snapshot.overallSeverity.rawValue
        env["DISK_HEALTH_SCORE"] = "\(snapshot.healthScore)"
        env["DISK_HEALTH_DEVICE"] = "\(snapshot.vendorName) \(snapshot.productName)".trimmingCharacters(in: .whitespaces)
        env["DISK_HEALTH_DRIVE_KEY"] = snapshot.driveKey
        env["DISK_HEALTH_SERIAL"] = snapshot.serialNumber
        env["DISK_HEALTH_BSD_NAME"] = snapshot.bsdName
        env["DISK_HEALTH_MOUNT_POINT"] = snapshot.mountPoint
        env["DISK_HEALTH_TEMP_C"] = "\(snapshot.temperatureCelsius)"
        env["DISK_HEALTH_ISSUES"] = snapshot.issues.map { "[\($0.code)] \($0.title)" }.joined(separator: "; ")
        return env
    }

    static func makeRuleScriptEnvironment(snapshot: DiskHealthSnapshot, rule: ActionRule, triggerReason: String) -> [String: String] {
        var env = makeCleanAlertScriptEnvironment(
            snapshot: snapshot,
            title: "Automation Rule: \(rule.name)",
            eventType: "automation_rule"
        )
        env["DISK_HEALTH_RULE_ID"] = rule.id
        env["DISK_HEALTH_RULE_NAME"] = rule.name
        env["DISK_HEALTH_TRIGGER_REASON"] = triggerReason
        env["DISK_HEALTH_ACTION_TYPE"] = rule.actionType.rawValue
        return env
    }

    /// Expands tilde and validates that a user-configured script exists, is executable, and is securely user/root-owned.
    static func validateExecutableScript(rawPath: String, missingReason: String) -> Result<String, DiskHealthError> {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.configurationInvalid(reason: missingReason))
        }
        let expandedPath = (trimmed as NSString).expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: expandedPath) else {
            return .failure(.scriptNotExecutable(path: expandedPath))
        }
        guard ConfigManager.isSecureUserOwnedFile(atPath: expandedPath) else {
            return .failure(.configurationInvalid(reason: "Script '\(expandedPath)' must be owned by current user (or root) and not group/world-writable."))
        }
        return .success(expandedPath)
    }

    func testAlertScriptResult(snapshot: DiskHealthSnapshot, timeoutSec: TimeInterval = 15.0) -> Result<String, DiskHealthError> {
        let validated = Self.validateExecutableScript(
            rawPath: ConfigManager.shared.resolvedAlertScriptPath,
            missingReason: "No alert script configured. Set alertScriptPath in Settings or via ALERT_SCRIPT_PATH environment variable."
        )
        let expandedPath: String
        switch validated {
        case .success(let p): expandedPath = p
        case .failure(let err): return .failure(err)
        }

        let cleanEnv = Self.makeCleanAlertScriptEnvironment(snapshot: snapshot, title: "\(snapshot.productName) Alert Script Test", eventType: "test_alert")
        let runResult = SubprocessRunner.run(
            executable: expandedPath,
            arguments: [],
            environment: cleanEnv,
            timeoutSeconds: timeoutSec
        )

        let outputStr = runResult.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let outSuffix = outputStr.isEmpty ? "" : "\n\(outputStr)"
        if runResult.timedOut {
            return .failure(.scriptExecutionFailed(exitCode: -1, output: "❌ Alert script timed out after \(Int(timeoutSec))s.\(outSuffix)"))
        }
        if runResult.exitCode == 0 {
            return .success("✅ Alert script executed successfully (exit code 0).\(outSuffix)")
        } else {
            return .failure(.scriptExecutionFailed(exitCode: runResult.exitCode, output: "❌ Alert script failed with exit code \(runResult.exitCode).\(outSuffix)"))
        }
    }

    func executeAlertScriptAsync(snapshot: DiskHealthSnapshot, title: String, eventType: String) {
        let rawScriptPath = ConfigManager.shared.resolvedAlertScriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawScriptPath.isEmpty else { return }
        let expandedPath: String
        switch Self.validateExecutableScript(rawPath: rawScriptPath, missingReason: "") {
        case .success(let p):
            expandedPath = p
        case .failure(let err):
            ConfigManager.shared.log("Alert script skipped: \(err.localizedDescription)")
            return
        }

        let group = self.notificationGroup
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            let cleanEnv = Self.makeCleanAlertScriptEnvironment(snapshot: snapshot, title: title, eventType: eventType)
            let runResult = SubprocessRunner.run(
                executable: expandedPath,
                arguments: [],
                environment: cleanEnv,
                timeoutSeconds: 15.0
            )
            if runResult.timedOut {
                ConfigManager.shared.log("Alert script timed out after 15s (\(expandedPath))")
            } else if runResult.exitCode != 0 {
                let errOut = String(runResult.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
                let suffix = errOut.isEmpty ? "" : " | output: \(errOut)"
                ConfigManager.shared.log("Alert script failed (\(expandedPath)): exit=\(runResult.exitCode)\(suffix)")
            } else {
                ConfigManager.shared.log("Alert script executed (\(expandedPath)): exit=0")
            }
        }
    }

    /// Schedules a coalesced utility-QoS outbox drain with a 5s scheduling budget after awake refreshes.
    /// Avoids extra timers, skips sleeping or suppressed sessions, and relies on the shared nonblocking
    /// drain lease in `AlertOutboxStore`. Delivery is at-least-once after a crash.
    func scheduleOutboxDrain(now: TimeInterval = Date().timeIntervalSince1970) {
        guard !isSystemSleepingProvider(), allowNotificationsProvider() else { return }
        guard FileManager.default.fileExists(atPath: outbox.filePath) else { return }

        drainStateLock.lock()
        if isDrainInFlight {
            drainStateLock.unlock()
            return
        }
        isDrainInFlight = true
        drainStateLock.unlock()

        let group = notificationGroup
        group.enter()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                self?.drainStateLock.lock()
                self?.isDrainInFlight = false
                self?.drainStateLock.unlock()
                group.leave()
            }
            guard let self = self,
                  !self.isSystemSleepingProvider(),
                  self.allowNotificationsProvider() else {
                return
            }
            _ = self.drainOutbox(nowTs: now, maxDurationSeconds: 5.0)
        }
    }

    private func defaultCanAttemptItem(_ item: AlertOutboxItem, nowTs: TimeInterval, loadedState: DiskPersistentState?) -> Bool {
        guard !isSystemSleepingProvider(), allowNotificationsProvider() else { return false }
        if let state = loadedState,
           (item.eventType == "health_alert" || item.eventType == "fleet_alert"),
           Self.isIssueSnoozed(driveKey: item.driveKey, issueCode: item.issueCode, in: state, nowTs: nowTs) {
            return false
        }
        switch item.channel {
        case .telegram:
            let token = ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let chatId = ConfigManager.shared.resolvedTelegramChatId.trimmingCharacters(in: .whitespacesAndNewlines)
            return !token.isEmpty && !chatId.isEmpty
        case .webhook:
            let url = ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            return !url.isEmpty
        case .script:
            if case .success = Self.validateExecutableScript(rawPath: ConfigManager.shared.resolvedAlertScriptPath, missingReason: "") {
                return true
            }
            return false
        }
    }

    /// Drains due alert outbox retries (used by Menu Bar wake/background refreshes, metrics polls, and CLI `--check`).
    /// Skips disabled channels, locked credentials, sleeping sessions, and snoozed alerts without advancing
    /// retry counts. Shares a nonblocking process-wide drain lease via `AlertOutboxStore`.
    /// Delivery is at-least-once after a crash.
    @discardableResult
    func drainOutbox(
        nowTs: TimeInterval = Date().timeIntervalSince1970,
        maxDurationSeconds: TimeInterval = 10.0
    ) -> (delivered: Int, remaining: Int) {
        guard !isSystemSleepingProvider(), allowNotificationsProvider() else {
            return (0, outbox.pendingItems(nowTs: nowTs).count)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + max(0.5, maxDurationSeconds)
        var didLoadState = false
        var cachedState: DiskPersistentState? = nil

        return outbox.drainDueItems(
            nowTs: nowTs,
            maxDurationSeconds: maxDurationSeconds,
            shouldAttempt: { item in
                guard !isSystemSleepingProvider(), allowNotificationsProvider() else { return false }
                if let customCheck = canAttemptItemProvider {
                    return customCheck(item, nowTs)
                }
                if !didLoadState {
                    didLoadState = true
                    cachedState = PersistentStateStore.loadStateIfAvailable()
                }
                return defaultCanAttemptItem(item, nowTs: nowTs, loadedState: cachedState)
            },
            sender: { item in
                let remainingBudget = max(0.5, min(8.0, deadline - ProcessInfo.processInfo.systemUptime))
                if let handler = deliveryHandler {
                    return handler(item, remainingBudget)
                }
                switch item.channel {
                case .telegram:
                    guard let html = item.htmlText, !html.isEmpty else {
                        return (true, nil, "")
                    }
                    let token = ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    let chatId = ConfigManager.shared.resolvedTelegramChatId.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !token.isEmpty && !chatId.isEmpty else {
                        return (false, 120.0, SecretStore.shared.isKeychainLockedWarning ? "Keychain locked" : "Telegram unconfigured")
                    }
                    let sem = DispatchSemaphore(value: 0)
                    let box = LockedDeliveryOutcome()
                    TelegramNotifier.shared.sendMessageDetailedAsync(htmlText: html, disableNotification: false) { ok, retryAfter, err in
                        box.set((ok, retryAfter, err))
                        sem.signal()
                    }
                    if sem.wait(timeout: .now() + remainingBudget) == .timedOut {
                        return (false, nil, "Telegram outbox retry timed out")
                    }
                    return box.get()

                case .webhook:
                    let url = ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else {
                        return (false, 120.0, SecretStore.shared.isKeychainLockedWarning ? "Keychain locked" : "Webhook unconfigured")
                    }
                    guard let data = item.snapshotJSON,
                          let snap = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: data) else {
                        return (true, nil, "")
                    }
                    let sem = DispatchSemaphore(value: 0)
                    let box = LockedDeliveryOutcome()
                    WebhookNotifier.shared.sendWebhookDetailedAsync(snapshot: snap, title: item.title, eventType: item.eventType) { ok, retryAfter, err in
                        box.set((ok, retryAfter, err))
                        sem.signal()
                    }
                    if sem.wait(timeout: .now() + remainingBudget) == .timedOut {
                        return (false, nil, "Webhook outbox retry timed out")
                    }
                    return box.get()

                case .script:
                    guard let data = item.snapshotJSON,
                          let snap = try? JSONDecoder().decode(DiskHealthSnapshot.self, from: data),
                          case .success(let path) = Self.validateExecutableScript(rawPath: ConfigManager.shared.resolvedAlertScriptPath, missingReason: "") else {
                        return (true, nil, "")
                    }
                    let env = Self.makeCleanAlertScriptEnvironment(snapshot: snap, title: item.title, eventType: item.eventType)
                    let res = SubprocessRunner.run(executable: path, arguments: [], environment: env, timeoutSeconds: remainingBudget)
                    return (res.exitCode == 0 && !res.timedOut, nil, res.combinedOutput)
                }
            }
        )
    }
}

private final class LockedDeliveryOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: (Bool, TimeInterval?, String) = (false, nil, "Unknown")
    func set(_ val: (Bool, TimeInterval?, String)) {
        lock.lock(); outcome = val; lock.unlock()
    }
    func get() -> (Bool, TimeInterval?, String) {
        lock.lock(); defer { lock.unlock() }; return outcome
    }
}
