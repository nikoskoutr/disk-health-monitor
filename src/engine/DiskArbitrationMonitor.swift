// ============================================================================
// File: DiskArbitrationMonitor.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Observes macOS DiskArbitration orderly unmount/eject approval events
//          (DARegisterDiskUnmountApprovalCallback / DARegisterDiskEjectApprovalCallback)
//          to accurately distinguish clean user ejects from sudden cable pulls.
// Concurrency: Dedicated background serial queue; leaf NSLock for clean-unmount cache.
// ============================================================================

import Foundation
import DiskArbitration

private func daUnmountOrEjectApprovalCallback(disk: DADisk, context: UnsafeMutableRawPointer?) -> Unmanaged<DADissenter>? {
    guard let context = context else { return nil }
    let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleOrderlyUnmountOrEject(disk: disk)
    // Always approve — purely observational
    return nil
}

/// Observes orderly DiskArbitration unmount/eject approvals on macOS so sudden USB cable pulls
/// (which never invoke approval callbacks) are cleanly distinguished as dirty disconnects.
final class DiskArbitrationMonitor: @unchecked Sendable {
    static let shared = DiskArbitrationMonitor()

    private let lock = NSLock()
    private let daQueue = DispatchQueue(label: "io.github.disk-health-monitor.disk-arbitration", qos: .utility)
    private var session: DASession? = nil
    private var cleanUnmountByMount: [String: TimeInterval] = [:]
    private var cleanUnmountByBsd: [String: TimeInterval] = [:]

    private init() {}

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard session == nil else { return }
        guard let sess = DASessionCreate(kCFAllocatorDefault) else { return }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskUnmountApprovalCallback(sess, nil, daUnmountOrEjectApprovalCallback, selfPtr)
        DARegisterDiskEjectApprovalCallback(sess, nil, daUnmountOrEjectApprovalCallback, selfPtr)
        DASessionSetDispatchQueue(sess, daQueue)
        self.session = sess
        ConfigManager.shared.log("DiskArbitration orderly unmount/eject observer registered.")
    }

    func stop() {
        lock.lock()
        guard let sess = session else {
            lock.unlock()
            return
        }
        session = nil
        lock.unlock()
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let cbPtr = unsafeBitCast(daUnmountOrEjectApprovalCallback as DADiskUnmountApprovalCallback, to: UnsafeMutableRawPointer.self)
        // Unregister twice: once for unmount approval and once for eject approval
        DAUnregisterCallback(sess, cbPtr, selfPtr)
        DAUnregisterCallback(sess, cbPtr, selfPtr)
        DASessionSetDispatchQueue(sess, nil)
    }

    func recordCleanUnmount(bsdName: String, mountPoint: String, at timestamp: TimeInterval = Date().timeIntervalSince1970) {
        let normMount = PathSafety.canonicalMountKey(mountPoint)
        lock.lock()
        if !normMount.isEmpty { cleanUnmountByMount[normMount] = timestamp }
        if !bsdName.isEmpty { cleanUnmountByBsd[bsdName] = timestamp }
        lock.unlock()
        // Dispatch state persistence asynchronously so DiskArbitration approval callbacks never block on engineLock/state.lock
        DispatchQueue.global(qos: .utility).async {
            DiskHealthMonitor.shared.recordCleanUnmount(bsdName: bsdName, mountPoint: normMount, timestamp: timestamp)
        }
    }

    func lastCleanUnmountTimestamp(bsdName: String, mountPoint: String) -> TimeInterval? {
        let normMount = PathSafety.canonicalMountKey(mountPoint)
        lock.lock()
        defer { lock.unlock() }
        let t1 = !normMount.isEmpty ? cleanUnmountByMount[normMount] : nil
        let t2 = !bsdName.isEmpty ? cleanUnmountByBsd[bsdName] : nil
        switch (t1, t2) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    fileprivate func handleOrderlyUnmountOrEject(disk: DADisk) {
        var bsdName = ""
        if let cBsd = DADiskGetBSDName(disk) {
            bsdName = String(cString: cBsd)
        }
        var mountPoint = ""
        if let desc = DADiskCopyDescription(disk) as? [String: Any],
           let volUrl = desc[kDADiskDescriptionVolumePathKey as String] as? URL {
            mountPoint = volUrl.path
        }
        guard !bsdName.isEmpty || !mountPoint.isEmpty else { return }
        recordCleanUnmount(bsdName: bsdName, mountPoint: mountPoint)
    }
}
