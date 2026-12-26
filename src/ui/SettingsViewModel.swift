// ============================================================================
// File: SettingsViewModel.swift
// Module: Layer 4 (Presentation / Settings UI)
// Purpose: Observable view model coordinating two-way SwiftUI state bindings,
//          launchd plist generation, alert testing, and ephemeral window lifecycle.
// Concurrency: Main thread (@MainActor / ObservableObject); debounced async sync.
// ============================================================================

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Darwin

// MARK: - Native macOS Settings Window Controller & ViewModel (Cmd+,)

/// Coordinates user settings state, credential changes, and hardware actions.
final class SettingsViewModel: ObservableObject {
    @Published var selectedTab: Int = 0
    @Published var availableDisks: [(id: String, name: String)] = []
    @Published var launchAgentInstalled: Bool = false
    @Published var isUpdatingLaunchAgent: Bool = false
    @Published var botToken: String = ""
    @Published var showToken: Bool = false
    @Published var telegramChatIdText: String = ""
    @Published var alertScriptPathText: String = ""
    @Published var webhookUrl: String = ""
    @Published var showWebhookUrl: Bool = false
    @Published var isResettingBaselines: Bool = false
    @Published var isTestingTelegram: Bool = false
    @Published var testResult: String? = nil
    @Published var testSuccess: Bool = false
    @Published var isTestingWebhook: Bool = false
    @Published var webhookTestResult: String? = nil
    @Published var webhookTestSuccess: Bool = false
    @Published var isTestingAlertScript: Bool = false
    @Published var alertScriptTestResult: String? = nil
    @Published var alertScriptTestSuccess: Bool = false
    @Published var isRunningSurfaceScan: Bool = false
    @Published var selectedSurfaceScanMode: DiskHealthMonitor.SurfaceScanMode = .quick
    @Published var surfaceScanProgress: DiskHealthMonitor.SurfaceScanProgress? = nil
    @Published var surfaceScanCancelToken: DiskHealthMonitor.SurfaceScanCancellationToken? = nil
    @Published var lastSurfaceScanSummary: String? = nil
    @Published var lastSurfaceScanOk: Bool = true
    @Published var isVerifyingVolumeInSettings: Bool = false
    @Published var diagnosticsStatusMsg: String? = nil
    @Published var keychainState: KeychainIntegrationState = SecretStore.shared.keychainState
    @Published var isOnboardingKeychain: Bool = false
    @Published var keychainStatusMessage: String? = nil
    @Published var keychainStatusIsError: Bool = false

    // Automation Rules Tab State (avoiding @State macro plugin requirement)
    @Published var isEditingAutomationRule: Bool = false
    @Published var draftAutomationRule: ActionRule = ActionRule(name: "Custom Disk Action Rule")
    @Published var editingAutomationRuleId: String? = nil
    @Published var simulationBannerText: String? = nil
    @Published var simulationBannerStatus: ActionExecutionStatus = .dryRun
    @Published var isSamplingIoProcesses: Bool = false
    @Published var topIoCulprits: [ProcessIoCulprit] = []

    // Prometheus / OpenMetrics Server (METRICS-01)
    @Published var metricsServerEnabled: Bool = ConfigManager.shared.currentConfig.metricsServerEnabled
    @Published var metricsServerPortString: String = String(ConfigManager.shared.currentConfig.metricsServerPort)

    // APFS Local Snapshots (APFS-02)
    @Published var apfsSnapshots: [ApfsSnapshotInfo] = []
    @Published var apfsSnapshotsMount: String = "/"
    @Published var isLoadingSnapshots: Bool = false
    @Published var snapshotThinningStatus: String? = nil

    // Open File Blocker Inspector (DA-01)
    @Published var openFileBlockers: [OpenFileBlocker] = []
    @Published var inspectingBlockerTarget: String? = nil
    @Published var unmountStatusMessage: String? = nil
    @Published var unmountStatusIsError: Bool = false
    @Published var isUnmountingVolume: Bool = false
    @Published var isLoadingBlockers: Bool = false

