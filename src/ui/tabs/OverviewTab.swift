import SwiftUI

struct OverviewTab: View {
    @ObservedObject var monitor: DiskHealthMonitor
    @ObservedObject var configMgr: ConfigManager
    @ObservedObject var viewModel: SettingsViewModel
    @FocusState private var focusedKey: String?
    @FocusState private var refreshFocused: Bool

    static let emptyMessage = "No monitored drives"

    static func orderedDisks(_ fleet: MultiDiskHealthSnapshot) -> [DiskHealthSnapshot] {
        fleet.disks.sorted {
            if $0.overallSeverity != $1.overallSeverity { return $0.overallSeverity.rank > $1.overallSeverity.rank }
            return $0.driveKey < $1.driveKey
        }
    }

    static func isOffline(_ disk: DiskHealthSnapshot) -> Bool {
        disk.issues.contains { $0.code == "HW_DISCONNECTED" }
    }

    private var monitoringMode: String {
        if configMgr.config.monitorAllDisks { return "All connected drives" }
        return configMgr.config.monitoredTargets.count > 1 ? "Selected drives" : "Single target"
    }

    var body: some View {
        let fleet = monitor.publishedMultiSnapshot
        let disks = fleet.map(Self.orderedDisks) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SettingsCard(title: "Storage fleet · \(monitoringMode)", icon: "square.grid.2x2.fill") {
                    HStack {
                        if let fleet {
                            Text(disks.isEmpty ? Self.emptyMessage :
                                "\(disks.count) monitored · \(disks.filter { $0.overallSeverity != .healthy || viewModel.pendingIncidentCodes[$0.driveKey] != nil }.count) affected")
                                .font(.headline)
                            Text("Last check \(fleet.formattedShortTime)")
                                .foregroundColor(.secondary)
                        } else {
                            Text("Waiting for the first health check…")
                        }
                        Spacer()
                        Button {
                            DispatchQueue.global(qos: .userInitiated).async {
                                _ = monitor.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false)
                            }
                        } label: {
                            Label("Refresh Fleet", systemImage: "arrow.clockwise")
                        }
                        .focused($refreshFocused)
                    }
                    if let fleet {
                        if let first = disks.first {
                            metrics(fleet)
                            let evidence = DriveAdvice.evaluateBackupEvidence(snapshot: first, backup: fleet.timeMachineStatus,
                                staleThresholdHours: configMgr.config.timeMachineStaleWarningHours)
                            Label(evidence.summary, systemImage: "clock.arrow.circlepath")
                                .font(.callout)
                        }
                        ForEach(fleet.fleetIssues) { issue in
                            Text("\(issue.severity.rawValue) · \(issue.title) — \(issue.detail)")
                        }
                    }
                }

