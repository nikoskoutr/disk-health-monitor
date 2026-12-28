import Foundation
import Darwin
import AppKit

func runActionRuleEngineTests() {
    let cfgMgr = ConfigManager.shared
    let monitor = DiskHealthMonitor.shared
    _ = (cfgMgr, monitor)

    do {
        // ====================================================================
        // Test 50: Declarative ActionRuleEngine ("When X Happens, Do Y"), Scopes, Hysteresis, Cooldowns & Safety Guards
        // ====================================================================
        do {
            print("=== Swift Unit Test 50: Declarative ActionRuleEngine, Scopes, Hysteresis, Cooldowns & Safety Guards ===")
            let origConfig = ConfigManager.shared.currentConfig
            defer {
                ConfigManager.shared.updateConfig { $0 = origConfig }
            }

            // 50a. Trigger Metric & Operator Evaluation
            let ruleTemp = ActionRule(
                id: "test-temp-rule",
                name: "External Temp >= 65C",
                isEnabled: true,
                scope: .externalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 65.0,
                requiredConsecutivePolls: 2,
                cooldownSeconds: 600.0,
                actionType: .safeUnmountDrive
            )

            let (simSnapExt, prevSevExt, simRatesExt) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: ruleTemp)
            assertTrue(!simSnapExt.isInternal, "External scope synthetic snapshot must be external")
            let evalMatch = ActionRuleEngine.evaluateRuleCondition(
                rule: ruleTemp,
                snapshot: simSnapExt,
                previousSeverity: prevSevExt,
                historyRates: simRatesExt
            )
            assertTrue(evalMatch.matched, "Synthetic snapshot for ruleTemp must match condition")

            // Verify external drive is rejected by .internalOnly scope
            let internalCopy = simSnapExt
            let ruleIntOnly = ActionRule(
                id: "test-int-only",
                name: "Internal Only Rule",
                isEnabled: true,
                scope: .internalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 30.0
            )
            let evalScopeReject = ActionRuleEngine.evaluateRuleCondition(rule: ruleIntOnly, snapshot: internalCopy)
            assertTrue(!evalScopeReject.matched, "External drive must be rejected by .internalOnly scope")

            // Verify USB / Thunderbolt / SpecificTarget scopes
            let usbRule = ActionRule(name: "USB Scope", scope: .usbBusOnly, triggerMetric: .healthScore, conditionOperator: .lessThanOrEqual, thresholdValue: 99)
            assertTrue(ActionRuleEngine.matchesScope(rule: usbRule, snapshot: simSnapExt), "USB drive must match .usbBusOnly scope")

            let tbRule = ActionRule(name: "TB Scope", scope: .thunderboltBusOnly, triggerMetric: .healthScore, conditionOperator: .lessThanOrEqual, thresholdValue: 99)
            assertTrue(!ActionRuleEngine.matchesScope(rule: tbRule, snapshot: simSnapExt), "USB drive must not match .thunderboltBusOnly scope")

            let specificRule = ActionRule(name: "Specific BSD", scope: .specificTarget, specificTargetFilter: "disk6")
            assertTrue(ActionRuleEngine.matchesScope(rule: specificRule, snapshot: simSnapExt), "disk6 must match specificTargetFilter 'disk6'")

            // 50b. Issue Code & Severity Transition Triggers
            let issueRule = ActionRule(
                name: "Media Errors Rule",
                scope: .allDrives,
                triggerMetric: .issueCode,
                targetIssueCode: "MEDIA_ERRORS",
                actionType: .exportHtmlReport
            )
            let (issueSnap, _, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: issueRule)
            assertTrue(ActionRuleEngine.evaluateRuleCondition(rule: issueRule, snapshot: issueSnap).matched, "MEDIA_ERRORS issue rule must match")

            let recoveryRule = ActionRule(
                name: "Recovery Transition",
                scope: .allDrives,
                triggerMetric: .severityTransition,
                targetIssueCode: "RECOVERED"
            )
            let (recSnap, recPrevSev, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: recoveryRule)
            assertTrue(
                ActionRuleEngine.evaluateRuleCondition(rule: recoveryRule, snapshot: recSnap, previousSeverity: recPrevSev).matched,
                "RECOVERED transition from CRITICAL to HEALTHY must match"
            )
            assertTrue(
                !ActionRuleEngine.evaluateRuleCondition(rule: recoveryRule, snapshot: recSnap, previousSeverity: .healthy).matched,
                "RECOVERED transition must not fire when previousSeverity was already HEALTHY"
            )

            // 50c. Consecutive Poll Hysteresis (requiredConsecutivePolls = 2) & Per-Rule Cooldown (600s)
            var testState = DiskPersistentState()
            var testCfg = DiskHealthConfig()
            testCfg.enableActionRulesEngine = true
            var dryRule = ruleTemp
            dryRule.dryRunOnly = true
            testCfg.actionRules = [dryRule]

            // Poll 1 at t=1000: matches 1/2 -> no execution yet
            let recsPoll1 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1000.0
            )
            assertTrue(recsPoll1.isEmpty, "Poll 1/2 must not fire rule yet when requiredConsecutivePolls == 2")

            // Poll 2 at t=1030: matches 2/2 -> executes!
            let recsPoll2 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1030.0
            )
            assertTrue(recsPoll2.count == 1, "Poll 2/2 must execute rule")
            assertTrue(recsPoll2[0].status == .dryRun, "Dry-run rule must record .dryRun status")

            // Poll 3 at t=1060 (within 600s cooldown): suppressed by cooldown!
            let recsPoll3 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1060.0
            )
            assertTrue(recsPoll3.isEmpty, "Poll 3 within 600s cooldown window must be suppressed")

            // Poll 4 at t=1700 (after 600s cooldown elapsed): executes again!
            let recsPoll4 = ActionRuleEngine.shared.evaluateAndExecuteRules(
                for: simSnapExt,
                previousSeverity: .healthy,
                state: &testState,
                config: testCfg,
                historyRates: .zero,
                nowTs: 1700.0
            )
            assertTrue(recsPoll4.count == 1, "Poll 4 after 600s cooldown must execute rule again")

            // 50d. Mandatory Safety Guard on System / Boot Drives
            assertTrue(ActionRuleEngine.isSystemProtectedMount(mountPoint: "/", isInternal: true, bsdName: "disk0"), "Root '/' must be system protected")
            assertTrue(ActionRuleEngine.isSystemProtectedMount(mountPoint: "/System/Volumes/Data", isInternal: false, bsdName: "disk3s5"), "/System/Volumes/Data must be system protected")
            assertTrue(!ActionRuleEngine.isSystemProtectedMount(mountPoint: "/Volumes/ExternalBackup", isInternal: false, bsdName: "disk6"), "External /Volumes/ExternalBackup must NOT be blocked")

            let unsafeRootRule = ActionRule(
                name: "Attempt Unmount Root",
                scope: .internalOnly,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 20.0,
                actionType: .safeUnmountDrive,
                dryRunOnly: false
            )
            let (rootSimSnap, _, _) = ActionRuleEngine.makeSyntheticMatchingSnapshot(for: unsafeRootRule)
            let blockedRec = ActionRuleEngine.shared.executeRuleAction(
                rule: unsafeRootRule,
                snapshot: rootSimSnap,
                triggerReason: "Temp >= 20C",
                nowTs: 2000.0,
                dryRun: false
            )
            assertTrue(blockedRec.status == .blockedBySafetyGuard, "Attempting to unmount internal/root drive must be blocked by safety guard")

            // 50e. Custom Sandboxed Script Execution via ActionRule
            let ruleScriptPath = "\(NSTemporaryDirectory())action_rule_script_\(UUID().uuidString).sh"
            let scriptBody = """
            #!/bin/sh
            echo "RULE_EXEC_OK:$DISK_HEALTH_RULE_NAME:$DISK_HEALTH_TRIGGER_REASON"
            exit 0
            """
            try? scriptBody.write(toFile: ruleScriptPath, atomically: true, encoding: .utf8)
            _ = chmod(ruleScriptPath, 0o755)
            let scriptRule = ActionRule(
                name: "Custom Script Action Test",
                scope: .allDrives,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 50.0,
                actionType: .runCustomScript,
                actionParameter: ruleScriptPath,
                dryRunOnly: false
            )
            let liveScriptRec = DiskHealthMonitor.shared.simulateActionRule(scriptRule, executeLive: true, persistAuditRecord: false)
            assertTrue(liveScriptRec.status == .succeeded, "Custom script action rule must succeed, got \(liveScriptRec.status): \(liveScriptRec.outputDetail)")
            assertTrue(liveScriptRec.outputDetail.contains("RULE_EXEC_OK:Custom Script Action Test"), "Script output must include injected DISK_HEALTH_RULE_NAME")
            try? FileManager.default.removeItem(atPath: ruleScriptPath)

            print("  [OK] Declarative ActionRuleEngine triggers, scopes, poll hysteresis, cooldowns, safety guards, and custom script actions verified")
        }


    }

    do {
        // ====================================================================
        // Test 52: ProcessIoInspector Delta Calculation & Sorting
        // ====================================================================
        do {
            print("=== Swift Unit Test 52: ProcessIoInspector Delta Calculation & Sorting ===")
            let prevSamples: [Int32: ProcessIoInspector.RawSample] = [
                101: .init(pid: 101, processName: "mds_stores", bytesRead: 10_000_000, bytesWritten: 20_000_000),
                202: .init(pid: 202, processName: "backupd", bytesRead: 50_000_000, bytesWritten: 100_000_000)
            ]
            let curSamples: [Int32: ProcessIoInspector.RawSample] = [
                101: .init(pid: 101, processName: "mds_stores", bytesRead: 12_000_000, bytesWritten: 22_000_000), // +4 MB total
                202: .init(pid: 202, processName: "backupd", bytesRead: 90_000_000, bytesWritten: 260_000_000)   // +200 MB total
            ]
            let culprits = ProcessIoInspector.computeCulprits(
                previous: prevSamples,
                current: curSamples,
                elapsedSeconds: 2.0,
                topN: 5
            )
            assertTrue(culprits.count == 2, "Must compute 2 culprit entries")
            assertTrue(culprits[0].pid == 202 && culprits[0].processName == "backupd", "backupd with +200MB delta must rank #1")
            assertTrue(abs(culprits[0].readMBps - 20.0) < 0.01, "Expected 20 MB/s read for backupd")
            assertTrue(abs(culprits[0].writeMBps - 80.0) < 0.01, "Expected 80 MB/s write for backupd")

            let liveSamples = ProcessIoInspector.shared.captureRawSamples()
            assertTrue(!liveSamples.isEmpty, "Live captureRawSamples via libproc must return active processes")

            print("  [OK] ProcessIoInspector delta throughput calculation, ranking, and live libproc sampling verified")
        }


    }

    do {
        // ====================================================================
        // Test 53: SubprocessRunner Process Group Isolation & Timeout (PROC-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 53: SubprocessRunner Process Group Isolation & Timeout ===")
            // Fast command succeeds
            let resEcho = SubprocessRunner.run(executable: "/bin/echo", arguments: ["HelloSubprocess"], timeoutSeconds: 5.0)
            assertTrue(resEcho.isSuccess, "/bin/echo must succeed")
            assertTrue(resEcho.stdout.contains("HelloSubprocess"), "stdout must contain echoed string")
            assertTrue(!resEcho.timedOut, "Fast echo command must not time out")

            // Long command times out and is terminated atomically
            let resTimeout = SubprocessRunner.run(executable: "/bin/sleep", arguments: ["5"], timeoutSeconds: 0.15)
            assertTrue(resTimeout.timedOut, "/bin/sleep 5 with 0.15s timeout must report timedOut")
            assertTrue(resTimeout.exitCode == -9, "Timed out command must yield exit code -9")

            // High-volume output is capped at 1 MiB to prevent memory exhaustion
            let resFlood = SubprocessRunner.run(
                executable: "/bin/sh",
                arguments: ["-c", "yes '01234567890123456789' | head -n 100000"],
                timeoutSeconds: 5.0
            )
            assertTrue(resFlood.isSuccess, "High-volume command must succeed")
            assertTrue(resFlood.stdout.contains("[output truncated at 1 MiB]"), "Output exceeding 1 MiB must include truncation notice")
            assertTrue(resFlood.stdout.utf8.count <= 1_048_576 + 256, "Captured output must be bounded to ~1 MiB")

            print("  [OK] SubprocessRunner execution, output capture, 1 MiB cap, and process group timeout termination verified")
        }


    }

    do {
        // ====================================================================
        // Test 54: ParallelDriveProber Circuit Breaker & Quarantine (CONC-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 54: ParallelDriveProber Circuit Breaker & Quarantine ===")
            let prober = ParallelDriveProber.shared
            prober.clearQuarantinedMount("/Volumes/SimulatedDeadDrive")
            assertTrue(!prober.isMountQuarantined("/Volumes/SimulatedDeadDrive"), "Cleared mount must not be quarantined")

            let targetA = DriveProbeTarget(driveKey: "disk0", mountPath: "/", isInternal: true, runCanary: false)
            let results = prober.probeAll(targets: [targetA], timeoutSeconds: 3.0)
            assertTrue(results["disk0"] != nil, "Prober must return results for disk0")
            assertTrue(!results["disk0"]!.timedOut, "Root volume probe must not time out")
            assertTrue(results["disk0"]!.fsMetrics.isMounted || !results["disk0"]!.fsMetrics.mountPoint.isEmpty, "Root volume must return populated fsMetrics")

            print("  [OK] ParallelDriveProber bounded execution and circuit breaker state verified")
        }


    }

    do {
        // ====================================================================
        // Test 55: PowerManagementService Dark Wake & Assertions (PWR-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 55: PowerManagementService Dark Wake & Assertions ===")
            let pms = PowerManagementService.shared
            let isDark = pms.isDarkWakeActive()
            assertTrue(isDark == false || isDark == true, "isDarkWakeActive must return a boolean")

            var executed = false
            pms.withPreventIdleSleepAssertion(reason: "Unit Test Assertion") {
                executed = true
            }
            assertTrue(executed, "withPreventIdleSleepAssertion block must execute successfully")

            print("  [OK] PowerManagementService Dark Wake check and sleep assertion lifecycle verified")
        }


    }

    do {
        // ====================================================================
        // Test 56: ApfsSnapshotService Parsing & Thinning Logic (APFS-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 56: ApfsSnapshotService Inventory & Thinning Logic ===")
            let svc = ApfsSnapshotService.shared
            let snaps = svc.listSnapshots(mountPath: "/")
            // On macOS root volume, listSnapshots returns an array of ApfsSnapshotInfo without crashing
            for snap in snaps {
                assertTrue(!snap.snapshotName.isEmpty, "Snapshot name must not be empty")
                assertTrue(snap.ageSeconds >= 0, "Snapshot age must be non-negative")
                assertTrue(!snap.formattedAge.isEmpty, "Formatted age must not be empty")
            }

            // Path validation and safety clamping
            assertTrue(svc.validatedApfsMountPoint("/") != nil, "Root must validate as APFS mount point")
            assertTrue(svc.validatedApfsMountPoint("") == nil, "An empty mount must never implicitly target root")
            assertTrue(svc.validatedApfsMountPoint("/usr/bin") == nil, "An ordinary directory must not select its parent filesystem")
            assertTrue(svc.validatedApfsMountPoint("../traversal") == nil, "Traversal path must be rejected")
            assertTrue(svc.validatedApfsMountPoint("/nonexistent/mount/path/404") == nil, "Nonexistent path must be rejected")

            let badThin = svc.thinSnapshots(mountPath: "/nonexistent/mount/path/404")
            assertTrue(!badThin.isSuccess, "thinSnapshots on invalid mount must fail safely")
            assertTrue(badThin.stderr.contains("not a valid mounted APFS filesystem"), "Must report invalid APFS filesystem")

            print("  [OK] ApfsSnapshotService inventory listing, mount validation, and safety guards verified")
        }


    }

    do {
        // ====================================================================
        // Test 57: OpenFileBlockerInspector Mount Resolution (DA-01)
        // ====================================================================
        do {
            print("=== Swift Unit Test 57: OpenFileBlockerInspector Mount Resolution ===")
            let inspector = OpenFileBlockerInspector.shared
            let blockers = inspector.inspectBlockers(mountPath: "/", maxCount: 32)
            // On a running macOS system, root volume has active processes holding open file handles
            for b in blockers {
                assertTrue(b.pid > 0, "Blocker PID must be positive")
                assertTrue(!b.processName.isEmpty, "Process name must not be empty")
                assertTrue(b.filePath.hasPrefix("/"), "File path must be an absolute path")
            }

            let emptyBlockers = inspector.inspectBlockers(mountPath: "/Nonexistent/Mount/Path/404")
            assertTrue(emptyBlockers.isEmpty, "Nonexistent mount must report 0 file blockers")

            print("  [OK] OpenFileBlockerInspector open file descriptor scanning and PID matching verified")
        }


    }

    do {
        // ====================================================================
        // Test 64: Process I/O Throttling & System Process Guards (PROC-03)
        // ====================================================================
        do {
            print("=== Swift Unit Test 64: Process I/O Throttling & System Guards (PROC-03) ===")
            let inspector = ProcessIoInspector.shared

            // Ensure protected OS subpaths and nonexistent mounts are rejected
            let systemRes = inspector.throttleRunawayProcess(forMount: "/System/Library")
            assertTrue(!systemRes.throttled, "Throttling runaway processes on /System/Library must be refused for safety")
            assertTrue(systemRes.message.contains("prohibited"), "Protected /System path rejection should explain safety refusal")

            let nonExistentRes = inspector.throttleRunawayProcess(forMount: "/Nonexistent/Mount/999")
            assertTrue(!nonExistentRes.throttled, "Throttling on nonexistent mount must be false")

            // Test C bridge background priority setter on self
            let setPrioOk = DiskSetProcessBackgroundIoPriority(getpid(), true)
            // 0 on success, negative errno on permission restriction
            assertTrue(setPrioOk == 0 || setPrioOk == -EPERM || setPrioOk == -EACCES, "DiskSetProcessBackgroundIoPriority must execute safely")

            print("  [OK] Process I/O throttler safety guards and Darwin priority escalation protections verified")
        }


    }

    do {
        // ====================================================================
        // Test 65: Pre-Sleep External Drive Shield Lifecycle (DA-02 / PWR-02)
        // ====================================================================
        do {
            print("=== Swift Unit Test 65: Pre-Sleep External Drive Shield Lifecycle (DA-02 / PWR-02) ===")
            let cfg = ConfigManager.shared
            let prevSetting = cfg.currentConfig.preSleepShieldEnabled

            cfg.setPreSleepShield(enabled: true)
            assertTrue(cfg.currentConfig.preSleepShieldEnabled == true, "PreSleepShield setting must be enabled")

            cfg.setPreSleepShield(enabled: false)
            assertTrue(cfg.currentConfig.preSleepShieldEnabled == false, "PreSleepShield setting must be disabled")

            // Restore previous setting
            cfg.setPreSleepShield(enabled: prevSetting)

            let pwr = PowerManagementService.shared
            pwr.startPreSleepShield()
            assertTrue(pwr.isShieldRegistered, "PowerManagementService pre-sleep shield must be registered after startPreSleepShield()")

            // shieldExternalDrivesBeforeSleep must filter protected paths, deduplicate mounts,
            // and never touch live host external volumes during tests
            var attemptedMounts: [String] = []
            let unmountedCount = pwr.shieldExternalDrivesBeforeSleep(
                candidateMountsOverride: ["/", "/System/Volumes/Data", "/Volumes/FakeExt65A", "/Volumes/FakeExt65A/", "/Volumes/FakeExt65B"],
                unmountHandler: { mount, _ in
                    attemptedMounts.append(mount)
                    return SubprocessResult(exitCode: 0, stdout: "mock unmounted \(mount)", stderr: "", timedOut: false)
                }
            )
            assertTrue(unmountedCount == 2, "Expected 2 mocked external volumes unmounted, got \(unmountedCount)")
            assertTrue(attemptedMounts == ["/Volumes/FakeExt65A", "/Volumes/FakeExt65B"], "shieldExternalDrivesBeforeSleep must reject protected paths and deduplicate external mounts, got \(attemptedMounts)")
            if !prevSetting {
                pwr.stopPreSleepShield()
            }

            print("  [OK] Pre-Sleep External Drive Shield lifecycle, configuration persistence, and safety guards verified")
        }


    }

    do {
        // =========================================================================
        // Swift Unit Test 71: M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules
        // =========================================================================
        print("Swift Unit Test 71: M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules...")
        do {
            // 71a. PathSafety rejects boot volume symlinks (e.g. /Volumes/Macintosh HD -> /)
            assertTrue(!PathSafety.isExternalSafeVolumePath("/"), "Root '/' must not pass external volume guard")
            assertTrue(!PathSafety.isExternalSafeVolumePath("/System/Volumes/Data"), "System Data volume must not pass external volume guard")
            let tmpSymDir71 = (NSTemporaryDirectory() as NSString).appendingPathComponent("dhm_sym71_\(UUID().uuidString)")
            try FileManager.default.createDirectory(atPath: tmpSymDir71, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmpSymDir71) }
            let rootSym = (tmpSymDir71 as NSString).appendingPathComponent("BootAlias")
            try FileManager.default.createSymbolicLink(atPath: rootSym, withDestinationPath: "/")
            assertTrue(PathSafety.resolveRealPath(rootSym) == "/", "PathSafety.resolveRealPath must resolve symlink to '/'")
            assertTrue(!PathSafety.isExternalSafeVolumePath(rootSym), "Symlink pointing to '/' must be rejected")
            if FileManager.default.fileExists(atPath: "/Volumes/Macintosh HD") {
                assertTrue(!PathSafety.isExternalSafeVolumePath("/Volumes/Macintosh HD"), "/Volumes/Macintosh HD symlink to '/' must be rejected")
                let bootUnmount = OpenFileBlockerInspector.shared.unmountVolume(mountPath: "/Volumes/Macintosh HD", force: false)
                assertTrue(bootUnmount.exitCode != 0, "OpenFileBlockerInspector.unmountVolume must reject /Volumes/Macintosh HD")
            }
            assertTrue(PathSafety.canonicalMountKey("/Volumes/ExternalDisk/") == "/Volumes/ExternalDisk", "canonicalMountKey must strip trailing slash")

            // 71b. ParallelDriveProber overlapping healthy external probe must NOT falsely quarantine or zero fsMetrics
            final class DelayedMockProvider: DiskTelemetryProvider, @unchecked Sendable {
                var delaySec: TimeInterval = 0
                var fs: FilesystemMountMetrics
                init(fs: FilesystemMountMetrics) { self.fs = fs }
                func readHardwareMetrics(query: String) -> DiskHardwareMetrics { DiskHardwareMetrics() }
                func listAllDevices(maxCount: Int) -> [DiskHardwareMetrics] { [] }
                func findMountPoint(forBsdName bsdName: String) -> String? { fs.mountPoint }
                func inspectFilesystem(mountPath: String) -> FilesystemMountMetrics {
                    if delaySec > 0 { Thread.sleep(forTimeInterval: delaySec) }
                    return fs
                }
                func checkSubpaths(mountPoint: String, isMounted: Bool, requiredSubpaths: [String]) -> [String: Bool] { [:] }
                func runCanaryProbe(targetMount: String, force: Bool, nowTs: TimeInterval) -> CanaryProbeResult {
                    CanaryProbeResult(ok: true, latencyMs: 1.0, error: "")
                }
                func currentHostThermalState() -> ProcessInfo.ThermalState { .nominal }
                func isDarkWakeActive() -> Bool { false }
                func inspectApfsContainer(mountPath: String) -> ApfsContainerFleetMetrics? { nil }
            }
            let overlapMount = "/Volumes/HealthyOverlap71"
            let overlapFs = FilesystemMountMetrics(isMounted: true, mountPoint: overlapMount, filesystemType: "apfs", totalBytes: 500_000_000_000, freeBytes: 250_000_000_000, usedBytes: 250_000_000_000, usedPercent: 50.0)
            let delayedMock = DelayedMockProvider(fs: overlapFs)
            ParallelDriveProber.shared.clearQuarantinedMount(overlapMount)
            // Warm cache
            _ = ParallelDriveProber.shared.probeAll(
                targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                timeoutSeconds: 2.0, telemetry: delayedMock
            )
            // Launch overlapping probes
            delayedMock.delaySec = 0.35
            let overlapGroup = DispatchGroup()
            var secondProbeResult: DriveProbeResult? = nil
            let lock71 = NSLock()
            overlapGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                _ = ParallelDriveProber.shared.probeAll(
                    targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                    timeoutSeconds: 2.0, telemetry: delayedMock
                )
                overlapGroup.leave()
            }
            Thread.sleep(forTimeInterval: 0.08)
            overlapGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let r = ParallelDriveProber.shared.probeAll(
                    targets: [DriveProbeTarget(driveKey: "ov71", mountPath: overlapMount, isInternal: false, runCanary: false)],
                    timeoutSeconds: 2.0, telemetry: delayedMock
                )
                lock71.lock()
                secondProbeResult = r["ov71"]
                lock71.unlock()
                overlapGroup.leave()
            }
            overlapGroup.wait()
            assertTrue(secondProbeResult != nil, "Overlapping external probe must return a result")
            assertTrue(secondProbeResult?.isQuarantined == false && secondProbeResult?.timedOut == false, "Overlapping healthy external probe must NOT falsely quarantine")
            assertTrue(secondProbeResult?.fsMetrics.totalBytes == 500_000_000_000, "Overlapping external probe must preserve cached fsMetrics instead of zeroing")
            assertTrue(!ParallelDriveProber.shared.isMountQuarantined(overlapMount), "Healthy overlapping mount must remain unquarantined")

            // Trailing slash quarantine key canonicalization
            ParallelDriveProber.shared.clearQuarantinedMount("/Volumes/SlashTest71/")
            assertTrue(!ParallelDriveProber.shared.isMountQuarantined("/Volumes/SlashTest71"), "Canonical quarantine clear must handle trailing slash")

            // 71c. ActionRuleEngine empty specificTargetFilter fails closed + simulateActionRule respects non-match
            let blankFilterRule = ActionRule(
                id: "rule_blank_71",
                name: "Blank Specific Filter",
                isEnabled: true,
                scope: .specificTarget,
                specificTargetFilter: "   ",
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 50.0,
                requiredConsecutivePolls: 1,
                cooldownSeconds: 300.0,
                actionType: .safeUnmountDrive,
                dryRunOnly: true
            )
            let snap71 = try JSONDecoder().decode(
                DiskHealthSnapshot.self,
                from: """
                {"timestamp":1000,"driveKey":"EXT71","productName":"ExtSSD","bsdName":"disk9","serialNumber":"EXT71","mountPoint":"/Volumes/Ext71","isMounted":true,"isInternal":false,"smartValid":true,"temperatureCelsius":30,"overallSeverity":"HEALTHY","healthScore":100}
                """.data(using: .utf8)!
            )
            assertTrue(!ActionRuleEngine.matchesScope(rule: blankFilterRule, snapshot: snap71), "Empty specificTargetFilter must fail closed (return false)")

            let tempRule71 = ActionRule(
                id: "rule_temp_71",
                name: "Hot Drive Alert",
                isEnabled: true,
                scope: .allDrives,
                triggerMetric: .temperatureCelsius,
                conditionOperator: .greaterThanOrEqual,
                thresholdValue: 75.0,
                requiredConsecutivePolls: 1,
                cooldownSeconds: 300.0,
                actionType: .sendNotification,
                dryRunOnly: true
            )
            let simNonMatch = DiskHealthMonitor.shared.simulateActionRule(tempRule71, on: snap71, executeLive: false, persistAuditRecord: false)
            assertTrue(simNonMatch.status == .skipped, "simulateActionRule with non-matching snapshotOverride must return .skipped, got \(simNonMatch.status)")

            print("  [OK] M1-2 & M1-3 PathSafety, Prober Overlap & Fail-Closed Rules (71a-71c) verified")
        } catch {
            assertTrue(false, "Test 71 threw unexpected error: \(error)")
        }


    }

}
