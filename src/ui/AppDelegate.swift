// ============================================================================
// File: AppDelegate.swift
// Module: Layer 4 (Presentation / Menu Bar UI)
// Purpose: NSApplicationDelegate managing NSStatusItem, status bar badge caching,
//          sleep/wake power notifications, mount listeners, and background timers.
// Concurrency: Main AppKit run loop (@MainActor); background I/O decoupled.
// ============================================================================

import AppKit
import SwiftUI
import Darwin
import Combine

// MARK: - AppKit Menu Bar Controller & Dynamic Drive Selection

/// Coordinates the NSStatusItem lifecycle, menu popups, and hardware event listeners.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var pollTimer: Timer?
    private var probeSchedule = ProbeSchedule()
    private var currentPollInterval: TimeInterval = 30.0
    private var configCancellable: AnyCancellable?
    private var dailyDigestItem: NSMenuItem!
    private var selectDiskMenu: NSMenu!
    private var selectDiskMenuItem: NSMenuItem!
    private let cacheLock = NSLock()
    private let powerStateQueue = DispatchQueue(label: "io.github.disk-health.power-events", qos: .utility)
    private var mountDebounceWorkItem: DispatchWorkItem?
    private var wakeWorkItem: DispatchWorkItem?
    private var configRefreshWorkItem: DispatchWorkItem?
    private var isRefreshingHealth: Bool = false
    private var lastPollTimestamp: TimeInterval?
    private var pendingRefresh: Bool = false
    private var pendingForceCanary: Bool = false
    private var isMenuOpen: Bool = false
    private var pendingMountCanary = false
    private var dashboardSizeCancellable: AnyCancellable?
    private var lastStatusSymbolSeverity: HealthSeverity?
    private var statusSymbolCache: [HealthSeverity: NSImage] = [:]

    private func cachedStatusImage(for severity: HealthSeverity) -> NSImage? {
        if let cached = statusSymbolCache[severity] {
            return cached
        }
        let symbolName: String
        switch severity {
        case .healthy: symbolName = "externaldrive.fill.badge.checkmark"
        case .warning: symbolName = "externaldrive.trianglebadge.exclamationmark"
        case .critical: symbolName = "externaldrive.fill.badge.xmark"
        }
        guard let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Disk Health") else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let configured = img.withSymbolConfiguration(config) ?? img
        configured.isTemplate = (severity == .healthy)
        statusSymbolCache[severity] = configured
        return configured
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Set application icon from bundled AppIcon.icns or assets fallback
        let candidateIconPaths = [
            Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
            "assets/AppIcon.icns",
            "\(Bundle.main.bundleURL.deletingLastPathComponent().path)/assets/AppIcon.icns"
        ]
        for p in candidateIconPaths {
            if let p = p, let iconImg = NSImage(contentsOfFile: p) {
                NSApp.applicationIconImage = iconImg
                break
            }
        }

        setupMainMenuForShortcuts()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setupMenu()

        // Observe macOS volume mount / unmount and system sleep / wake
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(volumeMountChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(volumeMountChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(systemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(systemDidWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)

        // Initial check
        refreshHealth(forceCanary: true)

        // Register DiskArbitration orderly unmount/eject observer & hot-reload config.json watcher
        DiskArbitrationMonitor.shared.start {
            DispatchQueue.main.async {
                (NSApp.delegate as? AppDelegate)?.scheduleInventoryRefresh(forceCanary: false)
            }
        }
        ConfigManager.shared.startWatchingConfigFile()

        // Observe interactive macOS notification "Inspect Drive" click actions
        NotificationCenter.default.addObserver(
            forName: MacOSNotifier.inspectDriveNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let key = note.userInfo?["driveKey"] as? String, !key.isEmpty {
                DiskHealthMonitor.shared.selectDashboardDrive(key: key)
            }
            self?.openSmartInspector()
        }

        // Register IOPMrootDomain sleep listener whenever Pre-Sleep Shield or any .systemWillSleep rule is active
        PowerManagementService.shared.syncSleepListener(config: ConfigManager.shared.currentConfig)

        // Auto-start Prometheus OpenMetrics Server off main thread if enabled
        if ConfigManager.shared.currentConfig.metricsServerEnabled {
            let port = ConfigManager.shared.currentConfig.metricsServerPort
            DispatchQueue.global(qos: .utility).async {
                OpenMetricsServer.shared.start(port: port)
            }
        }

        // Resize open menu popover dynamically when selected drive or issue count changes
        dashboardSizeCancellable = Publishers.CombineLatest(
            DiskHealthMonitor.shared.$publishedSnapshot,
            DiskHealthMonitor.shared.$selectedDashboardDriveKey
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _ in
            guard let self = self, self.isMenuOpen, let menu = self.statusItem?.menu else { return }
            self.resizeDashboardHostingView(in: menu)
        }

        // Dynamic timer polling
        schedulePollingTimer(interval: ConfigManager.shared.currentConfig.pollIntervalSeconds)

        configCancellable = ConfigManager.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                DiskArbitrationMonitor.shared.invalidateInventory()
                let newInterval = ConfigManager.shared.currentConfig.pollIntervalSeconds
                if abs(newInterval - self.currentPollInterval) > 0.01 {
                    self.schedulePollingTimer(interval: newInterval)
                }
                self.configRefreshWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, !DiskHealthMonitor.shared.isSystemSleeping else { return }
                    self.refreshHealth(forceCanary: false)
                }
                self.configRefreshWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }

        ConfigManager.shared.log("Disk Health Monitor Menu Bar App launched.")
    }

    private func schedulePollingTimer(interval: TimeInterval) {
        let safeInterval = max(5.0, interval)
        pollTimer?.invalidate()
        probeSchedule = ProbeSchedule()
        currentPollInterval = safeInterval
        let timer = Timer.scheduledTimer(withTimeInterval: safeInterval, repeats: true) { [weak self] _ in
            self?.refreshHealth(forceCanary: false, scheduled: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func adjustPolling(after multi: MultiDiskHealthSnapshot, scheduled: Bool,
                               started: TimeInterval, deadline: TimeInterval, retryPending: Bool) {
        guard let timer = pollTimer, timer.isValid else { return }
        let config = ConfigManager.shared.currentConfig
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let urgent = !scheduled || retryPending || multi.overallSeverity != .healthy ||
            !multi.fleetIssues.isEmpty || DiskHealthMonitor.shared.publishedDailySummaryEnabled
        let delay = probeSchedule.observe(disks: multi.disks, config: config, urgent: urgent, dueIn: deadline)
        // The repeating timer already queues a base poll if a slow evaluation overruns it.
        guard elapsed < currentPollInterval else { return }
        let next = Date(timeIntervalSinceNow: max(0, delay - elapsed))
        if scheduled || next < timer.fireDate { timer.fireDate = next }
    }

    private func setupMainMenuForShortcuts() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Quit Disk Health Monitor", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu (Essential for Cut/Copy/Paste/Select All in text fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "SMART", action: #selector(openSmartInspector), keyEquivalent: "i").target = self
        windowMenu.addItem(withTitle: "History", action: #selector(openStatisticsTab), keyEquivalent: "s").target = self
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let hostingItem = NSMenuItem()
        let dashboardView = DashboardMenuView(monitor: DiskHealthMonitor.shared)
        let hostingView = NSHostingView(rootView: dashboardView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 385, height: 310)
        hostingItem.view = hostingView
        menu.addItem(hostingItem)

        menu.addItem(NSMenuItem.separator())

        // Dynamic Disk Selection Submenu
        selectDiskMenuItem = NSMenuItem(title: "Select Monitored Disk", action: nil, keyEquivalent: "")
        selectDiskMenu = NSMenu()
        selectDiskMenuItem.submenu = selectDiskMenu
        menu.addItem(selectDiskMenuItem)

        menu.addItem(NSMenuItem.separator())

        let dashboardItem = NSMenuItem(title: "Open Dashboard…", action: #selector(openDashboard), keyEquivalent: "")
        dashboardItem.target = self
        menu.addItem(dashboardItem)

        let checkNowItem = NSMenuItem(title: "Run Deep Health & Canary Check Now", action: #selector(runCheckNow), keyEquivalent: "r")
        checkNowItem.target = self
        menu.addItem(checkNowItem)

        let verifyItem = NSMenuItem(title: "Verify Volume File System (diskutil)...", action: #selector(verifyVolumeNow), keyEquivalent: "v")
        verifyItem.target = self
        menu.addItem(verifyItem)

        let smartInspectorItem = NSMenuItem(title: "Inspect Raw S.M.A.R.T. & Hardware Counters...", action: #selector(openSmartInspector), keyEquivalent: "i")
        smartInspectorItem.target = self
        menu.addItem(smartInspectorItem)

        let statsItem = NSMenuItem(title: "Health History...", action: #selector(openStatisticsTab), keyEquivalent: "s")
        statsItem.target = self
        menu.addItem(statsItem)

        let automationItem = NSMenuItem(title: "Automation Rules & Actions...", action: #selector(openAutomationTab), keyEquivalent: "a")
        automationItem.target = self
        menu.addItem(automationItem)

        let telegramReportItem = NSMenuItem(title: "Send Status Report to Telegram Now", action: #selector(sendTelegramReportNow), keyEquivalent: "t")
        telegramReportItem.target = self
        menu.addItem(telegramReportItem)

        dailyDigestItem = NSMenuItem(title: "Daily Telegram Health Digest (09:00)", action: #selector(toggleDailyDigest), keyEquivalent: "")
        dailyDigestItem.target = self
        dailyDigestItem.state = DiskHealthMonitor.shared.publishedDailySummaryEnabled ? .on : .off
        menu.addItem(dailyDigestItem)

        menu.addItem(NSMenuItem.separator())

        let exportDiagItem = NSMenuItem(title: "Export Diagnostic Report (JSON)...", action: #selector(exportDiagnosticReportAction), keyEquivalent: "e")
        exportDiagItem.target = self
        menu.addItem(exportDiagItem)

        let exportHtmlItem = NSMenuItem(title: "Export HTML Health Report (RMA)...", action: #selector(exportHtmlReportAction), keyEquivalent: "h")
        exportHtmlItem.target = self
        menu.addItem(exportHtmlItem)

        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let openVolumeItem = NSMenuItem(title: "Open Volume in Finder", action: #selector(openVolumeInFinder), keyEquivalent: "o")
        openVolumeItem.target = self
        menu.addItem(openVolumeItem)

        let openLogItem = NSMenuItem(title: "View Health Monitor Log", action: #selector(openHealthLog), keyEquivalent: "l")
        openLogItem.target = self
        menu.addItem(openLogItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit Disk Health Monitor", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func populateSelectDiskMenu() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.populateSelectDiskMenu()
            }
            return
        }
        guard selectDiskMenu != nil else { return }

        selectDiskMenu.removeAllItems()

        let inventory = DiskArbitrationMonitor.shared.menuInventory
        let devices = inventory?.devices ?? []
        let mounts = inventory?.mounts ?? []

        let currentActive = DiskHealthMonitor.shared.publishedSnapshot?.bsdName ?? ""
        let currentMount = DiskHealthMonitor.shared.publishedSnapshot?.mountPoint ?? ""
        let cfg = ConfigManager.shared.currentConfig

        // Monitor All Disks Option
        let allItem = NSMenuItem(title: "Monitor All Connected Disks", action: #selector(toggleMonitorAllDisksAction(_:)), keyEquivalent: "")
        allItem.target = self
        if cfg.monitorAllDisks {
            allItem.state = .on
        }
        selectDiskMenu.addItem(allItem)
        selectDiskMenu.addItem(NSMenuItem.separator())

        // Auto option
        let autoItem = NSMenuItem(title: "Auto-detect First External Volume", action: #selector(selectDiskTarget(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = "auto"
        if !cfg.monitorAllDisks && cfg.targetVolumePath == nil && cfg.targetDeviceQuery == nil {
            autoItem.state = .on
        }
        selectDiskMenu.addItem(autoItem)
        selectDiskMenu.addItem(NSMenuItem.separator())

        let multi = DiskHealthMonitor.shared.publishedMultiSnapshot ?? DiskHealthMonitor.shared.currentMultiSnapshot

        // Physical Disks
        for d in devices {
            let prod = d.product
            let vendor = d.vendor
            let bsd = d.bsd
            let serial = d.serial
            let bus = d.bus
            var label = "\(vendor.isEmpty ? "" : vendor + " ")\(prod) (\(bsd), \(bus))"

            if let dSnap = multi?.disks.first(where: {
                !bsd.isEmpty && $0.bsdName == bsd && $0.serialNumber == serial &&
                    DriveIdentity.normalizeUUID($0.mediaUUID) == DriveIdentity.normalizeUUID(d.uuid)
            }) {
                let statusText = Self.diskMenuStatus(dSnap)
                label += " [\(dSnap.overallSeverity.emoji) \(statusText)]"
            }

            let item = NSMenuItem(title: label, action: #selector(selectDiskTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = bsd
            if !cfg.monitorAllDisks && ((cfg.targetDeviceQuery == bsd || (!serial.isEmpty && cfg.targetDeviceQuery == serial)) ||
               (cfg.targetVolumePath == nil && currentActive == bsd)) {
                item.state = .on
            }
            selectDiskMenu.addItem(item)
        }

        // Mounted Volumes in /Volumes
        if !mounts.isEmpty {
            selectDiskMenu.addItem(NSMenuItem.separator())
            let sectionItem = NSMenuItem(title: "Mounted Volumes:", action: nil, keyEquivalent: "")
            sectionItem.isEnabled = false
            selectDiskMenu.addItem(sectionItem)

            for m in mounts {
                let item = NSMenuItem(title: "  📂 \(m.displayName)", action: #selector(selectDiskTarget(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = m.path
                if !cfg.monitorAllDisks && (cfg.targetVolumePath == m.path ||
                   (cfg.targetVolumePath == nil && cfg.targetDeviceQuery == nil && currentMount == m.path)) {
                    item.state = .on
                }
                selectDiskMenu.addItem(item)
            }
        }

        // Custom / Offline configured target
        if let customVol = cfg.targetVolumePath, !customVol.isEmpty,
           !mounts.contains(where: { $0.path == customVol }) {
            selectDiskMenu.addItem(NSMenuItem.separator())
            let item = NSMenuItem(title: "📌 Configured Volume (\(customVol))", action: #selector(selectDiskTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = customVol
            item.state = .on
            selectDiskMenu.addItem(item)
        }
        if let customDev = cfg.targetDeviceQuery, !customDev.isEmpty,
           !devices.contains(where: { $0.bsd == customDev || (!$0.serial.isEmpty && $0.serial == customDev) }) {
            selectDiskMenu.addItem(NSMenuItem.separator())
            let item = NSMenuItem(title: "📌 Configured Device (\(customDev))", action: #selector(selectDiskTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = customDev
            item.state = .on
            selectDiskMenu.addItem(item)
        }
    }

    @objc private func toggleMonitorAllDisksAction(_ sender: NSMenuItem) {
        configRefreshWorkItem?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            ConfigManager.shared.updateConfig {
                $0.monitorAllDisks.toggle()
                if $0.monitorAllDisks {
                    $0.monitoredTargets.removeAll()
                }
            }
            DispatchQueue.main.async {
                self?.configRefreshWorkItem?.cancel()
                self?.refreshHealth(forceCanary: true)
            }
        }
    }

    @objc private func selectDiskTarget(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        ConfigManager.shared.log("User selected disk target: \(target)")
        configRefreshWorkItem?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if ConfigManager.shared.currentConfig.monitorAllDisks {
                ConfigManager.shared.setMonitorAllDisks(false)
            }
            if target == "auto" {
                DiskHealthMonitor.shared.setMonitoredTarget(volumePath: nil, deviceQuery: nil)
            } else if target.hasPrefix("/") {
                DiskHealthMonitor.shared.setMonitoredTarget(volumePath: target, deviceQuery: nil)
            } else {
                DiskHealthMonitor.shared.setMonitoredTarget(volumePath: nil, deviceQuery: target)
            }
            DispatchQueue.main.async {
                self?.configRefreshWorkItem?.cancel()
                self?.refreshHealth(forceCanary: true)
            }
        }
    }

    func testingSetSelectDiskMenu(_ menu: NSMenu) {
        self.selectDiskMenu = menu
    }

    var testingGetSelectDiskMenu: NSMenu? {
        return self.selectDiskMenu
    }

    private func resizeDashboardHostingView(in menu: NSMenu) {
        guard let hostingView = menu.items.first?.view else { return }
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let targetHeight = max(160, min(540, fitting.height))
        if abs(hostingView.frame.height - targetHeight) > 2.0 {
            hostingView.frame = NSRect(x: 0, y: 0, width: 385, height: targetHeight)
        }
    }

    static func diskMenuStatus(_ disk: DiskHealthSnapshot) -> String {
        disk.hasTemperature ? "\(disk.temperatureCelsius)°C" : disk.overallSeverity.rawValue
    }

    static func shouldRefreshOnOpen(lastPoll: TimeInterval?, now: TimeInterval,
                                    interval: TimeInterval, isRefreshing: Bool = false) -> Bool {
        guard !isRefreshing else { return false }
        guard let lastPoll else { return true }
        return now < lastPoll || now - lastPoll >= interval
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        let digestHour = ConfigManager.shared.currentConfig.dailyDigestHour
        dailyDigestItem.title = String(format: "Daily Fleet Health Digest (%02d:00)", digestHour)
        dailyDigestItem.state = DiskHealthMonitor.shared.publishedDailySummaryEnabled ? .on : .off
        populateSelectDiskMenu()
        resizeDashboardHostingView(in: menu)
        refreshHealth(forceCanary: false, menuInterval: currentPollInterval)
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    static func shouldProcessVolumeNotification(volumePath: String?) -> Bool {
        guard let path = volumePath, !path.isEmpty else { return true }
        if path == "/Volumes/Recovery" ||
           path.hasPrefix("/System/Volumes/") ||
           path.hasPrefix("/private/") ||
           path.hasPrefix("/dev/") ||
           path.contains(".timemachine") ||
           path.contains("com.apple.TimeMachine.localsnapshots") {
            return false
        }
        return path == "/" || path.hasPrefix("/Volumes/")
    }

    @objc private func volumeMountChanged(_ note: Notification) {
        guard !DiskHealthMonitor.shared.isSystemSleeping else {
            ConfigManager.shared.log("Ignoring dark-wake volume mount event while system is sleeping: \(note.name.rawValue)")
            return
        }
        let volumeURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        let volumePath = volumeURL?.path
        if note.name == NSWorkspace.didMountNotification, let vp = volumePath {
            ParallelDriveProber.shared.clearQuarantinedMount(vp)
        }
        guard AppDelegate.shouldProcessVolumeNotification(volumePath: volumePath) else {
            return
        }
        DiskArbitrationMonitor.shared.invalidateInventory()
        scheduleInventoryRefresh(forceCanary: true)
    }

    private func scheduleInventoryRefresh(forceCanary: Bool) {
        guard pollTimer?.isValid == true, !DiskHealthMonitor.shared.isSystemSleeping else { return }
        pendingMountCanary = pendingMountCanary || forceCanary
        mountDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !DiskHealthMonitor.shared.isSystemSleeping else { return }
            let force = self.pendingMountCanary
            self.pendingMountCanary = false
            self.refreshHealth(forceCanary: force)
        }
        mountDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Safely dismisses the status bar dropdown menu without touching open Settings windows.
    static func dismissStatusMenu() {
        let dismiss: () -> Void = {
            (NSApp.delegate as? AppDelegate)?.statusItem?.menu?.cancelTracking()
        }
        if Thread.isMainThread {
            dismiss()
        } else {
            DispatchQueue.main.async(execute: dismiss)
        }
    }

    /// Triggers a coalesced manual health refresh from menu UI controls.
    static func triggerManualRefresh() {
        let trigger: () -> Void = {
            if let delegate = NSApp.delegate as? AppDelegate {
                delegate.refreshHealth(forceCanary: true)
            } else {
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false)
                }
            }
        }
        if Thread.isMainThread {
            trigger()
        } else {
            DispatchQueue.main.async(execute: trigger)
        }
    }

    @objc private func systemWillSleep(_ note: Notification) {
        pollTimer?.invalidate()
        pendingMountCanary = false
        mountDebounceWorkItem?.cancel()
        wakeWorkItem?.cancel()
        configRefreshWorkItem?.cancel()
        // Avoid racing IOPMrootDomain handlePowerMessage when PowerManagementService already owns the sleep hold
        guard !PowerManagementService.shared.isShieldRegistered else { return }
        powerStateQueue.async {
            DiskHealthMonitor.shared.noteSystemWillSleep()
        }
    }

    @objc private func systemDidWake(_ note: Notification) {
        DiskArbitrationMonitor.shared.invalidateInventory()
        powerStateQueue.async {
            DiskHealthMonitor.shared.noteSystemDidWake()
        }
        wakeWorkItem?.cancel()
        // Wait 8 seconds for external USB/Thunderbolt buses to re-enumerate before polling
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !DiskHealthMonitor.shared.isSystemSleeping else { return }
            self.refreshHealth(forceCanary: false)
            self.schedulePollingTimer(interval: ConfigManager.shared.currentConfig.pollIntervalSeconds)
        }
        wakeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: work)
    }

    private func refreshHealth(forceCanary: Bool, menuInterval: TimeInterval? = nil, scheduled: Bool = false) {
        cacheLock.lock()
        // Decide under the same lock as poll completion so opens never queue a second pass.
        if let menuInterval,
           !Self.shouldRefreshOnOpen(lastPoll: lastPollTimestamp, now: Date().timeIntervalSince1970,
                                     interval: menuInterval, isRefreshing: isRefreshingHealth) {
            cacheLock.unlock()
            return
        }
        if isRefreshingHealth {
            pendingRefresh = true
            if forceCanary { pendingForceCanary = true }
            cacheLock.unlock()
            return
        }
        isRefreshingHealth = true
        var runForceCanary = forceCanary || pendingForceCanary
        pendingRefresh = false
        pendingForceCanary = false
        cacheLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            var scheduledPoll = scheduled
            while true {
                let started = ProcessInfo.processInfo.systemUptime
                let provider = IOKitTelemetryProvider.shared
                let live = DiskArbitrationMonitor.shared.discover(
                    devices: { provider.physicalDeviceInventory() },
                    mounts: { provider.listLocalMountedVolumes() }
                )
                if let live {
                    let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(
                        forceCanary: runForceCanary, allowNotifications: true, liveInventory: live)
                    let now = Date().timeIntervalSince1970
                    let outbox = AlertOutboxStore.shared
                    let pending = FileManager.default.fileExists(atPath: outbox.filePath)
                    let retry = pending ? outbox.pendingItems(nowTs: now).map(\.nextAttemptAt).filter { $0 > now }.min() : nil
                    // Already-due items are dispatched here once, even when delivery must be deferred.
                    if !DiskHealthMonitor.shared.isSystemSleeping {
                        AlertCoordinator.shared.scheduleOutboxDrain(now: now)
                    }
                    let canary = CanaryProbeService.shared.nextDeadline(for: multi.disks, now: now)
                    let recovery = ParallelDriveProber.shared.nextRecoveryDelay(now: now)
                    let deadline = min(canary, recovery, retry.map { $0 - now } ?? .infinity)
                        + (ProcessInfo.processInfo.systemUptime - started)
                    DispatchQueue.main.async { [scheduledPoll] in
                        self.updateStatusBarButton(with: multi)
                        self.adjustPolling(after: multi, scheduled: scheduledPoll, started: started,
                                           deadline: deadline, retryPending: pending || recovery.isFinite)
                    }
                    self.cacheLock.lock()
                    self.lastPollTimestamp = multi.timestamp
                } else {
                    // An event overtook discovery. Retry after the burst without losing explicit checks.
                    DispatchQueue.main.async { [force = runForceCanary] in
                        self.scheduleInventoryRefresh(forceCanary: force)
                    }
                    self.cacheLock.lock()
                }
                if self.pendingRefresh || self.pendingForceCanary {
                    scheduledPoll = false
                    runForceCanary = self.pendingForceCanary
                    self.pendingRefresh = false
                    self.pendingForceCanary = false
                    self.cacheLock.unlock()
                    continue
                }
                self.isRefreshingHealth = false
                self.cacheLock.unlock()
                break
            }
        }
    }

    static func formatStatusBarTitle(for multi: MultiDiskHealthSnapshot) -> String {
        if multi.disks.count > 1 {
            var maxTemp = 0
            for d in multi.disks where d.hasTemperature && d.temperatureCelsius > maxTemp {
                maxTemp = d.temperatureCelsius
            }
            let tempStr = maxTemp > 0 ? " \(maxTemp)°C" : ""
            if multi.overallSeverity == .critical {
                return " \(multi.disks.count) Disks 🚨\(tempStr)"
            } else if multi.overallSeverity == .warning {
                return " \(multi.disks.count) Disks ⚠️\(tempStr)"
            } else {
                return " \(multi.disks.count) Disks\(tempStr)"
            }
        } else if let snap = multi.primarySnapshot ?? multi.disks.first {
            let rawName: String
            if snap.mountPoint == "/" {
                rawName = snap.bsdName.isEmpty ? "Macintosh HD" : snap.bsdName
            } else if !snap.mountPoint.isEmpty {
                rawName = (snap.mountPoint as NSString).lastPathComponent
            } else {
                rawName = snap.bsdName.isEmpty ? "Disk" : snap.bsdName
            }
            let shortName = rawName.count > 18 ? String(rawName.prefix(16)) + "…" : rawName
            let hasValidTemp = snap.hasTemperature
            if !snap.isMounted || !snap.hardwareFound {
                return " \(shortName) ❌"
            } else if snap.overallSeverity == .critical {
                return hasValidTemp ? " \(shortName) 🚨 \(snap.temperatureCelsius)°C" : " \(shortName) 🚨"
            } else if snap.overallSeverity == .warning {
                return hasValidTemp ? " \(shortName) ⚠️ \(snap.temperatureCelsius)°C" : " \(shortName) ⚠️"
            } else if hasValidTemp {
                return " \(shortName) \(snap.temperatureCelsius)°C"
            } else {
                return " \(shortName) OK"
            }
        }
        return ""
    }

    private func updateStatusBarButton(with multi: MultiDiskHealthSnapshot) {
        guard let button = statusItem.button else { return }

        if lastStatusSymbolSeverity != multi.overallSeverity,
           let configured = cachedStatusImage(for: multi.overallSeverity) {
            button.image = configured
            button.imagePosition = .imageLeading
            lastStatusSymbolSeverity = multi.overallSeverity
        }

        let newTitle = AppDelegate.formatStatusBarTitle(for: multi)
        if !newTitle.isEmpty && button.title != newTitle {
            button.title = newTitle
        }
    }

    @objc private func openDashboard() { openWindow() }
    @objc func openSettings() { openWindow(.general) }
    @objc func openSmartInspector() { openWindow(.smart) }
    @objc func openStatisticsTab() { openWindow(.statistics) }
    @objc func openAutomationTab() { openWindow(.rules) }

    private func openWindow(_ section: SettingsSection? = nil) {
        statusItem.menu?.cancelTracking()
        SettingsWindowController.shared.showSettings(section: section)
    }

    @objc private func exportDiagnosticReportAction() {
        let cachedSnap = DiskHealthMonitor.shared.publishedSnapshot
        DispatchQueue.global(qos: .userInitiated).async {
            if let path = DiagnosticExporter.shared.saveDiagnosticReportToFile(snapshot: cachedSnap) {
                DispatchQueue.main.async {
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: ConfigManager.shared.logsDir)
                }
            }
        }
    }

    @objc private func exportHtmlReportAction() {
        let cachedSnap = DiskHealthMonitor.shared.publishedSnapshot
        DispatchQueue.global(qos: .userInitiated).async {
            if let path = DiagnosticExporter.shared.saveDiagnosticReportHTMLToFile(snapshot: cachedSnap) {
                DispatchQueue.main.async {
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: ConfigManager.shared.logsDir)
                }
            }
        }
    }

    @objc private func runCheckNow() {
        refreshHealth(forceCanary: true)
    }

    @objc private func verifyVolumeNow() {
        DispatchQueue.global(qos: .userInitiated).async {
            DiskHealthMonitor.shared.runVolumeVerification(sendTelegram: true)
        }
    }

    @objc private func sendTelegramReportNow() {
        let selectedKey = DiskHealthMonitor.shared.selectedDashboardDriveKey
        DispatchQueue.global(qos: .userInitiated).async {
            let multi = DiskHealthMonitor.shared.evaluateAllMonitoredDisks(forceCanary: true, allowNotifications: false)
            guard let snap = multi.disks.first(where: { $0.driveKey == selectedKey })
                ?? DiskHealthMonitor.shared.currentSnapshot
                ?? multi.primarySnapshot
                ?? multi.disks.first else {
                return
            }
            let html = TelegramNotifier.shared.formatReportHTML(snapshot: snap, title: "On-Demand Disk Health Report")
            TelegramNotifier.shared.sendMessage(htmlText: html, disableNotification: false)
        }
    }

    @objc private func toggleDailyDigest() {
        let next = !DiskHealthMonitor.shared.publishedDailySummaryEnabled
        dailyDigestItem.state = next ? .on : .off
        DiskHealthMonitor.shared.setDailySummaryEnabledAsync(next)
    }

    @objc private func openVolumeInFinder() {
        let path = DiskHealthMonitor.shared.publishedSnapshot?.mountPoint.isEmpty == false
            ? DiskHealthMonitor.shared.publishedSnapshot!.mountPoint
            : "/"
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func openHealthLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: ConfigManager.shared.logFilePath))
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        mountDebounceWorkItem?.cancel()
        wakeWorkItem?.cancel()
        configRefreshWorkItem?.cancel()
        configCancellable?.cancel()
        configCancellable = nil
        dashboardSizeCancellable?.cancel()
        dashboardSizeCancellable = nil
        DiskArbitrationMonitor.shared.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        OpenMetricsServer.shared.stop()
        PowerManagementService.shared.stopPreSleepShield()
        SingleInstanceLock.shared.release()
    }
}
