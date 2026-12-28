// ============================================================================
// File: PowerManagementService.swift
// Module: Layer 3 (Telemetry & Engine)
// Purpose: Manages macOS power state assertions and Dark Wake / Power Nap
//          awareness (PWR-01). Suppresses active canary checks during display-off
//          Dark Wake states to preserve external spinning drives, and holds
//          system sleep assertions during active surface scans and volume verification.
// Concurrency: Thread-safe; power assertion IDs tracked under private leaf lock.
// ============================================================================

import Foundation
import IOKit.pwr_mgt

private func powerChangeCallback(
    refCon: UnsafeMutableRawPointer?,
    service: io_service_t,
    messageType: natural_t,
    messageArgument: UnsafeMutableRawPointer?
) {
    guard let refCon = refCon else { return }
    let s = Unmanaged<PowerManagementService>.fromOpaque(refCon).takeUnretainedValue()
    s.handlePowerMessage(messageType: messageType, messageArgument: messageArgument)
}

public final class PowerManagementService {
    public static let shared = PowerManagementService()

    private let lock = NSLock()
    private var activeAssertionCount: Int = 0
    private var currentAssertionID: IOPMAssertionID = 0

    private var rootPowerPort: io_connect_t = 0
    private var notifierRef: io_object_t = 0
    private var notifyPortRef: IONotificationPortRef? = nil
    /// Dedicated serial queue for IOPMrootDomain callbacks so stopPreSleepShield() can drain cleanly.
    private let powerQueue = DispatchQueue(label: "io.github.disk-health-monitor.power-events", qos: .utility)

