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
import UserNotifications
import Darwin

// MARK: - Native macOS Settings Window Controller & ViewModel (Cmd+,)

struct IncidentTimelineEntry: Identifiable, Equatable, Sendable {
    let driveKey: String
    let name: String
    let event: IncidentEvent

    // An event ID is unique only within a drive.
    var id: [String] { [driveKey, event.id] }

    var label: String {
        switch event.transition {
        case .opened: return "Opened"
        case .severityChanged: return "Severity changed"
        case .resolved: return "Recovered"
        }
    }

    // The last poll can omit a signal without resolving its previous incident.
    static func pendingCodes(for disks: [DiskHealthSnapshot],
                             active: [String: [String: ActiveIncidentState]]) -> [String: [String]] {
        var pending: [String: [String]] = [:]
        for disk in disks {
            guard let incidents = active[disk.driveKey] else { continue }
            let missing = Set(incidents.values.flatMap(\.codes)).subtracting(disk.issues.map(\.code))
            if !missing.isEmpty { pending[disk.driveKey] = missing.sorted() }
        }
        return pending
    }

    static func load(for disks: [DiskHealthSnapshot], events: [String: [IncidentEvent]],
                     now: TimeInterval) -> [Self] {
        disks.flatMap { disk in
            IncidentEvent.pruneAndCap(events[disk.driveKey] ?? [], nowTs: now).map {
                Self(driveKey: disk.driveKey, name: disk.displayLabel, event: $0)
            }
        }.sorted {
            if $0.event.timestamp != $1.event.timestamp { return $0.event.timestamp > $1.event.timestamp }
            if $0.driveKey != $1.driveKey { return $0.driveKey < $1.driveKey }
            return $0.event.id < $1.event.id
        }
    }
}

/// Coordinates user settings state, credential changes, and hardware actions.
final class SettingsViewModel: ObservableObject {
    @Published var section: SettingsSection = .overview {
        didSet {
            guard oldValue != section else { return }
            flushPendingTextFieldCommitsAsync()
            maskSensitiveFields()
        }
    }
    @Published private(set) var incidentTimeline: [IncidentTimelineEntry] = []
    @Published private(set) var pendingIncidentCodes: [String: [String]] = [:]
    @Published private(set) var incidentsLoaded = false
    private var incidentGeneration: UInt64 = 0

    func beginIncidentRequest() -> UInt64 {
        incidentGeneration &+= 1
        return incidentGeneration
    }