    private var snapshotRequestGen: Int = 0
    private var blockerRequestGen: Int = 0
    private let configCommitQueue = DispatchQueue(label: "io.github.disk-health-monitor.settings-commit", qos: .userInitiated)
    private var pendingSliderWorkItem: DispatchWorkItem?
    private var chatIdSaveWorkItem: DispatchWorkItem?
    private var alertScriptSaveWorkItem: DispatchWorkItem?

    init() {
        applyConfigFieldsOnMain()
    }

    private func applyConfigFieldsOnMain() {
        let cfg = ConfigManager.shared.currentConfig
        self.botToken = ConfigManager.shared.resolvedTelegramBotToken
        self.webhookUrl = ConfigManager.shared.resolvedWebhookUrl
        self.telegramChatIdText = cfg.telegramChatId.isEmpty ? ConfigManager.shared.resolvedTelegramChatId : cfg.telegramChatId
        self.alertScriptPathText = cfg.alertScriptPath
        self.metricsServerEnabled = cfg.metricsServerEnabled
        self.metricsServerPortString = String(cfg.metricsServerPort)
        self.keychainState = SecretStore.shared.keychainState
    }

    /// Synchronizes editable text fields after any queued async config commits finish on `configCommitQueue`.
    func syncEditableFieldsFromConfig() {
        configCommitQueue.async { [weak self] in
            DispatchQueue.main.async {
                self?.applyConfigFieldsOnMain()
            }
        }
    }

