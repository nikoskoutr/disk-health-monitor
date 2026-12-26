// ============================================================================
// File: NotificationsSettingsTab.swift
// Module: Layer 4 (Presentation / Settings Tabs)
// Purpose: Notification preferences tab configuring macOS banners, sound alerts,
//          Telegram bot credentials, Webhook endpoints, and custom alert scripts.
// Concurrency: Main thread (@MainActor / SwiftUI view graph).
// ============================================================================

import SwiftUI
import AppKit

/// Preference tab managing alerting channels (macOS notifications, Telegram, Webhooks, Scripts).
struct NotificationsSettingsTab: View {
    @ObservedObject var configMgr: ConfigManager
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var monitor: DiskHealthMonitor

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard(title: "macOS Notification Center", icon: "bell.badge.fill", iconColor: .red) {
                    SettingsRow(
                        title: "Enable Desktop Alert Banners",
                        subtitle: "Deliver native macOS alerts when drive health transitions to Warning, Critical, or Recovered."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.enableNativeNotifications },
                            set: { val in viewModel.commitConfigAsync { $0.enableNativeNotifications = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow(
                        title: "Audible System Beep on Critical Faults",
                        subtitle: "Play a native macOS alert sound immediately when a Critical hardware or thermal fault occurs."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.enableCriticalSoundAlert },
                            set: { val in viewModel.commitConfigAsync { $0.enableCriticalSoundAlert = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow(
                        title: "Alert Repeat Cooldown",
                        subtitle: "Minimum interval before re-sending the same persistent issue alert."
                    ) {
                        Picker("", selection: Binding(
                            get: { configMgr.config.alertCooldownSeconds },
                            set: { val in viewModel.commitConfigAsync { $0.alertCooldownSeconds = val } }
                        )) {
                            Text("15 Minutes").tag(TimeInterval(900))
                            Text("30 Minutes").tag(TimeInterval(1800))
                            Text("1 Hour (Default)").tag(TimeInterval(3600))
                            Text("4 Hours").tag(TimeInterval(14400))
                            Text("12 Hours").tag(TimeInterval(43200))
                            Text("24 Hours").tag(TimeInterval(86400))
                        }
                        .labelsHidden()
                        .frame(width: 180)
                    }

                    Divider()

                    SettingsRow(
                        title: "Redact Serial Numbers in External Alerts",
                        subtitle: "Mask hardware serial numbers in Telegram, Webhook, and OpenMetrics /status.json payloads."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { configMgr.config.redactSerialsInExternalAlerts },
                            set: { val in viewModel.commitConfigAsync { $0.redactSerialsInExternalAlerts = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                SettingsCard(title: "Prometheus & OpenMetrics Server", icon: "server.rack", iconColor: .orange) {
                    SettingsRow(
                        title: "Enable OpenMetrics HTTP Server",
                        subtitle: "Expose live disk telemetry for Prometheus, Grafana, and homelab monitoring tools (dual-stack loopback by default)."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { viewModel.metricsServerEnabled },
                            set: { val in
                                viewModel.updateMetricsServer(enabled: val, portString: viewModel.metricsServerPortString)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    if viewModel.metricsServerEnabled {
                        Divider()

                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bind Address & Port")
                                    .font(.system(size: 13, weight: .medium))
                                Text("Use 'loopback' for 127.0.0.1/::1; non-loopback requires Bearer token")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 205, alignment: .leading)

                            HStack(spacing: 8) {
                                TextField("loopback", text: $viewModel.metricsServerBindAddress)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)
                                    .font(.system(size: 12, design: .monospaced))

                                TextField("9102", text: $viewModel.metricsServerPortString)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 72)
                                    .font(.system(size: 12, design: .monospaced))
                                    .onSubmit {
                                        viewModel.updateMetricsServer(enabled: viewModel.metricsServerEnabled, portString: viewModel.metricsServerPortString)
                                    }

                                Button("Apply") {
                                    viewModel.updateMetricsServer(enabled: viewModel.metricsServerEnabled, portString: viewModel.metricsServerPortString)
                                }
                                .font(.system(size: 12))

                                Spacer()

                                Circle()
                                    .fill(viewModel.metricsServerRunning ? Color.green : Color.red)
                                    .frame(width: 8, height: 8)
                                Text(viewModel.metricsServerRunning ? "Listening" : "Stopped")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(viewModel.metricsServerRunning ? .green : .red)
                            }
                        }

                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bearer Auth Token (Optional)")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("Required if binding non-loopback; /healthz stays unauthenticated")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 205, alignment: .leading)

                            HStack(spacing: 6) {
                                if viewModel.showMetricsAuthToken {
                                    TextField("Optional Bearer token", text: $viewModel.metricsServerAuthToken)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                } else {
                                    SecureField("Optional Bearer token", text: $viewModel.metricsServerAuthToken)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                }
                                Button(action: { viewModel.showMetricsAuthToken.toggle() }) {
                                    Image(systemName: viewModel.showMetricsAuthToken ? "eye.slash.fill" : "eye.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        if let err = viewModel.metricsServerError, !err.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text(err)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.red)
                                Spacer()
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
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

                SettingsCard(title: "Telegram Bot Integration", icon: "paperplane.fill", iconColor: .blue) {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Telegram Bot Token")
                                .font(.system(size: 13, weight: .medium))
                            Text(configMgr.config.useKeychainStorage ? "Protected in macOS Keychain" : "Stored in .env / .secrets.json (0600)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 175, alignment: .leading)

                        HStack(spacing: 6) {
                            if viewModel.showToken {
                                TextField("123456789:ABCDEF...", text: Binding(
                                    get: { viewModel.botToken },
                                    set: { val in viewModel.updateBotToken(val) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            } else {
                                SecureField("Enter Bot Token from @BotFather", text: Binding(
                                    get: { viewModel.botToken },
                                    set: { val in viewModel.updateBotToken(val) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            }

                            Button(action: { viewModel.showToken.toggle() }) {
                                Image(systemName: viewModel.showToken ? "eye.slash.fill" : "eye.fill")
                                    .foregroundColor(.secondary)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.borderless)
                            .help(viewModel.showToken ? "Hide Bot Token" : "Reveal Bot Token")
                        }
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Telegram Chat ID")
                                .font(.system(size: 13, weight: .medium))
                            Text("Target user or channel ID")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 175, alignment: .leading)

                        TextField("e.g. 123456789 or -100...", text: Binding(
                            get: { viewModel.telegramChatIdText },
                            set: { val in viewModel.updateTelegramChatId(val) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    }

                    Divider()

                    SettingsRow(
                        title: "Consolidated Daily Fleet Digest",
                        subtitle: "Send one daily fleet summary across Telegram, Webhook, and Alert Script at the chosen local hour."
                    ) {
                        HStack(spacing: 8) {
                            Picker("", selection: Binding(
                                get: { configMgr.config.dailyDigestHour },
                                set: { val in viewModel.commitConfigAsync { $0.dailyDigestHour = val } }
                            )) {
                                ForEach(0..<24, id: \.self) { hr in
                                    Text(String(format: "%02d:00", hr)).tag(hr)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 85)

                            Toggle("", isOn: Binding(
                                get: { monitor.publishedDailySummaryEnabled },
                                set: { val in monitor.setDailySummaryEnabledAsync(val) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }

                    Divider()

                    SettingsRow(
                        title: "Verify Telegram Delivery",
                        subtitle: "Send an immediate test notification to confirm your Bot Token and Chat ID."
                    ) {
                        Button(action: { viewModel.runTelegramTest() }) {
                            HStack(spacing: 6) {
                                if viewModel.isTestingTelegram {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "paperplane.fill")
                                }
                                Text("Send Test Message")
                            }
                            .padding(.horizontal, 4)
                        }
                        .disabled(viewModel.isTestingTelegram || viewModel.botToken.isEmpty || (viewModel.telegramChatIdText.isEmpty && configMgr.resolvedTelegramChatId.isEmpty))
                    }

                    if let result = viewModel.testResult {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: viewModel.testSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(viewModel.testSuccess ? .green : .red)
                            Text(result)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(viewModel.testSuccess ? .primary : .red)
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill((viewModel.testSuccess ? Color.green : Color.red).opacity(0.12))
                        )
                    }
                }

                SettingsCard(title: "Webhook & Custom Script Automation", icon: "network", iconColor: .purple) {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Webhook Endpoint URL")
                                .font(.system(size: 13, weight: .medium))
                            Text(configMgr.config.useKeychainStorage ? "Protected in macOS Keychain" : "Discord, Slack, ntfy / .secrets.json")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 175, alignment: .leading)

                        HStack(spacing: 6) {
                            if viewModel.showWebhookUrl {
                                TextField("https://discord.com/api/webhooks/...", text: Binding(
                                    get: { viewModel.webhookUrl },
                                    set: { val in viewModel.updateWebhookUrl(val) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            } else {
                                SecureField("https://...", text: Binding(
                                    get: { viewModel.webhookUrl },
                                    set: { val in viewModel.updateWebhookUrl(val) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            }

                            Button(action: { viewModel.showWebhookUrl.toggle() }) {
                                Image(systemName: viewModel.showWebhookUrl ? "eye.slash.fill" : "eye.fill")
                                    .foregroundColor(.secondary)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.borderless)

                            Button(action: { viewModel.runWebhookTest() }) {
                                if viewModel.isTestingWebhook {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Test")
                                }
                            }
                            .disabled(viewModel.isTestingWebhook || viewModel.webhookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if let hookRes = viewModel.webhookTestResult {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: viewModel.webhookTestSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(viewModel.webhookTestSuccess ? .green : .red)
                            Text(hookRes)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(viewModel.webhookTestSuccess ? .primary : .red)
                                .lineLimit(2)
                            Spacer()
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill((viewModel.webhookTestSuccess ? Color.green : Color.red).opacity(0.12))
                        )
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Alert Hook Script Path")
                                .font(.system(size: 13, weight: .medium))
                            Text("Executed on alert / recovery")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 175, alignment: .leading)

                        HStack(spacing: 6) {
                            TextField("/usr/local/bin/on-disk-alert.sh", text: Binding(
                                get: { viewModel.alertScriptPathText },
                                set: { val in viewModel.updateAlertScriptPath(val) }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                            Button("Browse...") {
                                viewModel.browseAlertScriptAction()
                            }

                            Button(action: { viewModel.runAlertScriptTest() }) {
                                if viewModel.isTestingAlertScript {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Test")
                                }
                            }
                            .disabled(viewModel.isTestingAlertScript || viewModel.alertScriptPathText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if let scriptRes = viewModel.alertScriptTestResult {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: viewModel.alertScriptTestSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(viewModel.alertScriptTestSuccess ? .green : .red)
                            Text(scriptRes)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(viewModel.alertScriptTestSuccess ? .primary : .red)
                                .lineLimit(3)
                            Spacer()
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill((viewModel.alertScriptTestSuccess ? Color.green : Color.red).opacity(0.12))
                        )
                    }
                }
            }
            .padding(8)
        }
        .onAppear {
            viewModel.syncEditableFieldsFromConfig()
        }
        .onDisappear {
            viewModel.flushPendingTextFieldCommitsAsync()
        }
    }
}
