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

private func daInventoryChanged(disk: DADisk, context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<DiskArbitrationMonitor>.fromOpaque(context).takeUnretainedValue().deviceChanged()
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

    struct DeviceIdentity: Equatable {
        let bsd, serial, uuid, vendor, product, bus: String

        init(_ hw: DiskHardwareMetrics) {
            bsd = cStringToSwift(hw.bsdName)
            serial = cStringToSwift(hw.serialNumber)
            uuid = cStringToSwift(hw.mediaUUID)
            vendor = cStringToSwift(hw.vendorName)
            product = cStringToSwift(hw.productName)
            bus = cStringToSwift(hw.interconnectType)
        }
    }

    struct MenuInventory {
        let devices: [DeviceIdentity]
        let mounts: [MountedVolumeInfo]
        let sampledAt: TimeInterval
    }

    private var inventoryGeneration: UInt64 = 0
    private var inventory: MenuInventory?
    private var onChange: (@Sendable () -> Void)?

    var menuInventory: MenuInventory? {
        lock.withLock { inventory }
    }

    func invalidateInventory() {
        lock.withLock {
            inventoryGeneration &+= 1
            inventory = nil
        }
    }

    fileprivate func deviceChanged() {
        invalidateInventory()
        let handler = lock.withLock { onChange }
        handler?()
    }

    // Hardware is always live. Only menu descriptors and the mount list survive a poll.
    func discover(now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                  devices: () -> [DiskHardwareMetrics],
                  mounts: () -> [MountedVolumeInfo]) -> [DiskHardwareMetrics]? {
        let generation = lock.withLock { inventoryGeneration }
        let live = devices()
        let identities = live.map(DeviceIdentity.init)
        lock.lock()
        guard generation == inventoryGeneration else {
            lock.unlock()
            return nil
        }
        if let inventory, inventory.devices == identities,
           (0..<300).contains(now - inventory.sampledAt) {
            lock.unlock()
            return live
        }
        inventoryGeneration &+= 1
        let ticket = inventoryGeneration
        inventory = nil
        lock.unlock()

        let updated = MenuInventory(devices: identities, mounts: mounts(), sampledAt: now)
        return lock.withLock {
            guard ticket == inventoryGeneration else { return nil }
            inventory = updated
            return live
        }
    }

    func start(onChange: (@Sendable () -> Void)? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard session == nil else { return }
        guard let sess = DASessionCreate(kCFAllocatorDefault) else { return }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        self.onChange = onChange
        DARegisterDiskAppearedCallback(sess, nil, daInventoryChanged, selfPtr)
        DARegisterDiskDisappearedCallback(sess, nil, daInventoryChanged, selfPtr)
        DARegisterDiskUnmountApprovalCallback(sess, nil, daUnmountOrEjectApprovalCallback, selfPtr)
        DARegisterDiskEjectApprovalCallback(sess, nil, daUnmountOrEjectApprovalCallback, selfPtr)
        DASessionSetDispatchQueue(sess, daQueue)
        self.session = sess
        ConfigManager.shared.log("DiskArbitration orderly unmount/eject observer registered.")
    }

    func stop() {
        lock.lock()
        onChange = nil
        inventoryGeneration &+= 1
        inventory = nil
        guard let sess = session else {
            lock.unlock()
            return
        }
        session = nil
        lock.unlock()
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let change = unsafeBitCast(daInventoryChanged as DADiskAppearedCallback, to: UnsafeMutableRawPointer.self)
        DAUnregisterCallback(sess, change, selfPtr)
        DAUnregisterCallback(sess, change, selfPtr)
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
