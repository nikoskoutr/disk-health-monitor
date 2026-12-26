// ============================================================================
// File: OpenMetricsServer.swift
// Module: Layer 3 (Telemetry & Networking)
// Purpose: Built-in loopback OpenMetrics / Prometheus HTTP exporter (METRICS-01).
//          Exposes scrapeable hardware health metrics on 127.0.0.1:<port>/metrics
//          and JSON snapshots on /status.json without third-party web servers.
// Concurrency: Thread-safe; reads snapshot under leaf snapshotLock (< 50µs hold time).
// ============================================================================

import Foundation
import Network

public final class OpenMetricsServer {
    public static let defaultPort: Int = 9102
    public static let shared = OpenMetricsServer()

    private let lock = NSLock()
    private var listener: NWListener?
    private var currentPort: Int = defaultPort
    private var isRunning: Bool = false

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

    private init() {}

    /// Starts the loopback HTTP server on the specified port.
    public func start(port: Int = 9102) {
        lock.lock()
        defer { lock.unlock() }

        if isRunning && currentPort == port {
            return
        }

        stopLocked()

        let clampedPort = UInt16(min(max(1024, port), 65535))
        self.currentPort = Int(clampedPort)

        do {
            let tcpOptions = NWProtocolTCP.Options()
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host("127.0.0.1"),
                port: NWEndpoint.Port(rawValue: clampedPort)!
            )

            let newListener = try NWListener(using: params)
            let bindSem = DispatchSemaphore(value: 0)
            let bindStateLock = NSLock()
            var bindCompleted = false
            var bindSucceeded = false

            let completeBind: (Bool) -> Void = { ok in
                bindStateLock.lock()
                let shouldSignal = !bindCompleted
                if shouldSignal {
                    bindCompleted = true
                    bindSucceeded = ok
                }
                bindStateLock.unlock()
                if shouldSignal {
                    bindSem.signal()
                }
            }

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self = self else {
                    completeBind(false)
                    return
                }
                switch state {
                case .ready:
                    ConfigManager.shared.log("OpenMetrics server listening on http://127.0.0.1:\(clampedPort)/metrics")
                    completeBind(true)
                case .failed(let err):
                    ConfigManager.shared.log("OpenMetrics server failed on port \(clampedPort): \(err.localizedDescription)")
                    completeBind(false)
                    self.lock.lock()
                    let isCurrent = (self.listener === newListener)
                    if isCurrent {
                        self.stopLocked()
                    }
                    self.lock.unlock()
                case .cancelled:
                    completeBind(false)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: DispatchQueue(label: "io.github.disk-health.metrics.server", qos: .utility))

            // Release self.lock while waiting up to 2s for async NWListener bind outcome (.ready / .failed)
            lock.unlock()
            _ = bindSem.wait(timeout: .now() + 2.0)
            lock.lock()

            bindStateLock.lock()
            let didSucceed = bindSucceeded
            bindStateLock.unlock()

            if self.listener === newListener {
                if didSucceed {
                    self.isRunning = true
                } else {
                    self.stopLocked()
                }
            }
        } catch {
            ConfigManager.shared.log("Failed to start OpenMetrics server on port \(clampedPort): \(error.localizedDescription)")
            self.isRunning = false
        }
    }

    /// Stops the loopback HTTP server.
    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        if let l = listener {
            l.cancel()
            listener = nil
            isRunning = false
            currentPort = Self.defaultPort
            ConfigManager.shared.log("OpenMetrics server stopped")
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue.global(qos: .utility))
        receiveRequest(connection: connection)
    }

    private func receiveRequest(connection: NWConnection) {
        let stateLock = NSLock()
        var finished = false
        var buffer = Data()
        let maxRequestBytes = 4096

        let markFinishedAndCancel: () -> Void = {
            stateLock.lock()
            let shouldCancel = !finished
            finished = true
            stateLock.unlock()
            if shouldCancel {
                connection.cancel()
            }
        }

        // Single 5s end-to-end connection watchdog covering both fragmented receive and send completion
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0) {
            markFinishedAndCancel()
        }

        func readNextChunk() {
            stateLock.lock()
            let remaining = maxRequestBytes - buffer.count
            let alreadyDone = finished
            stateLock.unlock()
            guard !alreadyDone, remaining > 0 else {
                markFinishedAndCancel()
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
                let reachedCap = currentReqData.count >= maxRequestBytes
                stateLock.unlock()

                if error != nil {
                    markFinishedAndCancel()
                    return
                }

                if !hasHeaderEnd && !isComplete && !reachedCap {
                    readNextChunk()
                    return
                }

                guard let self = self, !currentReqData.isEmpty else {
                    markFinishedAndCancel()
                    return
                }
                let req = String(decoding: currentReqData, as: UTF8.self)
                let fullResponse = self.routeRequest(req)
                if let outData = fullResponse.data(using: .utf8) {
                    connection.send(content: outData, completion: .contentProcessed({ _ in
                        markFinishedAndCancel()
                    }))
                    return
                }
                markFinishedAndCancel()
            }
        }

        readNextChunk()
    }

    func routeRequest(_ req: String) -> String {
        let firstLine = req.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\r")) ?? ""
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            return makeResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: "Bad Request\n", isHead: false)
        }

        let method = parts[0]
        let isHead = (method == "HEAD")
        guard method == "GET" || isHead else {
            return makeResponse(status: "405 Method Not Allowed", contentType: "text/plain; charset=utf-8", body: "Method Not Allowed\n", isHead: false)
        }

        let rawTarget = parts[1]
        let path = String(rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")

        switch path {
        case "/metrics":
            let body = generatePrometheusMetrics()
            return makeResponse(status: "200 OK", contentType: "text/plain; version=0.0.4; charset=utf-8", body: body, isHead: isHead)

        case "/status.json":
            guard let snap = DiskHealthMonitor.shared.currentMultiSnapshot else {
                return makeResponse(status: "503 Service Unavailable", contentType: "application/json; charset=utf-8", body: "{\"error\":\"telemetry_unavailable\"}\n", isHead: isHead)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(snap), let jsonStr = String(data: data, encoding: .utf8) {
                return makeResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: jsonStr, isHead: isHead)
            }
            return makeResponse(status: "500 Internal Server Error", contentType: "application/json; charset=utf-8", body: "{\"error\":\"encode_failed\"}\n", isHead: isHead)

        case "/healthz":
            let json = "{\"status\":\"ok\",\"version\":\"\(kAppVersion)\",\"build\":\"\(kAppBuildNumber)\"}\n"
            return makeResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: json, isHead: isHead)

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

    private func makeResponse(status: String, contentType: String, body: String, isHead: Bool) -> String {
        let length = body.utf8.count
        let payload = isHead ? "" : body
        return "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n\(payload)"
    }

    /// Formats live snapshots as standard OpenMetrics / Prometheus gauge and counter exposition.
    public func generatePrometheusMetrics() -> String {
        let multi = DiskHealthMonitor.shared.currentMultiSnapshot
        let drives = multi?.disks ?? []
        let driveLabels = drives.map { labels(for: $0) }
        var lines: [String] = []
        lines.reserveCapacity(64 + drives.count * 24)

        lines.append("# HELP disk_health_score Overall disk health composite score (0-100)")
        lines.append("# TYPE disk_health_score gauge")
        for (i, drive) in drives.enumerated() {
            lines.append("disk_health_score{\(driveLabels[i])} \(drive.healthScore)")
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
            lines.append("disk_canary_latency_ms{\(driveLabels[i])} \(formatPromFloat(drive.canaryLatencyMs, decimals: 2))")
        }

        lines.append("# HELP disk_canary_ok Active filesystem canary probe health status (1 = OK, 0 = failed)")
        lines.append("# TYPE disk_canary_ok gauge")
        for (i, drive) in drives.enumerated() where drive.isMounted {
            lines.append("disk_canary_ok{\(driveLabels[i])} \(drive.canaryOk ? 1 : 0)")
        }

        lines.append("# HELP disk_driver_errors_total Cumulative Darwin IOKit driver read and write errors")
        lines.append("# TYPE disk_driver_errors_total counter")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_driver_errors_total{\(driveLabels[i])} \(drive.errorsRead + drive.errorsWritten)")
        }

        lines.append("# HELP disk_driver_retries_total Cumulative Darwin IOKit driver read and write retries")
        lines.append("# TYPE disk_driver_retries_total counter")
        for (i, drive) in drives.enumerated() where drive.statsValid {
            lines.append("disk_driver_retries_total{\(driveLabels[i])} \(drive.retriesRead + drive.retriesWritten)")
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
        let key = sanitize(drive.driveKey)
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
