// ============================================================================
// File: SecretStore.swift
// Module: Layer 2 (Infrastructure & Security)
// Purpose: Opt-in macOS Keychain state machine and hardened atomic 0600 POSIX file
//          writer preventing unprompted modal dialogs during headless/daemon execution.
// Concurrency: Thread-safe via NSRecursiveLock (lock).
// ============================================================================

import Foundation
import Security
import Darwin

// MARK: - POSIX Atomic File Writer with Hardened 0600 Permissions

/// Atomic file replacement utility enforcing POSIX 0600 permissions and O_NOFOLLOW symlink safety.
enum AtomicFileWriter {
    @discardableResult
    static func writeRestricted(data: Data, toPath path: String, permissions: mode_t = 0o600) -> Bool {
        let fm = FileManager.default
        let parentDir = (path as NSString).deletingLastPathComponent
        if !parentDir.isEmpty && !fm.fileExists(atPath: parentDir) {
            try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir)
        }

        let tmpPath = "\(path).tmp.\(getpid()).\(UUID().uuidString)"
        let fd = open(tmpPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard fd >= 0 else { return false }
        fchmod(fd, permissions)

        let writtenOk: Bool = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return data.isEmpty }
            var totalWritten = 0
            while totalWritten < data.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                totalWritten += n
            }
            return true
        }

        guard writtenOk, fsync(fd) == 0 else {
            close(fd)
            unlink(tmpPath)
            return false
        }
        close(fd)

        if rename(tmpPath, path) != 0 {
            unlink(tmpPath)
            return false
        }
        return true
    }
}

// MARK: - Keychain Integration State Machine

enum KeychainIntegrationState: Equatable, Sendable {
    case localOnlyDefault
    case keychainLockedOrUnverified
    case keychainReadyAndUnlocked
    case accessDenied(Int32)
    case error(Int32)

    var statusBadgeText: String {
        switch self {
        case .localOnlyDefault:
            return "Local Restricted Storage (.env / .secrets.json 0600)"
        case .keychainLockedOrUnverified:
            return "macOS Keychain (Locked — Click Unlock to Read)"
        case .keychainReadyAndUnlocked:
            return "macOS Keychain (Unlocked & Active)"
        case .accessDenied:
            return "Keychain Access Denied — Using Local .secrets.json (0600)"
        case .error(let code):
            return "Keychain Unavailable (OSStatus \(code)) — Using .secrets.json (0600)"
        }
    }

    var isAccessDenied: Bool {
        if case .accessDenied = self { return true }
        return false
    }
}

// MARK: - Keychain Security & Secret Management

final class SecretStore: @unchecked Sendable {
    static let shared = SecretStore()
    private let serviceName = "io.github.disk-health-monitor"
    private let lock = NSRecursiveLock()
    private var _configDir: String? = nil
    private var _keychainState: KeychainIntegrationState = .localOnlyDefault
    private var _useKeychainOptIn: Bool = false
    private var sessionKeychainCache: [String: String] = [:]
    private var cachedFallbackPath: String? = nil
    private var cachedFallbackSecrets: [String: String]? = nil
    private var _simulatedKeychainStatusForTesting: OSStatus? = nil

