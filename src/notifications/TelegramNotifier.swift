// ============================================================================
// File: TelegramNotifier.swift
// Module: Layer 3 (Telemetry & Domain Engine / Notifications)
// Purpose: Dispatches asynchronous HTML alert messages and diagnostic summaries
//          via Telegram Bot API with token redaction and ephemeral URLSession.
// Concurrency: Thread-safe singleton using asynchronous URLSession tasks.
// ============================================================================

import Foundation

// MARK: - Telegram Notifier

/// Asynchronous notification adapter for dispatching alerts via the Telegram Bot API.
final class TelegramNotifier {
    static let shared = TelegramNotifier()
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12.0
        config.timeoutIntervalForResource = 15.0
        self.session = URLSession(configuration: config)
    }

    static func redactToken(_ text: String, token: String) -> String {
        guard !token.isEmpty else { return text }
        var result = text.replacingOccurrences(of: token, with: "[REDACTED_TOKEN]")
        if let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), encoded != token {
            result = result.replacingOccurrences(of: encoded, with: "[REDACTED_TOKEN]")
        }
        return result
    }

    /// Truncates Telegram HTML safely on line boundaries using UTF-16 code units (matching Telegram API limit)
    /// so open `<b>`/`<code>` tags are never split mid-tag.
    private static func truncateTelegramHTML(_ html: String, maxLength: Int = 3980) -> String {
        guard html.utf16.count > maxLength else { return html }
        var kept: [String] = []
        var total = 0
        for line in html.components(separatedBy: "\n") {
            let addition = line.utf16.count + (kept.isEmpty ? 0 : 1)
            if total + addition > maxLength { break }
            kept.append(line)
            total += addition
        }
        if kept.isEmpty {
            return boundedEscapedPlainSnippet(html, maxLength: maxLength) + "\n... [truncated]"
        }
        return kept.joined(separator: "\n") + "\n... [truncated]"
    }

    /// Escapes `&`, `<`, `>` first and slices without splitting an HTML entity or exceeding `maxLength`.
    private static func boundedEscapedPlainSnippet(_ raw: String, maxLength: Int) -> String {
        var result = ""
        result.reserveCapacity(min(raw.count, maxLength))
        var count = 0
        for ch in raw {
            let piece: String
            switch ch {
            case "&": piece = "&amp;"
            case "<": piece = "&lt;"
            case ">": piece = "&gt;"
            default: piece = String(ch)
            }
            if count + piece.count > maxLength { break }
            result.append(piece)
            count += piece.count
        }
        return result
    }

    private func postTelegramPayload(
        token rawToken: String,
        chatId rawChatId: String,
        htmlText: String,
        disableNotification: Bool,
        isTest: Bool = false,
        completion: @escaping (Bool, TimeInterval?, String) -> Void
    ) {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatId = rawChatId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            completion(false, nil, "Bot token cannot be empty.")
            return
        }
        guard !chatId.isEmpty else {
            completion(false, nil, "Chat ID cannot be empty.")
            return
        }
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else {
            completion(false, nil, "Invalid Telegram API URL.")
            return
        }

        let safeText = Self.truncateTelegramHTML(htmlText)
        let payload: [String: Any] = [
            "chat_id": chatId,
            "text": safeText,
            "parse_mode": "HTML",
            "disable_notification": disableNotification
        ]

        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(false, nil, "Failed to serialize Telegram payload.")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                let safeErr = TelegramNotifier.redactToken(error.localizedDescription, token: token)
                completion(false, nil, safeErr)
                return
            }
            let httpResp = response as? HTTPURLResponse
            let statusCode = httpResp?.statusCode ?? 0
            if statusCode == 200,
               let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = json["ok"] as? Bool, ok {
                completion(true, nil, isTest ? "Test message delivered successfully!" : "Telegram message delivered successfully.")
            } else {
                var retryAfter: TimeInterval? = nil
                if let hdr = httpResp?.value(forHTTPHeaderField: "Retry-After"), let secs = TimeInterval(hdr) {
                    retryAfter = secs
                }
                let desc: String
                if let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let params = json["parameters"] as? [String: Any],
                       let ra = params["retry_after"] as? NSNumber {
                        retryAfter = ra.doubleValue
                    }
                    desc = (json["description"] as? String) ?? "HTTP \(statusCode)"
                } else {
                    desc = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
                }
                let safeDesc = TelegramNotifier.redactToken(desc, token: token)
                completion(false, retryAfter, safeDesc)
            }
        }
        task.resume()
    }

    func sendMessageDetailedAsync(
        htmlText: String,
        disableNotification: Bool = false,
        completion: @escaping (Bool, TimeInterval?, String) -> Void
    ) {
        let token = ConfigManager.shared.resolvedTelegramBotToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatId = ConfigManager.shared.resolvedTelegramChatId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !chatId.isEmpty else {
            completion(false, nil, "Telegram not configured")
            return
        }
        postTelegramPayload(token: token, chatId: chatId, htmlText: htmlText, disableNotification: disableNotification, isTest: false) { ok, retryAfter, msg in
            if ok {
                ConfigManager.shared.log("Telegram notification sent successfully.")
            } else {
                ConfigManager.shared.log("Telegram send error: \(msg)")
            }
            completion(ok, retryAfter, msg)
        }
    }

    func sendMessageAsync(htmlText: String, disableNotification: Bool = false, completion: ((Bool) -> Void)? = nil) {
        sendMessageDetailedAsync(htmlText: htmlText, disableNotification: disableNotification) { ok, _, _ in
            completion?(ok)
        }
    }

    @discardableResult
    func sendMessage(htmlText: String, disableNotification: Bool = false) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var success = false
        sendMessageAsync(htmlText: htmlText, disableNotification: disableNotification) { ok in
            resultLock.lock()
            success = ok
            resultLock.unlock()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 16.0)
        resultLock.lock()
        let finalResult = success
        resultLock.unlock()
        return finalResult
    }

    func sendTestMessage(token: String, chatId: String, completion: @escaping (Bool, String) -> Void) {
        postTelegramPayload(
            token: token,
            chatId: chatId,
            htmlText: "🔔 <b>Disk Health Monitor Test Alert</b>\n\nTelegram notification connection is working properly!",
            disableNotification: false,
            isTest: true
        ) { ok, _, msg in
            completion(ok, msg)
        }
    }

    func escapeHTML(_ raw: String) -> String {
        return raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    func formatReportHTML(snapshot: DiskHealthSnapshot, title: String, redactSerials: Bool? = nil) -> String {
        let shouldRedactSerial = redactSerials ?? ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts
        let statusLine = "\(snapshot.overallSeverity.emoji) <b>\(escapeHTML(title))</b>"
        let mountState = snapshot.isMounted
            ? "✅ Mounted (<code>\(escapeHTML(snapshot.mountPoint))</code>, \(snapshot.isReadOnly ? "⚠️ READ-ONLY" : "R/W"))"
            : "❌ <b>UNMOUNTED / OFFLINE</b>"
        let purgeableNote = snapshot.purgeableBytes > 0 ? " [Purgeable: \(formatBytes(snapshot.purgeableBytes))]" : ""
        let capacityLine = snapshot.isMounted
            ? String(format: "%@ used / %@ free (%.1f%% of %@)%@",
                     formatBytes(snapshot.usedBytes),
                     formatBytes(snapshot.freeBytes),
                     snapshot.usedPercent,
                     formatBytes(snapshot.totalBytes),
                     purgeableNote)
            : "N/A"
        let smartTemp: String
        if snapshot.hasTemperature {
            smartTemp = snapshot.smartValid
                ? "\(snapshot.temperatureCelsius)°C (Peak: \(snapshot.peakTemperatureCelsius)°C)"
                : "\(snapshot.temperatureCelsius)°C (Die Sensor)"
        } else {
            smartTemp = "N/A"
        }
        let smartLife = snapshot.smartValid ? "\(snapshot.lifeRemainingPercent)% remaining (Spare: \(snapshot.availableSpare)%)" : "N/A"
        let smartTbw = snapshot.smartValid ? String(format: "%.2f TBW / %.2f TB Read", snapshot.totalTerabytesWritten, snapshot.totalTerabytesRead) : "N/A"
        let smartCounters = snapshot.smartValid
            ? "POH: \(snapshot.powerOnHours)h | Cycles: \(snapshot.powerCycles) | Unsafe: \(snapshot.unsafeShutdowns) | Media Err: \(snapshot.mediaErrors)"
            : "N/A"
        let canaryStr: String
        switch snapshot.canaryStatus {
        case .ok:
            canaryStr = String(format: "✅ OK (%.2f ms)", snapshot.canaryLatencyMs)
        case .fallbackReadDir:
            canaryStr = String(format: "✅ Read-Only Dir Probe (%.2f ms)", snapshot.canaryLatencyMs)
        case .disabled, .skippedReadOnly, .skippedSleep, .skippedBusy, .skippedRotational:
            canaryStr = "⚪️ \(escapeHTML(snapshot.canaryStatus.displayLabel))"
        case .failed:
            canaryStr = "❌ FAILED (\(escapeHTML(snapshot.canaryError)))"
        }

        let serialDisplay = shouldRedactSerial ? "[REDACTED]" : (snapshot.serialNumber.isEmpty ? "N/A" : snapshot.serialNumber)

        var lines: [String] = [
            statusLine,
            "━━━━━━━━━━━━━━━━━━━━",
            "• <b>Status:</b> \(snapshot.overallSeverity.rawValue) (Score: \(snapshot.healthScore)/100)",
            "• <b>Device:</b> \(escapeHTML(snapshot.vendorName)) \(escapeHTML(snapshot.productName)) (<code>\(escapeHTML(snapshot.bsdName.isEmpty ? "offline" : snapshot.bsdName))</code>)",
            "• <b>Bus / Link:</b> \(escapeHTML(snapshot.interconnectType)) • \(escapeHTML(snapshot.linkSpeedFormatted))",
            "• <b>Serial:</b> <code>\(escapeHTML(serialDisplay))</code>",
            "• <b>Volume:</b> \(mountState)",
            "• <b>Capacity:</b> \(capacityLine)",
            "• <b>Temperature:</b> \(smartTemp)",
            "• <b>SSD Wear / Spare:</b> \(smartLife)",
            "• <b>Lifetime I/O:</b> \(smartTbw)",
            "• <b>SMART Counters:</b> \(smartCounters)",
            "• <b>Driver I/O Errors:</b> \(snapshot.errorsRead) R / \(snapshot.errorsWritten) W (Retries: \(snapshot.retriesRead) R / \(snapshot.retriesWritten) W)",
            "• <b>I/O Canary Probe:</b> \(canaryStr)",
            "• <b>File System Check:</b> \(escapeHTML(snapshot.lastVerifyResult))"
        ]

        if !snapshot.issues.isEmpty {
            lines.append("")
            lines.append("⚠️ <b>Active Health Findings:</b>")
            for issue in snapshot.issues {
                lines.append("  \(issue.severity.emoji) <b>\(escapeHTML(issue.title)):</b> \(escapeHTML(issue.detail))")
            }
        }

        return lines.joined(separator: "\n")
    }

    func formatFleetDigestHTML(multiSnapshot: MultiDiskHealthSnapshot, title: String = "Disk Health Monitor — Daily Fleet Digest", redactSerials: Bool? = nil) -> String {
        let shouldRedact = redactSerials ?? ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts
        var lines: [String] = [
            "\(multiSnapshot.overallSeverity.emoji) <b>\(escapeHTML(title))</b>",
            "━━━━━━━━━━━━━━━━━━━━",
            "• <b>Fleet Status:</b> \(multiSnapshot.overallSeverity.rawValue) • Worst Score: \(multiSnapshot.worstHealthScore)/100 • Avg: \(multiSnapshot.averageHealthScore)/100",
            "• <b>Drives Monitored:</b> \(multiSnapshot.disks.count) • Active Findings: \(multiSnapshot.totalIssuesCount)"
        ]
        if let tm = multiSnapshot.timeMachineStatus, tm.isConfigured {
            let tmAge = tm.ageHours.map { String(format: "%.1fh ago", $0) } ?? "Unknown"
            lines.append("• <b>Time Machine:</b> \(escapeHTML(tm.destinationNames.joined(separator: ", "))) (Last backup: \(tmAge))")
        }
        lines.append("")
        for d in multiSnapshot.disks {
            let tempStr = d.hasTemperature ? "\(d.temperatureCelsius)°C" : "N/A"
            let wearStr = d.smartValid ? "\(d.lifeRemainingPercent)% life" : "No SMART"
            let freeStr = d.isMounted ? "\(formatBytes(d.freeBytes)) free" : "Unmounted"
            let serTag = shouldRedact || d.serialNumber.isEmpty ? "" : " • <code>\(escapeHTML(d.serialNumber))</code>"
            lines.append("\(d.overallSeverity.emoji) <b>\(escapeHTML(d.productName))</b> (<code>\(escapeHTML(d.bsdName))</code>\(serTag)) — Score \(d.healthScore) • \(tempStr) • \(wearStr) • \(freeStr)")
            for issue in d.issues {
                lines.append("   └ \(issue.severity.emoji) <b>\(escapeHTML(issue.title))</b>")
            }
        }
        if !multiSnapshot.fleetIssues.isEmpty {
            lines.append("")
            lines.append("⚠️ <b>Fleet-Level Findings:</b>")
            for issue in multiSnapshot.fleetIssues {
                lines.append("  \(issue.severity.emoji) <b>\(escapeHTML(issue.title)):</b> \(escapeHTML(issue.detail))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension TelegramNotifier: @unchecked Sendable {}
