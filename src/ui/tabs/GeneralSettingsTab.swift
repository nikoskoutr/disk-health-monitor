// ============================================================================
// File: GeneralSettingsTab.swift
// Module: Layer 4 (Presentation / Settings Tabs)
// Purpose: General configuration tab managing target disk selection, multi-disk
//          monitoring toggle, subpaths, and background launchd daemon setup.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

/// Preference tab managing drive targets, background launchd agent, and polling interval.
struct GeneralSettingsTab: View {
    @ObservedObject var configMgr: ConfigManager
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard(title: "Monitored Storage Target", icon: "externaldrive.fill.badge.checkmark", iconColor: .blue) {
                    SettingsRow(
                        title: "Monitor All Connected Disks",
                        subtitle: "Automatically detect and monitor hardware health for all internal SSDs and external storage devices simultaneously."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.monitorAllDisks },
                            set: { val in
                                DispatchQueue.global(qos: .userInitiated).async {
                                    configMgr.setMonitorAllDisks(val)
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    if !configMgr.config.monitorAllDisks {
                        Divider()

                        SettingsRow(
                            title: "Target Drive or Volume",
                            subtitle: "Choose a specific physical disk, mounted volume, or automatic external detection."
                        ) {
                            Picker("", selection: Binding(
                                get: {
                                    if let v = configMgr.config.targetVolumePath, !v.isEmpty { return v }
                                    if let d = configMgr.config.targetDeviceQuery, !d.isEmpty { return d }
                                    return "auto"
                                },
                                set: { (newVal: String) in
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        if newVal == "auto" {
                                            DiskHealthMonitor.shared.setMonitoredTarget(volumePath: nil, deviceQuery: nil)
                                        } else if newVal.hasPrefix("/") {
                                            DiskHealthMonitor.shared.setMonitoredTarget(volumePath: newVal, deviceQuery: nil)
                                        } else {
                                            DiskHealthMonitor.shared.setMonitoredTarget(volumePath: nil, deviceQuery: newVal)
                                        }
                                    }
                                }
                            )) {
                                Text("Auto-detect First External Volume").tag("auto")
                                Divider()
                                ForEach(viewModel.availableDisks, id: \.id) { disk in
                                    Text(disk.name).tag(disk.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 260)
                        }

                        if viewModel.availableDisks.count > 1 {
                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Monitored Drive Checklist (Multi-Select)")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Select one or more specific physical drives or mounted volumes to monitor simultaneously.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)

                                ForEach(viewModel.availableDisks, id: \.id) { disk in
                                    Toggle(isOn: Binding(
                                        get: { viewModel.isTargetSelected(disk.id) },
                                        set: { _ in viewModel.toggleDiskSelection(disk.id) }
                                    )) {
                                        Text(disk.name)
                                            .font(.system(size: 11.5, design: .monospaced))
                                    }
                                    .toggleStyle(.checkbox)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }

                SettingsCard(title: "Sampling & Active Health Probes", icon: "waveform.path.ecg", iconColor: .green) {
                    SettingsSliderRow(
                        title: "Background Poll Interval",
                        subtitle: "S.M.A.R.T. & I/O telemetry refresh rate",
                        value: Binding(
                            get: { configMgr.config.pollIntervalSeconds },
                            set: { val in viewModel.scheduleDebouncedConfigUpdate { $0.pollIntervalSeconds = val } }
                        ),
                        range: 10...300,
                        step: 5,
                        formattedValue: "\(Int(configMgr.config.pollIntervalSeconds))s",
                        badgeColor: .blue
                    )

                    Divider()

                    SettingsRow(
                        title: "Active Filesystem Canary Probe",
                        subtitle: "Periodically writes and verifies a test marker (.disk_health_canary) to measure I/O latency and detect APFS freezes."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.enableActiveCanary },
                            set: { val in viewModel.commitConfigAsync { $0.enableActiveCanary = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow(
                        title: "Scheduled Background Volume Verification",
                        subtitle: "Automatically run non-destructive diskutil verifyVolume checks in the background."
                    ) {
                        Picker("", selection: Binding(
                            get: { configMgr.config.scheduledVerifyIntervalHours },
                            set: { val in viewModel.commitConfigAsync { $0.scheduledVerifyIntervalHours = val } }
                        )) {
                            Text("Manual Only (Disabled)").tag(0)
                            Text("Every 12 Hours").tag(12)
                            Text("Every 24 Hours (Daily)").tag(24)
                            Text("Every 72 Hours (3 Days)").tag(72)
                            Text("Every 7 Days (Weekly)").tag(168)
                            Text("Every 30 Days (Monthly)").tag(720)
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    Divider()

                    SettingsRow(
                        title: "Time Machine Backup Freshness Alert",
                        subtitle: "Warn if the latest Time Machine backup is older than this threshold (escalates to CRITICAL if a drive is degrading)."
                    ) {
                        Picker("", selection: Binding(
                            get: { configMgr.config.timeMachineStaleWarningHours },
                            set: { val in viewModel.commitConfigAsync { $0.timeMachineStaleWarningHours = val } }
                        )) {
                            Text("Disabled").tag(0)
                            Text("24 Hours").tag(24)
                            Text("48 Hours").tag(48)
                            Text("72 Hours (Default)").tag(72)
                            Text("7 Days (168h)").tag(168)
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Required Volume Subpaths")
                                .font(.system(size: 13, weight: .medium))
                            Text("Comma-separated folders verified on target volume (e.g. Backups, Projects)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        TextField("Optional: FolderA, FolderB", text: Binding(
                            get: { viewModel.requiredSubpathsText },
                            set: { val in viewModel.updateRequiredSubpaths(val) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 230)
                    }

                    Divider()

                    SettingsRow(
                        title: "Pre-Sleep External Drive Shield (DA-02 / PWR-02)",
                        subtitle: "Safely unmounts external USB/Thunderbolt drives before macOS sleep to prevent filesystem corruption and kernel panics from sudden USB 5V rail cut."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.preSleepShieldEnabled },
                            set: { val in viewModel.setPreSleepShieldAsync(val) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                // Per-Drive Profiles (Expected Connected, Offline Grace, Exclude)
                if let multi = DiskHealthMonitor.shared.publishedMultiSnapshot, !multi.disks.isEmpty {
                    SettingsCard(title: "Per-Drive Profiles & Disconnect Guard", icon: "externaldrive.badge.timemachine", iconColor: .teal) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Pin critical drives as 'Expected Connected' to alert on unexpected cable pulls or overdue unmounts.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            ForEach(multi.disks) { disk in
                                let prof = configMgr.config.driveProfiles[disk.driveKey] ?? DriveProfile()
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(disk.productName) (\(disk.bsdName))")
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(disk.mountPoint.isEmpty ? disk.driveKey : disk.mountPoint)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Toggle("Expected", isOn: Binding(
                                        get: { prof.expectedConnected },
                                        set: { val in
                                            viewModel.updateDriveProfileAsync(driveKey: disk.driveKey) {
                                                $0.expectedConnected = val
                                            }
                                        }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 11))

                                    Toggle("Critical if Missing", isOn: Binding(
                                        get: { prof.criticalIfMissing },
                                        set: { val in
                                            viewModel.updateDriveProfileAsync(driveKey: disk.driveKey) {
                                                $0.criticalIfMissing = val
                                            }
                                        }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 11))
                                    .disabled(!prof.expectedConnected)

                                    Toggle("Exclude", isOn: Binding(
                                        get: { prof.excluded },
                                        set: { val in
                                            viewModel.updateDriveProfileAsync(driveKey: disk.driveKey) {
                                                $0.excluded = val
                                            }
                                        }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 11))
                                }
                                if disk.id != multi.disks.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }

                SettingsCard(title: "Permissions & System Status", icon: "checkmark.shield.fill", iconColor: .indigo) {
                    SettingsRow(
                        title: "macOS Notifications",
                        subtitle: viewModel.notificationAuthStatus
                    ) {
                        Button("Notification Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }

                    Divider()

                    SettingsRow(
                        title: "Full Disk Access (Optional — for Time Machine & Deep Scans)",
                        subtitle: viewModel.hasFullDiskAccess
                            ? "Granted — full visibility for local backups and protected directories."
                            : "Not granted — standard SMART & volume monitoring works without FDA."
                    ) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(viewModel.hasFullDiskAccess ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Button("Privacy Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }

                SettingsCard(title: "Credential Storage & Security", icon: "lock.shield.fill", iconColor: .green) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Active Storage Backend")
                                    .font(.system(size: 13, weight: .medium))
                                Text(viewModel.keychainState.statusBadgeText)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()

                            HStack(spacing: 8) {
                                if configMgr.config.useKeychainStorage || viewModel.keychainState.isAccessDenied {
                                    Button(action: { viewModel.switchToLocalStorageOnlyAction() }) {
                                        Text("Use Local File (.secrets.json)")
                                            .font(.system(size: 12))
                                    }
                                }

                                Button(action: { viewModel.onboardCredentialsToKeychainAction() }) {
                                    HStack(spacing: 5) {
                                        if viewModel.isOnboardingKeychain {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Image(systemName: "key.fill")
                                        }
                                        Text(configMgr.config.useKeychainStorage ? "Unlock / Sync Keychain" : "Onboard to macOS Keychain")
                                            .font(.system(size: 12))
                                    }
                                }
                                .disabled(viewModel.isOnboardingKeychain)
                            }
                        }

                        if let statusMsg = viewModel.keychainStatusMessage {
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: viewModel.keychainStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .foregroundColor(viewModel.keychainStatusIsError ? .orange : .green)
                                Text(statusMsg)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.primary)
                                Spacer()
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill((viewModel.keychainStatusIsError ? Color.orange : Color.green).opacity(0.12))
                            )
                        }

                        Text("By default, credentials are read from .env and restricted .secrets.json (0600) without prompting macOS Keychain. Click 'Onboard to macOS Keychain' if you prefer system Keychain encryption.")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }

                SettingsCard(title: "System Startup & Background Service", icon: "power.circle.fill", iconColor: .purple) {
                    SettingsRow(
                        title: "macOS LaunchAgent Service",
                        subtitle: viewModel.launchAgentInstalled
                            ? "Active — Disk Health Monitor starts automatically when you log in."
                            : "Not installed — application only runs when launched manually."
                    ) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(viewModel.launchAgentInstalled ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 8, height: 8)
                            Button(viewModel.launchAgentInstalled ? "Uninstall Service" : "Register Service") {
                                viewModel.toggleLaunchAgent()
                            }
                            .controlSize(.regular)
                            .disabled(viewModel.isUpdatingLaunchAgent)
                        }
                    }
                }

                SettingsCard(title: "Configuration Storage & Import / Export", icon: "folder.fill", iconColor: .blue) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Configuration File")
                                .font(.system(size: 13, weight: .medium))
                            Text(configMgr.configFilePath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button(action: {
                            NSWorkspace.shared.selectFile(configMgr.configFilePath, inFileViewerRootedAtPath: configMgr.configDir)
                        }) {
                            Text("Reveal in Finder")
                                .frame(width: 128)
                        }
                    }

                    Divider()

                    SettingsRow(
                        title: "Export Sanitized Configuration",
                        subtitle: "Save a shareable copy of config.json with sensitive tokens masked."
                    ) {
                        Button(action: {
                            viewModel.exportConfigAction()
                        }) {
                            Text("Export Config...")
                                .frame(width: 128)
                        }
                    }

                    Divider()

                    SettingsRow(
                        title: "Import Configuration Profile",
                        subtitle: "Restore configuration settings from an exported JSON profile."
                    ) {
                        Button(action: {
                            viewModel.importConfigAction()
                        }) {
                            Text("Import Config...")
                                .frame(width: 128)
                        }
                    }

                    if let msg = viewModel.configStatusMsg {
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
            .padding(8)
        }
        .onAppear {
            if viewModel.availableDisks.isEmpty {
                viewModel.refreshDiskList()
            }
            viewModel.refreshSystemPermissions()
            viewModel.syncEditableFieldsFromConfig()
        }
        .onDisappear {
            viewModel.flushPendingTextFieldCommitsAsync()
        }
    }
}