    public var isShieldRegistered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rootPowerPort != 0
    }

    private init() {}

    /// Returns true when macOS IOPMrootDomain sleep listener should be active
    /// (either Pre-Sleep External Drive Shield is enabled OR an enabled `.systemWillSleep` automation rule exists).
    static func shouldRegisterSleepListener(config: DiskHealthConfig) -> Bool {
        if config.preSleepShieldEnabled { return true }
        guard config.enableActionRulesEngine else { return false }
        return config.actionRules.contains { $0.isEnabled && $0.triggerMetric == .systemWillSleep }
    }

    func syncSleepListener(config: DiskHealthConfig) {
        if Self.shouldRegisterSleepListener(config: config) {
            startPreSleepShield()
        } else {
            stopPreSleepShield()
        }
    }

    /// Registers for macOS kernel sleep/wake notifications to shield external storage (DA-02 / PWR-02).
    public func startPreSleepShield() {
        lock.lock()
        defer { lock.unlock() }
        guard rootPowerPort == 0 else { return }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var thePort: IONotificationPortRef? = nil
        var notifier: io_object_t = 0

        let kernelPort = IORegisterForSystemPower(selfPtr, &thePort, powerChangeCallback, &notifier)
        if kernelPort != 0, let thePort = thePort {
            self.rootPowerPort = kernelPort
            self.notifierRef = notifier
            self.notifyPortRef = thePort
            IONotificationPortSetDispatchQueue(thePort, powerQueue)
            ConfigManager.shared.log("Pre-Sleep External Drive Shield registered with macOS IOPMrootDomain.")
        }
    }

    /// Deregisters from macOS kernel sleep/wake notifications (DA-02 / PWR-02) without ever blocking the main thread.
    public func stopPreSleepShield() {
        lock.lock()
        guard rootPowerPort != 0 else {
            lock.unlock()
            return
        }
        var localNotifier = notifierRef
        let localNotifyPort = notifyPortRef
        let localPowerPort = rootPowerPort
        notifierRef = 0
        notifyPortRef = nil
        rootPowerPort = 0
        lock.unlock()

        if localNotifier != 0 {
            IODeregisterForSystemPower(&localNotifier)
        }
        if let thePort = localNotifyPort {
            IONotificationPortDestroy(thePort)
        }
        // Close kernel power port asynchronously on powerQueue after any in-flight handlePowerMessage finishes
        // so UI toggles and applicationWillTerminate never stall the main thread for up to 20s.
        powerQueue.async {
            if localPowerPort != 0 {
                IOServiceClose(localPowerPort)
            }
            ConfigManager.shared.log("Pre-Sleep External Drive Shield deregistered from macOS IOPMrootDomain.")
        }
    }

    private let kIOMessageCanSystemSleepConst: natural_t = 0xe0000270
    private let kIOMessageSystemWillSleepConst: natural_t = 0xe0000280
    private let kIOMessageSystemHasPoweredOnConst: natural_t = 0xe0000300

    /// Handles system power state changes delivered from IOPMrootDomain.
    public func handlePowerMessage(messageType: natural_t, messageArgument: UnsafeMutableRawPointer?) {
        let msgId = Int(bitPattern: messageArgument)
        lock.lock()
        let port = rootPowerPort
        lock.unlock()

        switch messageType {
        case kIOMessageSystemWillSleepConst:
            ConfigManager.shared.log("macOS power event: System will sleep (kIOMessageSystemWillSleep).")
            // Shared 20s cumulative budget across sleep rules + unmount shield so macOS 30s sleep ack never times out
            let totalSleepDeadline = ProcessInfo.processInfo.systemUptime + 20.0
            let rulesDeadline = min(totalSleepDeadline, ProcessInfo.processInfo.systemUptime + 6.0)
            DiskHealthMonitor.shared.noteSystemWillSleep(deadlineUptime: rulesDeadline)
            if ConfigManager.shared.currentConfig.preSleepShieldEnabled {
                _ = shieldExternalDrivesBeforeSleep(deadlineUptime: totalSleepDeadline)
            }
            if port != 0 {
                _ = IOAllowPowerChange(port, msgId)
            }

        case kIOMessageCanSystemSleepConst:
            if port != 0 {
                _ = IOAllowPowerChange(port, msgId)
            }

        case kIOMessageSystemHasPoweredOnConst:
            ConfigManager.shared.log("macOS power event: System has powered on (kIOMessageSystemHasPoweredOn).")
            DiskHealthMonitor.shared.noteSystemDidWake()

        default:
            break
        }
    }

    @discardableResult
    public func shieldExternalDrivesBeforeSleep(
        deadlineUptime: TimeInterval? = nil,
        candidateMountsOverride: [String]? = nil,
        unmountHandler: ((String, TimeInterval) -> SubprocessResult)? = nil
    ) -> Int {
        var mountCandidates: [String] = []
        var seen = Set<String>()

        func addCandidate(_ rawPath: String) {
            guard PathSafety.isExternalSafeVolumePath(rawPath) else { return }
            let norm = PathSafety.canonicalMountKey(rawPath)
            guard !seen.contains(norm) else { return }
            seen.insert(norm)
            mountCandidates.append(norm)
        }

        if let overrideMounts = candidateMountsOverride {
            for rawPath in overrideMounts {
                addCandidate(rawPath)
            }
        } else {
            if let multi = DiskHealthMonitor.shared.currentMultiSnapshot {
                for d in multi.disks where !d.isInternal && d.isMounted {
                    addCandidate(d.mountPoint)
                }
            }
            for dev in IOKitTelemetryProvider.shared.listAllDevices(maxCount: 32) where dev.found && !dev.isInternal {
                let bsd = cStringToSwift(dev.bsdName)
                if !bsd.isEmpty, let mnt = IOKitTelemetryProvider.shared.findMountPoint(forBsdName: bsd) {
                    addCandidate(mnt)
                }
            }
        }

        let totalDeadline = deadlineUptime ?? (ProcessInfo.processInfo.systemUptime + 18.0)
        var unmountedCount = 0
        for mount in mountCandidates {
            if ParallelDriveProber.shared.isMountQuarantined(mount) {
                ConfigManager.shared.log("Pre-Sleep Shield: Skipping quarantined mount '\(mount)'.")
                continue
            }
            let remaining = totalDeadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0.5 {
                ConfigManager.shared.log("Pre-Sleep Shield: Reached cumulative sleep deadline; skipping remaining unmounts to protect IOAllowPowerChange budget.")
                break
            }
            let perDriveTimeout = min(6.0, remaining)
            ConfigManager.shared.log("Pre-Sleep Shield: Safely unmounting external volume '\(mount)'...")
            let res: SubprocessResult
            if let customUnmount = unmountHandler {
                res = customUnmount(mount, perDriveTimeout)
            } else {
                res = OpenFileBlockerInspector.shared.unmountVolume(mountPath: mount, force: false, timeoutSeconds: perDriveTimeout)
            }
            if res.exitCode == 0 {
                if unmountHandler == nil {
                    DiskArbitrationMonitor.shared.recordCleanUnmount(bsdName: "", mountPoint: mount)
                }
                ConfigManager.shared.log("Pre-Sleep Shield: Safely unmounted '\(mount)'.")
                unmountedCount += 1
            } else {
                ConfigManager.shared.log("Pre-Sleep Shield: Unmount failed for '\(mount)': \(res.combinedOutput)")
            }
        }
        return unmountedCount
    }

    /// Checks if the Mac is currently in Dark Wake (display asleep during Power Nap / background tasks).
    public func isDarkWakeActive() -> Bool {
        return DiskIsDarkWakeActive() != 0
    }

    /// Acquires an IOPMAssertion preventing idle system sleep while executing the supplied closure.
    /// Only releases the assertion if acquisition actually succeeded.
    public func withPreventIdleSleepAssertion<T>(reason: String, _ work: () throws -> T) rethrows -> T {
        let acquired = acquireAssertion(reason: reason)
        defer {
            if acquired {
                releaseAssertion()
            }
        }
        return try work()
    }

    /// Acquires an IOPMAssertion preventing idle system sleep asynchronously.
    @discardableResult
    public func acquireAssertion(reason: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if activeAssertionCount == 0 {
            var assertionID: IOPMAssertionID = 0
            let cfReason = reason as CFString
            let returnCode = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                cfReason,
                &assertionID
            )
            if returnCode == kIOReturnSuccess {
                self.currentAssertionID = assertionID
                self.activeAssertionCount = 1
                return true
            }
            return false
        } else {
            activeAssertionCount += 1
            return true
        }
    }

    /// Releases an existing IOPMAssertion.
    public func releaseAssertion() {
        lock.lock()
        defer { lock.unlock() }

        guard activeAssertionCount > 0 else { return }
        activeAssertionCount -= 1

        if activeAssertionCount == 0 && currentAssertionID != 0 {
            IOPMAssertionRelease(currentAssertionID)
            currentAssertionID = 0
        }
    }
}
