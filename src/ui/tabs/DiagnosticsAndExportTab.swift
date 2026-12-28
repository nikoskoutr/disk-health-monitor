// ============================================================================
// File: DiagnosticsAndExportTab.swift
// Module: Layer 4 (Presentation / Settings Tabs)
// Purpose: Diagnostics tab managing JSON/HTML report generation, non-destructive
//          surface scanning controls, volume verification, and log rotation.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

/// Preference tab managing diagnostics exports, surface scans, and verification.
struct DiagnosticsAndExportTab: View {
    @ObservedObject var configMgr: ConfigManager
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var monitor: DiskHealthMonitor

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                if let multi = monitor.publishedMultiSnapshot, multi.disks.count > 1 {
                    DriveSelectorPicker(label: "Target Drive for Diagnostics:", disks: multi.disks, monitor: monitor)
                        .padding(.horizontal, 4)
                }

                if viewModel.section == .blockers {
                    blockerCard
                } else {
                    diagnosticTools
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder private var diagnosticTools: some View {
        let activeDisk = monitor.publishedSnapshot
        let canActOnSelected = activeDisk.map {
            SettingsViewModel.canAct(on: $0.driveKey, mount: $0.mountPoint, current: $0)
        } ?? false

        SettingsCard(title: "File System Integrity Verification", icon: "checkmark.shield.fill", iconColor: .teal) {
            SettingsRow(
                title: "Verify Volume File System (diskutil verifyVolume)",
                subtitle: "Last Status: \(activeDisk?.lastVerifyResult ?? "Not run yet")"
            ) {
                Button(action: {
                    viewModel.runVolumeVerificationAction()
                }) {
                    HStack(spacing: 6) {
                        if viewModel.isVerifyingVolumeInSettings || monitor.isVerifyingVolume {
                            ProgressView()
                                .controlSize(.small)
                            Text("Verifying...")
                        } else {
                            Image(systemName: "checkmark.shield")
                            Text("Verify Volume")
                        }
                    }
                    .frame(width: 128)
                }
                .disabled(!canActOnSelected || viewModel.isVerifyingVolumeInSettings || monitor.isVerifyingVolume)
            }
        }

        SettingsCard(title: "Physical Media Surface Scan", icon: "waveform.path.badge.plus", iconColor: .blue) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Non-Destructive Surface Read Scanner (F_NOCACHE)")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Bypasses unified buffer cache to verify physical flash/media blocks for latent EIO read errors.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if viewModel.isRunningSurfaceScan {
                        Button(action: {
                            viewModel.cancelSurfaceScanAction()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "xmark.circle.fill")
                                Text("Stop Scan")
                            }
                            .foregroundColor(.red)
                            .frame(width: 132)
                        }
                    } else {
                        Button(action: {
                            viewModel.runSurfaceScanAction()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill")
                                Text("Run Surface Scan")
                            }
                            .frame(width: 132)
                        }
                        .disabled(!canActOnSelected)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: $viewModel.selectedSurfaceScanMode) {
                        ForEach(DiskHealthMonitor.SurfaceScanMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .disabled(viewModel.isRunningSurfaceScan)

                    Text(viewModel.selectedSurfaceScanMode.modeDescription)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let prog = viewModel.surfaceScanProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(viewModel.isRunningSurfaceScan ? "⚡ Live: \(prog.formattedThroughput)" : "⚡ Avg: \(prog.formattedThroughput)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.primary)
                            Spacer()
                            Text("Files: \(prog.filesScanned) | \(prog.formattedBytesScanned) / \(prog.formattedTargetBytes) (\(prog.formattedPercent))")
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundColor(.secondary)
                            if viewModel.isRunningSurfaceScan, let eta = prog.formattedETA {
                                Text("• ETA: \(eta)")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(.blue)
                            }
                        }

                        let progressVal = viewModel.isRunningSurfaceScan
                            ? min(1.0, max(0.0, prog.fractionCompleted))
                            : (viewModel.lastSurfaceScanOk ? 1.0 : min(1.0, max(0.0, prog.fractionCompleted)))
                        ProgressView(value: progressVal, total: 1.0)
                            .progressViewStyle(LinearProgressViewStyle())

                        if viewModel.isRunningSurfaceScan && !prog.currentFile.isEmpty {
                            Text("Reading: \(prog.currentFile)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.07)))
                }

                if let summary = viewModel.lastSurfaceScanSummary {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: viewModel.lastSurfaceScanOk ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(viewModel.lastSurfaceScanOk ? .green : .red)
                        Text(summary)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill((viewModel.lastSurfaceScanOk ? Color.green : Color.red).opacity(0.12)))
                }
            }
        }

