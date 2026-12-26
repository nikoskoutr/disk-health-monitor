// ============================================================================
// File: ConfigManager.swift
// Module: Layer 2 (Infrastructure & Configuration)
// Purpose: Manages 5-tier configuration precedence (CLI > Env > .env > config.json > Defaults),
//          atomic 0600 persistence, credential masking, and 5MB rotating event logging.
// Concurrency: Thread-safe via NSRecursiveLock (configLock) and NSLock (logLock).
//              ObservableObject publishing synchronized to @MainActor.
// ============================================================================

import Foundation
import Combine
import Darwin

// MARK: - Configuration Model

/// Strongly-typed configuration schema representing all tunable monitoring parameters.
struct DiskHealthConfig: Codable, Equatable {
    var targetVolumePath: String? = nil
    var targetDeviceQuery: String? = nil
    var monitorAllDisks: Bool = false
    var monitoredTargets: [String] = []
    var requiredSubpaths: [String] = []
    var enableActiveCanary: Bool = true
    var pollIntervalSeconds: TimeInterval = 30.0
    var alertCooldownSeconds: TimeInterval = 3600.0
    var tempWarningCelsius: Int = 58
    var tempCriticalCelsius: Int = 68
    var diskUsedWarningPercent: Double = 85.0
    var diskUsedCriticalPercent: Double = 93.0
    var minFreeSpaceCriticalGB: Double = 15.0
    var minFreeSpaceWarningGB: Double = 30.0
    var minExpectedUsbSpeedBps: UInt64 = 5_000_000_000
    var enableNativeNotifications: Bool = true
    var enableCriticalSoundAlert: Bool = false
    var scheduledVerifyIntervalHours: Int = 0
    var telegramBotToken: String = ""
    var telegramChatId: String = ""
    var webhookUrl: String = ""
    var alertScriptPath: String = ""
    var useKeychainStorage: Bool = false
    var enableActionRulesEngine: Bool = true
    var actionRules: [ActionRule] = ActionRule.defaultStarterRules
    var metricsServerEnabled: Bool = false
    var metricsServerPort: Int = 9102
    var preSleepShieldEnabled: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DiskHealthConfig()
        targetVolumePath = try container.decodeIfPresent(String.self, forKey: .targetVolumePath) ?? defaults.targetVolumePath
        targetDeviceQuery = try container.decodeIfPresent(String.self, forKey: .targetDeviceQuery) ?? defaults.targetDeviceQuery
        monitorAllDisks = try container.decodeIfPresent(Bool.self, forKey: .monitorAllDisks) ?? defaults.monitorAllDisks
        monitoredTargets = try container.decodeIfPresent([String].self, forKey: .monitoredTargets) ?? defaults.monitoredTargets
        requiredSubpaths = try container.decodeIfPresent([String].self, forKey: .requiredSubpaths) ?? defaults.requiredSubpaths
        enableActiveCanary = try container.decodeIfPresent(Bool.self, forKey: .enableActiveCanary) ?? defaults.enableActiveCanary
        pollIntervalSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .pollIntervalSeconds) ?? defaults.pollIntervalSeconds
        alertCooldownSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .alertCooldownSeconds) ?? defaults.alertCooldownSeconds
        tempWarningCelsius = try container.decodeIfPresent(Int.self, forKey: .tempWarningCelsius) ?? defaults.tempWarningCelsius
        tempCriticalCelsius = try container.decodeIfPresent(Int.self, forKey: .tempCriticalCelsius) ?? defaults.tempCriticalCelsius
        diskUsedWarningPercent = try container.decodeIfPresent(Double.self, forKey: .diskUsedWarningPercent) ?? defaults.diskUsedWarningPercent
        diskUsedCriticalPercent = try container.decodeIfPresent(Double.self, forKey: .diskUsedCriticalPercent) ?? defaults.diskUsedCriticalPercent
        minFreeSpaceCriticalGB = try container.decodeIfPresent(Double.self, forKey: .minFreeSpaceCriticalGB) ?? defaults.minFreeSpaceCriticalGB
        minFreeSpaceWarningGB = try container.decodeIfPresent(Double.self, forKey: .minFreeSpaceWarningGB) ?? defaults.minFreeSpaceWarningGB
        minExpectedUsbSpeedBps = try container.decodeIfPresent(UInt64.self, forKey: .minExpectedUsbSpeedBps) ?? defaults.minExpectedUsbSpeedBps
        enableNativeNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableNativeNotifications) ?? defaults.enableNativeNotifications
        enableCriticalSoundAlert = try container.decodeIfPresent(Bool.self, forKey: .enableCriticalSoundAlert) ?? defaults.enableCriticalSoundAlert
        scheduledVerifyIntervalHours = try container.decodeIfPresent(Int.self, forKey: .scheduledVerifyIntervalHours) ?? defaults.scheduledVerifyIntervalHours
        telegramBotToken = try container.decodeIfPresent(String.self, forKey: .telegramBotToken) ?? defaults.telegramBotToken
        telegramChatId = try container.decodeIfPresent(String.self, forKey: .telegramChatId) ?? defaults.telegramChatId
        webhookUrl = try container.decodeIfPresent(String.self, forKey: .webhookUrl) ?? defaults.webhookUrl
        alertScriptPath = try container.decodeIfPresent(String.self, forKey: .alertScriptPath) ?? defaults.alertScriptPath
        useKeychainStorage = try container.decodeIfPresent(Bool.self, forKey: .useKeychainStorage) ?? defaults.useKeychainStorage
        enableActionRulesEngine = try container.decodeIfPresent(Bool.self, forKey: .enableActionRulesEngine) ?? defaults.enableActionRulesEngine
        actionRules = try container.decodeIfPresent([ActionRule].self, forKey: .actionRules) ?? defaults.actionRules
        metricsServerEnabled = try container.decodeIfPresent(Bool.self, forKey: .metricsServerEnabled) ?? defaults.metricsServerEnabled
        metricsServerPort = try container.decodeIfPresent(Int.self, forKey: .metricsServerPort) ?? defaults.metricsServerPort
        preSleepShieldEnabled = try container.decodeIfPresent(Bool.self, forKey: .preSleepShieldEnabled) ?? defaults.preSleepShieldEnabled
    }

    func validated() -> DiskHealthConfig {
        var v = self
        if !v.pollIntervalSeconds.isFinite || v.pollIntervalSeconds < 5.0 { v.pollIntervalSeconds = 30.0 }
        v.pollIntervalSeconds = max(5.0, min(v.pollIntervalSeconds, 86_400.0))
        if !v.alertCooldownSeconds.isFinite || v.alertCooldownSeconds < 0.0 { v.alertCooldownSeconds = 3600.0 }
        v.alertCooldownSeconds = min(v.alertCooldownSeconds, 604_800.0)
        v.scheduledVerifyIntervalHours = max(0, min(v.scheduledVerifyIntervalHours, 8760))
        v.tempWarningCelsius = max(20, min(v.tempWarningCelsius, 110))
        v.tempCriticalCelsius = max(v.tempWarningCelsius + 1, min(v.tempCriticalCelsius, 120))
        if !v.diskUsedWarningPercent.isFinite { v.diskUsedWarningPercent = 85.0 }
        v.diskUsedWarningPercent = max(10.0, min(v.diskUsedWarningPercent, 98.0))
        if !v.diskUsedCriticalPercent.isFinite { v.diskUsedCriticalPercent = 93.0 }
        v.diskUsedCriticalPercent = max(v.diskUsedWarningPercent + 1.0, min(v.diskUsedCriticalPercent, 99.9))
        if !v.minFreeSpaceWarningGB.isFinite { v.minFreeSpaceWarningGB = 30.0 }
        v.minFreeSpaceWarningGB = max(1.0, v.minFreeSpaceWarningGB)
        if !v.minFreeSpaceCriticalGB.isFinite { v.minFreeSpaceCriticalGB = 15.0 }
        v.minFreeSpaceCriticalGB = max(0.5, min(v.minFreeSpaceCriticalGB, v.minFreeSpaceWarningGB - 0.5))
        v.metricsServerPort = max(1024, min(v.metricsServerPort, 65535))
        for i in v.actionRules.indices {
            v.actionRules[i].requiredConsecutivePolls = max(1, min(v.actionRules[i].requiredConsecutivePolls, 20))
            let cd = v.actionRules[i].cooldownSeconds
            v.actionRules[i].cooldownSeconds = max(60.0, min(cd.isFinite ? cd : 1800.0, 604_800.0))
            if !v.actionRules[i].thresholdValue.isFinite {
                v.actionRules[i].thresholdValue = 0.0
            }
        }
        return v
    }
}