    /// Applies slider edits to in-memory config immediately for smooth dragging and debounces disk persistence off main thread.
    func scheduleDebouncedConfigUpdate(_ updater: @escaping (inout DiskHealthConfig) -> Void) {
        ConfigManager.shared.updateConfig(persist: false, updater)
        debounceLock.lock()
        pendingSliderWorkItem?.cancel()
        var workRef: DispatchWorkItem?
        let work = DispatchWorkItem { [weak self] in
            ConfigManager.shared.persistCurrentConfig()
            guard let self else { return }
            self.debounceLock.lock()
            if self.pendingSliderWorkItem === workRef {
                self.pendingSliderWorkItem = nil
            }
            self.debounceLock.unlock()
        }
        workRef = work
        pendingSliderWorkItem = work
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func updateTelegramChatId(_ newValue: String) {
        self.telegramChatIdText = newValue
        debounceLock.lock()
        chatIdSaveWorkItem?.cancel()
        var workRef: DispatchWorkItem?
        let work = DispatchWorkItem { [weak self] in
            ConfigManager.shared.updateConfig { $0.telegramChatId = newValue }
            guard let self else { return }
            self.debounceLock.lock()
            if self.chatIdSaveWorkItem === workRef {
                self.chatIdSaveWorkItem = nil
            }
            self.debounceLock.unlock()
        }
        workRef = work
        chatIdSaveWorkItem = work
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func updateAlertScriptPath(_ newValue: String) {
        self.alertScriptPathText = newValue
        debounceLock.lock()
        alertScriptSaveWorkItem?.cancel()
        var workRef: DispatchWorkItem?
        let work = DispatchWorkItem { [weak self] in
            ConfigManager.shared.updateConfig { $0.alertScriptPath = newValue }
            guard let self else { return }
            self.debounceLock.lock()
            if self.alertScriptSaveWorkItem === workRef {
                self.alertScriptSaveWorkItem = nil
            }
            self.debounceLock.unlock()
        }
        workRef = work
        alertScriptSaveWorkItem = work
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func cancelAllPendingDebouncedSaves() {
        debounceLock.lock()
        pendingSliderWorkItem?.cancel()
        pendingSliderWorkItem = nil
        chatIdSaveWorkItem?.cancel()
        chatIdSaveWorkItem = nil
        alertScriptSaveWorkItem?.cancel()
        alertScriptSaveWorkItem = nil
        tokenSaveWorkItem?.cancel()
        tokenSaveWorkItem = nil
        webhookSaveWorkItem?.cancel()
        webhookSaveWorkItem = nil
        debounceLock.unlock()
    }

    func flushPendingTextFieldCommitsAsync() {
        let chatVal = self.telegramChatIdText
        let scriptVal = self.alertScriptPathText
        let tokVal = self.botToken
        let hookVal = self.webhookUrl

        debounceLock.lock()
        let hadSlider = (pendingSliderWorkItem != nil)
        pendingSliderWorkItem?.cancel()
        pendingSliderWorkItem = nil
        let hadChat = (chatIdSaveWorkItem != nil)
        chatIdSaveWorkItem?.cancel()
        chatIdSaveWorkItem = nil
        let hadScript = (alertScriptSaveWorkItem != nil)
        alertScriptSaveWorkItem?.cancel()
        alertScriptSaveWorkItem = nil
        let hadToken = (tokenSaveWorkItem != nil)
        tokenSaveWorkItem?.cancel()
        tokenSaveWorkItem = nil
        let hadWebhook = (webhookSaveWorkItem != nil)
        webhookSaveWorkItem?.cancel()
        webhookSaveWorkItem = nil
        debounceLock.unlock()

        guard hadSlider || hadChat || hadScript || hadToken || hadWebhook else { return }
        configCommitQueue.async {
            if hadSlider {
                ConfigManager.shared.persistCurrentConfig()
            }
            if hadChat {
                ConfigManager.shared.updateConfig { $0.telegramChatId = chatVal }
            }
            if hadScript {
                ConfigManager.shared.updateConfig { $0.alertScriptPath = scriptVal }
            }
            if hadToken {
                self.persistBotTokenSerialized(tokVal)
            }
            if hadWebhook {
                self.persistWebhookUrlSerialized(hookVal)
            }
        }
    }

    func checkLaunchAgent() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundleId = Bundle.main.bundleIdentifier ?? "io.github.disk-health-monitor"
        let plistPath = "\(home)/Library/LaunchAgents/\(bundleId).plist"
        launchAgentInstalled = FileManager.default.fileExists(atPath: plistPath)
    }

    func toggleLaunchAgent() {
        guard !isUpdatingLaunchAgent else { return }
        isUpdatingLaunchAgent = true
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundleId = Bundle.main.bundleIdentifier ?? "io.github.disk-health-monitor"
        let agentsDir = "\(home)/Library/LaunchAgents"
        let plistPath = "\(agentsDir)/\(bundleId).plist"
        let binaryPath = Bundle.main.executableURL?.resolvingSymlinksInPath().path
            ?? Bundle.main.executablePath
            ?? "/Applications/DiskHealthMonitor.app/Contents/MacOS/DiskHealthMonitor"
        let logsDir = ConfigManager.shared.logsDir
        let isCurrentlyInstalled = launchAgentInstalled

        DispatchQueue.global(qos: .userInitiated).async {
            // Only mask SIGTERM during `launchctl bootout` so uninstalling a launchd-spawned instance does not self-terminate.
            func runBootoutWithSigTermGuard() {
                let prevSigTerm = signal(SIGTERM, SIG_IGN)
                defer {
                    let prevPtr = unsafeBitCast(prevSigTerm, to: UnsafeRawPointer?.self)
                    let ignPtr = unsafeBitCast(SIG_IGN, to: UnsafeRawPointer?.self)
                    let errPtr = unsafeBitCast(SIG_ERR, to: UnsafeRawPointer?.self)
                    if prevPtr != ignPtr && prevPtr != errPtr {
                        signal(SIGTERM, prevSigTerm)
                    } else {
                        signal(SIGTERM, SIG_DFL)
                    }
                }
                _ = SubprocessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", "gui/\(getuid())/\(bundleId)"],
                    timeoutSeconds: 10.0
                )
            }

            if isCurrentlyInstalled {
                runBootoutWithSigTermGuard()
                try? FileManager.default.removeItem(atPath: plistPath)
            } else {
                try? FileManager.default.createDirectory(atPath: agentsDir, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
                let plistDict = SettingsViewModel.makeLaunchAgentPlistDict(bundleId: bundleId, binaryPath: binaryPath, logsDir: logsDir)
                guard let plistData = try? PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0),
                      AtomicFileWriter.writeRestricted(data: plistData, toPath: plistPath, permissions: 0o600) else {
                    ConfigManager.shared.log("Failed to write LaunchAgent plist at \(plistPath)")
                    DispatchQueue.main.async {
                        self.checkLaunchAgent()
                        self.isUpdatingLaunchAgent = false
                    }
                    return
                }
                // Ensure any stale registration is unloaded before bootstrapping
                runBootoutWithSigTermGuard()
                let bootRes = SubprocessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootstrap", "gui/\(getuid())", plistPath],
                    timeoutSeconds: 10.0
                )
                if !bootRes.isSuccess {
                    ConfigManager.shared.log("launchctl bootstrap failed (exit \(bootRes.exitCode)): \(bootRes.combinedOutput)")
                    try? FileManager.default.removeItem(atPath: plistPath)
                }
            }
            DispatchQueue.main.async {
                self.checkLaunchAgent()
                self.isUpdatingLaunchAgent = false
            }
        }
    }

