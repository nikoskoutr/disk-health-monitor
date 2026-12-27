// ============================================================================
// File: ParallelDriveProber.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Bounded parallel per-drive telemetry prober with a 3-second circuit
//          breaker. Prevents dead/hung USB-SATA/NVMe bridges from freezing VFS
//          statfs or canary polling for healthy drives across the fleet.
// Concurrency: Thread-safe NSLock + DispatchGroup with bounded maxConcurrency.
// ============================================================================

import Foundation

/// Main-thread scheduling state. Retain counters only, never reuse health telemetry.
struct ProbeSchedule {
    private struct Observation: Equatable {
        let key: String
        let reads, writes, bytesRead, bytesWritten: UInt64
        let temperature: Int
    }

    private var previous: [Observation] = []
    private var idlePolls = 0

    static func nextDelay(base: TimeInterval, idlePolls: Int, urgent: Bool, dueIn: TimeInterval) -> TimeInterval {
        let exponent = urgent ? 0 : min(5, max(0, idlePolls) / 3)
        let delay = min(max(base, 120), base * Double(1 << exponent))
        return min(delay, max(0, dueIn))
    }

    mutating func observe(disks: [DiskHealthSnapshot], config: DiskHealthConfig,
                          urgent: Bool, dueIn: TimeInterval) -> TimeInterval {
        let fixed = config.metricsServerEnabled || config.scheduledVerifyIntervalHours > 0 ||
            config.driveProfiles.values.contains { $0.expectedConnected && !$0.excluded } ||
            (config.enableActionRulesEngine && config.actionRules.contains {
                $0.isEnabled && $0.triggerMetric != .systemWillSleep
            })
        let eligible = !urgent && !fixed && !disks.isEmpty && disks.allSatisfy {
            $0.overallSeverity == .healthy && $0.issues.isEmpty && $0.hardwareFound && $0.isMounted &&
            !$0.identityUnresolved && !$0.isControllerUnresponsive && $0.statsValid && $0.smartValid &&
            $0.smartFreshness == .live && $0.canaryStatus != .skippedSleep && $0.canaryStatus != .failed
        }
        let samples = eligible ? disks.map {
            Observation(key: $0.driveKey, reads: $0.operationsRead, writes: $0.operationsWritten,
                        bytesRead: $0.sessionBytesRead, bytesWritten: $0.sessionBytesWritten,
                        temperature: $0.temperatureCelsius)
        } : []
        idlePolls = eligible && samples == previous ? min(15, idlePolls + 1) : 0
        previous = samples
        return Self.nextDelay(base: config.pollIntervalSeconds, idlePolls: idlePolls,
                              urgent: !eligible, dueIn: dueIn)
    }
}

/// Input descriptor for a single physical storage device probe.
struct DriveProbeTarget: Sendable {
    let driveKey: String
    let mountPath: String
    let isInternal: Bool
    var isRotational: Bool = false
    var isSleeping: Bool = false
    let runCanary: Bool
    var requiredSubpaths: [String] = []
    var inspectApfs: Bool = false
}

/// Output captured by `ParallelDriveProber` for one storage device.
struct DriveProbeResult: Sendable {
    let driveKey: String
    let fsMetrics: FilesystemMountMetrics
    var subpathsStatus: [String: Bool] = [:]
    var apfsContainer: ApfsContainerFleetMetrics? = nil
    let canaryResult: CanaryProbeResult?
    let timedOut: Bool
    let isQuarantined: Bool
    /// True when the prober completed inspection cleanly and intentionally skipped canary (e.g. Dark Wake, sleep, HDD, or RO mount).
    var canaryWasSkipped: Bool = false
    var canaryStatus: CanaryStatus = .ok
}

/// Decoupled bounded parallel drive prober replacing monolithic serialized polling.
/// If a storage controller hangs inside Darwin `statfs()` or `open()`, the 3s circuit breaker
/// drops waiting on that worker and quarantines the mount for 120s so other drives update immediately.
final class ParallelDriveProber: @unchecked Sendable {
    static let shared = ParallelDriveProber()

    private static let quarantineTtlSeconds: TimeInterval = 120.0

    private struct InFlightProbeState {
        let gen: UInt64
        var timedOut: Bool
    }

