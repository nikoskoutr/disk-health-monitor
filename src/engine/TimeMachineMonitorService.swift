// ============================================================================
// File: TimeMachineMonitorService.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Inspects macOS Time Machine backup configuration and freshness via
//          `tmutil destinationinfo -X` and `tmutil latestbackup` with 15-minute
//          caching, 5s SubprocessRunner timeouts, and Dark Wake awareness.
// Concurrency: Thread-safe NSLock cache; never holds locks across subprocesses.
// ============================================================================

import Foundation

/// Thread-safe Time Machine backup freshness observer with 15-minute TTL cache.
final class TimeMachineMonitorService: @unchecked Sendable {
    static let shared = TimeMachineMonitorService()

    static let defaultCacheTTLSeconds: TimeInterval = 900.0 // 15 minutes
    static let subprocessTimeoutSeconds: TimeInterval = 5.0

    private let lock = NSLock()
    private var cachedStatus: TimeMachineStatus? = nil
    private var cachedAtUptime: TimeInterval = 0

    private static let backupStampFormatter: SynchronizedDateFormatter = {
        let df = SynchronizedDateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        return df
    }()

    private init() {}

    /// Parses destination display names from `tmutil destinationinfo -X` XML plist output.
    static func parseDestinationNames(plistData: Data) -> [String] {
        guard !plistData.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let destinations = plist["Destinations"] as? [[String: Any]] else {
            return []
        }
        return destinations.compactMap { dict in
            let name = (dict["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let n = name, !n.isEmpty { return n }
            let mount = (dict["MountPoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = mount, !m.isEmpty { return (m as NSString).lastPathComponent }
            return nil
        }
    }

    /// Parses the most recent backup timestamp from `tmutil latestbackup` stdout.
    /// Supports both classic HFS+ paths (`.../2026-04-01-123000`) and APFS snapshots (`2026-04-01-123000.backup`).
    static func parseLatestBackupTimestamp(_ rawOutput: String) -> TimeInterval? {
        let lines = rawOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let lastLine = lines.last else { return nil }
        var component = (lastLine as NSString).lastPathComponent
        for suffix in [".backup", ".previous", ".inProgress", ".interrupted"] {
            if component.hasSuffix(suffix) {
                component = String(component.dropLast(suffix.count))
            }
        }
        guard component.count >= 17 else { return nil }
        let stamp = String(component.prefix(17))
        return backupStampFormatter.date(from: stamp)?.timeIntervalSince1970
    }

    /// Inspects Time Machine status using cached results (15m TTL) and skipping subprocesses during Dark Wake.
    func inspectStatus(
        forceRefresh: Bool = false,
        nowTs: TimeInterval = Date().timeIntervalSince1970,
        isDarkWake: Bool = PowerManagementService.shared.isDarkWakeActive()
    ) -> TimeMachineStatus? {
        let uptime = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let existing = cachedStatus
        let cacheFresh = (existing != nil) && ((uptime - cachedAtUptime) < Self.defaultCacheTTLSeconds)
        lock.unlock()

        if !forceRefresh && cacheFresh {
            if var cached = existing, let latestTs = cached.latestBackupTimestamp {
                cached.ageHours = max(0.0, (nowTs - latestTs) / 3600.0)
                return cached
            }
            return existing
        }

        if isDarkWake {
            return existing
        }

        let destRun = SubprocessRunner.run(
            executable: "/usr/bin/tmutil",
            arguments: ["destinationinfo", "-X"],
            timeoutSeconds: Self.subprocessTimeoutSeconds
        )
        if destRun.timedOut {
            return existing ?? TimeMachineStatus(
                isConfigured: false,
                destinationNames: [],
                latestBackupTimestamp: nil,
                ageHours: nil,
                lastCheckedTimestamp: nowTs,
                errorMessage: "tmutil destinationinfo timed out"
            )
        }

        let destData = destRun.stdout.data(using: .utf8) ?? Data()
        let destNames = Self.parseDestinationNames(plistData: destData)
        if destRun.exitCode != 0 || destNames.isEmpty {
            let status = TimeMachineStatus(
                isConfigured: false,
                destinationNames: [],
                latestBackupTimestamp: nil,
                ageHours: nil,
                lastCheckedTimestamp: nowTs,
                errorMessage: nil
            )
            lock.lock()
            cachedStatus = status
            cachedAtUptime = uptime
            lock.unlock()
            return status
        }

        let latestRun = SubprocessRunner.run(
            executable: "/usr/bin/tmutil",
            arguments: ["latestbackup"],
            timeoutSeconds: Self.subprocessTimeoutSeconds
        )

        var latestTs: TimeInterval? = nil
        var errMsg: String? = nil
        if latestRun.timedOut {
            errMsg = "tmutil latestbackup timed out"
        } else if latestRun.exitCode == 0 {
            latestTs = Self.parseLatestBackupTimestamp(latestRun.stdout)
        } else {
            let msg = latestRun.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            errMsg = msg.isEmpty ? "No completed backups found" : String(msg.prefix(200))
        }

        let ageHours = latestTs.map { max(0.0, (nowTs - $0) / 3600.0) }
        let status = TimeMachineStatus(
            isConfigured: true,
            destinationNames: destNames,
            latestBackupTimestamp: latestTs,
            ageHours: ageHours,
            lastCheckedTimestamp: nowTs,
            errorMessage: errMsg
        )
        lock.lock()
        cachedStatus = status
        cachedAtUptime = uptime
        lock.unlock()
        return status
    }

    func resetCacheForTesting() {
        lock.lock()
        cachedStatus = nil
        cachedAtUptime = 0
        lock.unlock()
    }
}
