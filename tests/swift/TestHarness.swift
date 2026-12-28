import Foundation
import Darwin
import AppKit

// MARK: - Modular Swift Unit Test Harness (Aggregating Assertions + Suite Filtering)

final class TestHarness: @unchecked Sendable {
    static let shared = TestHarness()
    private let lock = NSLock()
    private var passedCount: Int = 0
    private var failures: [String] = []

    func recordPass() {
        lock.lock()
        passedCount += 1
        lock.unlock()
    }

    func recordFailure(_ message: String, file: StaticString, line: UInt) {
        let entry = "❌ ASSERTION FAILED [\(file):\(line)]: \(message)"
        fputs(entry + "\n", stderr)
        lock.lock()
        failures.append(entry)
        lock.unlock()
    }

    func summary() -> (passed: Int, failures: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (passedCount, failures)
    }

    static func runSuite(_ name: String, filter: String?, _ body: () -> Void) {
        if let filter = filter, !filter.isEmpty, !name.localizedCaseInsensitiveContains(filter) {
            return
        }
        let t0 = Date()
        body()
        let dt = Date().timeIntervalSince(t0)
        print(String(format: "  --> Suite '%@' finished in %.2fs", name, dt))
    }
}

func assertTrue(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition() {
        TestHarness.shared.recordPass()
    } else {
        TestHarness.shared.recordFailure(message, file: file, line: line)
    }
}

func copyStringToTuple<T>(_ string: String, _ tuple: inout T) {
    withUnsafeMutablePointer(to: &tuple) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
            string.withCString { src in
                strncpy(cPtr, src, MemoryLayout<T>.size - 1)
                cPtr[MemoryLayout<T>.size - 1] = 0
            }
        }
    }
}

func makeMockDiskHardwareMetrics(
    found: Bool = true,
    bsdName: String = "disk42",
    serialNumber: String = "MOCK-NVME-001",
    vendorName: String = "MockVendor",
    productName: String = "MockSSD",
    productRevision: String = "1.0",
    interconnectType: String = "PCI-Express",
    protocolType: String = "NVMe",
    isInternal: Bool = true,
    isRemovable: Bool = false,
    linkSpeedBps: UInt64 = 0,
    smartValid: Bool = true,
    criticalWarning: UInt8 = 0,
    temperatureCelsius: Int32 = 35,
    temperatureKelvin: Int32 = 308,
    availableSpare: UInt8 = 100,
    availableSpareThreshold: UInt8 = 10,
    percentageUsed: UInt8 = 0,
    dataUnitsRead: UInt64 = 1000,
    dataUnitsWritten: UInt64 = 2000,
    hostReadCommands: UInt64 = 500,
    hostWriteCommands: UInt64 = 600,
    controllerBusyTime: UInt64 = 10,
    powerCycles: UInt64 = 20,
    powerOnHours: UInt64 = 100,
    unsafeShutdowns: UInt64 = 0,
    mediaErrors: UInt64 = 0,
    errorInfoLogEntries: UInt64 = 0,
    statsValid: Bool = false,
    bytesRead: UInt64 = 0,
    bytesWritten: UInt64 = 0,
    operationsRead: UInt64 = 0,
    operationsWritten: UInt64 = 0,
    errorsRead: UInt64 = 0,
    errorsWritten: UInt64 = 0,
    retriesRead: UInt64 = 0,
    retriesWritten: UInt64 = 0,
    totalTimeReadNs: UInt64 = 0,
    totalTimeWriteNs: UInt64 = 0
) -> DiskHardwareMetrics {
    var hw = DiskHardwareMetrics()
    hw.found = found
    copyStringToTuple(bsdName, &hw.bsdName)
    copyStringToTuple(serialNumber, &hw.serialNumber)
    copyStringToTuple(serialNumber, &hw.usbSerialNumber)
    copyStringToTuple(vendorName, &hw.vendorName)
    copyStringToTuple(productName, &hw.productName)
    copyStringToTuple(productRevision, &hw.productRevision)
    copyStringToTuple(interconnectType, &hw.interconnectType)
    copyStringToTuple(protocolType, &hw.protocolType)
    hw.isInternal = isInternal
    hw.isRemovable = isRemovable
    hw.linkSpeedBps = linkSpeedBps
    hw.usbLinkSpeedBps = linkSpeedBps
    hw.smartValid = smartValid
    hw.criticalWarning = criticalWarning
    hw.temperatureCelsius = temperatureCelsius
    hw.temperatureKelvin = temperatureKelvin
    hw.availableSpare = availableSpare
    hw.availableSpareThreshold = availableSpareThreshold
    hw.percentageUsed = percentageUsed
    hw.dataUnitsRead = dataUnitsRead
    hw.dataUnitsWritten = dataUnitsWritten
    hw.hostReadCommands = hostReadCommands
    hw.hostWriteCommands = hostWriteCommands
    hw.controllerBusyTime = controllerBusyTime
    hw.powerCycles = powerCycles
    hw.powerOnHours = powerOnHours
    hw.unsafeShutdowns = unsafeShutdowns
    hw.mediaErrors = mediaErrors
    hw.errorInfoLogEntries = errorInfoLogEntries
    hw.statsValid = statsValid
    hw.bytesRead = bytesRead
    hw.bytesWritten = bytesWritten
    hw.operationsRead = operationsRead
    hw.operationsWritten = operationsWritten
    hw.errorsRead = errorsRead
    hw.errorsWritten = errorsWritten
    hw.retriesRead = retriesRead
    hw.retriesWritten = retriesWritten
    hw.totalTimeReadNs = totalTimeReadNs
    hw.totalTimeWriteNs = totalTimeWriteNs
    return hw
}

