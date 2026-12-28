// ============================================================================
// File: StatisticsAndInsightsTab.swift
// Module: Layer 4 (Presentation / Settings Tabs)
// Purpose: Fleet analytics tab rendering multi-disk health cards, throughput gauges,
//          endurance summaries, and detailed hardware comparison tables.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

// MARK: - Native macOS Multi-Disk Statistics & Comparative Insights Tab

/// Fleet insights tab comparing health, throughput, endurance, and bus speeds across all drives.
struct StatisticsAndInsightsTab: View {
    @ObservedObject var monitor: DiskHealthMonitor
    @ObservedObject var configMgr: ConfigManager = ConfigManager.shared
    @ObservedObject var viewModel: SettingsViewModel

    static func formattedAdvice(
        for disk: DiskHealthSnapshot,
        backup: TimeMachineStatus?,
        staleThresholdHours: Int = 72
    ) -> [DriveAdvice] {
        disk.advice ?? DriveAdvice.make(snapshot: disk, backup: backup, staleThresholdHours: staleThresholdHours)
    }

    static func smartAvailabilityBadgeText(for disk: DiskHealthSnapshot) -> String {
        disk.smartAvailabilityLabel
    }

    private var currentMulti: MultiDiskHealthSnapshot? {
        monitor.publishedMultiSnapshot
    }