    private let lock = NSLock()
    private var quarantinedUntilByMount: [String: TimeInterval] = [:]
    private var probeGenerationByMount: [String: UInt64] = [:]
    private var inFlightStateByMount: [String: InFlightProbeState] = [:]
    private var lastKnownFsByMount: [String: FilesystemMountMetrics] = [:]
    private var leakedWorkerCount: Int = 0
    private static let maxHealthyExternalWorkers = 4
    private static let maxLeakedWorkersCeiling = 12
    private let healthyExternalSemaphore = DispatchSemaphore(value: maxHealthyExternalWorkers)
    private let externalDispatchQueue = DispatchQueue(
        label: "io.github.disk-health-monitor.parallel-prober-external",
        qos: .utility,
        attributes: .concurrent
    )
    /// Dedicated worker queue for protected internal mounts so hung external USB drives cannot starve `/`.
    private let protectedProbeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "io.github.disk-health-monitor.parallel-prober-internal"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    private init() {}

    private func isProtectedFromQuarantine(mountPath: String, isInternal: Bool) -> Bool {
        let key = PathSafety.canonicalMountKey(mountPath)
        return isInternal || key == "/" || key == "/System/Volumes/Data" || PathSafety.isBootOrSystemVolumePath(mountPath)
    }

    func nextRecoveryDelay(now: TimeInterval) -> TimeInterval {
        lock.withLock {
            quarantinedUntilByMount.values.filter { $0 > now }.min().map { $0 - now } ?? .infinity
        }
    }

    /// Queries whether a mount path is currently quarantined by an active circuit breaker.
    func isMountQuarantined(_ mountPath: String) -> Bool {
        let key = PathSafety.canonicalMountKey(mountPath)
        guard !key.isEmpty, key != "/", key != "/System/Volumes/Data" else { return false }
        let nowTs = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        if let until = quarantinedUntilByMount[key] {
            if nowTs < until {
                return true
            }
            quarantinedUntilByMount.removeValue(forKey: key)
        }
        return false
    }

    /// Invalidates stale probe generation, clears quarantine/cached FS state on remount,
    /// and clears the prior-generation in-flight slot so a fresh post-remount probe runs immediately.
    func clearQuarantinedMount(_ mountPath: String) {
        let key = PathSafety.canonicalMountKey(mountPath)
        guard !key.isEmpty else { return }
        lock.lock()
        let nextGen = (probeGenerationByMount[key] ?? 0) &+ 1
        probeGenerationByMount[key] = nextGen
        quarantinedUntilByMount.removeValue(forKey: key)
        lastKnownFsByMount.removeValue(forKey: key)
        if let existing = inFlightStateByMount[key], existing.gen != nextGen {
            inFlightStateByMount.removeValue(forKey: key)
        }
        lock.unlock()
    }

    private final class ProbeAttemptState: @unchecked Sendable {
        // Guarded exclusively by ParallelDriveProber.lock
        var acquiredSlot: Bool = false
        var releasedSlot: Bool = false
        var countedAsLeak: Bool = false
        var workFinished: Bool = false
        var abortedBeforeStart: Bool = false
    }

