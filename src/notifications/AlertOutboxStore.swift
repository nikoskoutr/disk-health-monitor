// ============================================================================
// File: AlertOutboxStore.swift
// Module: Layer 3 (Notifications & Alerting)
// Purpose: Durable 0600 JSONL delivery outbox with per-(channel, driveKey, issueCode)
//          deduplication, exponential backoff (30s -> 2m -> 10m -> 30m), HTTP 429
//          Retry-After support, 50-item cap, 24h TTL, and cross-process nonblocking
//          drain lease. Delivery is at-least-once after a crash.
// Concurrency: Thread-safe NSLock + cross-process flock on alert_outbox.lock (data only,
//              released during network calls) and alert_outbox.jsonl.drain.lock (drain lease).
// ============================================================================

import Foundation
import Darwin

enum AlertOutboxChannel: String, Codable, Sendable, Equatable {
    case telegram
    case webhook
    case script
}

struct AlertOutboxItem: Codable, Sendable, Equatable {
    let dedupKey: String
    let channel: AlertOutboxChannel
    let driveKey: String
    let issueCode: String
    var title: String
    var eventType: String
    var htmlText: String?
    var snapshotJSON: Data?
    let createdAt: TimeInterval
    var nextAttemptAt: TimeInterval
    var attemptCount: Int
    var lastError: String
}

/// Exclusive nonblocking cross-process drain lease backed by a dedicated 0600 lock file.
final class AlertOutboxDrainLease: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    fileprivate init(fd: Int32) {
        self.fd = fd
    }

    func release() {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()
        if current >= 0 {
            _ = flock(current, LOCK_UN)
            close(current)
        }
    }

    deinit {
        release()
    }
}

/// Durable retry outbox preventing alert loss during transient network/DNS outages or locked Keychain states.
/// Delivery is at-least-once after a crash: if a process terminates after a remote endpoint accepts an alert
/// but before the atomic outbox update commits, the next eligible drain may redeliver that item.
final class AlertOutboxStore: @unchecked Sendable {
    static let shared = AlertOutboxStore()

    static let maxItems = 50
    static let ttlSeconds: TimeInterval = 24 * 3600.0
    static let backoffSchedule: [TimeInterval] = [30.0, 120.0, 600.0, 1800.0]

    private let lock = NSLock()
    private let customFilePath: String?

    var filePath: String {
        customFilePath ?? "\(ConfigManager.shared.stateDir)/alert_outbox.jsonl"
    }

    /// Dedicated lock file serializing alert drains across GUI, CLI, and metrics processes.
    var drainLockPath: String {
        "\(filePath).drain.lock"
    }

    init(customFilePath: String? = nil) {
        self.customFilePath = customFilePath
    }

