// ============================================================================
// File: OpenMetricsServer.swift
// Module: Layer 3 (Telemetry & Networking)
// Purpose: Hardened dual-stack loopback OpenMetrics / Prometheus HTTP exporter.
//          Exposes scrapeable hardware health metrics on 127.0.0.1 / ::1:<port>/metrics,
//          JSON snapshots on /status.json, and unauthenticated /healthz with optional
//          Bearer auth (fail-closed on non-loopback bind addresses).
// Concurrency: Serial lifecycleQueue eliminates start/stop races; leaf lock for state.
// ============================================================================

import Foundation
import Network

public final class OpenMetricsServer: @unchecked Sendable {
    public static let defaultPort: Int = 9102
    public static let maxActiveConnections: Int = 32
    public static let maxRequestHeaderBytes: Int = 4096
    public static let shared = OpenMetricsServer()

    private let lifecycleQueue = DispatchQueue(label: "io.github.disk-health.metrics.lifecycle", qos: .utility)
    private let connectionQueue = DispatchQueue(label: "io.github.disk-health.metrics.connections", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var ipv4Listener: NWListener?
    private var ipv6Listener: NWListener?
    private var currentPort: Int = defaultPort
    private var currentBindAddress: String = "loopback"
    private var currentAuthToken: String?
    private var isRunning: Bool = false
    private var _lastStartError: String? = nil
    private var activeConnectionsCount: Int = 0

    public var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    public var port: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentPort
    }

