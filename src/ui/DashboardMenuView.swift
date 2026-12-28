// ============================================================================
// File: DashboardMenuView.swift
// Module: Layer 4 (Presentation / Menu Bar UI)
// Purpose: Compact SwiftUI menu bar fleet card displaying per-drive status,
//          available temperature, concise explanations, and quick navigation.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

// MARK: - Compact SwiftUI Menu Bar Dashboard Card

/// Compact menu bar card showing fleet health, up to five initially visible
/// scrollable drive rows, last check time, and direct Health/Diagnostics/Settings actions.
struct DashboardMenuView: View {
    @ObservedObject var monitor: DiskHealthMonitor
    @ObservedObject var configMgr: ConfigManager = ConfigManager.shared
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let maxInitialVisibleRows = 5
    static let emptyMessage = "No monitored drives"
    private static let approxRowHeight: CGFloat = 62
    private static let rowSpacing: CGFloat = 6

    static func orderedDisks(for fleet: MultiDiskHealthSnapshot?) -> [DiskHealthSnapshot] {
        guard let fleet else { return [] }
        return OverviewTab.orderedDisks(fleet)
    }

    static func visibleRowCount(for diskCount: Int) -> Int {
        min(max(0, diskCount), maxInitialVisibleRows)
    }

    static func severityDisplayText(_ severity: HealthSeverity) -> String {
        switch severity {
        case .healthy: return "Healthy"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }

    /// Shared compact summary used by visible drive rows and VoiceOver accessibility values.
    static func rowSummary(for disk: DiskHealthSnapshot) -> String {
        let sev = severityDisplayText(disk.overallSeverity)
        if OverviewTab.isOffline(disk) {
            return "\(sev) · Offline — reconnect drive"
        }

        var parts: [String] = [sev]
        if disk.hasTemperature {
            parts.append("\(disk.temperatureCelsius)°C")
        } else {
            parts.append("Temp unavailable")
        }
        parts.append(disk.smartAvailabilityLabel)

        if let topIssue = disk.issues.first {
            let extra = disk.issues.count > 1 ? " (+\(disk.issues.count - 1) more)" : ""
            parts.append("\(topIssue.title)\(extra)")
        } else if !disk.isMounted {
            parts.append("Unmounted")
        } else {
            parts.append(String(format: "%.0f%% used", disk.usedPercent))
        }
        return parts.joined(separator: " · ")
    }

    private var borderOpacity: Double {
        colorSchemeContrast == .increased ? 0.45 : 0.14
    }

    var body: some View {
        let multi = monitor.publishedMultiSnapshot
        let disks: [DiskHealthSnapshot] = {
            if let multi { return Self.orderedDisks(for: multi) }
            if let single = monitor.publishedSnapshot { return [single] }
            return []
        }()
        let selectedKey: String = {
            if !monitor.selectedDashboardDriveKey.isEmpty,
               disks.contains(where: { $0.driveKey == monitor.selectedDashboardDriveKey }) {
                return monitor.selectedDashboardDriveKey
            }
            return disks.first?.driveKey ?? ""
        }()

        VStack(alignment: .leading, spacing: 10) {
            // Header: Title + Fleet Severity + Settings
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Disk Health Monitor")
                        .font(.system(size: 13, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if let multi {
                        let affected = disks.filter { $0.overallSeverity != .healthy }.count
                        let fleetLabel = disks.isEmpty
                            ? Self.emptyMessage
                            : "\(Self.severityDisplayText(multi.overallSeverity)) · \(disks.count) drive\(disks.count == 1 ? "" : "s")\(affected > 0 ? " · \(affected) affected" : "")"
                        Text(fleetLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(multi.overallSeverity == .healthy ? .secondary : multi.overallSeverity.statusColor)
                            .lineLimit(1)
                    } else {
                        Text("Loading storage telemetry…")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button(action: {
                    AppDelegate.dismissStatusMenu()
                    SettingsWindowController.shared.showSettings(section: .general)
                }) {
                    Label("Settings", systemImage: "gearshape.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Open Settings")
            }

            // Fleet-level issues (if any)
            if let fleetIssues = multi?.fleetIssues, !fleetIssues.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(fleetIssues.prefix(2)) { issue in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: statusIconName(issue.severity))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(issue.severity.statusColor)
                                .accessibilityHidden(true)
                            Text("\(Self.severityDisplayText(issue.severity)): \(issue.title)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(2)
                        }
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.orange.opacity(colorSchemeContrast == .increased ? 0.22 : 0.13))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.orange.opacity(borderOpacity), lineWidth: 1)
                )
            }

            Divider()

            // Per-Drive Rows (Scrollable, capped at 5 initially visible rows)
            if multi == nil && disks.isEmpty {
                Text("Waiting for initial disk health check…")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else if disks.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "externaldrive.badge.questionmark")
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                    Text(Self.emptyMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                let visibleRows = Self.visibleRowCount(for: disks.count)
                let listHeight = CGFloat(visibleRows) * Self.approxRowHeight + CGFloat(max(0, visibleRows - 1)) * Self.rowSpacing + 4

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: disks.count > Self.maxInitialVisibleRows) {
                        LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
                            ForEach(disks) { disk in
                                driveRow(disk, isSelected: disk.driveKey == selectedKey)
                                    .id(disk.driveKey)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .frame(height: listHeight)
                    .task(id: selectedKey) {
                        scrollToSelected(proxy, key: selectedKey)
                    }
                }

                if disks.count > Self.maxInitialVisibleRows {
                    Text("Showing \(Self.maxInitialVisibleRows) of \(disks.count) drives · Scroll for more")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }

            Divider()

            // Footer: Last Checked + Refresh + Diagnostics
            HStack(spacing: 8) {
                let lastTime = multi?.formattedShortTime ?? monitor.publishedSnapshot?.formattedShortTime ?? "—"
                Text("Checked \(lastTime)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                Button(action: {
                    AppDelegate.triggerManualRefresh()
                }) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Refresh Fleet Health")

                Button(action: {
                    AppDelegate.dismissStatusMenu()
                    SettingsWindowController.shared.showSettings(section: .tools)
                }) {
                    Label("Diagnostics", systemImage: "wrench.and.screwdriver.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Open Diagnostics")
            }
        }
        .padding(12)
        .frame(width: 385)
    }

    private func scrollToSelected(_ proxy: ScrollViewProxy, key: String) {
        guard !key.isEmpty else { return }
        if reduceMotion {
            proxy.scrollTo(key, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.15)) {
                proxy.scrollTo(key, anchor: .center)
            }
        }
    }

    private func driveRow(_ disk: DiskHealthSnapshot, isSelected: Bool) -> some View {
        let offline = OverviewTab.isOffline(disk)
        let summary = Self.rowSummary(for: disk)
        let sevText = Self.severityDisplayText(disk.overallSeverity)

        return Button(action: {
            guard !offline else { return }
            AppDelegate.dismissStatusMenu()
            monitor.selectDashboardDrive(key: disk.driveKey)
            SettingsWindowController.shared.showSettings(section: .smart)
        }) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: offline ? "externaldrive.badge.xmark" : statusIconName(disk.overallSeverity))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(disk.overallSeverity.statusColor)
                        .accessibilityHidden(true)

                    Text(disk.displayLabel)
                        .font(.system(size: 12, weight: isSelected ? .bold : .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if isSelected {
                        Text("Selected")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    }

                    Spacer(minLength: 4)

                    if disk.hasTemperature && !offline {
                        Text("\(disk.temperatureCelsius)°C")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.primary)
                    }

                    Text(sevText)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(disk.overallSeverity.statusColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(disk.overallSeverity.statusColor.opacity(colorSchemeContrast == .increased ? 0.24 : 0.14))
                        )
                }

                Text(summary)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: Self.approxRowHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(colorSchemeContrast == .increased ? 0.20 : 0.11) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(borderOpacity), lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CompactRowButtonStyle())
        .disabled(offline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(disk.displayLabel)
        .accessibilityValue(summary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityHint(offline ? "Reconnect this drive to open Health." : "Selects this drive and opens Health.")
    }

    private struct CompactRowButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.78 : 1.0)
        }
    }

    private func statusIconName(_ severity: HealthSeverity) -> String {
        switch severity {
        case .healthy: return "externaldrive.fill.badge.checkmark"
        case .warning: return "externaldrive.trianglebadge.exclamationmark"
        case .critical: return "externaldrive.fill.badge.xmark"
        }
    }
}
