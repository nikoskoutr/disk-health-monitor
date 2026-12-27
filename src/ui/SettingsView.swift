// ============================================================================
// File: SettingsView.swift
// Module: Layer 4 (Presentation / Settings UI)
// Purpose: Multi-tab macOS settings container hosting the 7 modular configuration
//          and inspection views with custom native toolbar navigation.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

// MARK: - Native macOS Settings Window Container (Cmd+,)

/// Primary Settings window container hosting 7 modular preference tabs.
/// Intentionally avoids observing `DiskHealthMonitor.shared` at root so background
/// telemetry ticks only re-diff telemetry tabs rather than non-telemetry preference tabs.
struct SettingsView: View {
    @ObservedObject var configMgr = ConfigManager.shared
    @ObservedObject var viewModel: SettingsViewModel

    private let tabs: [(tag: Int, title: String, icon: String)] = [
        (0, "General", "gearshape.fill"),
        (1, "Thresholds", "slider.horizontal.3"),
        (2, "Notifications", "bell.badge.fill"),
        (6, "Automation", "bolt.shield.fill"),
        (3, "S.M.A.R.T.", "cpu.fill"),
        (4, "Statistics", "chart.bar.xaxis"),
        (5, "Diagnostics", "wrench.and.screwdriver.fill")
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Custom Native-Style Toolbar Tab Switcher (avoids macOS NSTabView label squishing)
            HStack(spacing: 6) {
                ForEach(Array(tabs.enumerated()), id: \.element.tag) { index, tab in
                    let isSelected = (viewModel.selectedTab == tab.tag)
                    let shortcutKey = KeyEquivalent(Character("\(index + 1)"))
                    Button(action: {
                        viewModel.selectedTab = tab.tag
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundColor(isSelected ? .white : .primary)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(shortcutKey, modifiers: [.command])
                    .accessibilityLabel("\(tab.title) Tab")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            // Active Tab Content
            Group {
                switch viewModel.selectedTab {
                case 0:
                    GeneralSettingsTab(configMgr: configMgr, viewModel: viewModel)
                case 1:
                    ThresholdsSettingsTab(configMgr: configMgr, viewModel: viewModel)
                case 2:
                    NotificationsSettingsTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                case 6:
                    AutomationRulesTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                case 3:
                    SmartInspectorTab(monitor: DiskHealthMonitor.shared)
                case 4:
                    StatisticsAndInsightsTab(monitor: DiskHealthMonitor.shared, configMgr: configMgr, viewModel: viewModel)
                default:
                    DiagnosticsAndExportTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 820, height: 700)
        // Keep selection changes visible even when neither inspection tab is mounted.
        .onReceive(DiskHealthMonitor.shared.$publishedSnapshot.removeDuplicates {
            $0?.driveKey == $1?.driveKey && $0?.mountPoint == $1?.mountPoint && $0?.isMounted == $1?.isMounted
        }.dropFirst()) { _ in
            viewModel.resetDriveInspections()
        }
    }
}