final class ConfigManager: ObservableObject, @unchecked Sendable {
    static let shared = ConfigManager()

    let configDir: String
    let stateDir: String
    let logsDir: String

    var stateFilePath: String { "\(stateDir)/state.json" }
    var historyFilePath: String { "\(stateDir)/history.json" }
    var configFilePath: String { "\(configDir)/config.json" }
    var logFilePath: String { "\(logsDir)/health.log" }
    var latestJsonPath: String { "\(stateDir)/latest_status.json" }

    private let configLock = NSRecursiveLock()
    private var persistedConfig: DiskHealthConfig
    private var _config: DiskHealthConfig
    private(set) var dotEnvTelegramToken: String? = nil
    private(set) var dotEnvChatId: String? = nil
    private(set) var dotEnvWebhookUrl: String? = nil

    static func isSecureUserOwnedFile(atPath path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) != 0 {
            return false
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        let uid = getuid()
        guard st.st_uid == uid || st.st_uid == 0 else {
            return false
        }
        guard (st.st_mode & 0o022) == 0 else {
            return false
        }
        return true
    }

    var config: DiskHealthConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return _config
    }

    private func notifyObjectWillChangeOnMain() {
        if Thread.isMainThread {
            self.objectWillChange.send()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
    }

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        // 1. Resolve User Configuration Directory
        if let envConfigDir = ProcessInfo.processInfo.environment["DISK_HEALTH_CONFIG_DIR"], !envConfigDir.isEmpty {
            self.configDir = (envConfigDir as NSString).standardizingPath
        } else {
            let userConfig = "\(home)/.config/disk-health-monitor"
            let appSupport = "\(home)/Library/Application Support/DiskHealthMonitor"

            if FileManager.default.fileExists(atPath: userConfig) ||
               (try? FileManager.default.createDirectory(atPath: userConfig, withIntermediateDirectories: true)) != nil {
                self.configDir = userConfig
            } else if FileManager.default.fileExists(atPath: appSupport) ||
                      (try? FileManager.default.createDirectory(atPath: appSupport, withIntermediateDirectories: true)) != nil {
                self.configDir = appSupport
            } else {
                self.configDir = userConfig
            }
        }
        let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(atPath: self.configDir, withIntermediateDirectories: true, attributes: dirAttrs)
        try? FileManager.default.setAttributes(dirAttrs, ofItemAtPath: self.configDir)
        SecretStore.shared.configDir = self.configDir

        // 2. Resolve State and Logs Directory (stateDir stays pinned to configDir; DISK_HEALTH_LOGS_DIR moves logs only)
        self.stateDir = self.configDir
        if let envLogsDir = ProcessInfo.processInfo.environment["DISK_HEALTH_LOGS_DIR"], !envLogsDir.isEmpty {
            self.logsDir = (envLogsDir as NSString).standardizingPath
        } else {
            self.logsDir = "\(self.configDir)/logs"
        }
        try? FileManager.default.createDirectory(atPath: self.logsDir, withIntermediateDirectories: true, attributes: dirAttrs)
        try? FileManager.default.createDirectory(atPath: self.stateDir, withIntermediateDirectories: true, attributes: dirAttrs)

        // 3. Load JSON configuration (preserve corrupt backup rather than silently wiping user config)
        var loadedConfig = DiskHealthConfig()
        let configPath = "\(self.configDir)/config.json"
        if FileManager.default.fileExists(atPath: configPath) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: configPath)) {
                if let decoded = try? JSONDecoder().decode(DiskHealthConfig.self, from: data) {
                    loadedConfig = decoded.validated()
                } else {
                    let backupPath = "\(configPath).corrupt.\(Int(Date().timeIntervalSince1970))"
                    _ = AtomicFileWriter.writeRestricted(data: data, toPath: backupPath, permissions: 0o600)
                    fputs("Warning: Failed to decode \(configPath); preserved backup at \(backupPath)\n", stderr)
                }
            }
        }
        SecretStore.shared.useKeychainOptIn = loadedConfig.useKeychainStorage

        // 4. Migrate plaintext Telegram Bot Token & Webhook URL into SecretStore (only redact if secret write succeeded)
        var needsResave = false
        if ConfigManager.isRealSecretToken(loadedConfig.telegramBotToken) {
            if SecretStore.shared.setSecret(loadedConfig.telegramBotToken, forKey: "telegramBotToken", allowInteractiveKeychain: false) {
                loadedConfig.telegramBotToken = "REDACTED_IN_KEYCHAIN"
                needsResave = true
            }
        }
        if ConfigManager.isRealSecretToken(loadedConfig.webhookUrl) {
            if SecretStore.shared.setSecret(loadedConfig.webhookUrl, forKey: "webhookUrl", allowInteractiveKeychain: false) {
                loadedConfig.webhookUrl = "REDACTED_IN_KEYCHAIN"
                needsResave = true
            }
        }
        if needsResave {
            ConfigManager.saveSanitizedConfigFile(loadedConfig, path: configPath)
        }
        self.persistedConfig = loadedConfig

        // 5. Apply .env configuration (runtime overrides without mutating persisted secrets)
        let (dotConfig, dotToken, dotChat, dotWebhook) = ConfigManager.loadDotEnvWithWebhook(into: loadedConfig, configDir: self.configDir)
        self.dotEnvTelegramToken = dotToken
        self.dotEnvChatId = dotChat
        if let dotWebhook = dotWebhook, ConfigManager.isRealSecretToken(dotWebhook) {
            self.dotEnvWebhookUrl = dotWebhook
        }

        // 6. Apply Environment variables
        self._config = ConfigManager.applyEnvironmentVariables(into: dotConfig).validated()

        // Enforce 0600 on config.json via O_NOFOLLOW fchmod (symlink-safe)
        let cfgFd = open(configPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if cfgFd >= 0 {
            fchmod(cfgFd, 0o600)
            close(cfgFd)
        }
    }

    var currentConfig: DiskHealthConfig {
        config
    }

    static func isRealSecretToken(_ token: String) -> Bool {
        return !token.isEmpty &&
               token != "REDACTED_IN_KEYCHAIN" &&
               token != "Stored in Keychain" &&
               token != "•••••••• (Protected)"
    }

    var resolvedTelegramBotToken: String {
        configLock.lock()
        defer { configLock.unlock() }
        if let envToken = ProcessInfo.processInfo.environment["TELEGRAM_BOT_TOKEN"], !envToken.isEmpty {
            return envToken
        }
        if let dotToken = dotEnvTelegramToken, !dotToken.isEmpty {
            return dotToken
        }
        if let secret = SecretStore.shared.getSecret(forKey: "telegramBotToken", allowInteractiveKeychain: false), !secret.isEmpty {
            return secret
        }
        if ConfigManager.isRealSecretToken(_config.telegramBotToken) {
            return _config.telegramBotToken
        }
        return ""
    }

    var resolvedTelegramChatId: String {
        configLock.lock()
        defer { configLock.unlock() }
        if let envChat = ProcessInfo.processInfo.environment["TELEGRAM_CHAT_ID"], !envChat.isEmpty {
            return envChat
        }
        if let dotChat = dotEnvChatId, !dotChat.isEmpty {
            return dotChat
        }
        if !_config.telegramChatId.isEmpty {
            return _config.telegramChatId
        }
        return ""
    }

    var resolvedWebhookUrl: String {
        configLock.lock()
        defer { configLock.unlock() }
        if let envUrl = ProcessInfo.processInfo.environment["WEBHOOK_URL"], !envUrl.isEmpty {
            return envUrl
        }
        if let dotUrl = dotEnvWebhookUrl, !dotUrl.isEmpty {
            return dotUrl
        }
        if let secret = SecretStore.shared.getSecret(forKey: "webhookUrl", allowInteractiveKeychain: false), !secret.isEmpty {
            return secret
        }
        if ConfigManager.isRealSecretToken(_config.webhookUrl) {
            return _config.webhookUrl
        }
        return ""
    }

    var resolvedAlertScriptPath: String {
        configLock.lock()
        defer { configLock.unlock() }
        if let envScript = ProcessInfo.processInfo.environment["ALERT_SCRIPT_PATH"], !envScript.isEmpty {
            return envScript
        }
        if !_config.alertScriptPath.isEmpty {
            return _config.alertScriptPath
        }
        return ""
    }

    static func loadDotEnv(into cfg: DiskHealthConfig, configDir: String) -> (DiskHealthConfig, String?, String?) {
        let (res, tok, chat, _) = loadDotEnvWithWebhook(into: cfg, configDir: configDir)
        return (res, tok, chat)
    }

    /// Opens a file with O_NOFOLLOW, verifies regular-file ownership/mode via fstat (TOCTOU-safe), and reads its UTF-8 content.
    private static func readSecureUserOwnedTextFile(atPath path: String, maxBytes: Int = 262_144) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let uid = getuid()
        guard st.st_uid == uid || st.st_uid == 0 else { return nil }
        guard (st.st_mode & 0o022) == 0 else { return nil }
        guard st.st_size >= 0 && st.st_size <= off_t(maxBytes) else { return nil }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let n = read(fd, &buf, min(buf.count, maxBytes - data.count))
            if n > 0 {
                data.append(buf, count: n)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private static func parseDotEnvValue(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2) ||
           (trimmed.hasPrefix("'") && trimmed.hasSuffix("'") && trimmed.count >= 2) {
            return String(trimmed.dropFirst().dropLast())
        }
        // Strip unquoted inline comment starting with " #" or "\t#"
        if let commentRange = trimmed.range(of: " #") ?? trimmed.range(of: "\t#") {
            return trimmed[..<commentRange.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    static func loadDotEnvWithWebhook(into cfg: DiskHealthConfig, configDir: String) -> (DiskHealthConfig, String?, String?, String?) {
        var result = cfg
        var foundToken: String? = nil
        var foundChatId: String? = nil
        var foundWebhook: String? = nil
        let currentDir = FileManager.default.currentDirectoryPath

        var searchPaths: [String] = []
        if let customEnv = ProcessInfo.processInfo.environment["DISK_HEALTH_ENV_FILE"], !customEnv.isEmpty {
            searchPaths.append((customEnv as NSString).standardizingPath)
        }
        searchPaths.append("\(configDir)/.env")
        if ProcessInfo.processInfo.environment["DISK_HEALTH_DEV_DOTENV"] == "1" {
            searchPaths.append("\(currentDir)/.env")
        }

        var dotEnvMap: [String: String] = [:]
        for path in searchPaths {
            guard let content = readSecureUserOwnedTextFile(atPath: path) else { continue }

            for rawLine in content.components(separatedBy: .newlines) {
                var line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if line.hasPrefix("export ") {
                    line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                }
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    let key = parts[0].trimmingCharacters(in: .whitespaces)
                    let val = parseDotEnvValue(parts[1])
                    if !key.isEmpty && !val.isEmpty {
                        dotEnvMap[key] = val
                    }
                }
            }
            break // Stop after first valid .env file is loaded
        }
        result = applyKeyValueMap(dotEnvMap, into: result)
        foundToken = dotEnvMap["TELEGRAM_BOT_TOKEN"]
        foundChatId = dotEnvMap["TELEGRAM_CHAT_ID"]
        foundWebhook = dotEnvMap["WEBHOOK_URL"]
        return (result, foundToken, foundChatId, foundWebhook)
    }

    static func applyEnvironmentVariables(into cfg: DiskHealthConfig, env: [String: String] = ProcessInfo.processInfo.environment) -> DiskHealthConfig {
        return applyKeyValueMap(env, into: cfg)
    }

    private static func parseBoolFlag(_ val: String) -> Bool {
        let lower = val.lowercased()
        return lower == "true" || val == "1" || lower == "yes" || lower == "on"
    }

    private static func applyKeyValueMap(_ map: [String: String], into cfg: DiskHealthConfig) -> DiskHealthConfig {
        var result = cfg
        if let v = map["DISK_HEALTH_VOLUME"], !v.isEmpty { result.targetVolumePath = v }
        if let v = map["DISK_HEALTH_DEVICE"], !v.isEmpty { result.targetDeviceQuery = v }
        if let v = map["MONITOR_ALL_DISKS"], !v.isEmpty { result.monitorAllDisks = parseBoolFlag(v) }
        if let v = map["DISK_HEALTH_TARGETS"], !v.isEmpty {
            result.monitoredTargets = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let v = map["DISK_HEALTH_REQUIRED_SUBPATHS"], !v.isEmpty {
            result.requiredSubpaths = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let v = map["ENABLE_ACTIVE_CANARY"], !v.isEmpty { result.enableActiveCanary = parseBoolFlag(v) }
        if let v = map["ENABLE_NATIVE_NOTIFICATIONS"], !v.isEmpty { result.enableNativeNotifications = parseBoolFlag(v) }
        if let v = map["ENABLE_CRITICAL_SOUND_ALERT"], !v.isEmpty { result.enableCriticalSoundAlert = parseBoolFlag(v) }
        if let v = map["SCHEDULED_VERIFY_INTERVAL_HOURS"], let val = Int(v), val >= 0 {
            result.scheduledVerifyIntervalHours = val
        }
        if let v = map["POLL_INTERVAL_SECONDS"], let val = TimeInterval(v), val.isFinite, val >= 5.0 { result.pollIntervalSeconds = val }
        if let v = map["ALERT_COOLDOWN_SECONDS"], let val = TimeInterval(v), val.isFinite, val >= 0.0 { result.alertCooldownSeconds = val }
        if let v = map["MIN_EXPECTED_USB_SPEED_BPS"], let val = UInt64(v) { result.minExpectedUsbSpeedBps = val }
        if let v = map["TELEGRAM_CHAT_ID"], !v.isEmpty { result.telegramChatId = v }
        if let v = map["ALERT_SCRIPT_PATH"], !v.isEmpty { result.alertScriptPath = v }
        if let v = map["TEMP_WARNING_CELSIUS"], let val = Int(v) { result.tempWarningCelsius = val }
        if let v = map["TEMP_CRITICAL_CELSIUS"], let val = Int(v) { result.tempCriticalCelsius = val }
        if let v = map["DISK_USED_WARNING_PERCENT"], let val = Double(v), val.isFinite { result.diskUsedWarningPercent = val }
        if let v = map["DISK_USED_CRITICAL_PERCENT"], let val = Double(v), val.isFinite { result.diskUsedCriticalPercent = val }
        if let v = map["MIN_FREE_SPACE_CRITICAL_GB"], let val = Double(v), val.isFinite { result.minFreeSpaceCriticalGB = val }
        if let v = map["MIN_FREE_SPACE_WARNING_GB"], let val = Double(v), val.isFinite { result.minFreeSpaceWarningGB = val }
        if let v = map["DISK_HEALTH_METRICS_SERVER"], !v.isEmpty {
            result.metricsServerEnabled = parseBoolFlag(v)
        }
        if let v = map["DISK_HEALTH_METRICS_ENABLED"], !v.isEmpty {
            result.metricsServerEnabled = parseBoolFlag(v)
        }
        if let v = map["DISK_HEALTH_METRICS_PORT"], let val = Int(v), val >= 1024 && val <= 65535 {
            result.metricsServerPort = val
        }
        if let v = map["DISK_HEALTH_PRE_SLEEP_SHIELD"], !v.isEmpty {
            result.preSleepShieldEnabled = parseBoolFlag(v)
        }
        return result
    }

    // In-memory override for CLI invocations (does not mutate config.json)
    func overrideTarget(volumePath: String?, deviceQuery: String?) {
        configLock.lock()
        var next = self._config
        next.targetVolumePath = volumePath
        next.targetDeviceQuery = deviceQuery
        // Explicit CLI target override scopes execution to that single target
        if volumePath != nil || deviceQuery != nil {
            next.monitorAllDisks = false
            next.monitoredTargets = []
        }
        self._config = next
        configLock.unlock()
        notifyObjectWillChangeOnMain()
    }

    func overrideMonitorAll(_ all: Bool) {
        configLock.lock()
        var next = self._config
        next.monitorAllDisks = all
        self._config = next
        configLock.unlock()
        notifyObjectWillChangeOnMain()
    }

    func setMonitorAllDisks(_ all: Bool) {
        updateConfig { cfg in
            cfg.monitorAllDisks = all
        }
    }

    func setMetricsServer(enabled: Bool, port: Int) {
        updateConfig { cfg in
            cfg.metricsServerEnabled = enabled
            cfg.metricsServerPort = max(1024, min(port, 65535))
        }
    }

    func setPreSleepShield(enabled: Bool) {
        updateConfig { cfg in
            cfg.preSleepShieldEnabled = enabled
        }
        if enabled {
            PowerManagementService.shared.startPreSleepShield()
        } else {
            PowerManagementService.shared.stopPreSleepShield()
        }
    }

    func toggleTargetInMonitoredList(_ target: String) {
        updateConfig { cfg in
            if let idx = cfg.monitoredTargets.firstIndex(of: target) {
                cfg.monitoredTargets.remove(at: idx)
            } else {
                cfg.monitoredTargets.append(target)
            }
        }
    }

    // Persistent target update (e.g. from Menu Bar UI dropdown)
    func updateTarget(volumePath: String?, deviceQuery: String?) {
        updateConfig {
            $0.targetVolumePath = volumePath
            $0.targetDeviceQuery = deviceQuery
        }
    }

    /// Persists the current in-memory `persistedConfig` to `config.json` (used after debounced UI edits).
    func persistCurrentConfig() {
        configLock.lock()
        let toSave = self.persistedConfig
        saveConfigLocked(toSave)
        configLock.unlock()
    }

    func updateConfig(persist: Bool = true, _ updater: (inout DiskHealthConfig) -> Void) {
        configLock.lock()
        let prevBotToken = self.persistedConfig.telegramBotToken
        let prevWebhook = self.persistedConfig.webhookUrl
        updater(&self.persistedConfig)
        self.persistedConfig = self.persistedConfig.validated()
        SecretStore.shared.useKeychainOptIn = self.persistedConfig.useKeychainStorage

        let userUpdatedBotToken = self.persistedConfig.telegramBotToken != prevBotToken
        let userUpdatedWebhook = self.persistedConfig.webhookUrl != prevWebhook

        if ConfigManager.isRealSecretToken(self.persistedConfig.telegramBotToken) {
            if SecretStore.shared.setSecret(self.persistedConfig.telegramBotToken, forKey: "telegramBotToken", allowInteractiveKeychain: false) {
                self.dotEnvTelegramToken = nil
                self.persistedConfig.telegramBotToken = "REDACTED_IN_KEYCHAIN"
            }
        }
        if ConfigManager.isRealSecretToken(self.persistedConfig.webhookUrl) {
            if SecretStore.shared.setSecret(self.persistedConfig.webhookUrl, forKey: "webhookUrl", allowInteractiveKeychain: false) {
                self.dotEnvWebhookUrl = nil
                self.persistedConfig.webhookUrl = "REDACTED_IN_KEYCHAIN"
            }
        }
        let toSave = self.persistedConfig
        if persist {
            saveConfigLocked(toSave)
        }

        // Recompute effective config from updated persistedConfig + .env + env
        let (dotConfig, dotToken, dotChat, dotWebhook) = ConfigManager.loadDotEnvWithWebhook(into: toSave, configDir: self.configDir)
        if !userUpdatedBotToken {
            self.dotEnvTelegramToken = dotToken
        }
        self.dotEnvChatId = dotChat
        if !userUpdatedWebhook {
            self.dotEnvWebhookUrl = (dotWebhook != nil && ConfigManager.isRealSecretToken(dotWebhook!)) ? dotWebhook : nil
        }
        self._config = ConfigManager.applyEnvironmentVariables(into: dotConfig).validated()
        configLock.unlock()
        notifyObjectWillChangeOnMain()
    }

    private func saveConfigLocked(_ cfg: DiskHealthConfig) {
        ConfigManager.saveSanitizedConfigFile(cfg, path: configFilePath)
    }

    private static func saveSanitizedConfigFile(_ cfg: DiskHealthConfig, path: String) {
        var sanitized = cfg
        if !sanitized.telegramBotToken.isEmpty {
            if ConfigManager.isRealSecretToken(sanitized.telegramBotToken) {
                if SecretStore.shared.setSecret(sanitized.telegramBotToken, forKey: "telegramBotToken", allowInteractiveKeychain: false) {
                    sanitized.telegramBotToken = "REDACTED_IN_KEYCHAIN"
                }
            } else {
                sanitized.telegramBotToken = "REDACTED_IN_KEYCHAIN"
            }
        }
        if !sanitized.webhookUrl.isEmpty {
            if ConfigManager.isRealSecretToken(sanitized.webhookUrl) {
                if SecretStore.shared.setSecret(sanitized.webhookUrl, forKey: "webhookUrl", allowInteractiveKeychain: false) {
                    sanitized.webhookUrl = "REDACTED_IN_KEYCHAIN"
                }
            } else {
                sanitized.webhookUrl = "REDACTED_IN_KEYCHAIN"
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(sanitized)
            if !AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600) {
                fputs("saveSanitizedConfigFile failed for \(path)\n", stderr)
            }
        } catch {
            fputs("saveSanitizedConfigFile failed for \(path): \(error.localizedDescription)\n", stderr)
        }
    }

    func exportSanitizedConfigJSON(includeSecrets: Bool = false) -> String {
        configLock.lock()
        var exported = self._config
        let token = resolvedTelegramBotToken
        let webhook = resolvedWebhookUrl
        let chatId = resolvedTelegramChatId
        configLock.unlock()

        if includeSecrets {
            exported.telegramBotToken = token
            exported.webhookUrl = webhook
        } else {
            exported.telegramBotToken = token.isEmpty ? "" : "•••••••• (Protected)"
            exported.webhookUrl = webhook.isEmpty ? "" : "•••••••• (Protected)"
        }
        if exported.telegramChatId.isEmpty {
            exported.telegramChatId = chatId
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(exported), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    @discardableResult
    func importConfig(from data: Data) -> Bool {
        guard let imported = try? JSONDecoder().decode(DiskHealthConfig.self, from: data) else {
            return false
        }
        updateConfig { cfg in
            let existingToken = cfg.telegramBotToken
            let existingWebhook = cfg.webhookUrl
            cfg = imported
            if !ConfigManager.isRealSecretToken(imported.telegramBotToken) {
                cfg.telegramBotToken = existingToken
            }
            if !ConfigManager.isRealSecretToken(imported.webhookUrl) {
                cfg.webhookUrl = existingWebhook
            }
        }
        return true
    }

    @discardableResult
    func importConfigFile(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return importConfig(from: data)
    }

    private let logLock = NSLock()
    private let maxLogFileBytes: Int64 = 5 * 1024 * 1024 // 5 MB
    private var lastLoggedMessage: String = ""
    private var lastLoggedTimestamp: Date = .distantPast
    private var isParentDirVerified: Bool = false

    private static let telegramBotRegex = try? NSRegularExpression(pattern: "bot[0-9]{5,}:[A-Za-z0-9_-]{15,}")
    private static let tokenRegex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])[0-9]{6,}:[A-Za-z0-9_-]{20,}")
    private static let webhookRegex = try? NSRegularExpression(pattern: "https?://[^\\s\"']+/(?:webhooks|api/webhook|hooks)/[^\\s\"']+")
    private static let slackWebhookRegex = try? NSRegularExpression(pattern: "https?://hooks\\.slack\\.com/services/[^\\s\"']+")
    private static let ntfyGotifyRegex = try? NSRegularExpression(pattern: "https?://(?:ntfy\\.sh/[^\\s\"']+|[^\\s\"']+\\?[^\\s\"']*token=[^\\s\"'&]+)")

    static func redactSensitiveLogText(_ text: String) -> String {
        guard text.contains("bot") || text.contains("http") || text.contains(":") else {
            return text
        }
        var sanitized = text
        if let regex = telegramBotRegex {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(location: 0, length: sanitized.utf16.count), withTemplate: "bot<REDACTED_TOKEN>")
        }
        if let regex = tokenRegex {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(location: 0, length: sanitized.utf16.count), withTemplate: "<REDACTED_TOKEN>")
        }
        if let regex = webhookRegex {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(location: 0, length: sanitized.utf16.count), withTemplate: "https://<REDACTED_WEBHOOK_URL>")
        }
        if let regex = slackWebhookRegex {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(location: 0, length: sanitized.utf16.count), withTemplate: "https://hooks.slack.com/services/<REDACTED>")
        }
        if let regex = ntfyGotifyRegex {
            sanitized = regex.stringByReplacingMatches(in: sanitized, range: NSRange(location: 0, length: sanitized.utf16.count), withTemplate: "https://<REDACTED_WEBHOOK_URL>")
        }
        return sanitized
    }

    func log(_ message: String, deduplicateBurstWindow: TimeInterval = 2.0) {
        logLock.lock()
        defer { logLock.unlock() }

        let redactedMessage = ConfigManager.redactSensitiveLogText(message)
        let now = Date()
        if deduplicateBurstWindow > 0,
           redactedMessage == lastLoggedMessage,
           now.timeIntervalSince(lastLoggedTimestamp) < deduplicateBurstWindow {
            return
        }
        lastLoggedMessage = redactedMessage
        lastLoggedTimestamp = now

        let line = "[\(isoTimestampFormatter.string(from: now))] \(redactedMessage)\n"
        guard let data = line.data(using: .utf8) else { return }

        if !isParentDirVerified {
            let fm = FileManager.default
            let parentDir = (logFilePath as NSString).deletingLastPathComponent
            if !fm.fileExists(atPath: parentDir) {
                try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
            }
            isParentDirVerified = true
        }

        var fd = open(logFilePath, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0 && errno == ENOENT {
            let parentDir = (logFilePath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            fd = open(logFilePath, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        if fd >= 0 {
            let currentSize = lseek(fd, 0, SEEK_END)
            if currentSize > maxLogFileBytes {
                if flock(fd, LOCK_EX) == 0 {
                    // Re-verify size under flock so concurrent CLI/LaunchAgent runs do not double-rotate
                    var st = stat()
                    if stat(logFilePath, &st) == 0 && st.st_size > maxLogFileBytes {
                        let rotatedPath = "\(logFilePath).1"
                        _ = Darwin.rename(logFilePath, rotatedPath)
                    }
                    flock(fd, LOCK_UN)
                }
                close(fd)
                fd = open(logFilePath, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
        }

        if fd >= 0 {
            fchmod(fd, 0o600)
            data.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                var bytesWritten = 0
                let totalBytes = data.count
                while bytesWritten < totalBytes {
                    let rc = write(fd, base.advanced(by: bytesWritten), totalBytes - bytesWritten)
                    if rc < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    if rc == 0 { break }
                    bytesWritten += rc
                }
            }
            close(fd)
        }
    }
}