        processIoCulpritCard

        if let disk = activeDisk {
            apfsContainerCard(for: disk)
            apfsSnapshotsCard(for: disk)
        }

        SettingsCard(title: "Diagnostic Reports & Runtime Logs", icon: "square.and.arrow.up.fill", iconColor: .green) {
            SettingsRow(
                title: "Export Full Diagnostic Report (JSON / HTML)",
                subtitle: "Generate a JSON diagnostic bundle or standalone HTML RMA report."
            ) {
                HStack(spacing: 8) {
                    Toggle("Redact PII", isOn: $viewModel.exportRedactedReports)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .help("Mask serial numbers, hostname, and user paths in exported reports")
                    Button(action: {
                        viewModel.exportDiagnosticReportAction()
                    }) {
                        Text("Export JSON...")
                    }
                    Button(action: {
                        viewModel.exportHtmlReportAction()
                    }) {
                        Text("Export HTML...")
                    }
                }
            }

            Divider()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Runtime Logs Directory")
                        .font(.system(size: 13, weight: .medium))
                    Text(configMgr.logsDir)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(action: {
                    NSWorkspace.shared.open(URL(fileURLWithPath: configMgr.logsDir))
                }) {
                    Text("Open Logs Folder")
                        .frame(width: 128)
                }
            }

            Divider()

