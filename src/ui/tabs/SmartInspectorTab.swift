// ============================================================================
// File: SmartInspectorTab.swift
// Module: Layer 4 (Presentation / Settings Tabs)
// Purpose: Hardware inspection tab displaying comprehensive NVMe S.M.A.R.T.
//          attributes, controller counters, wear percentages, and IOBlockStorage stats.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

/// Inspection tab rendering detailed raw NVMe SMART metrics and IOBlockStorageDriver statistics.
struct SmartInspectorTab: View {
    let snap: DiskHealthSnapshot
    @ObservedObject var configMgr: ConfigManager = ConfigManager.shared

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard(title: "Physical Controller & Endurance Summary", icon: "cpu.fill", iconColor: .blue) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(snap.vendorName) \(snap.productName)")
                                .font(.system(size: 14, weight: .bold))
                            Text("BSD: \(snap.bsdName.isEmpty ? "offline" : snap.bsdName) • Bus: \(snap.interconnectType) (\(snap.linkSpeedFormatted))\(snap.linkWidthLanes > 0 ? " [x\(snap.linkWidthLanes) Lanes]" : "") • Rev: \(snap.productRevision.isEmpty ? "N/A" : snap.productRevision)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text("Serial: \(snap.serialNumber.isEmpty ? "N/A" : snap.serialNumber)\(snap.usbCurrentAvailableMa > 0 || snap.usbCurrentRequiredMa > 0 ? " • USB Power: \(snap.usbCurrentRequiredMa)mA req / \(snap.usbCurrentAvailableMa)mA avail" : "")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(action: {
                            DispatchQueue.global(qos: .userInitiated).async {
                                _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false)
                            }
                        }) {
                            Label("Refresh SMART", systemImage: "arrow.clockwise")
                        }
                    }
                    Divider()
                    let wf = snap.effectiveWearForecast
                    let hasBurn = snap.isWearForecastSupported && snap.powerOnHours > 0
                    HStack(spacing: 12) {
                        MetricStatPill(
                            title: "ESTIMATED SSD LIFE",
                            value: wf.formattedEstimate,
                            color: wf.status == .depleted ? .red : (wf.status == .estimated ? .blue : .secondary)
                        )
                        MetricStatPill(
                            title: "7D WRITE BURN",
                            value: hasBurn && snap.rolling7dTerabytesWrittenPerDay.isFinite ? String(format: "%.2f GB/day", snap.rolling7dTerabytesWrittenPerDay * 1000.0) : "N/A",
                            color: .purple
                        )
                        MetricStatPill(
                            title: "30D WRITE BURN",
                            value: hasBurn && snap.rolling30dTerabytesWrittenPerDay.isFinite ? String(format: "%.2f GB/day", snap.rolling30dTerabytesWrittenPerDay * 1000.0) : "N/A",
                            color: .indigo
                        )
                        MetricStatPill(title: "HEALTH SCORE", value: "\(snap.healthScore) / 100 (\(snap.overallSeverity.rawValue))", color: snap.overallSeverity.statusColor)
                    }
                    Text(wf.status == .unavailable
                        ? (snap.smartValid && snap.smartSourceType != 1
                            ? "Wear Forecast: Unavailable (native NVMe wear counter unsupported on this bus)"
                            : "Wear Forecast: Unavailable (SMART unavailable or controller unresponsive)")
                        : "Wear Forecast Evidence: \(wf.evidenceLabel) • Confidence: \(wf.confidence.displayLabel)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                SettingsCard(title: "Raw NVMe / ATA S.M.A.R.T. Attributes", icon: "list.bullet.rectangle.portrait.fill", iconColor: .teal) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(snap.smartAvailabilityLabel)
                            .font(.callout)
                        SmartAttributesTableView(
                            disk: snap,
                            warningTempC: configMgr.config.tempWarningCelsius,
                            compact: false
                        )
                        if snap.smartValid && snap.smartSourceType == 2 {
                            Divider()
                            SmartAttributeRow(id: "ATA-05", name: "Reallocated Sector Count", raw: "\(snap.ataReallocatedSectors) sectors", status: snap.ataReallocatedSectors == 0 ? "OK" : "ALERT", isGood: snap.ataReallocatedSectors == 0)
                            SmartAttributeRow(id: "ATA-C5", name: "Current Pending Sector Count", raw: "\(snap.ataPendingSectors) sectors", status: snap.ataPendingSectors == 0 ? "OK" : "CRITICAL", isGood: snap.ataPendingSectors == 0)
                            SmartAttributeRow(id: "ATA-C6", name: "Offline Uncorrectable Sectors", raw: "\(snap.ataUncorrectableSectors) sectors", status: snap.ataUncorrectableSectors == 0 ? "OK" : "CRITICAL", isGood: snap.ataUncorrectableSectors == 0)
                        }
                        if snap.isRotational {
                            Divider()
                            SmartAttributeRow(id: "MEDIA", name: "Rotational HDD Spindle Speed", raw: snap.rotationRateRpm > 0 ? "\(snap.rotationRateRpm) RPM" : "Rotational HDD", status: "HDD", isGood: true)
                        }
                    }
                }
                SettingsCard(title: "IOBlockStorageDriver Kernel Telemetry", icon: "waveform.path.ecg", iconColor: .orange) {
                    if snap.statsValid {
                        VStack(spacing: 6) {
                            SmartAttributeRow(id: "IO-1", name: "Session Bytes Read / Written", raw: "\(formatBytes(snap.sessionBytesRead)) Read / \(formatBytes(snap.sessionBytesWritten)) Written", status: "Active", isGood: true)
                            SmartAttributeRow(id: "IO-2", name: "Session Read / Write Operations", raw: "\(snap.operationsRead) R / \(snap.operationsWritten) W ops", status: "Active", isGood: true)
                            if snap.operationsRead > 0 || snap.operationsWritten > 0 {
                                let nominal = max(snap.avgReadLatencyMs, snap.avgWriteLatencyMs) < 50
                                SmartAttributeRow(id: "IO-3", name: "Average Driver I/O Latency", raw: snap.latencySummary,
                                                  status: nominal ? "Nominal" : "Elevated", isGood: nominal)
                            } else {
                                Text("Driver latency unavailable").foregroundColor(.secondary)
                            }
                            SmartAttributeRow(id: "IO-4", name: "Kernel Driver Read / Write Errors", raw: "\(snap.errorsRead) Read / \(snap.errorsWritten) Write", status: (snap.errorsRead + snap.errorsWritten) == 0 ? "0 Errors" : "ALERT", isGood: (snap.errorsRead + snap.errorsWritten) == 0)
                            SmartAttributeRow(id: "IO-5", name: "Kernel Driver Read / Write Retries", raw: "\(snap.retriesRead) Read / \(snap.retriesWritten) Write", status: "\(snap.retriesRead + snap.retriesWritten)", isGood: (snap.retriesRead + snap.retriesWritten) == 0)
                        }
                    } else {
                        Text("Kernel block storage driver statistics unavailable for this device.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                SettingsCard(title: "Bus & PHY Signal Integrity (USB / PCIe / Thunderbolt)", icon: "cable.connector.horizontal", iconColor: .purple) {
                    VStack(spacing: 6) {
                        SmartAttributeRow(id: "PHY-1", name: "Physical Layer / Port CRC Errors", raw: "\(snap.busErrorCount) error packets", status: snap.busErrorCount == 0 ? "0 Errors" : "\(snap.busErrorCount) ERR", isGood: snap.busErrorCount == 0)
                        SmartAttributeRow(id: "PHY-2", name: "Bus / Port Recovery Resets", raw: "\(snap.busResetCount) link recovery resets", status: snap.busResetCount == 0 ? "0 Resets" : "\(snap.busResetCount) WARN", isGood: snap.busResetCount == 0)
                    }
                }
                if !snap.damagedExtents.isEmpty {
                    SettingsCard(title: "Pinpointed Bad Extents (Physical LBA Mapping)", icon: "exclamationmark.triangle.fill", iconColor: .red) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(snap.damagedExtents) { ext in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ext.filePath)
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundColor(.red)
                                            .lineLimit(1)
                                        Text("Logical Offset: \(ext.logicalOffset) • Physical LBA: 0x\(String(ext.physicalLbaOffset, radix: 16, uppercase: true)) • Size: \(formatBytes(ext.contiguousBytes))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("CORRUPTED")
                                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(.red)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.red.opacity(0.12)))
                                }
                                .padding(.vertical, 2)
                                if ext.id != snap.damagedExtents.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
    }
}
