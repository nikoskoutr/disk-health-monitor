// ============================================================================
// File: VolumeVerifierService.swift
// Module: Layer 3 (Telemetry & Domain Engine)
// Purpose: Asynchronous filesystem verification invoking /usr/sbin/diskutil verifyVolume
//          via process-group isolated SubprocessRunner with watchdog and exit classification.
// Concurrency: Executes on background utility dispatch queue; thread-safe.
// ============================================================================

import Foundation
import Darwin

// MARK: - Volume Verifier Service

/// Service running and classifying filesystem integrity verification passes.
final class VolumeVerifierService: @unchecked Sendable {
    /// Shared singleton instance.
    static let shared = VolumeVerifierService()

    init() {}

    /// Determines if a diskutil verification failure is due to permissions or lock contention rather than corruption.
    ///
    /// - Parameter result: Standard output/error string from diskutil.
    /// - Returns: True if failure is non-corruption related (e.g. error -69863 unprivileged).
    static func isNonCorruptionVerifyFailure(_ result: String) -> Bool {
        let lower = result.lowercased()
        return lower.contains("-69863") ||
               lower.contains("insufficient privileges") ||
               lower.contains("permission denied") ||
               lower.contains("not permitted") ||
               lower.contains("operation not permitted") ||
               lower.contains("-69888") ||
               lower.contains("couldn't unmount") ||
               lower.contains("could not unmount") ||
               lower.contains("couldn't be unmounted") ||
               lower.contains("could not be unmounted") ||
               lower.contains("unable to unmount") ||
               lower.contains("resource busy") ||
               lower.contains("volume is busy")
    }

    /// Classifies exit code and terminal output from diskutil verifyVolume into a structured health status.
    ///
    /// - Parameters:
    ///   - terminationStatus: Process exit status code from diskutil.
    ///   - output: Captured stdout/stderr text.
    ///   - didTimeout: True if the 180s watchdog killed the process.
    ///   - timeStr: Formatted timestamp string for display.
    /// - Returns: Tuple indicating (isHealthy, isSkipped, summaryText).
    static func classifyVolumeVerificationOutput(
        terminationStatus: Int32,
        output: String,
        didTimeout: Bool,
        timeStr: String,
        timeoutSec: Double = 180.0
    ) -> (isHealthy: Bool, isSkipped: Bool, summary: String) {
        if didTimeout {
            return (false, false, "Failed (\(timeStr)): Verification timed out after \(Int(timeoutSec))s")
        }
        let passed = (terminationStatus == 0) &&
            (output.contains("appears to be OK") ||
             output.contains("Finished file system verification") ||
             output.contains("File system check exit code is 0"))
        if passed {
            return (true, false, "Verified OK (\(timeStr))")
        }
        if isNonCorruptionVerifyFailure(output) {
            let lower = output.lowercased()
            if output.contains("-69863") || lower.contains("insufficient privileges") || lower.contains("permission denied") || lower.contains("not permitted") {
                return (true, true, "Skipped (\(timeStr)): Requires administrator privileges (-69863)")
            }
            return (true, true, "Skipped (\(timeStr)): Volume busy / in use")
        }
        let lastLines = output.components(separatedBy: .newlines).filter { !$0.isEmpty }.suffix(2).joined(separator: " | ")
        let detail = lastLines.isEmpty ? "Exit code \(terminationStatus)" : lastLines
        return (false, false, "Failed (\(timeStr)): \(detail)")
    }

    /// Runs filesystem verification asynchronously via SubprocessRunner (POSIX_SPAWN_SETPGROUP).
    ///
    /// - Parameters:
    ///   - target: Volume mount path or device BSD name (e.g. "/" or "disk0s2").
    ///   - timeoutSec: Watchdog timeout in seconds (default 180s).
    ///   - completion: Callback receiving (isHealthy, summaryText).
    func runVolumeVerification(
        target: String,
        timeoutSec: Double = 180.0,
        completion: @escaping (Bool, String) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            PowerManagementService.shared.withPreventIdleSleepAssertion(reason: "DiskHealthMonitor Volume Verification") {
                let result = SubprocessRunner.run(
                    executable: "/usr/sbin/diskutil",
                    arguments: ["verifyVolume", target],
                    timeoutSeconds: timeoutSec
                )

                let timeStr = shortMonthDateFormatter.string(from: Date())
                let combinedOutput = result.stdout + "\n" + result.stderr
                let classified = VolumeVerifierService.classifyVolumeVerificationOutput(
                    terminationStatus: result.exitCode,
                    output: combinedOutput,
                    didTimeout: result.timedOut,
                    timeStr: timeStr,
                    timeoutSec: timeoutSec
                )
                completion(classified.isHealthy, classified.summary)
            }
        }
    }
}