    func leakedWorkerCountForTesting() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return leakedWorkerCount
    }

    /// Probes all targets concurrently up to `timeoutSeconds` per target.
    /// Any target exceeding the deadline returns an unresponsive placeholder while remaining
    /// targets complete cleanly within the timeout envelope.
    func probeAll(
        targets: [DriveProbeTarget],
        forceCanary: Bool = false,
        isSystemSleeping: Bool = false,
        nowTs: TimeInterval = Date().timeIntervalSince1970,
        timeoutSeconds: TimeInterval = 3.0,
        telemetry: any DiskTelemetryProvider = IOKitTelemetryProvider.shared
    ) -> [String: DriveProbeResult] {
        guard !targets.isEmpty else { return [:] }

        let resultBox = LockedProbeResults()
        let isDarkWake = telemetry.isDarkWakeActive()
        let wallNow = Date().timeIntervalSince1970
        let overallDeadline = DispatchTime.now() + timeoutSeconds

        var pendingGroups: [(DriveProbeTarget, UInt64, DispatchGroup, LockedFlag, ProbeAttemptState)] = []
        pendingGroups.reserveCapacity(targets.count)

        for target in targets {
            let neverQuarantine = isProtectedFromQuarantine(mountPath: target.mountPath, isInternal: target.isInternal)
            let mountKey = PathSafety.canonicalMountKey(target.mountPath)

            lock.lock()
            let qUntil = quarantinedUntilByMount[mountKey] ?? 0
            let isQuarantined = !neverQuarantine && (wallNow < qUntil)
            if !neverQuarantine && qUntil > 0 && wallNow >= qUntil {
                quarantinedUntilByMount.removeValue(forKey: mountKey)
            }
            let alreadyInFlight = !mountKey.isEmpty && inFlightStateByMount[mountKey] != nil
            let cachedFs = lastKnownFsByMount[mountKey]
            let leakedCeilingHit = !neverQuarantine && (leakedWorkerCount >= Self.maxLeakedWorkersCeiling)
            if isQuarantined || alreadyInFlight || leakedCeilingHit {
                lock.unlock()
                // Never falsely quarantine healthy mounts merely because another poll is currently in flight.
                // Only treat an external mount as quarantined if the circuit breaker actually tripped.
                let markQuarantined = !neverQuarantine && isQuarantined
                let fallbackFs: FilesystemMountMetrics = {
                    if !markQuarantined, let cached = cachedFs {
                        return cached
                    }
                    return FilesystemMountMetrics(
                        isMounted: (neverQuarantine || !markQuarantined) && !target.mountPath.isEmpty,
                        mountPoint: target.mountPath
                    )
                }()
                resultBox.set(target.driveKey, result: DriveProbeResult(
                    driveKey: target.driveKey,
                    fsMetrics: fallbackFs,
                    canaryResult: nil,
                    timedOut: markQuarantined,
                    isQuarantined: markQuarantined,
                    canaryWasSkipped: true
                ))
                continue
            }
            let probeGen: UInt64
            if !mountKey.isEmpty {
                probeGen = probeGenerationByMount[mountKey] ?? 0
                inFlightStateByMount[mountKey] = InFlightProbeState(gen: probeGen, timedOut: false)
            } else {
                probeGen = 0
            }
            lock.unlock()

            let group = DispatchGroup()
            let didTimeOut = LockedFlag()
            let attempt = ProbeAttemptState()
            group.enter()
            pendingGroups.append((target, probeGen, group, didTimeOut, attempt))

            let workBlock: @Sendable () -> Void = { [weak self] in
                defer {
                    var shouldSignal = false
                    if let self = self {
                        self.lock.lock()
                        attempt.workFinished = true
                        if !mountKey.isEmpty && self.inFlightStateByMount[mountKey]?.gen == probeGen {
                            self.inFlightStateByMount.removeValue(forKey: mountKey)
                        }
                        if !neverQuarantine && attempt.countedAsLeak {
                            attempt.countedAsLeak = false
                            self.leakedWorkerCount = max(0, self.leakedWorkerCount - 1)
                        }
                        if !neverQuarantine && attempt.acquiredSlot && !attempt.releasedSlot {
                            attempt.releasedSlot = true
                            shouldSignal = true
                        }
                        self.lock.unlock()
                        if shouldSignal {
                            self.healthyExternalSemaphore.signal()
                        }
                    }
                    group.leave()
                }

                let deferOptional = isSystemSleeping || isDarkWake || (!target.isInternal && target.isSleeping)
                let fsMetrics = telemetry.inspectFilesystem(mountPath: target.mountPath, includePurgeable: !deferOptional)
                let subpathsStatus = deferOptional || target.requiredSubpaths.isEmpty
                    ? [:]
                    : telemetry.checkSubpaths(
                        mountPoint: fsMetrics.mountPoint.isEmpty ? target.mountPath : fsMetrics.mountPoint,
                        isMounted: fsMetrics.isMounted,
                        requiredSubpaths: target.requiredSubpaths
                    )

                let apfsContainer: ApfsContainerFleetMetrics?
                if !deferOptional && target.inspectApfs && fsMetrics.isMounted && fsMetrics.filesystemType.lowercased() == "apfs" {
                    let mnt = fsMetrics.mountPoint.isEmpty ? target.mountPath : fsMetrics.mountPoint
                    apfsContainer = telemetry.inspectApfsContainer(mountPath: mnt)
                } else {
                    apfsContainer = nil
                }

                var canaryRes: CanaryProbeResult? = nil
                var resolvedCanaryStatus: CanaryStatus = .disabled
                let mnt = fsMetrics.mountPoint.isEmpty ? target.mountPath : fsMetrics.mountPoint
                if !target.runCanary {
                    resolvedCanaryStatus = .disabled
                } else if deferOptional {
                    resolvedCanaryStatus = .skippedSleep
                } else if target.isRotational {
                    // Avoid waking sleeping mechanical HDDs every 5 minutes with active F_FULLFSYNC writes
                    resolvedCanaryStatus = .skippedRotational
                } else if fsMetrics.isMounted {
                    let res = telemetry.runCanaryProbe(targetMount: mnt, force: forceCanary, nowTs: nowTs)
                    canaryRes = res
                    if !res.ok {
                        resolvedCanaryStatus = .failed
                    } else if res.error == "FALLBACK_READDIR" {
                        resolvedCanaryStatus = .fallbackReadDir
                    } else {
                        resolvedCanaryStatus = .ok
                    }
                } else {
                    resolvedCanaryStatus = .skippedReadOnly
                }

                // Atomically check timeout under resultBox before mutating results or clearing quarantine
                let stored = resultBox.setIfNotTimedOut(target.driveKey, timedOutFlag: didTimeOut, result: DriveProbeResult(
                    driveKey: target.driveKey,
                    fsMetrics: fsMetrics,
                    subpathsStatus: subpathsStatus,
                    apfsContainer: apfsContainer,
                    canaryResult: canaryRes,
                    timedOut: false,
                    isQuarantined: false,
                    canaryWasSkipped: canaryRes == nil,
                    canaryStatus: resolvedCanaryStatus
                ))
                if !stored { return }

                if !mountKey.isEmpty {
                    self?.lock.lock()
                    let isCurrentGen = (self?.probeGenerationByMount[mountKey] ?? 0) == probeGen
                    if isCurrentGen && !didTimeOut.get() {
                        if fsMetrics.isMounted && fsMetrics.totalBytes > 0 {
                            self?.lastKnownFsByMount[mountKey] = fsMetrics
                        }
                        self?.quarantinedUntilByMount.removeValue(forKey: mountKey)
                    }
                    self?.lock.unlock()
                }
            }

            if neverQuarantine {
                protectedProbeQueue.addOperation(workBlock)
            } else {
                externalDispatchQueue.async { [weak self] in
                    guard let self = self else {
                        group.leave()
                        return
                    }
                    let waitStatus = self.healthyExternalSemaphore.wait(timeout: overallDeadline)
                    if waitStatus == .timedOut {
                        var cachedFs: FilesystemMountMetrics? = nil
                        self.lock.lock()
                        attempt.workFinished = true
                        cachedFs = self.lastKnownFsByMount[mountKey]
                        if !mountKey.isEmpty && self.inFlightStateByMount[mountKey]?.gen == probeGen {
                            self.inFlightStateByMount.removeValue(forKey: mountKey)
                        }
                        self.lock.unlock()
                        let fallbackFs = cachedFs ?? FilesystemMountMetrics(
                            isMounted: !target.mountPath.isEmpty,
                            mountPoint: target.mountPath
                        )
                        _ = resultBox.markTimedOutIfAbsent(
                            target.driveKey,
                            timedOutFlag: didTimeOut,
                            timeoutResult: DriveProbeResult(
                                driveKey: target.driveKey,
                                fsMetrics: fallbackFs,
                                canaryResult: nil,
                                timedOut: true,
                                isQuarantined: false,
                                canaryWasSkipped: true
                            )
                        )
                        group.leave()
                        return
                    }
                    var shouldAbort = false
                    var cachedFs: FilesystemMountMetrics? = nil
                    self.lock.lock()
                    if attempt.abortedBeforeStart || DispatchTime.now() >= overallDeadline {
                        shouldAbort = true
                        attempt.workFinished = true
                        cachedFs = self.lastKnownFsByMount[mountKey]
                        if !mountKey.isEmpty && self.inFlightStateByMount[mountKey]?.gen == probeGen {
                            self.inFlightStateByMount.removeValue(forKey: mountKey)
                        }
                    } else {
                        attempt.acquiredSlot = true
                    }
                    self.lock.unlock()
                    if shouldAbort {
                        let fallbackFs = cachedFs ?? FilesystemMountMetrics(
                            isMounted: !target.mountPath.isEmpty,
                            mountPoint: target.mountPath
                        )
                        _ = resultBox.markTimedOutIfAbsent(
                            target.driveKey,
                            timedOutFlag: didTimeOut,
                            timeoutResult: DriveProbeResult(
                                driveKey: target.driveKey,
                                fsMetrics: fallbackFs,
                                canaryResult: nil,
                                timedOut: true,
                                isQuarantined: false,
                                canaryWasSkipped: true
                            )
                        )
                        self.healthyExternalSemaphore.signal()
                        group.leave()
                        return
                    }
                    workBlock()
                }
            }
        }

        for (target, probeGen, group, didTimeOut, attempt) in pendingGroups {
            let waitRes = group.wait(timeout: overallDeadline)
            if waitRes == .timedOut {
                let mountKey = PathSafety.canonicalMountKey(target.mountPath)
                let isProtected = isProtectedFromQuarantine(mountPath: target.mountPath, isInternal: target.isInternal)
                lock.lock()
                let cached = lastKnownFsByMount[mountKey]
                let workerActive: Bool
                if !isProtected {
                    if attempt.acquiredSlot && !attempt.workFinished {
                        workerActive = true
                    } else {
                        workerActive = false
                        if !attempt.workFinished {
                            attempt.abortedBeforeStart = true
                        }
                    }
                } else {
                    workerActive = false
                }
                lock.unlock()

                let shouldQuarantine = !isProtected && workerActive
                let timeoutFs: FilesystemMountMetrics = (!shouldQuarantine ? cached : nil) ?? FilesystemMountMetrics(
                    isMounted: !shouldQuarantine && !target.mountPath.isEmpty,
                    mountPoint: target.mountPath
                )
                let alreadyCompleted = resultBox.markTimedOutIfAbsent(
                    target.driveKey,
                    timedOutFlag: didTimeOut,
                    timeoutResult: DriveProbeResult(
                        driveKey: target.driveKey,
                        fsMetrics: timeoutFs,
                        canaryResult: nil,
                        timedOut: true,
                        isQuarantined: shouldQuarantine,
                        canaryWasSkipped: true
                    )
                )

                if !alreadyCompleted && !isProtected && workerActive {
                    var shouldSignalSemaphore = false
                    var isCurrentGen = false
                    var leakedNow = 0
                    var recordedLeak = false
                    lock.lock()
                    if attempt.acquiredSlot && !attempt.workFinished {
                        recordedLeak = true
                        if !mountKey.isEmpty {
                            isCurrentGen = (probeGenerationByMount[mountKey] ?? 0) == probeGen
                            if isCurrentGen {
                                quarantinedUntilByMount[mountKey] = Date().timeIntervalSince1970 + Self.quarantineTtlSeconds
                                inFlightStateByMount[mountKey] = InFlightProbeState(gen: probeGen, timedOut: true)
                            } else if inFlightStateByMount[mountKey]?.gen == probeGen {
                                inFlightStateByMount.removeValue(forKey: mountKey)
                            }
                        }
                        if !attempt.countedAsLeak {
                            attempt.countedAsLeak = true
                            leakedWorkerCount += 1
                        }
                        leakedNow = leakedWorkerCount
                        // Release semaphore slot at most once so a D-state hung USB worker cannot starve healthy external probes or leak semaphore count
                        if !attempt.releasedSlot {
                            attempt.releasedSlot = true
                            shouldSignalSemaphore = true
                        }
                    }
                    lock.unlock()
                    if shouldSignalSemaphore {
                        healthyExternalSemaphore.signal()
                    }
                    if recordedLeak && isCurrentGen {
                        ConfigManager.shared.log("CIRCUIT BREAKER (CONC-03): Drive '\(target.driveKey)' at '\(mountKey)' hung during I/O probe (> \(String(format: "%.1f", timeoutSeconds))s). Quarantined for \(Int(Self.quarantineTtlSeconds))s (leaked D-state workers: \(leakedNow)/\(Self.maxLeakedWorkersCeiling)).")
                    }
                }
            }
        }

        return resultBox.snapshot()
    }
}

private final class LockedProbeResults: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [String: DriveProbeResult] = [:]

    func set(_ key: String, result: DriveProbeResult) {
        lock.lock()
        results[key] = result
        lock.unlock()
    }

    func setIfNotTimedOut(_ key: String, timedOutFlag: LockedFlag, result: DriveProbeResult) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if timedOutFlag.get() { return false }
        results[key] = result
        return true
    }

    func markTimedOutIfAbsent(_ key: String, timedOutFlag: LockedFlag, timeoutResult: DriveProbeResult) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if results[key] != nil { return true }
        timedOutFlag.set(true)
        results[key] = timeoutResult
        return false
    }

    func snapshot() -> [String: DriveProbeResult] {
        lock.lock()
        defer { lock.unlock() }
        return results
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func getAndSet(_ newValue: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let old = value
        value = newValue
        return old
    }
}