            SettingsRow(
                title: "Inspect Historical Event Log",
                subtitle: "Open logs/health.log in your default log or text viewer."
            ) {
                Button(action: {
                    NSWorkspace.shared.open(URL(fileURLWithPath: configMgr.logFilePath))
                }) {
                    Text("View Health Log")
                        .frame(width: 128)
                }
            }
        }

        SettingsCard(title: "State & Baseline Maintenance", icon: "arrow.counterclockwise.circle.fill", iconColor: .orange) {
            SettingsRow(
                title: "Reset Persistent Baselines",
                subtitle: "Clear recorded peak temperatures, baseline error counters, and alert cooldown timers."
            ) {
                Button(action: {
                    guard !viewModel.isResettingBaselines else { return }
                    guard SettingsViewModel.confirmDestructiveAction(
                        title: "Reset Persistent Baselines?",
                        message: "This clears peak temperatures, error counter baselines, acknowledged faults, and alert cooldowns for all active drives.",
                        confirmButtonTitle: "Reset Baselines"
                    ) else { return }
                    viewModel.isResettingBaselines = true
                    viewModel.diagnosticsStatusMsg = "Resetting baselines..."
                    DispatchQueue.global(qos: .userInitiated).async {
                        DiskHealthMonitor.shared.resetBaselines()
                        _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false)
                        DispatchQueue.main.async {
                            viewModel.isResettingBaselines = false
                            viewModel.diagnosticsStatusMsg = "Baselines and persistent state reset to clean defaults."
                        }
                    }
                }) {
                    Text("Reset Baselines")
                        .frame(width: 128)
                }
                .disabled(viewModel.isResettingBaselines)
            }

            if let msg = viewModel.diagnosticsStatusMsg {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(msg)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.primary)
                    Spacer()
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.12)))
            }
        }
    }

    @ViewBuilder
    private var processIoCulpritCard: some View {
        SettingsCard(title: "Active Process Disk I/O Culprit Detector (Darwin libproc)", icon: "waveform.path.ecg.rectangle.fill", iconColor: .teal) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Top Processes Reading & Writing to Storage")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Samples per-process kernel rusage_info_v4 disk I/O counters to pinpoint runaway background writers.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: { viewModel.sampleIoProcessesNow() }) {
                        HStack(spacing: 5) {
                            if viewModel.isSamplingIoProcesses {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("Sample Active I/O")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .disabled(viewModel.isSamplingIoProcesses)
                }

                if viewModel.topIoCulprits.isEmpty {
                    Text("Click 'Sample Active I/O' to inspect process disk activity.")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                } else {
                    Divider()
                    VStack(spacing: 4) {
                        HStack {
                            Text("PID")
                                .frame(width: 55, alignment: .leading)
                            Text("PROCESS")
                                .frame(width: 190, alignment: .leading)
                            Text("LIVE READ / WRITE")
                                .frame(width: 170, alignment: .leading)
                            Spacer()
                            Text("CUMULATIVE DISK I/O")
                        }
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)

                        ForEach(viewModel.topIoCulprits) { proc in
                            HStack {
                                Text("\(proc.pid)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .frame(width: 55, alignment: .leading)
                                Text(proc.processName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                    .frame(width: 190, alignment: .leading)
                                Text(String(format: "R %.2f / W %.2f MB/s", proc.readMBps, proc.writeMBps))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(proc.combinedMBps >= 1.0 ? .orange : .primary)
                                    .frame(width: 170, alignment: .leading)
                                Spacer()
                                Text("R \(formatBytes(proc.totalBytesRead)) • W \(formatBytes(proc.totalBytesWritten))")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                                if proc.pid > 100 {
                                    Button("Throttle") {
                                        viewModel.throttleProcessAction(pid: proc.pid, name: proc.processName)
                                    }
                                    .controlSize(.mini)
                                    .help("Deprioritize background disk I/O / CPU priority for this user-space process")
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        if let tMsg = viewModel.throttleStatusMessage {
                            HStack(spacing: 6) {
                                Image(systemName: viewModel.throttleStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .foregroundColor(viewModel.throttleStatusIsError ? .orange : .green)
                                Text(tMsg)
                                    .font(.system(size: 10.5, weight: .medium))
                                Spacer()
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill((viewModel.throttleStatusIsError ? Color.orange : Color.green).opacity(0.10)))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func apfsContainerCard(for disk: DiskHealthSnapshot) -> some View {
        if let container = disk.apfsContainer {
            SettingsCard(title: "APFS Container Space-Sharing & Volume Roles (APFS-03)", icon: "square.stack.3d.down.right.fill", iconColor: .teal) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(container.containerBsd.isEmpty ? "Container" : container.containerBsd) on \(disk.vendorName) \(disk.productName)")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("Pool: \(formatBytes(container.totalCapacityBytes)) • Free: \(formatBytes(container.freeSpaceBytes)) (\(String(format: "%.1f%%", container.freePercent)) free)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        GeometryReader { geo in
                            let segmentCount = container.volumes.count + 1
                            let spacingTotal = CGFloat(max(0, segmentCount - 1))
                            let usableWidth = max(1, geo.size.width - spacingTotal)
                            let usedSum = container.volumes.reduce(UInt64(0)) { $0 &+ $1.usedBytes }
                            let denom = CGFloat(max(1, max(container.totalCapacityBytes, usedSum &+ container.freeSpaceBytes)))
                            HStack(spacing: 1) {
                                ForEach(container.volumes) { vol in
                                    let width = max(1, CGFloat(vol.usedBytes) / denom * usableWidth)
                                    Rectangle()
                                        .fill(roleColor(vol.role))
                                        .frame(width: width)
                                }
                                let freeWidth = max(1, CGFloat(container.freeSpaceBytes) / denom * usableWidth)
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(width: freeWidth)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .frame(height: 12)
                        VStack(spacing: 4) {
                            ForEach(container.volumes) { vol in
                                HStack {
                                    Circle()
                                        .fill(roleColor(vol.role))
                                        .frame(width: 6, height: 6)
                                    Text(vol.name.isEmpty ? vol.bsdName : vol.name)
                                        .font(.system(size: 11, weight: .medium))
                                        .frame(width: 140, alignment: .leading)
                                        .lineLimit(1)
                                    Text("(\(vol.bsdName))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: 65, alignment: .leading)
                                    Text(vol.role)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(roleColor(vol.role))
                                        .frame(width: 80, alignment: .leading)
                                    Spacer()
                                    Text("\(formatBytes(vol.usedBytes)) (\(String(format: "%.1f%%", vol.percentOfContainer(total: container.totalCapacityBytes))))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 1)
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func apfsSnapshotsCard(for disk: DiskHealthSnapshot) -> some View {
        let activeKey = disk.driveKey
        let activeMount = disk.mountPoint
        let canManageSnapshots = SettingsViewModel.canAct(on: activeKey, mount: activeMount, current: disk) &&
            disk.filesystemType.lowercased() == "apfs"
        let matchesInspectedTarget = viewModel.apfsSnapshotsDriveKey == activeKey &&
            PathSafety.canonicalMountKey(viewModel.apfsSnapshotsMount) == PathSafety.canonicalMountKey(activeMount)

        SettingsCard(title: "APFS Local Snapshots & Retention (Time Machine)", icon: "camera.metering.matrix", iconColor: .teal) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(canManageSnapshots ? "Local Time Machine Snapshots (\(activeMount))" : "Local Time Machine Snapshots")
                            .font(.system(size: 13, weight: .semibold))
                        if !canManageSnapshots {
                            Text("Selected volume is unmounted, ineligible, or not formatted with APFS.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        } else {
                            let displayedMount = viewModel.apfsSnapshots.isEmpty ? activeMount : viewModel.apfsSnapshotsMount
                            Text(viewModel.apfsSnapshots.isEmpty ? "No active local snapshots found on '\(activeMount)'." : "\(viewModel.apfsSnapshots.count) local snapshot\(viewModel.apfsSnapshots.count == 1 ? "" : "s") on '\(displayedMount)'.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()

                    HStack(spacing: 8) {
                        Button(action: {
                            guard canManageSnapshots else { return }
                            viewModel.loadApfsSnapshots(mountPath: activeMount, driveKey: activeKey)
                        }) {
                            HStack(spacing: 4) {
                                if viewModel.isLoadingSnapshots {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text("Scan Snapshots")
                            }
                            .font(.system(size: 11))
                        }
                        .disabled(!canManageSnapshots || viewModel.isLoadingSnapshots)

                        Picker("", selection: $viewModel.snapshotThinningTargetGB) {
                            Text("5 GB").tag(UInt64(5))
                            Text("10 GB").tag(UInt64(10))
                            Text("20 GB").tag(UInt64(20))
                            Text("50 GB").tag(UInt64(50))
                            Text("100 GB").tag(UInt64(100))
                        }
                        .labelsHidden()
                        .frame(width: 78)
                        .disabled(!canManageSnapshots || viewModel.isLoadingSnapshots)

                        Button(action: {
                            let capturedKey = activeKey
                            let capturedMount = activeMount
                            let targetGB = viewModel.snapshotThinningTargetGB
                            guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else { return }
                            guard SettingsViewModel.confirmDestructiveAction(
                                title: "Thin APFS Snapshots on '\(capturedMount)'?",
                                message: "Request macOS to purge up to \(targetGB) GB of local Time Machine snapshots on \(disk.displayLabel) (\(capturedMount)).",
                                confirmButtonTitle: "Thin Snapshots"
                            ) else { return }
                            guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else {
                                viewModel.snapshotThinningStatus = "Confirmation expired because the active drive changed."
                                return
                            }
                            viewModel.thinApfsSnapshots(mountPath: capturedMount, targetGB: targetGB, driveKey: capturedKey)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                Text("Thin (\(viewModel.snapshotThinningTargetGB) GB)")
                            }
                            .font(.system(size: 11))
                        }
                        .disabled(!canManageSnapshots || viewModel.isLoadingSnapshots || viewModel.apfsSnapshots.isEmpty || !matchesInspectedTarget)
                    }
                }

                if let status = viewModel.snapshotThinningStatus {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.accentColor)
                        Text(status)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.1)))
                }

                if !viewModel.apfsSnapshots.isEmpty && matchesInspectedTarget {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(viewModel.apfsSnapshots.prefix(5)) { snap in
                            HStack {
                                Text(snap.snapshotName)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Text(snap.formattedAge)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                }
            }
        }
    }

    private func roleColor(_ role: String) -> Color {
        switch role.lowercased() {
        case "data": return .blue
        case "system": return .indigo
        case "vm": return .orange
        case "recovery": return .purple
        case "preboot": return .mint
        default: return .teal
        }
    }

    @ViewBuilder private var blockerCard: some View {
        SettingsCard(title: "Open File Blockers & Safe Volume Unmount (DA-01)", icon: "eject.circle.fill", iconColor: .orange) {
            let activeDisk = monitor.publishedSnapshot
            let activeKey = activeDisk?.driveKey ?? ""
            let activeTarget = activeDisk.flatMap { $0.isMounted ? $0.mountPoint : nil } ?? ""
            let canActOnTarget = SettingsViewModel.canAct(on: activeKey, mount: activeTarget, current: activeDisk)
            let isExternalMounted = canActOnTarget && activeTarget != "/" && !activeTarget.hasPrefix("/System")
            let matchesBlockerTarget = viewModel.inspectingBlockerDriveKey == activeKey && viewModel.inspectingBlockerTarget == activeTarget
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Inspect Active Vnode Locks & Eject")
                            .font(.system(size: 13, weight: .semibold))
                        Text(activeTarget.isEmpty
                             ? "Selected drive is not currently mounted."
                             : "Identifies processes keeping '\(activeTarget)' busy using Darwin proc_pidinfo to safely resolve unmount failures.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Button(action: {
                            guard canActOnTarget else { return }
                            viewModel.inspectOpenFileBlockers(mountPath: activeTarget, driveKey: activeKey)
                        }) {
                            HStack(spacing: 4) {
                                if viewModel.isLoadingBlockers {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "magnifyingglass")
                                }
                                Text("Scan Blockers")
                            }
                        }
                        .disabled(!canActOnTarget || viewModel.isLoadingBlockers || viewModel.isUnmountingVolume)

                        if isExternalMounted {
                            Button(action: {
                                let capturedKey = activeKey
                                let capturedMount = activeTarget
                                guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else { return }
                                viewModel.unmountVolumeAction(mountPath: capturedMount, force: false, driveKey: capturedKey)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "eject.fill")
                                    Text("Unmount")
                                }
                            }
                            .disabled(viewModel.isUnmountingVolume || viewModel.isLoadingBlockers)

                            Button(action: {
                                let capturedKey = activeKey
                                let capturedMount = activeTarget
                                guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else { return }
                                if SettingsViewModel.confirmDestructiveAction(
                                    title: "Force Unmount '\(capturedMount)'?",
                                    message: "Force unmounting terminates open file handles and may cause unsaved data loss on this volume.",
                                    confirmButtonTitle: "Force Unmount"
                                ) {
                                    guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else {
                                        viewModel.unmountStatusMessage = "Confirmation expired because the active drive changed."
                                        viewModel.unmountStatusIsError = true
                                        return
                                    }
                                    viewModel.unmountVolumeAction(mountPath: capturedMount, force: true, driveKey: capturedKey)
                                }
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                    Text("Force Unmount")
                                }
                                .foregroundColor(.red)
                            }
                            .disabled(viewModel.isUnmountingVolume || viewModel.isLoadingBlockers)
                        }
                    }
                }

                if let statusMsg = viewModel.unmountStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.unmountStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundColor(viewModel.unmountStatusIsError ? .red : .green)
                        Text(statusMsg)
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill((viewModel.unmountStatusIsError ? Color.red : Color.green).opacity(0.12)))
                }

                if !canActOnTarget {
                    Text("Select a mounted, verified volume to inspect open file descriptors.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else if !matchesBlockerTarget {
                    Text("Inspect this volume to check for open files.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else if viewModel.openFileBlockers.isEmpty {
                    Text(viewModel.isLoadingBlockers ? "Inspecting processes..." : "No open file blockers detected on '\(activeTarget)'. Some processes may be inaccessible.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(viewModel.openFileBlockers.count) process(es) holding file descriptors on this volume:")
                            .font(.system(size: 11, weight: .medium))
                        let topBlockers = Array(viewModel.openFileBlockers.prefix(8))
                        ForEach(topBlockers) { blocker in
                            blockerRow(blocker, activeKey: activeKey, activeTarget: activeTarget)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.08)))
                }
            }
        }
    }

    private func blockerRow(_ blocker: OpenFileBlocker, activeKey: String, activeTarget: String) -> some View {
        HStack(spacing: 8) {
            Text("PID \(blocker.pid)")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(.orange)
                .frame(width: 60, alignment: .leading)
            Text(blocker.processName)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 120, alignment: .leading)
            Text(blocker.filePath)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if blocker.isTerminatable {
                Button(action: {
                    let capturedKey = activeKey
                    let capturedMount = activeTarget
                    guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else { return }
                    if SettingsViewModel.confirmDestructiveAction(
                        title: "Terminate '\(blocker.processName)' (PID \(blocker.pid))?",
                        message: "This sends SIGTERM/SIGKILL to close open file handles on '\(capturedMount)'. Unsaved work in that process may be lost.",
                        confirmButtonTitle: "Terminate Process"
                    ) {
                        guard SettingsViewModel.canAct(on: capturedKey, mount: capturedMount, current: monitor.publishedSnapshot) else {
                            viewModel.unmountStatusMessage = "Confirmation expired because the active drive changed."
                            viewModel.unmountStatusIsError = true
                            return
                        }
                        viewModel.terminateBlockerAction(blocker, mountPath: capturedMount, driveKey: capturedKey)
                    }
                }) {
                    Text("Kill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.red)
                }
                .buttonStyle(BorderlessButtonStyle())
                .disabled(viewModel.isUnmountingVolume || viewModel.isLoadingBlockers)
            }
        }
        .padding(.vertical, 2)
    }
}