    private var activeDisks: [DiskHealthSnapshot] {
        if let multi = currentMulti, !multi.disks.isEmpty {
            return multi.disks
        }
        if let single = monitor.publishedSnapshot {
            return [single]
        }
        return []
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if activeDisks.count > 1 {
                    DriveSelectorPicker(label: "Active Drive Focus:", disks: activeDisks, monitor: monitor)
                        .padding(.horizontal, 4)
                }

                // 1. Fleet Health Summary Header Card
                fleetSummaryCard

                // 2. Backup Coverage & Recommended Actions (v3.8)
                backupAndAdviceCard

                // 3. Drive Lifetime & Endurance Comparison
                enduranceComparisonCard

                // 3. Operating Thermal Profile Comparison
                thermalProfileCard

                // 4. Kernel Driver Latency & Canary Performance
                latencyAndPerformanceCard

                // 5. Historical Telemetry Ring Buffer & Sparklines
                historicalTrendSparklinesCard

                // 6. 90-Day Rolling Forecasts & Long-Term Trend Model (HIST-01)
                rollingForecastCard

                // 7. Advisory Sustained Change Detection (v3.8)
                sustainedTrendsCard

                // 8. APFS Container Space-Sharing & Volume Roles (APFS-03)
                apfsContainerCard

                // 9. APFS Local Snapshots (APFS-02)
                apfsSnapshotsCard

                // 10. Per-Drive Raw S.M.A.R.T. Register Breakdown
                smartRegisterBreakdownCard
            }
            .padding(.bottom, 16)
        }
        .onAppear {
            viewModel.refreshHistoryCharts(for: activeDisks)
        }
        .onDisappear { viewModel.invalidateHistoryCharts() }
        .onReceive(viewModel.$selectedHistoryRange.dropFirst()) { newRange in
            viewModel.invalidateHistoryCharts()
            viewModel.refreshHistoryCharts(for: activeDisks, range: newRange)
        }
        .onReceive(monitor.$publishedMultiSnapshot.dropFirst()) { incoming in
            viewModel.refreshHistoryCharts(for: incoming?.disks ?? [])
        }
        .onReceive(monitor.$selectedDashboardDriveKey.removeDuplicates().dropFirst()) { _ in
            viewModel.refreshHistoryCharts(for: activeDisks)
        }
        .onReceive(NotificationCenter.default.publisher(for: TelemetryHistoryStore.didClear)
            .receive(on: DispatchQueue.main)) { _ in
            viewModel.invalidateHistoryCharts()
            viewModel.refreshHistoryCharts(for: activeDisks, force: true)
        }
    }

    // MARK: - 1. Fleet Summary Card

    @ViewBuilder
    private var fleetSummaryCard: some View {
        SettingsCard(title: "Storage Fleet Health Overview", icon: "square.grid.2x2.fill", iconColor: .blue) {
            let disks = activeDisks
            let worstSeverity = currentMulti?.overallSeverity ?? (disks.first?.overallSeverity ?? .healthy)
            let worstScore = currentMulti?.worstHealthScore ?? (disks.first?.healthScore ?? 100)
            let avgScore = currentMulti?.averageHealthScore ?? (disks.first?.healthScore ?? 100)
            let totalTBW = disks.reduce(0.0) { $0 + $1.totalTerabytesWritten }
            let thermalDisks = disks.filter(\.hasTemperature)
            let maxTemp = thermalDisks.map(\.temperatureCelsius).max()

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(disks.count) Storage Device\(disks.count == 1 ? "" : "s") Monitored")
                            .font(.system(size: 14, weight: .bold))
                        Text(configMgr.config.monitorAllDisks
                             ? "Mode: Automatic Full-Fleet Monitoring (All Connected Disks)"
                             : (configMgr.config.monitoredTargets.count > 1 ? "Mode: Selective Multi-Disk Target List" : "Mode: Single Target"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: {
                        DispatchQueue.global(qos: .userInitiated).async {
                            _ = monitor.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false)
                        }
                    }) {
                        Label("Refresh Fleet", systemImage: "arrow.clockwise")
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    MetricStatPill(
                        title: "FLEET STATUS",
                        value: "\(worstSeverity.rawValue) (\(worstScore)%)",
                        color: worstSeverity.statusColor,
                        compact: true
                    )
                    MetricStatPill(
                        title: "AVERAGE HEALTH",
                        value: "\(avgScore) / 100",
                        color: avgScore >= 90 ? .green : (avgScore >= 75 ? .orange : .red),
                        compact: true
                    )
                    MetricStatPill(
                        title: "COMBINED TBW",
                        value: String(format: "%.2f TB", totalTBW),
                        color: .purple,
                        compact: true
                    )
                    MetricStatPill(
                        title: "PEAK FLEET TEMP",
                        value: maxTemp != nil ? "\(maxTemp!) °C" : "N/A",
                        color: (maxTemp ?? 0) >= configMgr.config.tempCriticalCelsius ? .red : ((maxTemp ?? 0) >= configMgr.config.tempWarningCelsius ? .orange : .teal),
                        compact: true
                    )
                }
            }
        }
    }

    // MARK: - 2. Backup Coverage & Recommended Actions (v3.8)

    @ViewBuilder
    private var backupAndAdviceCard: some View {
        let backup = currentMulti?.timeMachineStatus
        let thresholdHours = configMgr.config.timeMachineStaleWarningHours
        SettingsCard(title: "Backup Coverage & Recommended Actions", icon: "checkmark.shield.fill", iconColor: .blue) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(activeDisks) { disk in
                    let items = Self.formattedAdvice(for: disk, backup: backup, staleThresholdHours: thresholdHours)
                    let smartLabel = Self.smartAvailabilityBadgeText(for: disk)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("\(disk.vendorName) \(disk.productName) (\(disk.bsdName.isEmpty ? "offline" : disk.bsdName))")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text(disk.overallSeverity.rawValue)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(disk.overallSeverity.statusColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(disk.overallSeverity.statusColor.opacity(0.14)))
                            Text(smartLabel)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(disk.smartValid && disk.smartFreshness != .unavailable ? .secondary : .orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.14)))
                        }

                        if let be = items.first?.backupEvidence {
                            Text("Backup: \(be.summary) [\(be.coverage.displayLabel)]")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.priority.displayLabel.uppercased())
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundColor(advicePriorityColor(item.priority))
                                        Text(item.action.displayLabel)
                                            .font(.system(size: 11, weight: .semibold))
                                        Spacer()
                                        Text("Confidence: \(item.confidence.displayLabel)")
                                            .font(.system(size: 9.5))
                                            .foregroundColor(.secondary)
                                    }
                                    Text(item.title)
                                        .font(.system(size: 10.5, weight: .medium))
                                    if !item.sourceCodes.isEmpty {
                                        Text("Codes: \(item.sourceCodes.joined(separator: ", "))")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Text("Evidence: \(item.evidence)")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(.secondary)
                                    Text("Uncertainty: \(item.uncertainty)")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(.secondary)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                            }
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    private func advicePriorityColor(_ priority: AdvicePriority) -> Color {
        switch priority {
        case .urgent: return .red
        case .high: return .orange
        case .advisory: return .blue
        case .info: return .secondary
        }
    }

    private func driveDisplayName(_ disk: DiskHealthSnapshot) -> String {
        let vendor = disk.vendorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let product = disk.productName.trimmingCharacters(in: .whitespacesAndNewlines)
        if vendor.isEmpty { return product }
        if product.isEmpty { return vendor }
        return "\(vendor) \(product)"
    }

    // MARK: - 3. Drive Endurance Comparison Card

    @ViewBuilder
    private var enduranceComparisonCard: some View {
        SettingsCard(title: "SSD Lifetime & Endurance Projections", icon: "hourglass.badge.plus", iconColor: .green) {
            VStack(spacing: 12) {
                ForEach(activeDisks) { disk in
                    let wf = disk.effectiveWearForecast
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(driveDisplayName(disk))
                                .font(.system(size: 12, weight: .semibold))
                            if !disk.bsdName.isEmpty {
                                Text(disk.bsdName)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.18))
                                    .cornerRadius(4)
                            }
                            Spacer()
                            Text(wf.formattedEstimate)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(wf.status == .depleted ? .red : (wf.status == .estimated ? .blue : .secondary))
                        }

                        if disk.smartValid {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.secondary.opacity(0.18))
                                        .frame(height: 6)
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(wearColor(disk.percentageUsed))
                                        .frame(width: max(4, geo.size.width * CGFloat(min(100, disk.percentageUsed)) / 100.0), height: 6)
                                }
                            }
                            .frame(height: 6)

                            HStack {
                                Text("Wear: \(disk.percentageUsed)% (\(disk.lifeRemainingPercent)% Left)")
                                Spacer()
                                Text(String(format: "Burn: %.2f GB/day • Written: %.2f TB (POH: %lluh)",
                                            disk.dailyTerabytesWritten * 1000.0,
                                            disk.totalTerabytesWritten,
                                            disk.powerOnHours))
                            }
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Operating Thermal Profile Comparison

    @ViewBuilder
    private var thermalProfileCard: some View {
        let warnTemp = configMgr.config.tempWarningCelsius
        let critTemp = configMgr.config.tempCriticalCelsius

        SettingsCard(title: "Operating Thermal Profile Comparison", icon: "thermometer.medium", iconColor: .orange) {
            VStack(spacing: 10) {
                ForEach(activeDisks) { disk in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(disk.vendorName) \(disk.productName) (\(disk.bsdName))")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            if disk.hasTemperature {
                                Text("\(disk.temperatureCelsius) °C")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(tempColor(disk.temperatureCelsius, warn: warnTemp, crit: critTemp))
                                Text(disk.smartValid ? "(Peak: \(disk.peakTemperatureCelsius) °C)" : "(Die Sensor)")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            } else {
                                Text("No Temp Sensor")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if disk.hasTemperature {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.secondary.opacity(0.18))
                                        .frame(height: 6)
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(tempColor(disk.temperatureCelsius, warn: warnTemp, crit: critTemp))
                                        .frame(width: max(4, geo.size.width * CGFloat(min(100, max(0, disk.temperatureCelsius))) / 100.0), height: 6)
                                }
                            }
                            .frame(height: 6)
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Kernel Latency & Canary Performance

    @ViewBuilder
    private var latencyAndPerformanceCard: some View {
        SettingsCard(title: "Kernel I/O Latency & Canary Filesystem Probe", icon: "waveform.path.ecg", iconColor: .teal) {
            VStack(spacing: 10) {
                ForEach(activeDisks) { disk in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(disk.vendorName) \(disk.productName) (\(disk.bsdName))")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if disk.canaryStatus == .skippedSleep {
                                Text(disk.canaryStatus.displayLabel)
                                    .foregroundColor(.secondary)
                            } else if disk.canaryOk {
                                Text(String(format: "Canary: %.2f ms", disk.canaryLatencyMs))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.green)
                            } else if disk.isMounted {
                                Text("Canary: \(disk.canaryError)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.orange)
                            }
                        }

                        HStack(spacing: 16) {
                            if disk.statsValid {
                                Text(String(format: "Kernel Latency: %.2f ms Read / %.2f ms Write", disk.avgReadLatencyMs, disk.avgWriteLatencyMs))
                                Text(String(format: "Errors: %llu R / %llu W", disk.errorsRead, disk.errorsWritten))
                                Text("Retries: \(disk.retriesRead + disk.retriesWritten)")
                            } else {
                                Text("Kernel driver statistics unavailable")
                            }
                            Spacer()
                            if disk.smartValid {
                                Text("Unsafe: \(disk.unsafeShutdowns)")
                                Text("Media: \(disk.mediaErrors)")
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 6. APFS Local Snapshots Inventory & Pruning (APFS-02)

    @ViewBuilder
    private var apfsSnapshotsCard: some View {
        let selectedDisk = monitor.publishedSnapshot
        let activeMount = selectedDisk?.mountPoint ?? ""
        let canManageSnapshots = selectedDisk?.isMounted == true && !activeMount.isEmpty &&
            selectedDisk?.filesystemType.lowercased() == "apfs"

        SettingsCard(title: "APFS Local Snapshots & Retention (Time Machine)", icon: "camera.metering.matrix", iconColor: .teal) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(canManageSnapshots ? "Local Time Machine Snapshots (\(activeMount))" : "Local Time Machine Snapshots")
                            .font(.system(size: 13, weight: .semibold))
                        if !canManageSnapshots {
                            Text("Selected volume is unmounted or not formatted with APFS.")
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
                            viewModel.loadApfsSnapshots(mountPath: activeMount)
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
                            guard canManageSnapshots else { return }
                            viewModel.thinApfsSnapshots(mountPath: activeMount, targetGB: viewModel.snapshotThinningTargetGB)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                Text("Thin (\(viewModel.snapshotThinningTargetGB) GB)")
                            }
                            .font(.system(size: 11))
                        }
                        .disabled(!canManageSnapshots || viewModel.isLoadingSnapshots || viewModel.apfsSnapshots.isEmpty || viewModel.apfsSnapshotsMount != activeMount)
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

                if !viewModel.apfsSnapshots.isEmpty {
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

    // MARK: - 5. Historical Telemetry Ring Buffer & Trend Sparklines

    @ViewBuilder
    private var historicalTrendSparklinesCard: some View {
        SettingsCard(title: "Historical Telemetry Trends & Rate-of-Change (history.json)", icon: "chart.xyaxis.line", iconColor: .indigo) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Time Window:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    Picker("", selection: $viewModel.selectedHistoryRange) {
                        ForEach(HistoryTimeRange.allCases, id: \.self) { rng in
                            Text(rng.displayLabel).tag(rng)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                    Spacer()
                }

                ForEach(activeDisks) { disk in
                    let points = viewModel.historySeriesByDriveKey[disk.driveKey] ?? []
                    let rates = viewModel.historyRatesByDriveKey[disk.driveKey] ?? .zero
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(disk.vendorName) \(disk.productName) (\(disk.bsdName))")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(points.count) samples (\(viewModel.selectedHistoryRange.displayLabel)) • 24h Burn: \(String(format: "%.2f TB/day", rates.terabytesWrittenLast24h)) • 1h Drop: \(String(format: "%.2f GB/hr", rates.freeSpaceDropGBPerHour))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        if points.count >= 2 {
                            let recent = Array(points.suffix(36))
                            HStack(spacing: 12) {
                                sparklineStrip(
                                    title: "TEMP (°C)",
                                    values: recent.map { Double($0.temperatureCelsius) },
                                    minBound: 20.0,
                                    maxBound: 85.0,
                                    tint: .orange
                                )
                                sparklineStrip(
                                    title: "HEALTH SCORE",
                                    values: recent.map { Double($0.healthScore) },
                                    minBound: 0.0,
                                    maxBound: 100.0,
                                    tint: .green
                                )
                                sparklineStrip(
                                    title: "USED SPACE (%)",
                                    values: recent.map(\.usedPercent),
                                    minBound: 0.0,
                                    maxBound: 100.0,
                                    tint: .blue
                                )
                            }
                        } else {
                            Text("Collecting time-series points (sampled every 5 minutes or on severity change)...")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    private func sparklineStrip(title: String, values: [Double], minBound: Double, maxBound: Double, tint: Color) -> some View {
        let minVal = values.min() ?? minBound
        let maxVal = values.max() ?? maxBound
        let lo = min(minBound, minVal)
        let hi = max(maxBound, maxVal, lo + 1.0)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.secondary)
                Spacer()
                Text(String(format: "min %.0f / max %.0f", minVal, maxVal))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, val in
                    let norm = max(0.12, min(1.0, (val - lo) / (hi - lo)))
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(tint.opacity(0.8))
                        .frame(width: 4, height: CGFloat(norm * 24.0))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 24)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.08)))
    }

    // MARK: - 6. 90-Day Rolling Forecasts & Long-Term Trend Model (HIST-01)

    @ViewBuilder
    private var rollingForecastCard: some View {
        SettingsCard(title: "90-Day Rolling Forecasts & Wear Regression (HIST-01)", icon: "chart.line.uptrend.xyaxis", iconColor: .blue) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(activeDisks) { disk in
                    let sampleCount = (viewModel.historySeriesByDriveKey[disk.driveKey] ?? []).count
                    let wf = disk.effectiveWearForecast
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(driveDisplayName(disk)) (\(disk.bsdName))")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("Ring Buffer: \(sampleCount) samples")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: 8) {
                            forecastMetricPill(
                                title: "7-DAY BURN",
                                value: String(format: "%.2f GB/d", disk.rolling7dTerabytesWrittenPerDay * 1000.0),
                                sub: "Short-term rate",
                                color: .purple
                            )
                            forecastMetricPill(
                                title: "30-DAY REGRESSION",
                                value: String(format: "%.2f GB/d", disk.rolling30dTerabytesWrittenPerDay * 1000.0),
                                sub: "OLS trend slope",
                                color: .blue
                            )
                            forecastMetricPill(
                                title: "P95 LATENCY",
                                value: String(format: "%.1f ms", disk.p95WriteLatencyMs),
                                sub: "Tail latency",
                                color: disk.p95WriteLatencyMs > 50.0 ? .orange : .green
                            )
                            forecastMetricPill(
                                title: "P95 THERMAL",
                                value: "\(disk.p95TemperatureCelsius) °C",
                                sub: "Peak operating",
                                color: disk.p95TemperatureCelsius >= configMgr.config.tempWarningCelsius ? .orange : .teal
                            )
                            forecastMetricPill(
                                title: "ESTIMATED LIFE",
                                value: wf.formattedEstimate,
                                sub: wf.evidenceSummary,
                                color: wf.status == .depleted ? .red : (wf.status == .estimated ? .indigo : .secondary)
                            )
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    private func forecastMetricPill(title: String, value: String, sub: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
            Text(sub)
                .font(.system(size: 8))
                .foregroundColor(.secondary)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.08)))
    }

    // MARK: - 7. Advisory Sustained Change Detection (v3.8)

    @ViewBuilder
    private var sustainedTrendsCard: some View {
        SettingsCard(title: "Sustained Change Trends (Advisory)", icon: "waveform.path.ecg.rectangle", iconColor: .indigo) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Advisory baseline comparison (3 consecutive UTC hours vs. prior 30-day median/MAD). Does not alter hard-rule severity or exit codes.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)

                ForEach(activeDisks) { disk in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(driveDisplayName(disk)) (\(disk.bsdName))")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if let assessment = disk.trendAssessment {
                                trendStatusBadge(
                                    status: assessment.overallStatus,
                                    confidence: assessment.overallConfidence
                                )
                            } else {
                                trendStatusBadge(status: .calibrating, confidence: .calibrating)
                            }
                        }

                        if let assessment = disk.trendAssessment {
                            VStack(spacing: 4) {
                                ForEach(assessment.allMetrics) { result in
                                    HStack(spacing: 8) {
                                        Text(result.metric.displayLabel)
                                            .font(.system(size: 11, weight: .medium))
                                            .frame(width: 110, alignment: .leading)
                                        if let band = result.workloadBand {
                                            Text(band)
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.14))
                                                .cornerRadius(4)
                                        }
                                        Text(result.status.displayLabel)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(trendColor(result.status))
                                        Text("• \(result.confidence.displayLabel)")
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                        Spacer()
                                        Text(result.detail)
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .help(result.detail)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                        } else {
                            Text("Calibrating — awaiting baseline history.")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }

                        if disk.id != activeDisks.last?.id {
                            Divider().padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    private func trendStatusBadge(status: TrendState, confidence: TrendConfidence) -> some View {
        let color = trendColor(status)
        return Text("\(status.displayLabel) (\(confidence.displayLabel))")
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    private func trendColor(_ status: TrendState) -> Color {
        switch status {
        case .calibrating: return .secondary
        case .stable: return .green
        case .degrading: return .orange
        }
    }

    // MARK: - 8. APFS Container Space-Sharing & Volume Roles (APFS-03)

    @ViewBuilder
    private var apfsContainerCard: some View {
        let containers = activeDisks.compactMap { disk -> (DiskHealthSnapshot, ApfsContainerFleetMetrics)? in
            guard let cont = disk.apfsContainer else { return nil }
            return (disk, cont)
        }

        if !containers.isEmpty {
            SettingsCard(title: "APFS Container Space-Sharing & Volume Roles (APFS-03)", icon: "square.stack.3d.down.right.fill", iconColor: .teal) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(containers, id: \.0.id) { disk, container in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(container.containerBsd.isEmpty ? "Container" : container.containerBsd) on \(disk.vendorName) \(disk.productName)")
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text("Pool: \(formatBytes(container.totalCapacityBytes)) • Free: \(formatBytes(container.freeSpaceBytes)) (\(String(format: "%.1f%%", container.freePercent)) free)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }

                            // Horizontal Allocation Bar (proportionally scaled within available width so free segment never clips)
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

                            // Volume Table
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

                            if disk.id != containers.last?.0.id {
                                Divider().padding(.top, 4)
                            }
                        }
                    }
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

    // MARK: - 5. Per-Drive Raw S.M.A.R.T. Register Breakdown

    @ViewBuilder
    private var smartRegisterBreakdownCard: some View {
        SettingsCard(title: "Per-Drive Hardware Register Inspection", icon: "cpu.fill", iconColor: .purple) {
            VStack(alignment: .leading, spacing: 8) {
                if activeDisks.count > 1 {
                    DriveSelectorPicker(label: "Select Monitored Drive:", disks: activeDisks, monitor: monitor)
                    Divider()
                }

                let targetDisk = activeDisks.first(where: { $0.driveKey == monitor.selectedDashboardDriveKey }) ?? activeDisks.first
                if let disk = targetDisk {
                    SmartAttributesTableView(
                        disk: disk,
                        warningTempC: configMgr.config.tempWarningCelsius,
                        compact: true
                    )
                } else {
                    Text("Hardware S.M.A.R.T. telemetry is not supported on this bus/device.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Component Helpers

    private func wearColor(_ used: UInt8) -> Color {
        if used >= 90 { return .red }
        if used >= 75 { return .orange }
        return .green
    }

    private func tempColor(_ temp: Int, warn: Int, crit: Int) -> Color {
        if temp >= crit { return .red }
        if temp >= warn { return .orange }
        return .green
    }
}