    func refreshIncidents(for disks: [DiskHealthSnapshot], monitor: DiskHealthMonitor) {
        guard !disks.isEmpty else { invalidateIncidents(); return }
        let generation = beginIncidentRequest()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = monitor.persistentState
            let pending = IncidentTimelineEntry.pendingCodes(for: disks, active: state.activeIncidentsByDrive)
            let entries = IncidentTimelineEntry.load(for: disks, events: state.incidentEventsByDrive,
                                                     now: Date().timeIntervalSince1970)
            DispatchQueue.main.async { [weak self] in
                self?.publishIncidents(entries, pending: pending, generation: generation)
            }
        }
    }

    func publishIncidents(_ entries: [IncidentTimelineEntry], pending: [String: [String]], generation: UInt64) {
        guard generation == incidentGeneration else { return }
        if entries != incidentTimeline { incidentTimeline = entries }
        if pending != pendingIncidentCodes { pendingIncidentCodes = pending }
        if !incidentsLoaded { incidentsLoaded = true }
    }

    func invalidateIncidents() {
        incidentGeneration &+= 1
        if !incidentTimeline.isEmpty { incidentTimeline = [] }
        if !pendingIncidentCodes.isEmpty { pendingIncidentCodes = [:] }
        if incidentsLoaded { incidentsLoaded = false }
    }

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
    @Published var lastSurfaceScanCoverage: ScanCoverage? = nil
    @Published var lastSurfaceScanSkippedCount: Int = 0
    @Published var isVerifyingVolumeInSettings: Bool = false
    @Published var diagnosticsStatusMsg: String? = nil
    @Published var configStatusMsg: String? = nil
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
    @Published var metricsServerBindAddress: String = ConfigManager.shared.currentConfig.metricsServerBindAddress
    @Published var metricsServerAuthToken: String = ConfigManager.shared.resolvedMetricsServerAuthToken
    @Published var showMetricsAuthToken: Bool = false
    @Published var metricsServerRunning: Bool = OpenMetricsServer.shared.running
    @Published var metricsServerError: String? = OpenMetricsServer.shared.lastStartError

    // Multi-range History Charts (loaded off-main to keep SwiftUI body lock-free)
    @Published var selectedHistoryRange: HistoryTimeRange = .twentyFourHours
    @Published private(set) var archiveByDriveKey: [String: HealthArchiveSummary] = [:]
    @Published private(set) var historySeriesByDriveKey: [String: [TelemetryHistoryPoint]] = [:]
    @Published private(set) var historyRatesByDriveKey: [String: HistoryRateMetrics] = [:]

    // General / Diagnostics Controls (v3.6.0)
    @Published var requiredSubpathsText: String = ConfigManager.shared.currentConfig.requiredSubpaths.joined(separator: ", ")
    @Published var snapshotThinningTargetGB: UInt64 = 20
    @Published var exportRedactedReports: Bool = false
    @Published var throttleStatusMessage: String? = nil
    @Published var throttleStatusIsError: Bool = false
    @Published var notificationAuthStatus: String = "Checking..."
    @Published var hasFullDiskAccess: Bool = false

    // APFS Local Snapshots (APFS-02)
    @Published var apfsSnapshots: [ApfsSnapshotInfo] = []
    @Published var apfsSnapshotsMount: String = "/"
    @Published var apfsSnapshotsDriveKey: String? = nil
    @Published var isLoadingSnapshots: Bool = false
    @Published var snapshotThinningStatus: String? = nil

    // Open File Blocker Inspector (DA-01)
    @Published var openFileBlockers: [OpenFileBlocker] = []
    @Published var inspectingBlockerTarget: String? = nil
    @Published var inspectingBlockerDriveKey: String? = nil
    @Published var unmountStatusMessage: String? = nil
    @Published var unmountStatusIsError: Bool = false
    @Published var isUnmountingVolume: Bool = false
    @Published var isLoadingBlockers: Bool = false

    private var snapshotRequestGen: Int = 0
    private var blockerRequestGen: Int = 0
    private var processIoRequestGen: Int = 0
    private var preserveUnmountSuccessBannerOnce: Bool = false
    private let configCommitQueue = DispatchQueue(label: "io.github.disk-health-monitor.settings-commit", qos: .userInitiated)
    private enum Edit: CaseIterable { case slider, chatID, script, subpaths, token, webhook, metricsToken }
    private let debounceLock = NSLock()
    private var pendingEdits: [Edit: (timer: DispatchWorkItem, save: () -> Void)] = [:]

    /// View-level eligibility guard ensuring a confirmation or inspection action
    /// still matches the active drive identity and mount path before dispatch.
    static func canAct(on driveKey: String, mount: String, current: DiskHealthSnapshot?) -> Bool {
        let trimmedMount = mount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !driveKey.isEmpty, !trimmedMount.isEmpty, let current else { return false }
        guard current.driveKey == driveKey,
              !current.identityUnresolved,
              current.isMounted,
              !current.mountPoint.isEmpty,
              !current.isControllerUnresponsive,
              !OverviewTab.isOffline(current) else {
            return false
        }
        return PathSafety.canonicalMountKey(current.mountPoint) == PathSafety.canonicalMountKey(trimmedMount)
    }

    func maskSensitiveFields() {
        if showToken { showToken = false }
        if showWebhookUrl { showWebhookUrl = false }
        if showMetricsAuthToken { showMetricsAuthToken = false }
    }

    func waitForConfigCommits() {
        configCommitQueue.sync {}
    }

    func beginBlockerRequest(driveKey: String, mount: String) -> Int {
        blockerRequestGen += 1
        openFileBlockers = []
        inspectingBlockerDriveKey = driveKey
        inspectingBlockerTarget = mount
        isLoadingBlockers = true
        return blockerRequestGen
    }

    func publishBlockerResult(_ list: [OpenFileBlocker], gen: Int) {
        guard blockerRequestGen == gen else { return }
        openFileBlockers = list
        isLoadingBlockers = false
    }

    func beginSnapshotRequest(driveKey: String, mount: String) -> Int {
        snapshotRequestGen += 1
        apfsSnapshots = []
        snapshotThinningStatus = nil
        apfsSnapshotsDriveKey = driveKey
        apfsSnapshotsMount = mount
        isLoadingSnapshots = true
        return snapshotRequestGen
    }

    func publishSnapshotResult(_ list: [ApfsSnapshotInfo], gen: Int) {
        guard snapshotRequestGen == gen else { return }
        apfsSnapshots = list
        isLoadingSnapshots = false
    }

    func beginProcessIoRequest() -> Int {
        processIoRequestGen += 1
        isSamplingIoProcesses = true
        return processIoRequestGen
    }

    func publishProcessIoResult(_ list: [ProcessIoCulprit], gen: Int) {
        guard processIoRequestGen == gen else { return }
        topIoCulprits = list
        isSamplingIoProcesses = false
    }

    func sampleIoProcessesNow() {
        guard !isSamplingIoProcesses else { return }
        let gen = beginProcessIoRequest()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sampled = ProcessIoInspector.shared.sampleActiveCulpritsWindow(durationSec: 0.25, topN: 5)
            DispatchQueue.main.async {
                self?.publishProcessIoResult(sampled, gen: gen)
            }
        }
    }

    private struct EditableConfigSnapshot {
        let botToken: String
        let webhookUrl: String
        let telegramChatIdText: String
        let alertScriptPathText: String
        let metricsServerEnabled: Bool
        let metricsServerPortString: String
        let metricsServerBindAddress: String
        let metricsServerAuthToken: String
        let metricsServerRunning: Bool
        let metricsServerError: String?
        let requiredSubpathsText: String
        let keychainState: KeychainIntegrationState

        static func capture() -> EditableConfigSnapshot {
            let cfg = ConfigManager.shared.currentConfig
            return EditableConfigSnapshot(
                botToken: ConfigManager.shared.resolvedTelegramBotToken,
                webhookUrl: ConfigManager.shared.resolvedWebhookUrl,
                telegramChatIdText: cfg.telegramChatId.isEmpty ? ConfigManager.shared.resolvedTelegramChatId : cfg.telegramChatId,
                alertScriptPathText: cfg.alertScriptPath,
                metricsServerEnabled: cfg.metricsServerEnabled,
                metricsServerPortString: String(cfg.metricsServerPort),
                metricsServerBindAddress: cfg.metricsServerBindAddress,
                metricsServerAuthToken: ConfigManager.shared.resolvedMetricsServerAuthToken,
                metricsServerRunning: OpenMetricsServer.shared.running,
                metricsServerError: OpenMetricsServer.shared.lastStartError,
                requiredSubpathsText: cfg.requiredSubpaths.joined(separator: ", "),
                keychainState: SecretStore.shared.keychainState
            )
        }
    }

    init() {
        applyConfigFieldsOnMain(EditableConfigSnapshot.capture())
    }

    private func applyConfigFieldsOnMain(_ snapshot: EditableConfigSnapshot) {
        self.botToken = snapshot.botToken
        self.webhookUrl = snapshot.webhookUrl
        self.telegramChatIdText = snapshot.telegramChatIdText
        self.alertScriptPathText = snapshot.alertScriptPathText
        self.metricsServerEnabled = snapshot.metricsServerEnabled
        self.metricsServerPortString = snapshot.metricsServerPortString
        self.metricsServerBindAddress = snapshot.metricsServerBindAddress
        self.metricsServerAuthToken = snapshot.metricsServerAuthToken
        self.metricsServerRunning = snapshot.metricsServerRunning
        self.metricsServerError = snapshot.metricsServerError
        self.requiredSubpathsText = snapshot.requiredSubpathsText
        self.keychainState = snapshot.keychainState
    }

    /// Dispatches a configuration mutation off the main thread onto the serialized commit queue.
    func commitConfigAsync(syncSleepListener: Bool = false, _ updater: @escaping (inout DiskHealthConfig) -> Void) {
        configCommitQueue.async {
            ConfigManager.shared.updateConfig(updater)
            if syncSleepListener {
                PowerManagementService.shared.syncSleepListener(config: ConfigManager.shared.currentConfig)
            }
        }
    }

    /// Updates a per-drive profile off the main thread.
    func updateDriveProfileAsync(driveKey: String, _ mutator: @escaping (inout DriveProfile) -> Void) {
        configCommitQueue.async {
            ConfigManager.shared.updateDriveProfile(forDriveKey: driveKey, mutator)
        }
    }

    /// Updates Pre-Sleep Shield configuration and syncs IOPMrootDomain listener off the main thread.
    func setPreSleepShieldAsync(_ enabled: Bool) {
        configCommitQueue.async {
            ConfigManager.shared.setPreSleepShield(enabled: enabled)
        }
    }

    /// Updates comma-separated required subpaths with debounced off-main persistence.
    func updateRequiredSubpaths(_ rawText: String) {
        self.requiredSubpathsText = rawText
        let parsed = rawText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        scheduleSave(.subpaths, delay: 0.35) {
            ConfigManager.shared.updateConfig { $0.requiredSubpaths = parsed }
        }
    }

    /// Presents a native macOS confirmation alert before destructive actions (Force Unmount, Kill, Delete Rule, Reset Baselines).
    static func confirmDestructiveAction(title: String, message: String, confirmButtonTitle: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let confirmBtn = alert.addButton(withTitle: confirmButtonTitle)
        confirmBtn.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Refreshes macOS Notifications authorization, Full Disk Access probe, and LaunchAgent status off-main.
    func refreshSystemPermissions() {
        checkLaunchAgent()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fdaTestPath = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Application Support/com.apple.TCC/TCC.db"
            let fd = open(fdaTestPath, O_RDONLY | O_CLOEXEC)
            let fdaOk = (fd >= 0)
            if fd >= 0 { close(fd) }
            DispatchQueue.main.async {
                self?.hasFullDiskAccess = fdaOk
            }
        }
        if MacOSNotifier.hasValidAppBundle {
            UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
                let label: String
                switch settings.authorizationStatus {
                case .authorized: label = "Authorized"
                case .provisional: label = "Provisional"
                case .denied: label = "Denied (Enable in System Settings)"
                case .notDetermined: label = "Not Requested Yet"
                default: label = "Unknown"
                }
                DispatchQueue.main.async {
                    self?.notificationAuthStatus = label
                }
            }
        } else {
            self.notificationAuthStatus = "Requires .app Bundle"
        }
    }

    private(set) var historyRequestGeneration: UInt64 = 0
    private var historyWork: DispatchWorkItem?
    private var previousHistory: HistoryData?
    #if TESTING
    private(set) var chartReloadCount = 0
    #endif

    struct HistoryData: Sendable {
        let range: HistoryTimeRange
        let loadedAt: TimeInterval
        var series: [String: [TelemetryHistoryPoint]] = [:]
        var archive: [String: HealthArchiveSummary] = [:]
        var rates: [String: HistoryRateMetrics] = [:]
        var revisions: [String: UInt64] = [:]
        var latest: [String: TimeInterval] = [:]
        var reloaded = false
    }

    struct HistoryRequest: Sendable {
        let generation: UInt64
        let disks: [DiskHealthSnapshot]
        let range: HistoryTimeRange
        let now: TimeInterval
        let previous: HistoryData?

        func load(from store: TelemetryHistoryStore) -> HistoryData {
            var result = HistoryData(range: range, loadedAt: now)
            for disk in disks {
                let key = disk.driveKey
                let revision = store.revision(forDriveKey: key)
                let latest = store.latestTimestamp(forDriveKey: key)
                result.revisions[key] = revision
                result.latest[key] = latest
                if let previous, previous.range == range, previous.loadedAt <= now,
                   previous.revisions[key] == revision, previous.latest[key] == latest,
                   let points = previous.series[key],
                   (points.first?.timestamp ?? .infinity) >= now - range.windowSeconds,
                   (latest ?? 0) <= previous.loadedAt + 60 {
                    result.series[key] = points
                } else {
                    result.series[key] = store.series(forDriveKey: key, range: range, nowTs: now)
                    result.reloaded = true
                }
                // Rates depend on the live counters and the age of the baseline, even between samples.
                result.rates[key] = store.computeRateMetrics(for: disk)
                result.archive[key] = store.healthArchive(for: key, now: now)
            }
            return result
        }
    }

    func makeHistoryRequest(for disks: [DiskHealthSnapshot], range: HistoryTimeRange,
                            now: TimeInterval, force: Bool) -> HistoryRequest {
        historyWork?.cancel()
        historyRequestGeneration &+= 1
        return HistoryRequest(generation: historyRequestGeneration, disks: disks, range: range,
                              now: now, previous: force ? nil : previousHistory)
    }

    func publishHistory(_ data: HistoryData, generation: UInt64) {
        guard generation == historyRequestGeneration else { return }
        historyWork = nil
        previousHistory = data
        #if TESTING
        if data.reloaded { chartReloadCount += 1 }
        #endif
        if archiveByDriveKey != data.archive { archiveByDriveKey = data.archive }
        if historySeriesByDriveKey != data.series { historySeriesByDriveKey = data.series }
        if historyRatesByDriveKey != data.rates { historyRatesByDriveKey = data.rates }
    }

    func invalidateHistoryCharts() {
        historyRequestGeneration &+= 1
        historyWork?.cancel()
        historyWork = nil
        previousHistory = nil
        if !archiveByDriveKey.isEmpty { archiveByDriveKey = [:] }
        if !historySeriesByDriveKey.isEmpty { historySeriesByDriveKey = [:] }
        if !historyRatesByDriveKey.isEmpty { historyRatesByDriveKey = [:] }
    }

    /// Loads time-series history and rate metrics off the main thread for the selected HistoryTimeRange.
    func refreshHistoryCharts(for disks: [DiskHealthSnapshot], range: HistoryTimeRange? = nil, force: Bool = false) {
        let request = makeHistoryRequest(for: disks, range: range ?? selectedHistoryRange,
                                         now: Date().timeIntervalSince1970, force: force)
        let work = DispatchWorkItem { [weak self] in
            let data = request.load(from: .shared)
            DispatchQueue.main.async { [weak self] in
                self?.publishHistory(data, generation: request.generation)
            }
        }
        historyWork = work
        DispatchQueue.global(qos: .utility).async(execute: work)
    }

    /// Manually throttles a user-space process via ProcessIoInspector (honest PRIO_DARWIN_BG vs nice fallback).
    func throttleProcessAction(pid: Int32, name: String) {
        let gen = processIoRequestGen
        throttleStatusMessage = "Throttling \(name) (PID \(pid))..."
        throttleStatusIsError = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (ok, message) = ProcessIoInspector.shared.throttleProcess(pid: pid, processName: name)
            DispatchQueue.main.async {
                guard let self, self.processIoRequestGen == gen else { return }
                self.throttleStatusIsError = !ok
                self.throttleStatusMessage = message
            }
        }
    }

    /// Clears all transient UI banners, progress indicators, and modal editor state when the Settings window closes.
    func resetTransientWindowState() {
        invalidateIncidents()
        invalidateHistoryCharts()
        processIoRequestGen += 1
        isSamplingIoProcesses = false
        topIoCulprits = []
        availableDisks.removeAll()
        surfaceScanProgress = nil
        lastSurfaceScanCoverage = nil
        lastSurfaceScanSkippedCount = 0
        testResult = nil
        webhookTestResult = nil
        alertScriptTestResult = nil
        diagnosticsStatusMsg = nil
        configStatusMsg = nil
        keychainStatusMessage = nil
        maskSensitiveFields()
        simulationBannerText = nil
        throttleStatusMessage = nil
        isEditingAutomationRule = false
        editingAutomationRuleId = nil
        preserveUnmountSuccessBannerOnce = false
        resetDriveInspections()
    }

    func resetDriveInspections() {
        blockerRequestGen += 1
        snapshotRequestGen += 1
        isLoadingBlockers = false
        isLoadingSnapshots = false
        if preserveUnmountSuccessBannerOnce {
            preserveUnmountSuccessBannerOnce = false
        } else {
            unmountStatusMessage = nil
        }
        snapshotThinningStatus = nil
        openFileBlockers = []
        inspectingBlockerTarget = nil
        inspectingBlockerDriveKey = nil
        apfsSnapshots = []
        apfsSnapshotsDriveKey = nil
    }

    /// Synchronizes editable text fields after any queued async config commits finish on `configCommitQueue`.
    func syncEditableFieldsFromConfig() {
        configCommitQueue.async { [weak self] in
            let snapshot = EditableConfigSnapshot.capture()
            DispatchQueue.main.async {
                self?.applyConfigFieldsOnMain(snapshot)
            }
        }
    }

    /// A timer claims its own edit once. Closing the window drains the same captured
    /// values even if a config refresh has since replaced the displayed text.
    private func scheduleSave(_ field: Edit, delay: TimeInterval = 0.3, save: @escaping () -> Void) {
        weak var timerRef: DispatchWorkItem?
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceLock.lock()
            let edit = self.pendingEdits[field]?.timer === timerRef ? self.pendingEdits.removeValue(forKey: field) : nil
            self.debounceLock.unlock()
            edit?.save()
        }
        timerRef = timer
        debounceLock.lock()
        pendingEdits.updateValue((timer, save), forKey: field)?.timer.cancel()
        debounceLock.unlock()
        configCommitQueue.asyncAfter(deadline: .now() + delay, execute: timer)
    }

    private func cancelSave(_ field: Edit) {
        debounceLock.lock()
        pendingEdits.removeValue(forKey: field)?.timer.cancel()
        debounceLock.unlock()
    }

    func scheduleDebouncedConfigUpdate(_ updater: @escaping (inout DiskHealthConfig) -> Void) {
        ConfigManager.shared.updateConfig(persist: false, updater)
        scheduleSave(.slider, delay: 0.25) { ConfigManager.shared.persistCurrentConfig() }
    }

    func updateTelegramChatId(_ newValue: String) {
        telegramChatIdText = newValue
        scheduleSave(.chatID) { ConfigManager.shared.updateConfig { $0.telegramChatId = newValue } }
    }

    func updateAlertScriptPath(_ newValue: String) {
        alertScriptPathText = newValue
        scheduleSave(.script) { ConfigManager.shared.updateConfig { $0.alertScriptPath = newValue } }
    }

    func flushPendingTextFieldCommitsAsync() {
        debounceLock.lock()
        let edits = Edit.allCases.compactMap { pendingEdits.removeValue(forKey: $0) }
        debounceLock.unlock()
        for edit in edits {
            edit.timer.cancel()
            configCommitQueue.async { edit.save() }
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

    func updateBotToken(_ newValue: String) {
        botToken = newValue
        scheduleSave(.token) { [weak self] in self?.persistBotTokenSerialized(newValue) }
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
        cancelSave(.token)
        configCommitQueue.sync {
            persistBotTokenSerialized(val)
        }
    }

    func updateWebhookUrl(_ newValue: String) {
        webhookUrl = newValue
        scheduleSave(.webhook) { [weak self] in self?.persistWebhookUrlSerialized(newValue) }
    }

    func updateMetricsServerAuthToken(_ newValue: String) {
        metricsServerAuthToken = newValue
        scheduleSave(.metricsToken) {
            _ = ConfigManager.shared.setMetricsServerAuthToken(newValue)
        }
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
        cancelSave(.webhook)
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
        let currentMetricsToken = self.metricsServerAuthToken.trimmingCharacters(in: .whitespacesAndNewlines)

        configCommitQueue.async {
            self.persistBotTokenSerialized(currentBotToken)
            self.persistWebhookUrlSerialized(currentWebhook)
            _ = ConfigManager.shared.setMetricsServerAuthToken(currentMetricsToken)
            // Hand off interactive Keychain modal off serial configCommitQueue so other config saves never stall
            DispatchQueue.global(qos: .userInitiated).async {
                let res = SecretStore.shared.onboardOrUnlockKeychainInteractive(secretsToStore: [
                    "telegramBotToken": currentBotToken,
                    "webhookUrl": currentWebhook,
                    "metricsServerAuthToken": currentMetricsToken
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
                        self.metricsServerAuthToken = ConfigManager.shared.resolvedMetricsServerAuthToken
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
        configCommitQueue.async {
            SecretStore.shared.switchToLocalRestrictedStorageOnly()
            ConfigManager.shared.updateConfig { $0.useKeychainStorage = false }
            let updatedState = SecretStore.shared.keychainState
            DispatchQueue.main.async {
                self.keychainState = updatedState
                self.keychainStatusIsError = false
                self.keychainStatusMessage = "Using local restricted storage (.env / .secrets.json 0600). macOS Keychain prompts disabled."
            }
        }
    }

    static func formatSurfaceScanBanner(_ res: SurfaceScannerService.ScanResult) -> String {
        let coverageLabel = res.coverage.displayLabel
        let hasCoverage = res.summary.contains(coverageLabel)
        let hasSkipped = res.summary.lowercased().contains("skipped")
        if hasCoverage && hasSkipped {
            return res.summary
        }
        return "\(res.summary) [Coverage: \(coverageLabel), Skipped: \(res.totalSkippedFiles), Traversal errors: \(res.traversalErrors), Unexpected EOF: \(res.unexpectedEOFCount)]"
    }

    func runSurfaceScanAction() {
        guard !isRunningSurfaceScan else { return }
        let mode = selectedSurfaceScanMode
        guard let disk = DiskHealthMonitor.shared.publishedSnapshot,
              Self.canAct(on: disk.driveKey, mount: disk.mountPoint, current: disk) else { return }
        let targetMount = disk.mountPoint
        surfaceScanProgress = nil
        let token = DiskHealthMonitor.SurfaceScanCancellationToken()
        surfaceScanCancelToken = token
        isRunningSurfaceScan = true
        lastSurfaceScanSummary = nil
        lastSurfaceScanCoverage = nil
        lastSurfaceScanSkippedCount = 0

        DispatchQueue.global(qos: .userInitiated).async {
            let res = DiskHealthMonitor.shared.runSurfaceReadScan(
                targetMount: targetMount,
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
                self.lastSurfaceScanCoverage = res.coverage
                self.lastSurfaceScanSkippedCount = res.totalSkippedFiles
                self.lastSurfaceScanSummary = Self.formatSurfaceScanBanner(res)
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
        guard let disk = DiskHealthMonitor.shared.publishedSnapshot,
              Self.canAct(on: disk.driveKey, mount: disk.mountPoint, current: disk) else {
            diagnosticsStatusMsg = "Selected drive is not eligible for volume verification."
            return
        }
        let targetMount = disk.mountPoint
        let driveKey = disk.driveKey
        isVerifyingVolumeInSettings = true
        diagnosticsStatusMsg = "Running diskutil verifyVolume on active target..."
        DispatchQueue.global(qos: .userInitiated).async {
            DiskHealthMonitor.shared.runVolumeVerification(
                targetMountOverride: targetMount,
                driveKeyOverride: driveKey,
                sendTelegram: false
            ) { _, summary in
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
                    self?.configStatusMsg = ok ? "Saved configuration to \(url.lastPathComponent)" : "Failed to save configuration."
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
            flushPendingTextFieldCommitsAsync()
            configCommitQueue.async { [weak self] in
                let ok = ConfigManager.shared.importConfigFile(at: url)
                let cfg = ConfigManager.shared.currentConfig
                if ok {
                    if cfg.metricsServerEnabled {
                        OpenMetricsServer.shared.start(port: cfg.metricsServerPort)
                    } else {
                        OpenMetricsServer.shared.stop()
                    }
                    PowerManagementService.shared.syncSleepListener(config: cfg)
                }
                let snapshot = ok ? EditableConfigSnapshot.capture() : nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let snapshot {
                        self.applyConfigFieldsOnMain(snapshot)
                        self.configStatusMsg = "Imported configuration from \(url.lastPathComponent)"
                    } else {
                        self.configStatusMsg = "Failed to decode configuration file."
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
            let redact = self.exportRedactedReports
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let savedPath = DiagnosticExporter.shared.saveDiagnosticReportToFile(at: url.path, snapshot: cachedSnap, redact: redact)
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
            let redact = self.exportRedactedReports
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let savedPath = DiagnosticExporter.shared.saveDiagnosticReportHTMLToFile(at: url.path, snapshot: cachedSnap, redact: redact)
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

    func updateMetricsServer(
        enabled: Bool,
        portString: String,
        bindAddress: String? = nil,
        authToken: String? = nil
    ) {
        let portVal = Int(portString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? OpenMetricsServer.defaultPort
        let safePort = max(1024, min(portVal, 65535))
        let resolvedBind = (bindAddress ?? self.metricsServerBindAddress).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBind = resolvedBind.isEmpty ? "loopback" : resolvedBind
        let resolvedToken = (authToken ?? self.metricsServerAuthToken).trimmingCharacters(in: .whitespacesAndNewlines)

        metricsServerEnabled = enabled
        metricsServerPortString = String(safePort)
        metricsServerBindAddress = effectiveBind
        metricsServerAuthToken = resolvedToken
        metricsServerError = nil
        cancelSave(.metricsToken)

        configCommitQueue.async { [weak self] in
            _ = ConfigManager.shared.setMetricsServerAuthToken(resolvedToken)
            ConfigManager.shared.updateConfig { cfg in
                cfg.metricsServerEnabled = enabled
                cfg.metricsServerPort = safePort
                cfg.metricsServerBindAddress = effectiveBind
            }
            var startedOk = false
            if enabled {
                startedOk = OpenMetricsServer.shared.start(port: safePort, bindAddress: effectiveBind, authTokenOverride: resolvedToken)
            } else {
                OpenMetricsServer.shared.stop()
            }
            let bindErr = enabled ? OpenMetricsServer.shared.lastStartError : nil
            let isRun = OpenMetricsServer.shared.running
            DispatchQueue.main.async {
                self?.metricsServerRunning = isRun
                self?.metricsServerError = (enabled && !startedOk) ? (bindErr ?? "Failed to start OpenMetrics server on \(effectiveBind):\(safePort).") : bindErr
            }
        }
    }

    func loadApfsSnapshots(mountPath target: String, driveKey: String? = nil) {
        let current = DiskHealthMonitor.shared.publishedSnapshot
        let resolvedKey = driveKey ?? current?.driveKey ?? ""
        guard !isLoadingSnapshots, Self.canAct(on: resolvedKey, mount: target, current: current) else { return }
        let gen = beginSnapshotRequest(driveKey: resolvedKey, mount: target)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = ApfsSnapshotService.shared.listSnapshots(mountPath: target)
            DispatchQueue.main.async {
                self?.publishSnapshotResult(list, gen: gen)
            }
        }
    }

    func thinApfsSnapshots(mountPath target: String, targetGB: UInt64 = 20, driveKey: String? = nil) {
        let current = DiskHealthMonitor.shared.publishedSnapshot
        let resolvedKey = driveKey ?? apfsSnapshotsDriveKey ?? current?.driveKey ?? ""
        guard !isLoadingSnapshots,
              Self.canAct(on: resolvedKey, mount: target, current: current),
              resolvedKey == apfsSnapshotsDriveKey,
              PathSafety.canonicalMountKey(target) == PathSafety.canonicalMountKey(apfsSnapshotsMount),
              !apfsSnapshots.isEmpty else {
            snapshotThinningStatus = "Target drive changed or is no longer eligible. Rescan snapshots before thinning."
            return
        }
        isLoadingSnapshots = true
        snapshotRequestGen += 1
        let gen = snapshotRequestGen
        snapshotThinningStatus = "Thinning snapshots on '\(target)'..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bytes = max(1, min(targetGB, 500)) * 1_000_000_000
            let res = ApfsSnapshotService.shared.thinSnapshots(mountPath: target, targetPurgeBytes: bytes, urgency: 4)
            let updated = ApfsSnapshotService.shared.listSnapshots(mountPath: target)
            DispatchQueue.main.async {
                guard let self, self.snapshotRequestGen == gen else { return }
                self.isLoadingSnapshots = false
                self.apfsSnapshots = updated
                let detail = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                if res.isSuccess {
                    self.snapshotThinningStatus = "Thinned up to \(targetGB) GB on '\(target)' successfully."
                } else {
                    let errSummary = detail.isEmpty ? "exit code \(res.exitCode)" : String(detail.prefix(160))
                    self.snapshotThinningStatus = "Snapshot thinning failed on '\(target)': \(errSummary)"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                    if self.snapshotRequestGen == gen {
                        self.snapshotThinningStatus = nil
                    }
                }
            }
        }
    }

    func inspectOpenFileBlockers(mountPath: String, driveKey: String? = nil) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = DiskHealthMonitor.shared.publishedSnapshot
        let resolvedKey = driveKey ?? current?.driveKey ?? ""
        guard Self.canAct(on: resolvedKey, mount: trimmed, current: current) else {
            openFileBlockers = []
            inspectingBlockerTarget = nil
            inspectingBlockerDriveKey = nil
            return
        }
        let gen = beginBlockerRequest(driveKey: resolvedKey, mount: trimmed)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = OpenFileBlockerInspector.shared.inspectBlockers(mountPath: trimmed)
            DispatchQueue.main.async {
                self?.publishBlockerResult(list, gen: gen)
            }
        }
    }

    func unmountVolumeAction(mountPath: String, force: Bool, driveKey: String? = nil) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = (trimmed as NSString).standardizingPath
        let current = DiskHealthMonitor.shared.publishedSnapshot
        let resolvedKey = driveKey ?? current?.driveKey ?? ""
        guard Self.canAct(on: resolvedKey, mount: trimmed, current: current) else {
            unmountStatusMessage = "Target drive changed or is no longer eligible for unmount."
            unmountStatusIsError = true
            return
        }
        guard !trimmed.isEmpty, norm != "/", !norm.hasPrefix("/System") else {
            unmountStatusMessage = "Cannot unmount unmounted or protected macOS system volume."
            unmountStatusIsError = true
            return
        }
        guard !isUnmountingVolume else { return }
        blockerRequestGen += 1
        let gen = blockerRequestGen
        isLoadingBlockers = false
        isUnmountingVolume = true
        unmountStatusMessage = force ? "Force unmounting '\(norm)'..." : "Unmounting '\(norm)'..."
        DispatchQueue.global(qos: .userInitiated).async {
            let res = OpenFileBlockerInspector.shared.unmountVolume(mountPath: norm, force: force)
            DispatchQueue.main.async {
                self.isUnmountingVolume = false
                guard self.blockerRequestGen == gen else { return }
                let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                self.unmountStatusMessage = res.isSuccess
                    ? "Volume '\(norm)' unmounted successfully."
                    : (out.isEmpty ? "Failed to unmount '\(norm)' (code \(res.exitCode))." : out)
                self.unmountStatusIsError = !res.isSuccess
                if res.isSuccess {
                    self.openFileBlockers = []
                    self.preserveUnmountSuccessBannerOnce = true
                    DispatchQueue.global(qos: .userInitiated).async {
                        _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true)
                        DispatchQueue.main.async {
                            self.preserveUnmountSuccessBannerOnce = false
                        }
                    }
                } else {
                    self.inspectOpenFileBlockers(mountPath: norm, driveKey: resolvedKey)
                }
            }
        }
    }

    func terminateBlockerAction(_ blocker: OpenFileBlocker, mountPath: String, driveKey: String? = nil) {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = DiskHealthMonitor.shared.publishedSnapshot
        let resolvedKey = driveKey ?? inspectingBlockerDriveKey ?? ""
        guard Self.canAct(on: resolvedKey, mount: trimmed, current: current),
              inspectingBlockerDriveKey == resolvedKey,
              inspectingBlockerTarget == trimmed,
              !isLoadingBlockers, !isUnmountingVolume else {
            unmountStatusMessage = "Target drive changed or is no longer eligible. Rescan blockers first."
            unmountStatusIsError = true
            return
        }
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

    func showSettings(section: SettingsSection? = nil) {
        if let section { viewModel.section = section }
        SettingsWindowController.sharedVM.refreshDiskList()
        SettingsWindowController.sharedVM.checkLaunchAgent()
        SettingsWindowController.sharedVM.flushPendingTextFieldCommitsAsync()
        SettingsWindowController.sharedVM.syncEditableFieldsFromConfig()
        let window = ensureWindowCreated()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Self.sharedVM.flushPendingTextFieldCommitsAsync()
        Self.sharedVM.resetTransientWindowState()
        self.window?.contentViewController = nil
        self.window = nil
    }
}
