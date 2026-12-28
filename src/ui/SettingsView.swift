// ============================================================================
// File: SettingsView.swift
// Module: Layer 4 (Presentation / Settings UI)
// Purpose: Five destinations hosting the seven modular configuration
//          and inspection views with custom native toolbar navigation.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

enum SettingsDestination: String, CaseIterable {
    case overview = "Overview", health = "Health", diagnostics = "Diagnostics"
    case automation = "Automation", settings = "Settings"

    var icon: String {
        switch self {
        case .overview: return "rectangle.grid.2x2.fill"
        case .health: return "heart.text.square.fill"
        case .diagnostics: return "wrench.and.screwdriver.fill"
        case .automation: return "bolt.shield.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var sections: [SettingsSection] {
        SettingsSection.allCases.filter { $0.destination == self }
    }
}

// The first section in each group is the destination's keyboard default.
enum SettingsSection: String, CaseIterable {
    case overview = "Overview"
    case smart = "SMART", statistics = "History", advice = "Advice"
    case tools = "Tools", blockers = "Open File Blockers"
    case rules = "Rules", notifications = "Notifications"
    case general = "General", thresholds = "Thresholds"

    var destination: SettingsDestination {
        switch self {
        case .overview: return .overview
        case .smart, .statistics, .advice: return .health
        case .tools, .blockers: return .diagnostics
        case .rules, .notifications: return .automation
        case .general, .thresholds: return .settings
        }
    }
}

// MARK: - Native macOS Settings Window Container (Cmd+,)

/// Primary Settings window container hosting seven feature views.
/// Intentionally avoids observing `DiskHealthMonitor.shared` at root so background
/// telemetry ticks only re-diff telemetry tabs rather than non-telemetry preference tabs.
struct SettingsView: View {
    @ObservedObject var configMgr = ConfigManager.shared
    @ObservedObject var viewModel: SettingsViewModel
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @FocusState private var focusedDestination: SettingsDestination?

    var body: some View {
        VStack(spacing: 0) {
            // Custom Native-Style Toolbar Tab Switcher (avoids macOS NSTabView label squishing)
            HStack(spacing: 6) {
                ForEach(Array(SettingsDestination.allCases.enumerated()), id: \.element) { index, tab in
                    let isSelected = (viewModel.section.destination == tab)
                    let shortcutKey = KeyEquivalent(Character("\(index + 1)"))
                    Button(action: {
                        viewModel.section = tab.sections[0]
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(tab.rawValue)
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
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(colorSchemeContrast == .increased ? 0.35 : 0.0), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(shortcutKey, modifiers: [.command])
                    .accessibilityLabel("\(tab.rawValue) Tab")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            let destination = viewModel.section.destination
            if destination != .overview {
                Picker(destination.rawValue, selection: $viewModel.section) {
                    ForEach(destination.sections, id: \.self) { section in
                        Text(section.rawValue).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)
                .padding(.top, 10)
                .focused($focusedDestination, equals: destination)
                .task(id: viewModel.section) {
                    await Task.yield()
                    if !Task.isCancelled { focusedDestination = destination }
                }
            }

            // Active Tab Content
            Group {
                switch viewModel.section {
                case .overview:
                    OverviewTab(monitor: DiskHealthMonitor.shared, configMgr: configMgr, viewModel: viewModel)
                case .general:
                    GeneralSettingsTab(configMgr: configMgr, viewModel: viewModel)
                case .thresholds:
                    ThresholdsSettingsTab(configMgr: configMgr, viewModel: viewModel)
                case .notifications:
                    NotificationsSettingsTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                case .rules:
                    AutomationRulesTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                case .smart, .statistics, .advice:
                    HealthView(monitor: DiskHealthMonitor.shared, viewModel: viewModel)
                case .tools, .blockers:
                    DiagnosticsAndExportTab(configMgr: configMgr, viewModel: viewModel, monitor: DiskHealthMonitor.shared)
                        .id(viewModel.section)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 820, height: 700)
        // Keep selection changes visible even when neither inspection tab is mounted.
        .onReceive(DiskHealthMonitor.shared.$publishedSnapshot.removeDuplicates {
            $0?.driveKey == $1?.driveKey &&
            $0?.mountPoint == $1?.mountPoint &&
            $0?.isMounted == $1?.isMounted &&
            $0?.isControllerUnresponsive == $1?.isControllerUnresponsive &&
            $0?.identityUnresolved == $1?.identityUnresolved
        }.dropFirst()) { _ in
            viewModel.resetDriveInspections()
        }
    }
}

/// All Health sections follow the same selection, including changes made from the status menu.
private struct HealthView: View {
    @ObservedObject var monitor: DiskHealthMonitor
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        VStack(spacing: 8) {
            if let fleet = monitor.publishedMultiSnapshot, fleet.disks.count > 1 {
                DriveSelectorPicker(label: "Drive", disks: fleet.disks, monitor: monitor)
            }
            if let disk = monitor.publishedSnapshot {
                if viewModel.section == .smart {
                    SmartInspectorTab(snap: disk)
                } else {
                    StatisticsAndInsightsTab(monitor: monitor, viewModel: viewModel, disk: disk)
                }
            } else {
                Text(monitor.publishedMultiSnapshot == nil ? "Waiting for telemetry…" : "No monitored drives")
            }
        }
        .padding(.horizontal, 4)
    }
}