    /// Test injection hook to simulate macOS Keychain OSStatus responses (e.g. errSecAuthFailed / -25293 or errSecUserCanceled / -128) without triggering a GUI modal dialog during automated tests.
    var simulatedKeychainStatusForTesting: OSStatus? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _simulatedKeychainStatusForTesting
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _simulatedKeychainStatusForTesting = newValue
        }
    }

    var configDir: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _configDir
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if _configDir != newValue {
                _configDir = newValue
                cachedFallbackPath = nil
                cachedFallbackSecrets = nil
            }
        }
    }

    var keychainState: KeychainIntegrationState {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _keychainState
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _keychainState = newValue
        }
    }

    var useKeychainOptIn: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _useKeychainOptIn
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _useKeychainOptIn = newValue
            if !newValue && !_keychainState.isAccessDenied {
                _keychainState = .localOnlyDefault
            } else if newValue && _keychainState == .localOnlyDefault {
                _keychainState = .keychainLockedOrUnverified
            }
        }
    }

    private var isCustomConfigDirOverride: Bool {
        if let env = ProcessInfo.processInfo.environment["DISK_HEALTH_CONFIG_DIR"], !env.isEmpty {
            return true
        }
        return false
    }

    var fallbackSecretsPath: String {
        let base: String
        if let dir = configDir, !dir.isEmpty {
            base = dir
        } else if let env = ProcessInfo.processInfo.environment["DISK_HEALTH_CONFIG_DIR"], !env.isEmpty {
            base = (env as NSString).standardizingPath
        } else {
            base = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/disk-health-monitor"
        }
        return "\(base)/.secrets.json"
    }

    private init() {}

    /// Reset session cache and state for unit tests.
    func resetForTesting() {
        lock.lock()
        defer { lock.unlock() }
        _simulatedKeychainStatusForTesting = nil
        sessionKeychainCache.removeAll()
        cachedFallbackPath = nil
        cachedFallbackSecrets = nil
        _useKeychainOptIn = false
        _keychainState = .localOnlyDefault
    }

    /// Stores a secret.
    /// - IMPORTANT: By default (`allowInteractiveKeychain == false`), this writes ONLY to the local `0600` `.secrets.json` file (and updates the in-memory session cache) so it NEVER triggers an unprompted macOS Keychain popup.
    /// - If `allowInteractiveKeychain == true` (called when user explicitly clicks "Onboard to Keychain"), it writes to the macOS Keychain and handles denial gracefully.
    @discardableResult
    func setSecret(_ value: String, forKey key: String, allowInteractiveKeychain: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if value.isEmpty {
            return deleteSecret(forKey: key, allowInteractiveKeychain: allowInteractiveKeychain)
        }

        // Always persist to 0600 fallback file first so credentials are never lost even if Keychain is denied or locked
        guard var secrets = loadFallbackSecrets(forMutation: true) else {
            return false
        }
        secrets[key] = value
        let localSaved = saveFallbackSecrets(secrets)
        guard localSaved else {
            return false
        }
        sessionKeychainCache[key] = value

        guard allowInteractiveKeychain && _useKeychainOptIn else {
            return localSaved
        }

        let kcResult = writeSecretToKeychainInteractiveLocked(value, forKey: key)
        switch kcResult {
        case .success:
            return true
        case .failure:
            // Fallback file already saved above; return localSaved so caller never breaks
            return localSaved
        }
    }

    /// Reads a secret without EVER triggering an unprompted macOS Keychain modal dialog.
    /// Only reads from macOS Keychain if `allowInteractiveKeychain == true` (explicit user button click).
    func getSecret(forKey key: String, allowInteractiveKeychain: Bool = false) -> String? {
        lock.lock()
        defer { lock.unlock() }

        // 1. Check in-memory session cache first
        if let cached = sessionKeychainCache[key], !cached.isEmpty {
            return cached
        }

        // 2. Check local 0600 .secrets.json file (cached in memory to avoid repeated disk reads on absent keys)
        let fallback = loadFallbackSecrets(forMutation: false) ?? [:]
        if let val = fallback[key], !val.isEmpty {
            sessionKeychainCache[key] = val
            return val
        }

        // 3. Only query macOS Keychain if explicitly requested by user interaction
        guard allowInteractiveKeychain && _useKeychainOptIn else {
            return nil
        }

        if let simulated = _simulatedKeychainStatusForTesting {
            handleKeychainFailureStatusLocked(simulated)
            return nil
        }

        guard !isCustomConfigDirOverride else {
            return nil
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let str = String(data: data, encoding: .utf8),
           !str.isEmpty {
            sessionKeychainCache[key] = str
            _keychainState = .keychainReadyAndUnlocked
            return str
        } else if status != errSecItemNotFound {
            handleKeychainFailureStatusLocked(status)
        }

        return nil
    }

    /// Explicit User Action: Onboards the provided secrets into macOS Keychain (or unlocks existing ones).
    /// Releases internal lock during interactive Security framework calls so UI/config readers never stall on a modal prompt.
    func onboardOrUnlockKeychainInteractive(secretsToStore: [String: String]) -> Result<KeychainIntegrationState, DiskHealthError> {
        lock.lock()
        _useKeychainOptIn = true

        // Always ensure non-empty secrets are saved in local 0600 fallback first so nothing is lost on Deny.
        // Fail closed when existing .secrets.json is unreadable or corrupt to avoid wiping other secrets.
        let secretsPath = fallbackSecretsPath
        guard var localSecrets = loadFallbackSecrets(forMutation: true) else {
            lock.unlock()
            return .failure(.fileWriteFailed(path: secretsPath, underlying: "Existing local secrets file is unreadable or corrupt"))
        }
        var updatedLocal = false
        for (k, v) in secretsToStore where !v.isEmpty {
            if localSecrets[k] != v {
                localSecrets[k] = v
                updatedLocal = true
            }
        }
        if updatedLocal {
            guard saveFallbackSecrets(localSecrets) else {
                lock.unlock()
                return .failure(.fileWriteFailed(path: secretsPath, underlying: "Failed to persist local 0600 secrets backup"))
            }
        }
        for (k, v) in secretsToStore where !v.isEmpty {
            sessionKeychainCache[k] = v
        }

        if let simulated = _simulatedKeychainStatusForTesting {
            if simulated == errSecSuccess {
                _keychainState = .keychainReadyAndUnlocked
                lock.unlock()
                return .success(.keychainReadyAndUnlocked)
            } else {
                let err = handleKeychainFailureStatusLocked(simulated)
                lock.unlock()
                return .failure(err)
            }
        }

        if isCustomConfigDirOverride {
            _keychainState = .keychainReadyAndUnlocked
            lock.unlock()
            return .success(.keychainReadyAndUnlocked)
        }
        let secretsSnapshot = localSecrets
        lock.unlock()

        // Write non-empty secrets to Keychain interactively outside lock
        for (key, val) in secretsSnapshot where !val.isEmpty {
            let status = writeSecretToKeychainRaw(val, forKey: key)
            if status != errSecSuccess {
                lock.lock()
                let err = handleKeychainFailureStatusLocked(status)
                lock.unlock()
                return .failure(err)
            }
        }

        // Also attempt to read telegramBotToken and webhookUrl from Keychain if local was empty
        var recovered: [String: String] = [:]
        for key in ["telegramBotToken", "webhookUrl"] where (secretsSnapshot[key] ?? "").isEmpty {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: key,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecSuccess,
               let data = item as? Data,
               let str = String(data: data, encoding: .utf8),
               !str.isEmpty {
                recovered[key] = str
            } else if status != errSecItemNotFound && status != errSecSuccess {
                lock.lock()
                let err = handleKeychainFailureStatusLocked(status)
                lock.unlock()
                return .failure(err)
            }
        }

        lock.lock()
        if !recovered.isEmpty {
            if var merged = loadFallbackSecrets(forMutation: true) {
                for (k, v) in recovered {
                    merged[k] = v
                }
                if saveFallbackSecrets(merged) {
                    for (k, v) in recovered {
                        sessionKeychainCache[k] = v
                    }
                }
            } else {
                for (k, v) in recovered {
                    sessionKeychainCache[k] = v
                }
            }
        }
        _keychainState = .keychainReadyAndUnlocked
        lock.unlock()
        return .success(.keychainReadyAndUnlocked)
    }

    /// Disables macOS Keychain integration and uses strictly `.secrets.json` (0600) + `.env`.
    func switchToLocalRestrictedStorageOnly() {
        lock.lock()
        defer { lock.unlock() }
        _useKeychainOptIn = false
        _keychainState = .localOnlyDefault
    }

    @discardableResult
    func deleteSecret(forKey key: String, allowInteractiveKeychain: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard var secrets = loadFallbackSecrets(forMutation: true) else {
            return false
        }
        secrets.removeValue(forKey: key)
        let localOk = saveFallbackSecrets(secrets)
        if localOk {
            sessionKeychainCache.removeValue(forKey: key)
        }

        if allowInteractiveKeychain && _useKeychainOptIn && !isCustomConfigDirOverride && _simulatedKeychainStatusForTesting == nil {
            _ = deleteSecretFromKeychainLocked(key: key)
        }
        return localOk
    }

    // MARK: - Private Keychain Helpers

    private func writeSecretToKeychainRaw(_ value: String, forKey key: String) -> OSStatus {
        guard let data = value.data(using: .utf8) else {
            return errSecParam
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            let updateAttrs: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(query as CFDictionary, updateAttrs as CFDictionary)
            if updateStatus == errSecSuccess || isUserDeniedOrCancelled(updateStatus) {
                return updateStatus
            }
            // If ad-hoc signature changed across rebuilds, recreate the item
            _ = SecItemDelete(query as CFDictionary)
            var newQuery = query
            newQuery[kSecValueData as String] = data
            newQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(newQuery as CFDictionary, nil)
        } else if status == errSecItemNotFound {
            var newQuery = query
            newQuery[kSecValueData as String] = data
            newQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(newQuery as CFDictionary, nil)
        }
        return status
    }

    private func writeSecretToKeychainInteractiveLocked(_ value: String, forKey key: String) -> Result<Void, DiskHealthError> {
        guard value.data(using: .utf8) != nil else {
            return .failure(.secretStoreFailure(key: key))
        }

        if let simulated = _simulatedKeychainStatusForTesting {
            if simulated == errSecSuccess {
                _keychainState = .keychainReadyAndUnlocked
                return .success(())
            } else {
                return .failure(handleKeychainFailureStatusLocked(simulated))
            }
        }

        if isCustomConfigDirOverride {
            _keychainState = .keychainReadyAndUnlocked
            return .success(())
        }

        let status = writeSecretToKeychainRaw(value, forKey: key)
        if status == errSecSuccess {
            _keychainState = .keychainReadyAndUnlocked
            return .success(())
        }
        return .failure(handleKeychainFailureStatusLocked(status))
    }

    private func isUserDeniedOrCancelled(_ status: OSStatus) -> Bool {
        return status == errSecAuthFailed ||           // -25293 (User clicked Deny or auth failed)
               status == errSecUserCanceled ||         // -128   (User cancelled dialog)
               status == errSecInteractionNotAllowed   // -25308 (Headless / interaction disallowed)
    }

    @discardableResult
    private func handleKeychainFailureStatusLocked(_ status: OSStatus) -> DiskHealthError {
        _useKeychainOptIn = false
        if isUserDeniedOrCancelled(status) {
            _keychainState = .accessDenied(status)
            return .keychainAccessDenied(status: status)
        } else {
            _keychainState = .error(status)
            return .keychainOperationFailed(status: status)
        }
    }

    private func deleteSecretFromKeychainLocked(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func loadFallbackSecrets(forMutation: Bool) -> [String: String]? {
        let path = fallbackSecretsPath
        if !forMutation, cachedFallbackPath == path, let cached = cachedFallbackSecrets {
            return cached
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT {
                cachedFallbackPath = path
                cachedFallbackSecrets = [:]
                return [:]
            }
            return forMutation ? nil : [:]
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_uid == getuid() || st.st_uid == 0),
              (st.st_mode & 0o077) == 0,
              st.st_size >= 0 && st.st_size <= 262_144 else {
            return forMutation ? nil : [:]
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < 262_144 {
            let n = read(fd, &buf, min(buf.count, 262_144 - data.count))
            if n > 0 {
                data.append(buf, count: n)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        guard let json = try? JSONDecoder().decode([String: String].self, from: data) else {
            return forMutation ? nil : [:]
        }
        cachedFallbackPath = path
        cachedFallbackSecrets = json
        return json
    }

    @discardableResult
    private func saveFallbackSecrets(_ secrets: [String: String]) -> Bool {
        let path = fallbackSecretsPath
        if secrets.isEmpty {
            if unlink(path) != 0 && errno != ENOENT {
                return false
            }
            cachedFallbackPath = path
            cachedFallbackSecrets = [:]
            return true
        }
        guard let data = try? JSONEncoder().encode(secrets) else {
            return false
        }
        let ok = AtomicFileWriter.writeRestricted(data: data, toPath: path, permissions: 0o600)
        if ok {
            cachedFallbackPath = path
            cachedFallbackSecrets = secrets
        }
        return ok
    }
}