func makeSharedNormalSnap() -> DiskHealthSnapshot {
    let now = Date()
    let ts = now.timeIntervalSince1970
    return DiskHealthSnapshot(
        timestamp: ts,
        formattedTime: isoTimestampFormatter.string(from: now),
        formattedShortTime: shortTimeFormatter.string(from: now),
        overallSeverity: .healthy,
        healthScore: 100,
        issues: [],
        hardwareFound: true,
        vendorName: "Apple",
        productName: "SSD",
        productRevision: "1.0",
        bsdName: "disk0",
        serialNumber: "SHARED_TEST_SN",
        usbSerialNumber: "SHARED_TEST_SN",
        interconnectType: "Apple Fabric",
        protocolType: "NVMe",
        isInternal: true,
        isRemovable: false,
        linkSpeedBps: 0,
        linkSpeedFormatted: "Internal",
        isMounted: true,
        mountPoint: "/",
        filesystemType: "apfs",
        isReadOnly: false,
        totalBytes: 1_000_000_000_000,
        freeBytes: 500_000_000_000,
        usedBytes: 500_000_000_000,
        usedPercent: 50.0,
        subpathsStatus: ["System": true, "Users": true],
        canaryOk: true,
        canaryLatencyMs: 1.0,
        canaryError: "",
        smartValid: true,
        criticalWarning: 0,
        temperatureCelsius: 36,
        peakTemperatureCelsius: 40,
        availableSpare: 100,
        availableSpareThreshold: 10,
        percentageUsed: 1,
        lifeRemainingPercent: 99,
        totalTerabytesRead: 10.0,
        totalTerabytesWritten: 20.0,
        powerCycles: 25,
        powerOnHours: 500,
        unsafeShutdowns: 0,
        mediaErrors: 0,
        errorInfoLogEntries: 0,
        statsValid: true,
        sessionBytesRead: 0,
        sessionBytesWritten: 0,
        operationsRead: 100,
        operationsWritten: 100,
        errorsRead: 0,
        errorsWritten: 0,
        retriesRead: 0,
        retriesWritten: 0,
        avgReadLatencyMs: 1.0,
        avgWriteLatencyMs: 1.0,
        readThroughputMBps: 0.0,
        writeThroughputMBps: 0.0,
        lastVerifyResult: "Verified OK",
        lastVerifyOk: true
    )
}