    /// Acquires an exclusive nonblocking cross-process drain lease (`O_NOFOLLOW | O_CLOEXEC`, `0600`).
    /// Returns `nil` when another process/thread holds the lease or the lock file cannot be opened safely.
    func acquireDrainLease() -> AlertOutboxDrainLease? {
        let path = drainLockPath
        let parentDir = (path as NSString).deletingLastPathComponent
        if !parentDir.isEmpty {
            try? FileManager.default.createDirectory(
                atPath: parentDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return nil
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        if (st.st_mode & 0o777) != 0o600 {
            _ = fchmod(fd, 0o600)
        }
        return AlertOutboxDrainLease(fd: fd)
    }

    private func withFileLock<T>(_ body: () -> T) -> T {
        let lockPath = "\(filePath).lock"
        let parentDir = (lockPath as NSString).deletingLastPathComponent
        if !parentDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            _ = flock(fd, LOCK_EX)
        }
        defer {
            if fd >= 0 {
                _ = flock(fd, LOCK_UN)
                close(fd)
            }
        }
        return body()
    }

    private func loadItemsLocked(nowTs: TimeInterval) -> [AlertOutboxItem] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)), !data.isEmpty else {
            return []
        }
        let decoder = JSONDecoder()
        var items: [AlertOutboxItem] = []
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        for line in text.split(separator: "\n") where !line.isEmpty {
            if let lineData = line.data(using: .utf8),
               let item = try? decoder.decode(AlertOutboxItem.self, from: lineData),
               (nowTs - item.createdAt) <= Self.ttlSeconds {
                items.append(item)
            }
        }
        return items
    }

    private func saveItemsLocked(_ items: [AlertOutboxItem]) {
        if items.isEmpty {
            _ = unlink(filePath)
            return
        }
        let encoder = JSONEncoder()
        var out = Data()
        for item in items.suffix(Self.maxItems) {
            if let encoded = try? encoder.encode(item) {
                out.append(encoded)
                out.append(0x0A)
            }
        }
        _ = AtomicFileWriter.writeRestricted(data: out, toPath: filePath, permissions: 0o600)
    }

    static func backoffDelay(forAttempt attempt: Int, retryAfterSeconds: TimeInterval?) -> TimeInterval {
        let idx = max(0, min(attempt, backoffSchedule.count - 1))
        let base = backoffSchedule[idx]
        if let retryAfter = retryAfterSeconds, retryAfter.isFinite && retryAfter > 0 {
            return max(base, min(retryAfter, 3600.0))
        }
        return base
    }

    func pendingItems(nowTs: TimeInterval = Date().timeIntervalSince1970) -> [AlertOutboxItem] {
        lock.lock()
        defer { lock.unlock() }
        return withFileLock {
            loadItemsLocked(nowTs: nowTs)
        }
    }

    /// Enqueues or replaces an alert item keyed by `(channel, driveKey, issueCode)`.
    func enqueue(
        channel: AlertOutboxChannel,
        driveKey: String,
        issueCode: String,
        title: String,
        eventType: String,
        htmlText: String?,
        snapshotJSON: Data?,
        nowTs: TimeInterval = Date().timeIntervalSince1970,
        retryAfterSeconds: TimeInterval? = nil,
        lastError: String = ""
    ) {
        let dedupKey = "\(channel.rawValue):\(driveKey):\(issueCode)"
        lock.lock()
        defer { lock.unlock() }
        withFileLock {
            var items = loadItemsLocked(nowTs: nowTs)
            if let idx = items.firstIndex(where: { $0.dedupKey == dedupKey }) {
                var existing = items[idx]
                existing.title = title
                existing.eventType = eventType
                existing.htmlText = htmlText
                existing.snapshotJSON = snapshotJSON
                existing.lastError = lastError
                let delay = Self.backoffDelay(forAttempt: existing.attemptCount, retryAfterSeconds: retryAfterSeconds)
                existing.nextAttemptAt = max(existing.nextAttemptAt, nowTs + delay)
                items[idx] = existing
            } else {
                let delay = Self.backoffDelay(forAttempt: 0, retryAfterSeconds: retryAfterSeconds)
                let newItem = AlertOutboxItem(
                    dedupKey: dedupKey,
                    channel: channel,
                    driveKey: driveKey,
                    issueCode: issueCode,
                    title: title,
                    eventType: eventType,
                    htmlText: htmlText,
                    snapshotJSON: snapshotJSON,
                    createdAt: nowTs,
                    nextAttemptAt: nowTs + delay,
                    attemptCount: 0,
                    lastError: lastError
                )
                items.append(newItem)
            }
            saveItemsLocked(items)
        }
    }

    /// Drains due outbox items up to `maxDurationSeconds`, removing delivered items and backing off failures.
    /// Acquires the dedicated nonblocking drain lease so competing GUI/CLI/metrics drains never duplicate
    /// in-flight deliveries, while keeping `alert_outbox.lock` free during network calls.
    /// Delivery is at-least-once after a crash.
    @discardableResult
    func drainDueItems(
        nowTs: TimeInterval = Date().timeIntervalSince1970,
        maxDurationSeconds: TimeInterval = 10.0,
        shouldAttempt: (AlertOutboxItem) -> Bool = { _ in true },
        sender: (AlertOutboxItem) -> (ok: Bool, retryAfterSeconds: TimeInterval?, error: String)
    ) -> (delivered: Int, remaining: Int) {
        guard let lease = acquireDrainLease() else {
            return (0, pendingItems(nowTs: nowTs).count)
        }
        defer { lease.release() }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.5, maxDurationSeconds)
        lock.lock()
        let snapshotItems = withFileLock { loadItemsLocked(nowTs: nowTs) }
        lock.unlock()

        guard !snapshotItems.isEmpty else { return (0, 0) }

        var outcomes: [(original: AlertOutboxItem, replacement: AlertOutboxItem?)] = []
        var deliveredCount = 0
        for item in snapshotItems {
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            guard item.nextAttemptAt <= nowTs else { continue }
            guard shouldAttempt(item) else { continue }
            let result = sender(item)
            if result.ok {
                outcomes.append((item, nil))
                deliveredCount += 1
            } else {
                var retry = item
                if retry.attemptCount < Int.max { retry.attemptCount += 1 }
                retry.nextAttemptAt = nowTs + Self.backoffDelay(forAttempt: retry.attemptCount, retryAfterSeconds: result.retryAfterSeconds)
                retry.lastError = result.error
                outcomes.append((item, retry))
            }
        }

        guard !outcomes.isEmpty else { return (0, snapshotItems.count) }
        lock.lock()
        defer { lock.unlock() }
        let remainingCount = withFileLock {
            var latest = loadItemsLocked(nowTs: nowTs)
            for (original, replacement) in outcomes {
                // Another writer may have replaced the same key while delivery ran unlocked.
                guard let index = latest.firstIndex(of: original) else { continue }
                if let replacement {
                    latest[index] = replacement
                } else {
                    latest.remove(at: index)
                }
            }
            saveItemsLocked(latest)
            return latest.count
        }
        return (deliveredCount, remainingCount)
    }
}