    func refreshDiskList() {
        DispatchQueue.global(qos: .userInitiated).async {
            var items: [(id: String, name: String)] = []
            let devices = IOKitTelemetryProvider.shared.listAllDevices(maxCount: 32)
            for d in devices where d.found && !DiskHealthMonitor.isVirtualDiskMetrics(d) {
                let prod = cStringToSwift(d.productName)
                let vendor = cStringToSwift(d.vendorName)
                let bsd = cStringToSwift(d.bsdName)
                let bus = cStringToSwift(d.interconnectType)
                let label = "\(vendor.isEmpty ? "" : vendor + " ")\(prod) (\(bsd), \(bus))"
                items.append((id: bsd, name: label))
            }

            let mounts = IOKitTelemetryProvider.shared.listLocalMountedVolumes()
            for m in mounts {
                items.append((id: m.path, name: "📂 \(m.displayName) (\(m.path))"))
            }

            let cfg = ConfigManager.shared.currentConfig
            if let customVol = cfg.targetVolumePath, !customVol.isEmpty,
               !items.contains(where: { $0.id == customVol }) {
                items.append((id: customVol, name: "📌 Configured Volume (\(customVol))"))
            }
            if let customDev = cfg.targetDeviceQuery, !customDev.isEmpty,
               !items.contains(where: { $0.id == customDev }) {
                items.append((id: customDev, name: "📌 Configured Device (\(customDev))"))
            }
            DispatchQueue.main.async {
                self.availableDisks = items
            }
        }
    }

    func isTargetSelected(_ id: String) -> Bool {
        let cfg = ConfigManager.shared.currentConfig
        if cfg.monitorAllDisks { return true }
        if cfg.monitoredTargets.contains(id) { return true }
        if cfg.targetVolumePath == id || cfg.targetDeviceQuery == id { return true }
        return false
    }

    func toggleDiskSelection(_ id: String) {
        configCommitQueue.async {
            ConfigManager.shared.toggleTargetInMonitoredList(id)
        }
    }

    private let debounceLock = NSLock()
    private var tokenSaveWorkItem: DispatchWorkItem?