func makeSharedDummyHtmlSnap(from base: DiskHealthSnapshot = makeSharedNormalSnap(), severity: HealthSeverity = .warning) -> DiskHealthSnapshot {
    return DiskHealthSnapshot(
        timestamp: base.timestamp,
        formattedTime: base.formattedTime,
        formattedShortTime: base.formattedShortTime,
        overallSeverity: severity,
        healthScore: 85,
        issues: [
            HealthIssue(code: "TEST_HTML", severity: severity, title: "Issue <Title>", detail: "Detail & <More>")
        ],
        hardwareFound: true,
        vendorName: "Vendor & Co",
        productName: "Bad <Name> & Drive",
        productRevision: "1.0",
        bsdName: "disk9",
        serialNumber: "SN&123<4>",
        usbSerialNumber: "SN&123<4>",
        interconnectType: "USB",
        protocolType: "NVMe",
        isInternal: false,
        isRemovable: true,
        linkSpeedBps: 5_000_000_000,
        linkSpeedFormatted: "5 Gbps",
        isMounted: true,
        mountPoint: "/Volumes/Test & <Drive>",
        filesystemType: "apfs",
        isReadOnly: false,
        totalBytes: 1_000_000,
        freeBytes: 500_000,
        usedBytes: 500_000,
        usedPercent: 50.0,
        subpathsStatus: [:],
        canaryOk: false,
        canaryLatencyMs: 0.0,
        canaryError: "Error: size < 0 & failed",
        smartValid: false,
        criticalWarning: 0,
        temperatureCelsius: 0,
        peakTemperatureCelsius: 0,
        availableSpare: 0,
        availableSpareThreshold: 0,
        percentageUsed: 0,
        lifeRemainingPercent: 0,
        totalTerabytesRead: 0.0,
        totalTerabytesWritten: 0.0,
        powerCycles: 0,
        powerOnHours: 0,
        unsafeShutdowns: 0,
        mediaErrors: 0,
        errorInfoLogEntries: 0,
        statsValid: false,
        sessionBytesRead: 0,
        sessionBytesWritten: 0,
        operationsRead: 0,
        operationsWritten: 0,
        errorsRead: 0,
        errorsWritten: 0,
        retriesRead: 0,
        retriesWritten: 0,
        avgReadLatencyMs: 0.0,
        avgWriteLatencyMs: 0.0,
        readThroughputMBps: 0.0,
        writeThroughputMBps: 0.0,
        lastVerifyResult: "fsck: found 1 <error> & 2 warnings",
        lastVerifyOk: false
    )
}

@main
struct CoreLogicTestRunner {
    static func main() {
        var filter: String? = nil
        let args = CommandLine.arguments
        for i in 1..<args.count {
            if args[i] == "--filter" && i + 1 < args.count {
                filter = args[i + 1]
            } else if args[i].hasPrefix("--filter=") {
                filter = String(args[i].dropFirst("--filter=".count))
            }
        }

        TestHarness.runSuite("HealthRules", filter: filter) { runHealthRulesTests() }
        TestHarness.runSuite("SecurityAndNetwork", filter: filter) { runSecurityAndNetworkTests() }
        TestHarness.runSuite("AlertCoordinator", filter: filter) { runAlertCoordinatorTests() }
        TestHarness.runSuite("PersistenceAndHistory", filter: filter) { runPersistenceAndHistoryTests() }
        TestHarness.runSuite("ActionRuleEngine", filter: filter) { runActionRuleEngineTests() }
        TestHarness.runSuite("DiagnosticsAndUI", filter: filter) { runDiagnosticsAndUITests() }

        let (passed, failures) = TestHarness.shared.summary()
        if !failures.isEmpty {
            fputs("\n❌ Swift Test Suite FAILED: \(failures.count) failure(s) out of \(passed + failures.count) assertions:\n", stderr)
            for f in failures {
                fputs("  \(f)\n", stderr)
            }
            exit(1)
        }
        print("✅ All Swift Core Logic Unit Tests Passed! (\(passed) assertions verified)")
    }
}

// Virtual runners may expose a root disk without a usable serial or media UUID.
func makeRootTelemetry() -> MockTelemetryProvider {
    var disk = DiskHardwareMetrics()
    disk.found = true
    disk.statsValid = true
    disk.smartValid = true
    disk.smartSourceType = 1
    disk.availableSpare = 100
    disk.availableSpareThreshold = 10
    disk.temperatureValid = true
    disk.temperatureCelsius = 35
    _ = "disk900".withCString { strlcpy(&disk.bsdName.0, $0, 32) }
    _ = "TEST-ROOT-900".withCString { strlcpy(&disk.serialNumber.0, $0, 64) }
    let provider = MockTelemetryProvider()
    provider.hardwareMetrics = disk
    provider.allDevices = [disk]
    provider.mountPointByBsd["disk900"] = "/"
    provider.filesystemMetrics = FilesystemMountMetrics(
        isMounted: true, mountPoint: "/", filesystemType: "apfs",
        totalBytes: 500_000_000_000, freeBytes: 250_000_000_000,
        usedBytes: 250_000_000_000, usedPercent: 50.0)
    provider.canaryResultOverride = CanaryProbeResult(ok: true, latencyMs: 1, error: "")
    return provider
}
