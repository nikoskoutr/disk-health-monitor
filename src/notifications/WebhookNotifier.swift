// ============================================================================
// File: WebhookNotifier.swift
// Module: Layer 3 (Telemetry & Domain Engine / Notifications)
// Purpose: Universal multi-platform webhook dispatcher supporting Discord, Slack,
//          Home Assistant, and generic JSON endpoints with URL redaction.
// Concurrency: Thread-safe singleton using asynchronous URLSession tasks.
// ============================================================================

import Foundation

// MARK: - Universal Multi-Platform Webhook Notifier (Discord, Slack, Home Assistant, Generic JSON)

/// Asynchronous notification adapter dispatching webhook payloads across multiple services.
final class WebhookNotifier {
    static let shared = WebhookNotifier()
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12.0
        config.timeoutIntervalForResource = 15.0
        self.session = URLSession(configuration: config)
    }

    static func redactWebhookUrl(_ text: String, webhookUrl: String) -> String {
        guard !webhookUrl.isEmpty else { return text }
        var result = text.replacingOccurrences(of: webhookUrl, with: "[REDACTED_WEBHOOK_URL]")
        if let url = URL(string: webhookUrl) {
            if let password = url.password, !password.isEmpty {
                result = result.replacingOccurrences(of: password, with: "[REDACTED_PASSWORD]")
            }
            if let user = url.user, !user.isEmpty, url.password != nil {
                result = result.replacingOccurrences(of: user, with: "[REDACTED_USER]")
            }
            // Scope path replacement to host+path when short, or full path when specific (>= 12 chars)
            if !url.path.isEmpty && url.path != "/" {
                if let host = url.host, !host.isEmpty {
                    result = result.replacingOccurrences(of: "\(host)\(url.path)", with: "\(host)/[REDACTED_WEBHOOK_PATH]")
                }
                if url.path.count >= 6 {
                    result = result.replacingOccurrences(of: url.path, with: "/[REDACTED_WEBHOOK_PATH]")
                }
            }
            if let query = url.query, !query.isEmpty {
                result = result.replacingOccurrences(of: query, with: "[REDACTED_QUERY]")
            }
        }
        return result
    }

    private static func sanitizeMentions(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "@everyone", with: "@\u{200B}everyone")
            .replacingOccurrences(of: "@here", with: "@\u{200B}here")
    }

    private static func truncateLineBounded(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        var kept: [String] = []
        var total = 0
        for line in text.components(separatedBy: "\n") {
            let add = line.count + (kept.isEmpty ? 0 : 1)
            if total + add > maxLength { break }
            kept.append(line)
            total += add
        }
        if kept.isEmpty {
            return String(text.prefix(maxLength)) + "\n... [truncated]"
        }
        return kept.joined(separator: "\n") + "\n... [truncated]"
    }

    static func buildPayload(snapshot: DiskHealthSnapshot, title: String, eventType: String, redactSerials: Bool = false) -> [String: Any] {
        let issueSummaries = snapshot.issues.map { "\($0.severity.emoji) [\($0.code)] \(sanitizeMentions($0.title)): \(sanitizeMentions($0.detail))" }
        let issuesText = issueSummaries.isEmpty ? "All storage and filesystem health checks passed." : issueSummaries.joined(separator: "\n")
        let tempText: String = {
            guard snapshot.hasTemperature else { return "N/A" }
            return snapshot.smartValid
                ? "\(snapshot.temperatureCelsius)°C (Peak: \(snapshot.peakTemperatureCelsius)°C)"
                : "\(snapshot.temperatureCelsius)°C (Die Sensor)"
        }()
        let safeTitle = sanitizeMentions(title)
        let safeDevice = sanitizeMentions("\(snapshot.vendorName) \(snapshot.productName)".trimmingCharacters(in: .whitespaces))
        let safeMount = snapshot.isMounted ? sanitizeMentions(snapshot.mountPoint) : "UNMOUNTED"
        let discordMarkdown = """
        \(snapshot.overallSeverity.emoji) **\(safeTitle)**
        • **Status:** \(snapshot.overallSeverity.rawValue) (Score: \(snapshot.healthScore)/100)
        • **Device:** \(safeDevice) (`\(snapshot.bsdName.isEmpty ? "offline" : snapshot.bsdName)`)
        • **Bus / Link:** \(snapshot.interconnectType) • \(snapshot.linkSpeedFormatted)
        • **Volume:** \(safeMount)
        • **Temperature:** \(tempText)
        • **Findings:**
        \(issuesText)
        """
        let slackMarkdown = """
        \(snapshot.overallSeverity.emoji) *\(safeTitle)*
        • *Status:* \(snapshot.overallSeverity.rawValue) (Score: \(snapshot.healthScore)/100)
        • *Device:* \(safeDevice) (`\(snapshot.bsdName.isEmpty ? "offline" : snapshot.bsdName)`)
        • *Bus / Link:* \(snapshot.interconnectType) • \(snapshot.linkSpeedFormatted)
        • *Volume:* \(safeMount)
        • *Temperature:* \(tempText)
        • *Findings:*
        \(issuesText)
        """

        let trimmedDiscord = truncateLineBounded(discordMarkdown, maxLength: 1900)
        let trimmedSlack = truncateLineBounded(slackMarkdown, maxLength: 1900)
        let safeUsedPercent = snapshot.usedPercent.isFinite ? snapshot.usedPercent : 0.0

        return [
            "content": trimmedDiscord, // Discord / Mattermost compatibility
            "text": trimmedSlack,      // Slack compatibility
            "message": trimmedSlack,   // ntfy compatibility
            "event": eventType,
            "title": safeTitle,
            "timestamp": snapshot.formattedTime,
            "overallSeverity": snapshot.overallSeverity.rawValue,
            "healthScore": snapshot.healthScore,
            "device": [
                "vendorName": snapshot.vendorName,
                "productName": snapshot.productName,
                "bsdName": snapshot.bsdName,
                "serialNumber": redactSerials ? "[REDACTED]" : snapshot.serialNumber,
                "interconnectType": snapshot.interconnectType,
                "linkSpeedFormatted": snapshot.linkSpeedFormatted
            ],
            "filesystem": [
                "isMounted": snapshot.isMounted,
                "mountPoint": snapshot.mountPoint,
                "freeBytes": snapshot.freeBytes,
                "purgeableBytes": snapshot.purgeableBytes,
                "totalBytes": snapshot.totalBytes,
                "usedPercent": safeUsedPercent
            ],
            "smart": [
                "valid": snapshot.smartValid,
                "sourceType": snapshot.smartSourceType,
                "hasTemperature": snapshot.hasTemperature,
                "temperatureCelsius": snapshot.temperatureCelsius,
                "peakTemperatureCelsius": snapshot.peakTemperatureCelsius,
                "lifeRemainingPercent": snapshot.lifeRemainingPercent,
                "availableSpare": snapshot.availableSpare,
                "mediaErrors": snapshot.mediaErrors,
                "unsafeShutdowns": snapshot.unsafeShutdowns,
                "totalTerabytesWritten": snapshot.totalTerabytesWritten,
                "busErrorCount": snapshot.busErrorCount,
                "busResetCount": snapshot.busResetCount,
                "isControllerUnresponsive": snapshot.isControllerUnresponsive,
                "damagedExtentsCount": snapshot.damagedExtents.count
            ],
            "issues": snapshot.issues.map { [
                "code": $0.code,
                "severity": $0.severity.rawValue,
                "title": $0.title,
                "detail": $0.detail
            ] }
        ]
    }

    private func postWebhook(
        rawUrl: String,
        payload: [String: Any],
        isTest: Bool = false,
        completion: @escaping (Bool, Int, TimeInterval?, String) -> Void
    ) {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http") else {
            completion(false, 0, nil, "Please enter a valid HTTP/HTTPS Webhook URL.")
            return
        }

        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(false, 0, nil, "Failed to serialize webhook JSON payload.")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                let safeErr = WebhookNotifier.redactWebhookUrl(error.localizedDescription, webhookUrl: trimmed)
                completion(false, 0, nil, safeErr)
                return
            }
            let httpResp = response as? HTTPURLResponse
            let statusCode = httpResp?.statusCode ?? 0
            var retryAfter: TimeInterval? = nil
            if let hdr = httpResp?.value(forHTTPHeaderField: "Retry-After"), let secs = TimeInterval(hdr) {
                retryAfter = secs
            }
            if (200...299).contains(statusCode) {
                completion(true, statusCode, nil, isTest ? "Webhook test payload delivered (HTTP \(statusCode))!" : "Webhook payload delivered (HTTP \(statusCode)).")
            } else {
                let rawResp = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
                let safeResp = WebhookNotifier.redactWebhookUrl(rawResp, webhookUrl: trimmed)
                completion(false, statusCode, retryAfter, "HTTP \(statusCode): \(safeResp)")
            }
        }
        task.resume()
    }

    func sendWebhookDetailedAsync(
        snapshot: DiskHealthSnapshot,
        title: String,
        eventType: String = "health_alert",
        completion: @escaping (Bool, TimeInterval?, String) -> Void
    ) {
        let webhookUrlStr = ConfigManager.shared.resolvedWebhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !webhookUrlStr.isEmpty else {
            completion(false, nil, "Webhook not configured")
            return
        }
        let redact = ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts
        let payload = WebhookNotifier.buildPayload(snapshot: snapshot, title: title, eventType: eventType, redactSerials: redact)
        postWebhook(rawUrl: webhookUrlStr, payload: payload, isTest: false) { ok, statusCode, retryAfter, msg in
            if ok {
                ConfigManager.shared.log("Webhook notification sent successfully (HTTP \(statusCode)).")
            } else {
                ConfigManager.shared.log("Webhook send error: \(msg)")
            }
            completion(ok, retryAfter, msg)
        }
    }

    func sendWebhookAsync(snapshot: DiskHealthSnapshot, title: String, eventType: String = "health_alert", completion: ((Bool) -> Void)? = nil) {
        sendWebhookDetailedAsync(snapshot: snapshot, title: title, eventType: eventType) { ok, _, _ in
            completion?(ok)
        }
    }

    func sendTestWebhook(webhookUrl: String, completion: @escaping (Bool, String) -> Void) {
        let trimmed = webhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http") else {
            completion(false, "Please enter a valid HTTP/HTTPS Webhook URL.")
            return
        }

        let snap = DiskHealthMonitor.shared.currentSnapshot ?? DiskHealthMonitor.shared.evaluateHealth(forceCanary: false, allowNotifications: false, persistState: false)
        let redact = ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts
        let payload = WebhookNotifier.buildPayload(snapshot: snap, title: "Disk Health Monitor Webhook Test", eventType: "test_alert", redactSerials: redact)
        postWebhook(rawUrl: trimmed, payload: payload, isTest: true) { ok, _, _, msg in
            completion(ok, msg)
        }
    }
}

extension WebhookNotifier: @unchecked Sendable {}