    func updateBotToken(_ newValue: String) {
        self.botToken = newValue
        debounceLock.lock()
        tokenSaveWorkItem?.cancel()
        var workRef: DispatchWorkItem?
        let work = DispatchWorkItem { [weak self] in
            self?.persistBotTokenSerialized(newValue)
            guard let self else { return }
            self.debounceLock.lock()
            if self.tokenSaveWorkItem === workRef {
                self.tokenSaveWorkItem = nil
            }
            self.debounceLock.unlock()
        }
        workRef = work
        tokenSaveWorkItem = work
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func persistBotTokenSerialized(_ val: String) {
        if val.isEmpty {
            _ = SecretStore.shared.deleteSecret(forKey: "telegramBotToken", allowInteractiveKeychain: false)
            ConfigManager.shared.updateConfig { $0.telegramBotToken = "" }
        } else {
            _ = SecretStore.shared.setSecret(val, forKey: "telegramBotToken", allowInteractiveKeychain: false)
            ConfigManager.shared.updateConfig { $0.telegramBotToken = "REDACTED_IN_KEYCHAIN" }
        }
    }

    func commitBotTokenNow(_ val: String) {
        debounceLock.lock()
        tokenSaveWorkItem?.cancel()
        tokenSaveWorkItem = nil
        debounceLock.unlock()

        configCommitQueue.sync {
            persistBotTokenSerialized(val)
        }
    }

    private var webhookSaveWorkItem: DispatchWorkItem?

    func updateWebhookUrl(_ newValue: String) {
        self.webhookUrl = newValue
        debounceLock.lock()
        webhookSaveWorkItem?.cancel()
        var workRef: DispatchWorkItem?
        let work = DispatchWorkItem { [weak self] in
            self?.persistWebhookUrlSerialized(newValue)
            guard let self else { return }
            self.debounceLock.lock()
            if self.webhookSaveWorkItem === workRef {
                self.webhookSaveWorkItem = nil
            }
            self.debounceLock.unlock()
        }
        workRef = work
        webhookSaveWorkItem = work
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func persistWebhookUrlSerialized(_ val: String) {
        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            _ = SecretStore.shared.deleteSecret(forKey: "webhookUrl", allowInteractiveKeychain: false)
            ConfigManager.shared.updateConfig { $0.webhookUrl = "" }
        } else {
            _ = SecretStore.shared.setSecret(trimmed, forKey: "webhookUrl", allowInteractiveKeychain: false)
            ConfigManager.shared.updateConfig { $0.webhookUrl = "REDACTED_IN_KEYCHAIN" }
        }
    }

    func commitWebhookUrlNow(_ val: String) {
        debounceLock.lock()
        webhookSaveWorkItem?.cancel()
        webhookSaveWorkItem = nil
        debounceLock.unlock()

        configCommitQueue.sync {
            persistWebhookUrlSerialized(val)
        }
    }

    func onboardCredentialsToKeychainAction() {
        guard !isOnboardingKeychain else { return }
        isOnboardingKeychain = true
        keychainStatusMessage = nil

        let currentBotToken = self.botToken
        let currentWebhook = self.webhookUrl.trimmingCharacters(in: .whitespacesAndNewlines)

        configCommitQueue.async {
            self.persistBotTokenSerialized(currentBotToken)
            self.persistWebhookUrlSerialized(currentWebhook)
            // Hand off interactive Keychain modal off serial configCommitQueue so other config saves never stall
            DispatchQueue.global(qos: .userInitiated).async {
                let res = SecretStore.shared.onboardOrUnlockKeychainInteractive(secretsToStore: [
                    "telegramBotToken": currentBotToken,
                    "webhookUrl": currentWebhook
                ])
                DispatchQueue.main.async {
                    self.isOnboardingKeychain = false
                    self.keychainState = SecretStore.shared.keychainState
                    switch res {
                    case .success:
                        self.configCommitQueue.async {
                            ConfigManager.shared.updateConfig { $0.useKeychainStorage = true }
                        }
                        self.botToken = ConfigManager.shared.resolvedTelegramBotToken
                        self.webhookUrl = ConfigManager.shared.resolvedWebhookUrl
                        self.keychainStatusIsError = false
                        self.keychainStatusMessage = "macOS Keychain unlocked and credentials synchronized."
                    case .failure(let err):
                        self.configCommitQueue.async {
                            ConfigManager.shared.updateConfig { $0.useKeychainStorage = false }
                        }
                        self.keychainStatusIsError = true
                        self.keychainStatusMessage = err.localizedDescription
                    }
                }
            }
        }
    }

    func switchToLocalStorageOnlyAction() {
        SecretStore.shared.switchToLocalRestrictedStorageOnly()
        ConfigManager.shared.updateConfig { $0.useKeychainStorage = false }
        self.keychainState = SecretStore.shared.keychainState
        self.keychainStatusIsError = false
        self.keychainStatusMessage = "Using local restricted storage (.env / .secrets.json 0600). macOS Keychain prompts disabled."
    }

    func runSurfaceScanAction() {
        guard !isRunningSurfaceScan else { return }
        let mode = selectedSurfaceScanMode
        let token = DiskHealthMonitor.SurfaceScanCancellationToken()
        surfaceScanCancelToken = token
        isRunningSurfaceScan = true
        lastSurfaceScanSummary = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let res = DiskHealthMonitor.shared.runSurfaceReadScan(
                mode: mode,
                cancellationToken: token
            ) { prog in
                DispatchQueue.main.async {
                    self.surfaceScanProgress = prog
                }
            }
            DispatchQueue.main.async {
                self.isRunningSurfaceScan = false
                self.surfaceScanCancelToken = nil
                self.lastSurfaceScanOk = res.ok
                self.lastSurfaceScanSummary = res.summary
                DispatchQueue.global(qos: .utility).async {
                    _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: false, allowNotifications: false)
                }
            }
        }
    }

    func cancelSurfaceScanAction() {
        surfaceScanCancelToken?.cancel()
        lastSurfaceScanSummary = "Cancelling surface scan..."
    }

    func runVolumeVerificationAction() {
        guard !isVerifyingVolumeInSettings && !DiskHealthMonitor.shared.isVerifyingVolume else { return }
        isVerifyingVolumeInSettings = true
        diagnosticsStatusMsg = "Running diskutil verifyVolume on active target..."
        DispatchQueue.global(qos: .userInitiated).async {
            DiskHealthMonitor.shared.runVolumeVerification(sendTelegram: false) { _, summary in
                DispatchQueue.main.async {
                    self.isVerifyingVolumeInSettings = false
                    self.diagnosticsStatusMsg = "Volume Verification: \(summary)"
                }
            }
        }
    }

    func runTelegramTest() {
        isTestingTelegram = true
        testResult = nil
        let token = botToken
        let chatDraft = telegramChatIdText
        configCommitQueue.async {
            self.persistBotTokenSerialized(token)
            if !chatDraft.isEmpty {
                ConfigManager.shared.updateConfig { $0.telegramChatId = chatDraft }
            }
            let chatId = ConfigManager.shared.resolvedTelegramChatId
            TelegramNotifier.shared.sendTestMessage(token: token, chatId: chatId) { success, message in
                DispatchQueue.main.async {
                    self.isTestingTelegram = false
                    self.testSuccess = success
                    self.testResult = message
                }
            }
        }
    }

    func runWebhookTest() {
        isTestingWebhook = true
        webhookTestResult = nil
        let targetUrl = webhookUrl
        configCommitQueue.async {
            self.persistWebhookUrlSerialized(targetUrl)
            WebhookNotifier.shared.sendTestWebhook(webhookUrl: targetUrl) { success, message in
                DispatchQueue.main.async {
                    self.isTestingWebhook = false
                    self.webhookTestSuccess = success
                    self.webhookTestResult = message
                }
            }
        }
    }

    func browseAlertScriptAction() {
        let panel = NSOpenPanel()
        panel.title = "Select Executable Alert Script"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            alertScriptPathText = url.path
            configCommitQueue.async {
                ConfigManager.shared.updateConfig { $0.alertScriptPath = url.path }
            }
        }
    }

    func runAlertScriptTest() {
        isTestingAlertScript = true
        alertScriptTestResult = nil
        let scriptDraft = alertScriptPathText
        configCommitQueue.async {
            ConfigManager.shared.updateConfig { $0.alertScriptPath = scriptDraft }
            // Run blocking alert script test off serial configCommitQueue so config saves never stall
            DispatchQueue.global(qos: .userInitiated).async {
                let res = DiskHealthMonitor.shared.testAlertScript()
                DispatchQueue.main.async {
                    self.isTestingAlertScript = false
                    self.alertScriptTestSuccess = res.ok
                    self.alertScriptTestResult = res.summary
                }
            }
        }
    }

    func exportConfigAction() {
        let panel = NSSavePanel()
        panel.title = "Export Sanitized Config"
        panel.nameFieldStringValue = "disk-health-config.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let json = ConfigManager.shared.exportSanitizedConfigJSON(includeSecrets: false)
                let ok = json.data(using: .utf8).map {
                    AtomicFileWriter.writeRestricted(data: $0, toPath: url.path, permissions: 0o600)
                } ?? false
                DispatchQueue.main.async {
                    self?.diagnosticsStatusMsg = ok ? "Saved configuration to \(url.lastPathComponent)" : "Failed to save configuration."
                }
            }
        }
    }

    func importConfigAction() {
        let panel = NSOpenPanel()
        panel.title = "Import Configuration JSON"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            cancelAllPendingDebouncedSaves()
            configCommitQueue.async { [weak self] in
                let ok = ConfigManager.shared.importConfigFile(at: url)
                let cfg = ConfigManager.shared.currentConfig
                if ok {
                    if cfg.metricsServerEnabled {
                        OpenMetricsServer.shared.start(port: cfg.metricsServerPort)
                    } else {
                        OpenMetricsServer.shared.stop()
                    }
                    if cfg.preSleepShieldEnabled {
                        PowerManagementService.shared.startPreSleepShield()
                    } else {
                        PowerManagementService.shared.stopPreSleepShield()
                    }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok {
                        self.applyConfigFieldsOnMain()
                        self.diagnosticsStatusMsg = "Imported configuration from \(url.lastPathComponent)"
                    } else {
                        self.diagnosticsStatusMsg = "Failed to decode configuration file."
                    }
                }
            }
        }
    }

    func exportDiagnosticReportAction() {
        let panel = NSSavePanel()
        panel.title = "Export Full Diagnostic Report"
        panel.nameFieldStringValue = "diagnostic-report.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            let cachedSnap = DiskHealthMonitor.shared.publishedSnapshot
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let savedPath = DiagnosticExporter.shared.saveDiagnosticReportToFile(at: url.path, snapshot: cachedSnap)
                DispatchQueue.main.async {
                    if let savedPath = savedPath {
                        self?.diagnosticsStatusMsg = "Saved diagnostic report to \((savedPath as NSString).lastPathComponent)"
                    } else {
                        self?.diagnosticsStatusMsg = "Failed to save diagnostic report."
                    }
                }
            }
        }
    }

    func exportHtmlReportAction() {
        let panel = NSSavePanel()
        panel.title = "Export Standalone HTML Health Report"
        panel.nameFieldStringValue = "disk-health-report.html"
        panel.allowedContentTypes = [.html]
        if panel.runModal() == .OK, let url = panel.url {
            let cachedSnap = DiskHealthMonitor.shared.publishedSnapshot
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let savedPath = DiagnosticExporter.shared.saveDiagnosticReportHTMLToFile(at: url.path, snapshot: cachedSnap)
                DispatchQueue.main.async {
                    if let savedPath = savedPath {
                        self?.diagnosticsStatusMsg = "Saved HTML report to \((savedPath as NSString).lastPathComponent)"
                    } else {
                        self?.diagnosticsStatusMsg = "Failed to save HTML report."
                    }
                }
            }
        }
    }

    static func makeLaunchAgentPlistDict(bundleId: String, binaryPath: String, logsDir: String) -> [String: Any] {
        return [
            "Label": bundleId,
            "ProgramArguments": [binaryPath, "--menubar"],
            "WorkingDirectory": logsDir,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "StandardOutPath": "\(logsDir)/launchd.out.log",
            "StandardErrorPath": "\(logsDir)/launchd.err.log",
            "ProcessType": "Interactive"
        ]
    }

    func updateMetricsServer(enabled: Bool, portString: String) {
        let portVal = Int(portString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? OpenMetricsServer.defaultPort
        let safePort = max(1024, min(portVal, 65535))
        ConfigManager.shared.setMetricsServer(enabled: enabled, port: safePort)
        metricsServerEnabled = enabled
        metricsServerPortString = String(safePort)
        if enabled {
            OpenMetricsServer.shared.start(port: safePort)
        } else {
            OpenMetricsServer.shared.stop()
        }
    }

    func loadApfsSnapshots(mountPath: String = "/") {
        let target = mountPath.isEmpty ? "/" : mountPath
        snapshotRequestGen += 1
        let gen = snapshotRequestGen
        apfsSnapshotsMount = target
        isLoadingSnapshots = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = ApfsSnapshotService.shared.listSnapshots(mountPath: target)
            DispatchQueue.main.async {
                guard self.snapshotRequestGen == gen else { return }
                self.apfsSnapshots = list
                self.isLoadingSnapshots = false
            }
        }
    }

    func thinApfsSnapshots(mountPath: String = "/", targetGB: UInt64 = 20) {
        let target = mountPath.isEmpty ? "/" : mountPath
        snapshotRequestGen += 1
        let gen = snapshotRequestGen
        apfsSnapshotsMount = target
        snapshotThinningStatus = "Thinning snapshots on '\(target)'..."
        DispatchQueue.global(qos: .userInitiated).async {
            let bytes = max(1, min(targetGB, 500)) * 1_000_000_000
            let res = ApfsSnapshotService.shared.thinSnapshots(mountPath: target, targetPurgeBytes: bytes, urgency: 4)
            let updated = ApfsSnapshotService.shared.listSnapshots(mountPath: target)
            DispatchQueue.main.async {
                guard self.snapshotRequestGen == gen else { return }
                self.apfsSnapshots = updated
                self.snapshotThinningStatus = res.isSuccess ? "Thinned successfully on '\(target)'" : "Thinning completed on '\(target)'"
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                    if self.snapshotRequestGen == gen {
                        self.snapshotThinningStatus = nil
                    }
                }
            }
        }
    }

    func inspectOpenFileBlockers(mountPath: String) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            openFileBlockers = []
            inspectingBlockerTarget = nil
            return
        }
        blockerRequestGen += 1
        let gen = blockerRequestGen
        inspectingBlockerTarget = trimmed
        isLoadingBlockers = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = OpenFileBlockerInspector.shared.inspectBlockers(mountPath: trimmed)
            DispatchQueue.main.async {
                guard self.blockerRequestGen == gen else { return }
                self.openFileBlockers = list
                self.isLoadingBlockers = false
            }
        }
    }

    func unmountVolumeAction(mountPath: String, force: Bool) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = (trimmed as NSString).standardizingPath
        guard !trimmed.isEmpty, norm != "/", !norm.hasPrefix("/System") else {
            unmountStatusMessage = "Cannot unmount unmounted or protected macOS system volume."
            unmountStatusIsError = true
            return
        }
        guard !isUnmountingVolume else { return }
        isUnmountingVolume = true
        unmountStatusMessage = force ? "Force unmounting '\(norm)'..." : "Unmounting '\(norm)'..."
        DispatchQueue.global(qos: .userInitiated).async {
            let res = OpenFileBlockerInspector.shared.unmountVolume(mountPath: norm, force: force)
            if res.isSuccess {
                _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true)
            }
            DispatchQueue.main.async {
                self.isUnmountingVolume = false
                let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                self.unmountStatusMessage = res.isSuccess
                    ? "Volume '\(norm)' unmounted successfully."
                    : (out.isEmpty ? "Failed to unmount '\(norm)' (code \(res.exitCode))." : out)
                self.unmountStatusIsError = !res.isSuccess
                if res.isSuccess {
                    self.openFileBlockers = []
                } else {
                    self.inspectOpenFileBlockers(mountPath: norm)
                }
            }
        }
    }

    func terminateBlockerAction(_ blocker: OpenFileBlocker, mountPath: String) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        blockerRequestGen += 1
        let gen = blockerRequestGen
        isLoadingBlockers = true
        DispatchQueue.global(qos: .userInitiated).async {
            let (ok, msg) = OpenFileBlockerInspector.shared.terminateBlocker(blocker, mountPath: trimmed)
            let updatedList = OpenFileBlockerInspector.shared.inspectBlockers(mountPath: trimmed)
            DispatchQueue.main.async {
                guard self.blockerRequestGen == gen else { return }
                self.unmountStatusMessage = msg
                self.unmountStatusIsError = !ok
                self.openFileBlockers = updatedList
                self.isLoadingBlockers = false
            }
        }
    }
}

// MARK: - Settings Window Controller

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()
    static let sharedVM = SettingsViewModel()
    var viewModel: SettingsViewModel { Self.sharedVM }

    convenience init() {
        self.init(window: nil)
    }

    private func ensureWindowCreated() -> NSWindow {
        if let existing = self.window {
            return existing
        }
        let vm = Self.sharedVM
        let settingsView = SettingsView(viewModel: vm)
        let hostingController = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Disk Health Monitor Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 820, height: 700))
        window.minSize = NSSize(width: 760, height: 660)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        return window
    }

    func showSettings(tab: Int? = nil) {
        if let tab = tab {
            SettingsWindowController.sharedVM.selectedTab = tab
        }
        SettingsWindowController.sharedVM.refreshDiskList()
        SettingsWindowController.sharedVM.checkLaunchAgent()
        SettingsWindowController.sharedVM.syncEditableFieldsFromConfig()
        let window = ensureWindowCreated()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Self.sharedVM.flushPendingTextFieldCommitsAsync()
        Self.sharedVM.availableDisks.removeAll()
        Self.sharedVM.surfaceScanProgress = nil
        self.window?.contentViewController = nil
        self.window = nil
    }
}