    public var lastStartError: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastStartError
    }

    private init() {}

    /// Returns true if the requested bind address resolves strictly to local loopback.
    static func isLoopbackBindAddress(_ bindAddress: String) -> Bool {
        let lower = bindAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "loopback" || lower == "127.0.0.1" || lower == "::1" || lower == "localhost"
    }

    /// Constant-time UTF-8 byte comparison to avoid timing side channels on Bearer auth tokens.
    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= (ab[i] ^ bb[i])
        }
        return diff == 0
    }

    private static func saturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? UInt64.max : sum
    }

    /// Starts the OpenMetrics HTTP server synchronously via the serial lifecycle queue.
    /// Fails closed if `bindAddress` is non-loopback and no Bearer auth token is configured.
    @discardableResult
    public func start(port: Int = 9102, bindAddress: String? = nil, authTokenOverride: String? = nil) -> Bool {
        return lifecycleQueue.sync {
            let clampedPort = UInt16(min(max(1024, port), 65535))
            let resolvedBind = (bindAddress ?? ConfigManager.shared.currentConfig.metricsServerBindAddress)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBind = resolvedBind.isEmpty ? "loopback" : resolvedBind
            let token = (authTokenOverride ?? ConfigManager.shared.resolvedMetricsServerAuthToken)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Fail closed: refuse non-loopback bind without Bearer authentication
            if !Self.isLoopbackBindAddress(effectiveBind) && token.isEmpty {
                stopOnLifecycleQueue()
                let errMsg = "Refusing to bind OpenMetrics on non-loopback address '\(effectiveBind)' without a Bearer auth token."
                lock.lock()
                _lastStartError = errMsg
                isRunning = false
                lock.unlock()
                ConfigManager.shared.log("OpenMetrics security guard: \(errMsg)")
                return false
            }

            lock.lock()
            let alreadyMatching = isRunning && currentPort == Int(clampedPort) && currentBindAddress == effectiveBind
            if alreadyMatching { currentAuthToken = token }
            lock.unlock()
            if alreadyMatching {
                return true
            }

            stopOnLifecycleQueue()

            let primaryHost: String = {
                let lower = effectiveBind.lowercased()
                if lower == "loopback" || lower == "localhost" { return "127.0.0.1" }
                return effectiveBind
            }()

            let (primaryListener, primaryErr) = createAndBindListener(host: primaryHost, port: clampedPort)
            guard let listener4 = primaryListener else {
                let errMsg = primaryErr ?? "Could not bind \(primaryHost):\(clampedPort) (port may be in use)."
                lock.lock()
                _lastStartError = errMsg
                isRunning = false
                lock.unlock()
                ConfigManager.shared.log("OpenMetrics server failed on \(primaryHost):\(clampedPort): \(errMsg)")
                return false
            }

            // Dual-stack IPv6 loopback (::1) when binding loopback — best-effort so IPv4-only environments still succeed
            var listener6: NWListener? = nil
            if effectiveBind.lowercased() == "loopback" || effectiveBind.lowercased() == "localhost" {
                let (v6, _) = createAndBindListener(host: "::1", port: clampedPort)
                listener6 = v6
            }

            lock.lock()
            self.ipv4Listener = listener4
            self.ipv6Listener = listener6
            self.currentPort = Int(clampedPort)
            self.currentBindAddress = effectiveBind
            self.currentAuthToken = token
            self.isRunning = true
            self._lastStartError = nil
            lock.unlock()

            let v6Note = listener6 != nil ? " (+ [::1]:\(clampedPort))" : ""
            ConfigManager.shared.log("OpenMetrics server listening on http://\(primaryHost):\(clampedPort)/metrics\(v6Note)")
            return true
        }
    }

    private func createAndBindListener(host: String, port: UInt16) -> (NWListener?, String?) {
        do {
            let tcpOptions = NWProtocolTCP.Options()
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.allowLocalEndpointReuse = true
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                return (nil, "Invalid port \(port)")
            }
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(host),
                port: nwPort
            )

            let newListener = try NWListener(using: params)
            let bindSem = DispatchSemaphore(value: 0)
            let stateLock = NSLock()
            var completed = false
            var succeeded = false
            var errorMessage: String? = nil

            let finishBind: (Bool, String?) -> Void = { ok, err in
                stateLock.lock()
                let shouldSignal = !completed
                if shouldSignal {
                    completed = true
                    succeeded = ok
                    errorMessage = err
                }
                stateLock.unlock()
                if shouldSignal {
                    bindSem.signal()
                }
            }

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                switch state {
                case .ready:
                    finishBind(true, nil)
                case .failed(let err):
                    finishBind(false, err.localizedDescription)
                    guard let self = self, let failedListener = newListener else { return }
                    self.lock.lock()
                    let isPrimary = (self.ipv4Listener === failedListener)
                    if isPrimary {
                        self.ipv4Listener = nil
                        self.isRunning = false
                        self._lastStartError = err.localizedDescription
                    } else if self.ipv6Listener === failedListener {
                        self.ipv6Listener = nil
                    }
                    self.lock.unlock()
                case .cancelled:
                    finishBind(false, "Listener cancelled")
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self, weak newListener] connection in
                guard let newListener else { connection.cancel(); return }
                self?.handleConnection(connection, listener: newListener)
            }

            newListener.start(queue: connectionQueue)
            let waitRes = bindSem.wait(timeout: .now() + 2.0)

            stateLock.lock()
            let ok = succeeded
            let err = (waitRes == .timedOut && !completed) ? "Timed out binding \(host):\(port)" : errorMessage
            stateLock.unlock()

            if ok {
                return (newListener, nil)
            }
            newListener.cancel()
            return (nil, err)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Stops all OpenMetrics listeners synchronously via the serial lifecycle queue.
    public func stop() {
        lifecycleQueue.sync {
            stopOnLifecycleQueue()
        }
    }

    private func stopOnLifecycleQueue() {
        lock.lock()
        let l4 = ipv4Listener
        let l6 = ipv6Listener
        ipv4Listener = nil
        ipv6Listener = nil
        let wasRunning = isRunning || l4 != nil || l6 != nil
        isRunning = false
        currentPort = Self.defaultPort
        currentAuthToken = nil
        lock.unlock()

        l4?.cancel()
        l6?.cancel()
        if wasRunning {
            ConfigManager.shared.log("OpenMetrics server stopped")
        }
    }

    private func handleConnection(_ connection: NWConnection, listener: NWListener) {
        lock.lock()
        if activeConnectionsCount >= Self.maxActiveConnections {
            lock.unlock()
            connection.cancel()
            return
        }
        activeConnectionsCount += 1
        lock.unlock()

        connection.start(queue: connectionQueue)
        receiveRequest(connection: connection, listener: listener)
    }

    private func receiveRequest(connection: NWConnection, listener: NWListener) {
        let stateLock = NSLock()
        var finished = false
        var buffer = Data()

        let markFinishedAndClose: (Bool) -> Void = { [weak self] graceful in
            stateLock.lock()
            let shouldClose = !finished
            finished = true
            stateLock.unlock()
            if shouldClose {
                if graceful {
                    connection.cancel()
                } else {
                    connection.forceCancel()
                }
                self?.lock.lock()
                if let s = self, s.activeConnectionsCount > 0 {
                    s.activeConnectionsCount -= 1
                }
                self?.lock.unlock()
            }
        }

        // Single 5s end-to-end connection watchdog covering fragmented receive and send completion
        connectionQueue.asyncAfter(deadline: .now() + 5.0) {
            markFinishedAndClose(false)
        }

        func sendAndFinish(_ response: String) {
            guard let outData = response.data(using: .utf8) else {
                markFinishedAndClose(false)
                return
            }
            connection.send(content: outData, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                markFinishedAndClose(true)
            })
        }

        func readNextChunk() {
            stateLock.lock()
            // Allow reading up to maxRequestHeaderBytes + 1 so we accurately detect > 4096B headers
            let remaining = (Self.maxRequestHeaderBytes + 1) - buffer.count
            let alreadyDone = finished
            stateLock.unlock()
            guard !alreadyDone, remaining > 0 else {
                markFinishedAndClose(false)
                return
            }

            connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
                stateLock.lock()
                if finished {
                    stateLock.unlock()
                    return
                }
                if let data, !data.isEmpty {
                    buffer.append(data)
                }
                let currentReqData = buffer
                let hasHeaderEnd = currentReqData.range(of: Data("\r\n\r\n".utf8)) != nil
                    || currentReqData.range(of: Data("\n\n".utf8)) != nil
                let exceededCap = currentReqData.count > Self.maxRequestHeaderBytes
                stateLock.unlock()

                if error != nil {
                    markFinishedAndClose(false)
                    return
                }

                guard let self = self else {
                    markFinishedAndClose(false)
                    return
                }

                if exceededCap && !hasHeaderEnd {
                    sendAndFinish(self.makeResponse(
                        status: "431 Request Header Fields Too Large",
                        contentType: "text/plain; charset=utf-8",
                        body: "Request Header Fields Too Large\n",
                        isHead: false
                    ))
                    return
                }

                if !hasHeaderEnd && !isComplete {
                    readNextChunk()
                    return
                }

                guard !currentReqData.isEmpty else {
                    markFinishedAndClose(false)
                    return
                }

                let req = String(decoding: currentReqData, as: UTF8.self)
                let fullResponse = self.routeRequest(req, listener: listener)
                sendAndFinish(fullResponse)
            }
        }

        readNextChunk()
    }

    /// Routes an HTTP/1.1 request string with optional Bearer auth override (used by unit tests).
    func routeRequest(_ req: String, authTokenOverride: String? = nil, listener: NWListener? = nil) -> String {
        if req.utf8.count > Self.maxRequestHeaderBytes &&
           !req.contains("\r\n\r\n") && !req.contains("\n\n") {
            return makeResponse(
                status: "431 Request Header Fields Too Large",
                contentType: "text/plain; charset=utf-8",
                body: "Request Header Fields Too Large\n",
                isHead: false
            )
        }

        let lines = req.components(separatedBy: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        let firstLine = lines.first ?? ""
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            return makeResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: "Bad Request\n", isHead: false)
        }

        let method = parts[0]
        let isHead = (method == "HEAD")
        guard method == "GET" || isHead else {
            return makeResponse(
                status: "405 Method Not Allowed",
                contentType: "text/plain; charset=utf-8",
                body: "Method Not Allowed\n",
                isHead: false,
                extraHeaders: ["Allow: GET, HEAD"]
            )
        }

        let rawTarget = parts[1]
        let path = String(rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")

        // /healthz always remains unauthenticated for container/launchd liveness probes
        if path == "/healthz" {
            let json = "{\"status\":\"ok\",\"version\":\"\(kAppVersion)\",\"build\":\"\(kAppBuildNumber)\"}\n"
            return makeResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: json, isHead: isHead)
        }

        // Keep the bind-time policy even if the Keychain later becomes inaccessible.
        lock.lock()
        let activeToken = currentAuthToken
        let retired = listener.map { !isRunning || ($0 !== ipv4Listener && $0 !== ipv6Listener) } ?? false
        lock.unlock()
        if retired {
            return makeResponse(status: "503 Service Unavailable", contentType: "text/plain", body: "", isHead: isHead)
        }
        let expectedToken = (authTokenOverride ?? activeToken ?? ConfigManager.shared.resolvedMetricsServerAuthToken)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !expectedToken.isEmpty {
            var providedToken: String? = nil
            for line in lines.dropFirst() {
                if line.isEmpty { break }
                if let colon = line.firstIndex(of: ":") {
                    let headerName = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    if headerName == "authorization" {
                        let headerVal = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if headerVal.lowercased().hasPrefix("bearer ") {
                            providedToken = String(headerVal.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                        }
                        break
                    }
                }
            }
            guard let supplied = providedToken, Self.constantTimeEquals(supplied, expectedToken) else {
                return makeResponse(
                    status: "401 Unauthorized",
                    contentType: "text/plain; charset=utf-8",
                    body: "Unauthorized\n",
                    isHead: isHead,
                    extraHeaders: ["WWW-Authenticate: Bearer realm=\"disk-health-monitor\""]
                )
            }
        }

        switch path {
        case "/metrics":
            let body = generatePrometheusMetrics()
            return makeResponse(status: "200 OK", contentType: "text/plain; version=0.0.4; charset=utf-8", body: body, isHead: isHead)

        case "/status.json":
            guard var snap = DiskHealthMonitor.shared.currentMultiSnapshot else {
                return makeResponse(status: "503 Service Unavailable", contentType: "application/json; charset=utf-8", body: "{\"error\":\"telemetry_unavailable\"}\n", isHead: isHead)
            }
            if ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts {
                snap = Self.redactMultiSnapshotForStatusJSON(snap)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(snap), let jsonStr = String(data: data, encoding: .utf8) {
                return makeResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: jsonStr, isHead: isHead)
            }
            return makeResponse(status: "500 Internal Server Error", contentType: "application/json; charset=utf-8", body: "{\"error\":\"encode_failed\"}\n", isHead: isHead)

        case "/", "/index.html":
            let body = """
            <!DOCTYPE html>
            <html>
            <head><title>Disk Health Monitor</title></head>
            <body style="font-family:sans-serif;padding:2rem;">
            <h2>Universal Disk Health Monitor v\(kAppVersion)</h2>
            <p>Available endpoints:</p>
            <ul>
              <li><a href="/metrics">/metrics</a> (Prometheus / OpenMetrics exposition)</li>
              <li><a href="/status.json">/status.json</a> (Live multi-disk JSON telemetry)</li>
              <li><a href="/healthz">/healthz</a> (Health check)</li>
            </ul>
            </body>
            </html>\n
            """
            return makeResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: body, isHead: isHead)

        default:
            return makeResponse(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: "Not Found\n", isHead: isHead)
        }
    }

    static func redactMultiSnapshotForStatusJSON(_ snap: MultiDiskHealthSnapshot) -> MultiDiskHealthSnapshot {
        var fleetSecrets: Set<String> = []

        func replaceTokens(_ text: String, tokens: [String], replacement: String) -> String {
            var out = text
            for token in tokens {
                if !token.isEmpty {
                    out = out.replacingOccurrences(of: token, with: replacement)
                }
            }
            return out
        }

        let redactedDisks = snap.disks.map { d -> DiskHealthSnapshot in
            let redactedKey = d.bsdName.isEmpty ? "redacted" : d.bsdName
            var textTokens = Set([d.serialNumber, d.usbSerialNumber].filter { !$0.isEmpty })
            if let uuid = d.mediaUUID, !uuid.isEmpty {
                textTokens.insert(uuid)
            }
            if !d.driveKey.isEmpty && d.driveKey != redactedKey && d.driveKey != d.bsdName && !d.driveKey.hasPrefix("session:") {
                textTokens.insert(d.driveKey)
            }
            fleetSecrets.formUnion(textTokens)
            let sortedTextTokens = textTokens.sorted { $0.count > $1.count }
            let prefixTokens = Array(Set([d.driveKey, d.serialNumber, d.usbSerialNumber].filter { !$0.isEmpty })).sorted { $0.count > $1.count }

            func redactId(_ value: String) -> String {
                for prefix in prefixTokens {
                    if value == prefix {
                        return redactedKey
                    }
                    if value.hasPrefix("\(prefix):") {
                        let tail = String(value.dropFirst(prefix.count + 1))
                        return "\(redactedKey):\(replaceTokens(tail, tokens: sortedTextTokens, replacement: "[REDACTED]"))"
                    }
                }
                return replaceTokens(value, tokens: sortedTextTokens, replacement: "[REDACTED]")
            }

            func redactText(_ value: String) -> String {
                replaceTokens(value, tokens: sortedTextTokens, replacement: "[REDACTED]")
            }

            let redactedIssues = d.issues.map { issue in
                HealthIssue(
                    code: issue.code,
                    severity: issue.severity,
                    title: redactText(issue.title),
                    detail: redactText(issue.detail)
                )
            }
            let redactedIncidents = d.incidents?.map { inc in
                DriveIncident(
                    id: redactId(inc.id),
                    driveKey: redactedKey,
                    category: inc.category,
                    severity: inc.severity,
                    codes: inc.codes,
                    title: redactText(inc.title),
                    summary: redactText(inc.summary),
                    suggestions: inc.suggestions.map(redactText)
                )
            }
            let redactedAdvice = d.advice?.map { adv in
                DriveAdvice(
                    id: redactId(adv.id),
                    priority: adv.priority,
                    action: adv.action,
                    title: redactText(adv.title),
                    reason: redactText(adv.reason),
                    evidence: redactText(adv.evidence),
                    uncertainty: redactText(adv.uncertainty),
                    sourceCodes: adv.sourceCodes,
                    confidence: adv.confidence,
                    coverage: adv.coverage,
                    backupEvidence: adv.backupEvidence.map { be in
                        BackupEvidence(
                            hostState: be.hostState,
                            coverage: be.coverage,
                            latestBackupTimestamp: be.latestBackupTimestamp,
                            ageHours: be.ageHours,
                            isExternalTarget: be.isExternalTarget,
                            summary: redactText(be.summary)
                        )
                    },
                    showsMissingSMART: adv.showsMissingSMART
                )
            }

            var copy = DiskHealthSnapshot(
                timestamp: d.timestamp, formattedTime: d.formattedTime, formattedShortTime: d.formattedShortTime,
                overallSeverity: d.overallSeverity, healthScore: d.healthScore, issues: redactedIssues,
                hardwareFound: d.hardwareFound, vendorName: d.vendorName, productName: d.productName,
                productRevision: d.productRevision, bsdName: d.bsdName,
                serialNumber: "[REDACTED]", usbSerialNumber: "[REDACTED]",
                interconnectType: d.interconnectType, protocolType: d.protocolType,
                isInternal: d.isInternal, isRemovable: d.isRemovable,
                linkSpeedBps: d.linkSpeedBps, linkSpeedFormatted: d.linkSpeedFormatted,
                isMounted: d.isMounted, mountPoint: d.mountPoint, filesystemType: d.filesystemType,
                isReadOnly: d.isReadOnly, totalBytes: d.totalBytes, freeBytes: d.freeBytes,
                purgeableBytes: d.purgeableBytes, usedBytes: d.usedBytes, usedPercent: d.usedPercent,
                subpathsStatus: d.subpathsStatus, canaryOk: d.canaryOk, canaryLatencyMs: d.canaryLatencyMs,
                canaryError: d.canaryError, smartValid: d.smartValid, criticalWarning: d.criticalWarning,
                temperatureCelsius: d.temperatureCelsius, temperatureKelvin: d.temperatureKelvin,
                peakTemperatureCelsius: d.peakTemperatureCelsius, availableSpare: d.availableSpare,
                availableSpareThreshold: d.availableSpareThreshold, percentageUsed: d.percentageUsed,
                lifeRemainingPercent: d.lifeRemainingPercent, dataUnitsRead: d.dataUnitsRead,
                dataUnitsWritten: d.dataUnitsWritten, totalTerabytesRead: d.totalTerabytesRead,
                totalTerabytesWritten: d.totalTerabytesWritten, hostReadCommands: d.hostReadCommands,
                hostWriteCommands: d.hostWriteCommands, controllerBusyTime: d.controllerBusyTime,
                powerCycles: d.powerCycles, powerOnHours: d.powerOnHours, unsafeShutdowns: d.unsafeShutdowns,
                mediaErrors: d.mediaErrors, errorInfoLogEntries: d.errorInfoLogEntries,
                statsValid: d.statsValid, sessionBytesRead: d.sessionBytesRead,
                sessionBytesWritten: d.sessionBytesWritten, operationsRead: d.operationsRead,
                operationsWritten: d.operationsWritten, errorsRead: d.errorsRead,
                errorsWritten: d.errorsWritten, retriesRead: d.retriesRead, retriesWritten: d.retriesWritten,
                avgReadLatencyMs: d.avgReadLatencyMs, avgWriteLatencyMs: d.avgWriteLatencyMs,
                readThroughputMBps: d.readThroughputMBps, writeThroughputMBps: d.writeThroughputMBps,
                lastVerifyResult: d.lastVerifyResult, lastVerifyOk: d.lastVerifyOk,
                customDriveKey: redactedKey,
                usbCurrentAvailableMa: d.usbCurrentAvailableMa, usbCurrentRequiredMa: d.usbCurrentRequiredMa,
                linkWidthLanes: d.linkWidthLanes, smartSourceType: d.smartSourceType,
                smartFreshness: d.smartFreshness, smartAgeSeconds: d.smartAgeSeconds,
                isControllerUnresponsive: d.isControllerUnresponsive, busErrorCount: d.busErrorCount,
                busResetCount: d.busResetCount, damagedExtents: d.damagedExtents,
                apfsContainer: d.apfsContainer, rolling7dTerabytesWrittenPerDay: d.rolling7dTerabytesWrittenPerDay,
                rolling30dTerabytesWrittenPerDay: d.rolling30dTerabytesWrittenPerDay,
                p95WriteLatencyMs: d.p95WriteLatencyMs, p95TemperatureCelsius: d.p95TemperatureCelsius,
                trendAssessment: d.trendAssessment,
                wearForecast: d.wearForecast,
                incidents: redactedIncidents,
                advice: redactedAdvice
            )
            copy.identityUnresolved = d.identityUnresolved
            copy.warningTempThresholdC = d.warningTempThresholdC
            copy.criticalTempThresholdC = d.criticalTempThresholdC
            copy.rotationRateRpm = d.rotationRateRpm
            copy.ataReallocatedSectors = d.ataReallocatedSectors
            copy.ataPendingSectors = d.ataPendingSectors
            copy.ataUncorrectableSectors = d.ataUncorrectableSectors
            copy.ataThresholdExceeded = d.ataThresholdExceeded
            copy.firstSeenTimestamp = d.firstSeenTimestamp
            copy.temperatureValid = d.temperatureValid
            copy.isRotational = d.isRotational
            copy.canaryStatus = d.canaryStatus
            return copy
        }

        let sortedFleetSecrets = fleetSecrets.sorted { $0.count > $1.count }
        let redactedFleetIssues = sortedFleetSecrets.isEmpty ? snap.fleetIssues : snap.fleetIssues.map { issue in
            HealthIssue(
                code: issue.code,
                severity: issue.severity,
                title: replaceTokens(issue.title, tokens: sortedFleetSecrets, replacement: "[REDACTED]"),
                detail: replaceTokens(issue.detail, tokens: sortedFleetSecrets, replacement: "[REDACTED]")
            )
        }

        return MultiDiskHealthSnapshot(
            timestamp: snap.timestamp,
            formattedTime: snap.formattedTime,
            formattedShortTime: snap.formattedShortTime,
            overallSeverity: snap.overallSeverity,
            worstHealthScore: snap.worstHealthScore,
            averageHealthScore: snap.averageHealthScore,
            totalIssuesCount: snap.totalIssuesCount,
            disks: redactedDisks,
            fleetIssues: redactedFleetIssues,
            timeMachineStatus: snap.timeMachineStatus
        )
    }

    private func makeResponse(
        status: String,
        contentType: String,
        body: String,
        isHead: Bool,
        extraHeaders: [String] = []
    ) -> String {
        let length = body.utf8.count
        let payload = isHead ? "" : body
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(length)"
        ]
        headerLines.append(contentsOf: extraHeaders)
        headerLines.append("Connection: close")
        return headerLines.joined(separator: "\r\n") + "\r\n\r\n" + payload
    }

    /// Formats live snapshots as standard OpenMetrics / Prometheus gauge and counter exposition.
    public func generatePrometheusMetrics() -> String {
        let multi = DiskHealthMonitor.shared.currentMultiSnapshot
        let drives = multi?.disks ?? []
        let driveLabels = drives.map { labels(for: $0) }
        var lines: [String] = []
        lines.reserveCapacity(96 + drives.count * 34)

        lines.append("# HELP disk_health_build_info Build and version metadata for Universal Disk Health Monitor")
        lines.append("# TYPE disk_health_build_info gauge")
        lines.append("disk_health_build_info{version=\"\(sanitize(kAppVersion))\",build=\"\(sanitize(kAppBuildNumber))\",arch=\"\(sanitize(kAppArchShort))\"} 1")

        lines.append("# HELP disk_health_snapshot_timestamp_seconds Unix timestamp of the last completed telemetry evaluation")
        lines.append("# TYPE disk_health_snapshot_timestamp_seconds gauge")
        lines.append("disk_health_snapshot_timestamp_seconds \(formatPromFloat(multi?.timestamp ?? 0, decimals: 0))")

        lines.append("# HELP disk_fleet_issues_total Active fleet-level health issues (host thermal, Time Machine freshness)")
        lines.append("# TYPE disk_fleet_issues_total gauge")
        lines.append("disk_fleet_issues_total \(multi?.fleetIssues.count ?? 0)")

        lines.append("# HELP disk_health_score Overall disk health composite score (0-100)")
        lines.append("# TYPE disk_health_score gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_health_score{\(driveLabels[i])} \(drive.healthScore)")
        }

        lines.append("# HELP disk_health_severity Overall disk severity rank (0=HEALTHY, 1=WARNING, 2=CRITICAL)")
        lines.append("# TYPE disk_health_severity gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_health_severity{\(driveLabels[i])} \(drive.overallSeverity.rank)")
        }

        lines.append("# HELP disk_smart_valid Whether native SMART telemetry is readable (1=yes, 0=no)")
        lines.append("# TYPE disk_smart_valid gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_smart_valid{\(driveLabels[i])} \(drive.smartValid ? 1 : 0)")
        }

        lines.append("# HELP disk_smart_age_seconds Age in seconds since the original successful SMART hardware read")
        lines.append("# TYPE disk_smart_age_seconds gauge")
        for (i, drive) in drives.enumerated() {
            if drive.smartValid, let age = drive.smartAgeSeconds, age.isFinite, age >= 0 {
                lines.append("disk_smart_age_seconds{\(driveLabels[i])} \(formatPromFloat(age, decimals: 3))")
            }
        }

        lines.append("# HELP disk_is_mounted Whether a volume on this drive is currently mounted (1=yes, 0=no)")
        lines.append("# TYPE disk_is_mounted gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_is_mounted{\(driveLabels[i])} \(drive.isMounted ? 1 : 0)")
        }

        lines.append("# HELP disk_is_read_only Whether the mounted volume is read-only (1=yes, 0=no)")
        lines.append("# TYPE disk_is_read_only gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_is_read_only{\(driveLabels[i])} \(drive.isReadOnly ? 1 : 0)")
        }

        lines.append("# HELP disk_is_quarantined Whether the drive controller is currently quarantined (1=yes, 0=no)")
        lines.append("# TYPE disk_is_quarantined gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_is_quarantined{\(driveLabels[i])} \(drive.isControllerUnresponsive ? 1 : 0)")
        }

        lines.append("# HELP disk_temperature_celsius Drive composite controller temperature in Celsius")
        lines.append("# TYPE disk_temperature_celsius gauge")
        for (i, drive) in drives.enumerated() where drive.hasTemperature {
            lines.append("disk_temperature_celsius{\(driveLabels[i])} \(drive.temperatureCelsius)")
        }

        lines.append("# HELP disk_percentage_used Drive wear percentage (0% = new, >= 100% = warranty exceeded)")
        lines.append("# TYPE disk_percentage_used gauge")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_percentage_used{\(driveLabels[i])} \(drive.percentageUsed)")
        }

        lines.append("# HELP disk_available_spare_percent Remaining available spare percentage (0-100)")
        lines.append("# TYPE disk_available_spare_percent gauge")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_available_spare_percent{\(driveLabels[i])} \(drive.availableSpare)")
        }

        lines.append("# HELP disk_capacity_total_bytes Filesystem total capacity in bytes")
        lines.append("# TYPE disk_capacity_total_bytes gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted && drive.totalBytes > 0 {
            lines.append("disk_capacity_total_bytes{\(driveLabels[i])} \(drive.totalBytes)")
        }

        lines.append("# HELP disk_free_bytes Filesystem available free capacity in bytes")
        lines.append("# TYPE disk_free_bytes gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted && drive.totalBytes > 0 {
            lines.append("disk_free_bytes{\(driveLabels[i])} \(drive.freeBytes)")
        }

        lines.append("# HELP disk_used_percent Volume capacity utilization percentage")
        lines.append("# TYPE disk_used_percent gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted && drive.totalBytes > 0 {
            lines.append("disk_used_percent{\(driveLabels[i])} \(formatPromFloat(drive.usedPercent, decimals: 2))")
        }

        lines.append("# HELP disk_link_speed_bps Negotiated interconnect link speed in bits per second")
        lines.append("# TYPE disk_link_speed_bps gauge")
        for (i, drive) in drives.enumerated() where drive.linkSpeedBps > 0 {
            lines.append("disk_link_speed_bps{\(driveLabels[i])} \(drive.linkSpeedBps)")
        }

        lines.append("# HELP disk_damaged_extents_count Persisted surface read error / damaged extent count")
        lines.append("# TYPE disk_damaged_extents_count gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_damaged_extents_count{\(driveLabels[i])} \(drive.damagedExtents.count)")
        }

        lines.append("# HELP disk_io_latency_ms Recent read/write I/O latency in milliseconds")
        lines.append("# TYPE disk_io_latency_ms gauge")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_io_latency_ms{\(driveLabels[i])} \(formatPromFloat(max(drive.avgReadLatencyMs, drive.avgWriteLatencyMs), decimals: 3))")
        }

        lines.append("# HELP disk_critical_warning_bitmask NVMe S.M.A.R.T. critical warning bitmask")
        lines.append("# TYPE disk_critical_warning_bitmask gauge")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_critical_warning_bitmask{\(driveLabels[i])} \(drive.criticalWarning)")
        }

        lines.append("# HELP disk_media_errors Cumulative unrecoverable media data integrity errors")
        lines.append("# TYPE disk_media_errors counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_media_errors{\(driveLabels[i])} \(drive.mediaErrors)")
        }

        lines.append("# HELP disk_total_terabytes_written Lifetime host data written in terabytes")
        lines.append("# TYPE disk_total_terabytes_written counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_total_terabytes_written{\(driveLabels[i])} \(formatPromFloat(drive.totalTerabytesWritten, decimals: 3))")
        }

        lines.append("# HELP disk_total_terabytes_read Lifetime host data read in terabytes")
        lines.append("# TYPE disk_total_terabytes_read counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_total_terabytes_read{\(driveLabels[i])} \(formatPromFloat(drive.totalTerabytesRead, decimals: 3))")
        }

        lines.append("# HELP disk_power_on_hours Total cumulative device power on hours")
        lines.append("# TYPE disk_power_on_hours counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_power_on_hours{\(driveLabels[i])} \(drive.powerOnHours)")
        }

        lines.append("# HELP disk_power_cycles Total cumulative device power cycles")
        lines.append("# TYPE disk_power_cycles counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_power_cycles{\(driveLabels[i])} \(drive.powerCycles)")
        }

        lines.append("# HELP disk_unsafe_shutdowns Cumulative unsafe shutdowns / power loss events")
        lines.append("# TYPE disk_unsafe_shutdowns counter")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_unsafe_shutdowns{\(driveLabels[i])} \(drive.unsafeShutdowns)")
        }

        lines.append("# HELP disk_bus_phy_errors_total Hardware bus physical layer link CRC errors")
        lines.append("# TYPE disk_bus_phy_errors_total counter")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_bus_phy_errors_total{\(driveLabels[i])} \(drive.busErrorCount)")
        }

        lines.append("# HELP disk_bus_resets_total Hardware storage bus recovery resets")
        lines.append("# TYPE disk_bus_resets_total counter")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_bus_resets_total{\(driveLabels[i])} \(drive.busResetCount)")
        }

        lines.append("# HELP disk_canary_latency_ms Active filesystem canary probe round-trip latency in milliseconds")
        lines.append("# TYPE disk_canary_latency_ms gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted {
            guard drive.canaryStatus != .skippedSleep else { continue }
            lines.append("disk_canary_latency_ms{\(driveLabels[i])} \(formatPromFloat(drive.canaryLatencyMs, decimals: 2))")
        }

        lines.append("# HELP disk_canary_ok Active filesystem canary probe health status (1 = OK, 0 = failed)")
        lines.append("# TYPE disk_canary_ok gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted {
            guard drive.canaryStatus != .skippedSleep else { continue }
            lines.append("disk_canary_ok{\(driveLabels[i])} \(drive.canaryOk ? 1 : 0)")
        }

        lines.append("# HELP disk_driver_errors_total Cumulative Darwin IOKit driver read and write errors")
        lines.append("# TYPE disk_driver_errors_total counter")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_driver_errors_total{\(driveLabels[i])} \(Self.saturatingAdd(drive.errorsRead, drive.errorsWritten))")
        }

        lines.append("# HELP disk_driver_retries_total Cumulative Darwin IOKit driver read and write retries")
        lines.append("# TYPE disk_driver_retries_total counter")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_driver_retries_total{\(driveLabels[i])} \(Self.saturatingAdd(drive.retriesRead, drive.retriesWritten))")
        }

        lines.append("# HELP disk_rolling_30d_tbw_per_day Rolling 30-day linear regression write rate in TB/day")
        lines.append("# TYPE disk_rolling_30d_tbw_per_day gauge")
        for (i, drive) in drives.enumerated() where drive.smartValid {
            lines.append("disk_rolling_30d_tbw_per_day{\(driveLabels[i])} \(formatPromFloat(drive.rolling30dTerabytesWrittenPerDay, decimals: 4))")
        }

        lines.append("# HELP disk_p95_write_latency_ms Bounded 95th percentile write latency in milliseconds")
        lines.append("# TYPE disk_p95_write_latency_ms gauge")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_p95_write_latency_ms{\(driveLabels[i])} \(formatPromFloat(drive.p95WriteLatencyMs, decimals: 3))")
        }

        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func formatPromFloat(_ value: Double, decimals: Int = 3) -> String {
        guard value.isFinite else { return "0" }
        return String(format: "%.\(decimals)f", value)
    }

    private func labels(for drive: DiskHealthSnapshot) -> String {
        let redact = ConfigManager.shared.currentConfig.redactSerialsInExternalAlerts
        let key = sanitize(redact ? (drive.bsdName.isEmpty ? "redacted" : drive.bsdName) : drive.driveKey)
        let bsd = sanitize(drive.bsdName)
        let model = sanitize(drive.productName)
        let mount = sanitize(drive.mountPoint)
        let bus = sanitize(drive.interconnectType)
        let isInt = drive.isInternal ? "1" : "0"
        return "drive_key=\"\(key)\",bsd_name=\"\(bsd)\",model=\"\(model)\",mount=\"\(mount)\",interconnect=\"\(bus)\",is_internal=\"\(isInt)\""
    }

    private func sanitize(_ str: String) -> String {
        return str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