                if !disks.isEmpty {
                    SettingsCard(title: "Monitored drives", icon: "externaldrive.fill") {
                        ForEach(disks) { disk in
                            driveRow(disk, backup: fleet?.timeMachineStatus)
                        }
                    }
                    timeline
                }
            }
            .padding(6)
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            let available = disks.filter { !Self.isOffline($0) }
            if let target = available.first(where: { $0.driveKey == monitor.selectedDashboardDriveKey }) ?? available.first {
                focusedKey = target.driveKey
            } else {
                refreshFocused = true
            }
        }
        .onReceive(monitor.$publishedMultiSnapshot) { incoming in
            viewModel.refreshIncidents(for: incoming?.disks ?? [], monitor: monitor)
        }
        .onDisappear { viewModel.invalidateIncidents() }
    }

    private func metrics(_ fleet: MultiDiskHealthSnapshot) -> some View {
        let worstSeverity = fleet.overallSeverity
        let worstScore = fleet.worstHealthScore
        let avgScore = fleet.averageHealthScore
        let totalTBW = fleet.disks.reduce(0.0) { $0 + $1.totalTerabytesWritten }
        let maxTemp = fleet.disks.filter(\.hasTemperature).map(\.temperatureCelsius).max()
        return HStack(spacing: 10) {
            MetricStatPill(title: "FLEET STATUS", value: "\(worstSeverity.rawValue) (\(worstScore)%)",
                           color: worstSeverity.statusColor, compact: true)
            MetricStatPill(title: "AVERAGE HEALTH", value: "\(avgScore) / 100",
                           color: avgScore >= 90 ? .green : (avgScore >= 75 ? .orange : .red), compact: true)
            MetricStatPill(title: "COMBINED TBW", value: String(format: "%.2f TB", totalTBW), color: .purple, compact: true)
            MetricStatPill(title: "PEAK FLEET TEMP", value: maxTemp.map { "\($0) °C" } ?? "N/A",
                           color: (maxTemp ?? 0) >= configMgr.config.tempCriticalCelsius ? .red :
                            ((maxTemp ?? 0) >= configMgr.config.tempWarningCelsius ? .orange : .teal), compact: true)
        }
    }

    private func driveRow(_ disk: DiskHealthSnapshot, backup: TimeMachineStatus?) -> some View {
        let selected = monitor.selectedDashboardDriveKey == disk.driveKey
        let offline = Self.isOffline(disk)
        let incidents = disk.incidents ?? DriveIncident.group(driveKey: disk.driveKey, issues: disk.issues)
        return Button {
            guard let current = monitor.publishedMultiSnapshot?.disks.first(where: { $0.driveKey == disk.driveKey }),
                  !Self.isOffline(current) else { return }
            monitor.selectDashboardDrive(key: current.driveKey)
            viewModel.section = .smart
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(disk.displayLabel).font(.headline)
                    if selected { Label("Selected", systemImage: "checkmark.circle.fill").foregroundColor(.accentColor) }
                    Spacer()
                    Text(disk.overallSeverity.rawValue).bold().foregroundColor(disk.overallSeverity.statusColor)
                    if !offline { Image(systemName: "chevron.right").accessibilityHidden(true) }
                }
                if offline {
                    Text("Offline · Reconnect this drive to inspect its health.").bold()
                } else {
                    Text(disk.smartAvailabilityLabel + (disk.hasTemperature ? " · \(disk.temperatureCelsius) °C" : ""))
                        .foregroundColor(.secondary)
                }
                if let pending = viewModel.pendingIncidentCodes[disk.driveKey] {
                    Text("Recovery unconfirmed · \(pending.joined(separator: ", "))").bold()
                }
                ForEach(incidents) { incident in
                    Text("\(incident.severity.rawValue) · \(incident.title)")
                }
                if let top = incidents.first {
                    let advice = StatisticsAndInsightsTab.formattedAdvice(for: disk, backup: backup,
                        staleThresholdHours: configMgr.config.timeMachineStaleWarningHours)
                        .first { item in item.sourceCodes.contains { top.codes.contains($0) } }
                    Text(advice?.title ?? top.suggestions.first ?? "Review the drive health details.").bold()
                    Text(advice?.evidence ?? disk.issues.first(where: { top.codes.contains($0.code) })?.detail ?? top.summary)
                        .font(.callout)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(DriveRowStyle())
        .focused($focusedKey, equals: disk.driveKey)
        .disabled(offline)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(offline ? "Reconnect this drive to open Health." : "Opens Health for this drive.")
    }

    // Keep disconnected drive evidence at full contrast while navigation is disabled.
    private struct DriveRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
        }
    }

    private var timeline: some View {
        SettingsCard(title: "Incident timeline · Last 90 days", icon: "clock.fill") {
            if !viewModel.incidentsLoaded {
                Text("Loading incident history…").foregroundColor(.secondary)
            } else if viewModel.incidentTimeline.isEmpty {
                Text("No recorded incidents for these drives.").foregroundColor(.secondary)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(viewModel.incidentTimeline) { entry in
                    DisclosureGroup {
                        Text(entry.event.codes.joined(separator: ", ")).font(.callout.monospaced())
                    } label: {
                        HStack {
                            Text(entry.label).bold()
                            Text("\(entry.name) · \(entry.event.category.displayLabel)")
                            Spacer()
                            Text(entry.event.severity.rawValue).foregroundColor(entry.event.severity.statusColor)
                            Text(Date(timeIntervalSince1970: entry.event.timestamp), format: .dateTime.month().day().hour().minute())
                        }
                    }
                }
            }
        }
    }
}
