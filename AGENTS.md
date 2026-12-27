> [!IMPORTANT]
> # CRITICAL AGENT DIRECTIVE: ALWAYS KEEP THIS DOCUMENT UP TO DATE
> Every AI agent or developer modifying this repository MUST synchronize and update this document (`AGENTS.md`) immediately upon completing any code, architecture, configuration, or documentation changes. Never leave this file stale.

# AGENTS.md — Universal Disk Health Monitor (`v3.7.0` Build `20`)

Definitive LLM/Agent reference for `disk-health-monitor`. Token-optimized. Zero fluff.

---

## 1. PROJECT IDENTITY & CORE CONSTRAINTS

- **Name**: Universal Disk Health Monitor (`DiskHealthMonitor.app` / `./disk-health` CLI symlink)
- **Version**: `v3.7.0` (Build `20`), Bundle ID: `io.github.disk-health-monitor`
- **Platform**: macOS 13.0+ (Ventura through macOS 15+ Sequoia). Universal Mach-O Binary (`arm64` Apple Silicon + `x86_64` Intel).
- **Zero External Dependencies**: Compiled directly via `build_and_install.sh` using `clang` (`-std=c11 -O2 -Wall -Wextra -Werror=implicit-function-declaration -Wshadow -fstack-protector-strong`) and `swiftc` (`-O -whole-module-optimization -strict-concurrency=targeted -Xlinker -dead_strip`). Links only native Apple frameworks (`Cocoa`, `SwiftUI`, `IOKit`, `CoreFoundation`, `DiskArbitration`, `Network`, `UserNotifications`, `Security`, `LocalAuthentication`, `UniformTypeIdentifiers`) and Darwin/POSIX libc. No SwiftPM, no CocoaPods, no Swift 5.9+ macro plugins (`@Observable` and `@State` prohibited in standalone `swiftc` builds; use `ObservableObject` / `@Published`).
- **Dual-Mode Single Binary**:
  - **Headless CLI / LaunchAgent**: Synchronous execution with deterministic exit codes (`0` = `HEALTHY`, `1` = `WARNING` / CLI error, `2` = `CRITICAL` / scan failure, `64` = unknown CLI flag).
  - **Menu Bar Agent (`LSUIElement = true`)**: Detaches from controlling TTY via `posix_spawn` (`POSIX_SPAWN_SETSID`), acquires non-blocking `flock` on `~/.config/disk-health-monitor/menubar.lock`, runs `NSApplication` status bar item + popover + 7-tab Settings window (`820x700`).

---

## 2. ARCHITECTURAL TOPOLOGY & SUBSYSTEMS

### Layer 1: C11 / IOKit Hardware Bridge (`src/bridge/`)
- **`src/bridge/DiskHealthBridge.h` & `src/bridge/DiskHealthBridge.c`**:
  - **Role**: Low-level IOKit registry traversal (`IOBlockStorageDevice`, `IOBlockStorageDriver`, `IOMedia`), NVMe SMART Log Page `02h` (`IONVMeSMARTUserClient` COM vtable), SAT ATA / USB pass-through (`BRIDGE-07`), USB/Thunderbolt PHY error & bus reset telemetry (`BRIDGE-08`), physical bad extent LBA resolution (`SCAN-02`), APFS container volume role & capacity inspection (`APFS-03`, strict container `'s'`/`'\0'` prefix boundary + `Encrypted`/`CapacityConsumed`/`getattrlist`), and VFS mount resolution (`getfsstat`).
- **`src/bridge/DiskProcessBridge.c`**:
  - **Role**: Darwin `<libproc.h>` process I/O sampler (`DiskSampleProcessIoMetrics` via shared `listAllSystemPids` with exact `proc_listallpids` PID-count sizing), firmlink-aware open-file blocker inspection (`DiskListOpenFileBlockers`, `DiskListProcessOpenFilesOnMount`), PID-reuse-safe termination & signal verifiers capturing `startTimeSec` via shared `verifyProcessBsdInfo` (`DiskVerifyBlockerForTermination`, `DiskVerifyProcessForSignal`, `DiskIsSafeUserSpaceProcess`), and background I/O throttling (`DiskSetProcessBackgroundIoPriority` via `PRIO_DARWIN_BG`).
- **`src/bridge/DiskPowerHidBridge.c`**:
  - **Role**: CoreGraphics console session check (`DiskIsDarkWakeActive` with `pthread_once_t` symbol lookup) and Apple Silicon NAND die thermal sensor fallback (`DiskReadAppleSiliconStorageDieTemperature` via `IOHIDEventSystemClient` with exact ABI function typedefs, serialized refresh + negative-caching under `sHidCacheMutex`, and 5s valid / 60s unavailable `CLOCK_UPTIME_RAW` TTL).
  - **Key Functions**:
    - `DiskReadHardwareMetrics(targetIdentifier, outMetrics)` (populates `smartSourceType`, `smartFromCache`, `smartReadUptimeNs`, `smartSampleAgeNs`, `busErrorCount`, `busResetCount`, and HID die temperature fallback when SMART temp unavailable)
    - `DiskInvalidateSmartCache(void)` (clears all cached SMART slots and increments `sSmartCacheGeneration` so in-flight pre-wake reads cannot repopulate cache)
    - `DiskListAllDevices(outArray, maxCount)`
    - `DiskFindMountForBlockDevice(deviceBsdName, outMountPoint, maxLen)`
    - `DiskResolvePhysicalExtent(fd, logicalOffset, length, outPhysOffset, outContigBytes)` (`F_LOG2PHYS` / `F_LOG2PHYS_EXT` physical device byte offset pinpointer)
    - `DiskListApfsContainerVolumes(targetBsdOrMount, outContainer, outVolumes, maxVolumes)` (APFS pool capacity and volume role enumeration)
    - `DiskSetProcessBackgroundIoPriority(pid, enable)` (Darwin `PRIO_DARWIN_BG` disk I/O throttler)
    - `DiskListProcessOpenFilesOnMount(pid, mountPath, outList, maxCount)` (enumerates open FDs for a specific PID on a mount, resolving APFS firmlinks)
    - `DiskVerifyBlockerForTermination(pid, expectedStartTimeSec, expectedName, mountPath, outIsZombie)` (checks PID liveness, start time against PID reuse, user ownership, name, and open FD on mount)
    - `DiskVerifyProcessForSignal(pid, expectedName, requireCurrentUid, outIsZombie)`
    - `DiskIsSafeUserSpaceProcess(pid)` (checks PID > 100, not launchd/system daemon, owned by non-root user)
    - `DiskConvertNVMeTemperature(tempRaw)` (validates `233K..423K` $\rightarrow$ `-40°C..150°C`, direct Celsius `1..150`, else `0`)
    - `DiskDecodeNVMeLE128(bytes)` (128-bit little-endian to `uint64_t` with `UINT64_MAX` saturation if upper 64 bits non-zero)
    - `DiskNormalizeLinkSpeedToBps(rawSpeed)` (maps USB speed codes `1..5` $\rightarrow$ `12M, 480M, 5G, 10G, 20G` bps; passes raw bps $\ge 1\text{M}$ through)
    - `DiskExtractCFNumberU64(dict, key)` (clamps negative signed integers to `0`)
    - `DiskSampleProcessIoMetrics(outArray, maxCount)` (Darwin `<libproc.h>` `proc_listallpids` + `proc_pid_rusage(RUSAGE_INFO_V4)` per-PID `ri_diskio_bytesread` / `ri_diskio_byteswritten` sampler)
    - `DiskListOpenFileBlockers(mountPath, outList, maxCount)` (Darwin `<libproc.h>` `proc_listpids` + `PROC_PIDLISTFDS` + `PROC_PIDVNODEPATHTOFD` to locate processes holding open file handles on a volume mount)
    - `DiskIsDarkWakeActive(void)` (checks `kCGSSessionOnConsoleKey` / `kCGSessionOnConsoleKey` dynamically via `dlsym(RTLD_DEFAULT, "CGSessionCopyCurrentDictionary")`)
    - `DiskReadAppleSiliconStorageDieTemperature(void)` (unprivileged `IOHIDEventSystemClient` query for Apple Silicon `NAND CH0 temp` thermal die sensor fallback)
  - **Bridge Invariants**:
    - **APFS Subtree Pruning (`C11-01`)**: `inspectChildrenForDriverStatsRecursive` (max depth 12) prunes `AppleAPFSContainerScheme`, `AppleAPFSContainer`, `AppleAPFSMedia`, and `AppleAPFSVolume` before checking `Whole == true` on `IOMedia`. Prevents virtual APFS containers from clobbering physical whole-disk `bsdName`.
    - **Static Cache & Live BSD Name (`OPT-01`, `UAT2-03`, `BRIDGE-04`, `BRIDGE-09`)**: 64-entry ring buffer `sStaticCache` protected by `sStaticCacheMutex` (`pthread_mutex_t`), keyed by `IORegistryEntryGetRegistryEntryID`. Caches invariant strings (`productName`, `vendorName`, `serialNumber`, `interconnectType`, `linkSpeedBps`, `usbCurrentAvailableMa`, `usbCurrentRequiredMa`, `linkWidthLanes`) and last-known-good NVMe SMART telemetry (`CachedSmartTelemetry`, `hasValidSmartCache`), skips virtual disk images (`isVirtualDiskDevice`), refreshes dynamic parent PHY error/reset counters (`refreshDynamicBusErrorCounters` at depth 16 with single `IORegistryEntryCreateCFProperties` IPC + saturating addition) on cache hits, and **never caches or restores `bsdName` or `mediaUUID`** so `inspectChildrenForDriverStats` always queries live physical whole-disk `IOMedia` child (`kIOMediaUUIDKey`, excluding volume UUIDs and synthetic APFS containers; prevents stale identity after USB hot-replug).
    - **NVMe SMART UserClient Serialization, Sample Age & 2.0s Rate Throttle (`BRIDGE-09`, `v3.7`)**: `sSmartClientMutex` (`pthread_mutex_t`) serializes `IOCreatePlugInInterfaceForService(..., kIONVMeSMARTUserClientTypeID, ...)` and `SMARTReadData` across concurrent threads. Runs **after** live `inspectChildrenForDriverStats` so live `bsdName` and `mediaUUID` validate cached SMART identity before restore. Tracks original acquisition uptime (`CLOCK_UPTIME_RAW`) in `smartReadUptimeNs`, elapsed age in `smartSampleAgeNs`, and cache origin in `smartFromCache`. Preserves the 2.0s TTL throttle (`kSmartCacheTtlNs = 2000000000ULL`, re-checked under `sSmartClientMutex`) and 60s fallback ceiling (`kSmartFallbackMaxAgeNs`), commits fresh SMART payloads only when `sSmartCacheGeneration` is unchanged, uses 6-attempt bounded retry with 25ms backoff (`attempt < 5`), invalidates on identity change (`bsdName`, `mediaUUID`, `serialNumber`), wake (`DiskInvalidateSmartCache()`), or reversed clock (`nowNs < lastSmartReadTimeNs`), and leaves live HID die temp visible when SMART is unavailable. In `AppDelegate.swift`, `refreshHealth` coalesces concurrent invocations via `pendingRefresh`, `pendingForceCanary`, and `pendingRefreshDiskCache`. In `DiskHealthMonitor.swift`, `applyTransientSmartRecovery` preserves original acquisition uptime across bridge cache hits and Swift-only recovery (`<15s` ceiling, no freshness extension), invalidates on identity change, wake, or reversed clock, and keeps independent HID die temp visible with `smartFreshness == .unavailable`.
    - **Bus Precedence, USB Power, APFS Prefix & CFNumber Safety (`SYS-06`, `BRIDGE-02`, `APFS-03`, `v3.2.0`)**: `inspectParentsForBusProperties` (max depth 16) evaluates parent class (`USB`, `Thunderbolt`, `DiskImage`/`HDIX`, `AHCI`/`SATA`, `PCI`/`NVMe`) before normalizing link speed. Extracts USB bus power budgets with per-key mA scaling (`kUSBHostPortPropertyCurrentAllocation` in mA, `BusPowerAvailable` 2mA units, `bMaxPower` 8mA USB 3.x / 2mA USB 2.0) and PCIe/Thunderbolt link width (`LINK-WIDTH`, `Current Link Width`). `extractDiskContainerPrefix` skips `"disk"` before searching slice `'s'`, `DiskResolvePhysicalExtent` validates non-negative offsets and preserves caller `lseek` offset, and `getCFNumberU64` checks `CFNumberIsFloatType` first to safely handle `NaN`/`±Inf` and saturating doubles.
    - **Mount Resolution Fast-Path (`OPT2-02`, `MISSED-04`)**: `DiskFindMountForBlockDevice` uses stack-allocated `struct statfs stackFs[64]` (falling back to `calloc` only if mounts $> 64$) and candidate score pruning (`10` = exact slice match, `6` = `/`, `5` = writable `/Volumes/*`, `4` = RO `/Volumes/*`, `3` = `/System/Volumes/Data`, `1` = EFI/Recovery/Preboot, `0` = `/System/Volumes/*`) to skip redundant IOKit parent walks.

### Layer 2: Domain Models, Config & Security (`src/models/`, `src/config/`, `src/security/`)
- **`src/models/HealthModels.swift` & `src/models/AutomationModels.swift`**:
  - Defines `kAppVersion = "3.7.0"`, `kAppBuildNumber = "20"`, `HealthSeverity` (`.healthy` rank 0, `.warning` rank 1, `.critical` rank 2), `HealthIssue` (`id` = `"\(code):\(detail)"`), `DriveBaselineState` (`firstSeenTimestamp`, `damagedExtents`, `activeIssueCodes`, `lastAlertedMediaErrors`, `baselineAtaReallocatedSectors`, `baselineBusErrors`, `baselineBusResets`), `KnownDriveRecord`, `TimeMachineStatus`, `CanaryStatus`, `DiskPersistentState` (schema v2 with `knownDrives`, `acknowledgedFaults`, `snoozedAlerts`), `DiskHealthSnapshot` (`hasTemperature`, `temperatureValid`, `isRotational`, `rotationRateRpm`, native ATA SMART fields), and `MultiDiskHealthSnapshot` (`fleetIssues`, `timeMachineStatus`).
  - **SMART Source, Freshness, Signal & Bad Extent Models (`v3.0.0`, `v3.7`)**: Tracks `smartSourceType` (0 = Unavailable/None, 1 = Native NVMe, 2 = SAT ATA, 3 = USB Vendor Pass-Through), `SmartFreshness` (`live`, `cached`, `unavailable`), optional `smartFreshness` and `smartAgeSeconds: Double?` (decoded via `decodeIfPresent` so legacy Build 19 snapshots keep `nil` without assuming freshness), `busErrorCount`, `busResetCount`, `damagedExtents: [DamagedPhysicalExtent]`, and `apfsContainer: ApfsContainerFleetMetrics?`.
  - **Declarative Rule Engine Models (`AutomationModels.swift`)**: Defines `ActionTriggerMetric` (14 metrics including event-driven `.systemWillSleep` with `usesNumericThreshold == false`), `ActionConditionOperator` (`>=`, `<=`, `>`, `<`, `==`), `ActionDriveScope` (6 scopes), `ActionExecutionType` (14 actions including `.throttleTopIoProcess` and `.preSleepShield`), `ActionRule` (with resilient `decodeIfPresent` decoder and 5 starter presets `ActionRule.defaultStarterRules`), `ActionExecutionStatus`, and `ActionExecutionRecord`.
  - **Composite `driveKey` & Conservative Replug Identity (`STATE-03`, `RULE-05`, `v3.7`)**: `DiskHealthSnapshot.isPlaceholderSerial(_:)` rejects empty/dummy serials (`00000000`, `0123456789abcdef`, `none`, `n/a`, `unknown`, `generic`, `default`, repeating chars). `KnownDriveRecord` stores optional `mediaUUID` (`decodeIfPresent` for Build 19 compatibility). `DriveIdentity.resolve(serial:bsd:mediaUUID:known:serialCount:)` prefers an unambiguous `(serial, mediaUUID)` match reusing original `driveKey` across BSD renumbering, preserves unique valid serial keys when `mediaUUID == nil` and `serialCount == 1` (only when `existing.driveKey == cleanSerial`), and returns `nil` on ambiguous clones, legacy UUID-less composite keys (`existing.driveKey != cleanSerial`), placeholder serials without UUID, conflicting serial/UUID evidence, or multiple matches (never inferring continuity from path/product name). Unresolved devices carry `identityUnresolved = true`, session-only `session:` identifier, and `IDENTITY_UNRESOLVED` warning issue.
  - **Endurance & 90-Day Rolling Forecasting (`HIST-01`)**: `dailyTerabytesWritten` ($\text{TBW} / \max(1, \text{POH}/24)$), `rolling7dTerabytesWrittenPerDay`, `rolling30dTerabytesWrittenPerDay` (OLS linear regression slope over 30 days), and `estimatedRemainingLifeFormatted` (`Calibrating (< 24h POH)`, `> 10 Years (0% Wear)`, `~X.Y Years`, `Depleted (< 1% left)`).
  - **Zero-Copy C-String Bridging (`OPT2-05`)**: `cStringToSwift<T>(_ tuple: T)` slices raw bytes up to first `0` byte and trims ASCII whitespace in-place before constructing `String`.
  - **Formatters**: Thread-safe `SynchronizedDateFormatter` (`en_US_POSIX` locale, `NSLock`) for `isoTimestampFormatter`, `shortTimeFormatter`, `shortMonthDateFormatter`.
- **`src/models/DiskHealthError.swift`**:
  - `DiskHealthError: LocalizedError, Sendable, Equatable` covering all hardware, mount, canary, surface scan, verification, config, Keychain (`keychainAccessDenied`, `keychainOperationFailed`), file write, and alert script failure modes.
- **`src/security/SubprocessRunner.swift` (`PROC-02`, `PROC-04`)**:
  - Native `posix_spawn` process runner configuring `POSIX_SPAWN_SETPGROUP`, `FD_CLOEXEC` pipes, `/dev/null` on `STDIN_FILENO`, and checked `posix_spawn_file_actions_*` / `posix_spawnattr_*` return codes. Drains stdout/stderr pipes asynchronously with a 1 MiB cap per stream (`maxOutputBytes = 1_048_576`), non-blocking `poll()`, a 0.25s post-exit drain cutoff checked at loop head, and lossy UTF-8 decoding. On timeout, holds the leader unreaped as a zombie to prevent PGID recycling, sends `kill(-pid, SIGTERM)` with a 200ms `procSource`-monitored grace window, unconditionally executes `kill(-pid, SIGKILL)` across the entire process group before reaping `pid` via `waitpid()`. Unified across `ActionRuleEngine`, `ApfsSnapshotService`, `VolumeVerifierService`, `OpenFileBlockerInspector`, and `SettingsViewModel` (`launchctl`).
- **`src/security/SecretStore.swift`**:
  - **`AtomicFileWriter.writeRestricted(data:toPath:permissions:)`**: Creates parent directory with `0700`, writes sibling temp file with `open(..., O_CREAT | O_EXCL | O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)`, `fchmod(0600)`, short-write guarded write loop, `fsync`, `close`, and atomic `rename()`. Zero `umask`/symlink TOCTOU window.
  - **`SecretStore` & `KeychainIntegrationState`**: Zero-prompt default (`useKeychainOptIn = false`, `.localOnlyDefault`). Caches fallback `.secrets.json` (read via `O_NOFOLLOW` + `fstat`, failing closed on corrupt/unreadable files before mutation, updating `sessionKeychainCache` only after `saveFallbackSecrets` succeeds), releases `lock` during interactive `SecItem*` calls, and handles denial gracefully (`errSecAuthFailed`, `errSecUserCanceled`, `errSecInteractionNotAllowed`).
- **`src/security/SingleInstanceLock.swift`**:
  - Non-blocking exclusive lock (`flock(fd, LOCK_EX | LOCK_NB)`) on `~/.config/disk-health-monitor/menubar.lock` opened with `O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC` (`0600`). Writes current PID. Headless CLI commands bypass this lock.
- **`src/config/ConfigManager.swift`**:
  - **5-Tier Precedence**: CLI Flags (`overrideTarget`, `overrideMonitorAll`) > Process Env > `.env` file > `config.json` > Defaults, using a shared `applyKeyValueMap(_:into:)` parser across both `.env` and process environment (`DISK_HEALTH_METRICS_SERVER`, `DISK_HEALTH_METRICS_ENABLED`, `DISK_HEALTH_METRICS_PORT`, `DISK_HEALTH_PRE_SLEEP_SHIELD`).
  - **Pinned Directories (`SEC-01`, `STATE-01`)**: `configDir` defaults to `~/.config/disk-health-monitor` (`0700`, override via `DISK_HEALTH_CONFIG_DIR`). `stateDir` is pinned to `configDir` (`state.json`, `latest_status.json`). `logsDir` defaults to `"\(configDir)/logs"` (override via `DISK_HEALTH_LOGS_DIR`).
  - **Pre-Sleep Shield & Metrics Server Configuration**: `preSleepShieldEnabled` (default `false`), `metricsServerEnabled` (default `false`), and `metricsServerPort` (clamped `1024..65535`, default `9102`).
  - **`.env` Security (`SEC-01`)**: Only loads `$DISK_HEALTH_ENV_FILE` and `"\(configDir)/.env"` (plus `./.env` only if `DISK_HEALTH_DEV_DOTENV=1`). Validates files via `ConfigManager.isSecureUserOwnedFile(atPath:)` (`lstat` regular file, owned by `getuid()` or `0`, not group/world-writable `(st_mode & 0o022) == 0`).
  - **Separated Configs (`CFG-01`)**: Separates `persistedConfig` (written to `config.json`) from `_config` (effective runtime config with `.env`/env overrides). `DiskHealthConfig.validated()` clamps ranges and enforces `warn < crit`.
  - **Rotating Redacted Logger (`LOG-01`)**: `log(_:deduplicateBurstWindow: 2.0)` automatically redacts Telegram bot tokens and webhook URLs (`redactSensitiveLogText`) before writing to `health.log`, deduplicates identical messages within 2s, checks size via `lseek(fd, 0, SEEK_END)`, and rotates `health.log` $\rightarrow$ `health.log.1` at 5 MB.

### Layer 3: Telemetry & Domain Engine (`src/engine/`, `src/diagnostics/`, `src/notifications/`, `src/network/`)
- **`src/engine/ParallelDriveProber.swift` (`CONC-03`, `v3.7`)**:
  - Decoupled parallel drive prober with dedicated `protectedProbeQueue` for internal/`/` mounts plus bounded external `OperationQueue` (max concurrency 4), a 3.0s circuit breaker (`probeTimeoutSeconds: 3.0`), `probeGenerationByMount` / `inFlightStateByMount` de-duplication (invalidated on actual remount via `clearQuarantinedMount`, clearing prior-generation in-flight slots even before deadline expiry and ignoring late completions/timeouts for cache, quarantine, and newer-slot ownership), lock-guarded `ProbeAttemptState` + shared `overallDeadline` (ensuring semaphore-wait timeouts emit `timedOut: true, isQuarantined: false` in `resultBox` instead of omitting drives, abort late slot acquisitions cleanly, and count `leakedWorkerCount` only for workers that acquired a slot and remain active), `markTimedOutIfAbsent` leak-accounting protection, `resultLock` synchronization, internal/`/` non-quarantine guarantee, and 120s auto-recovery quarantine TTL (`quarantinedUntilByMount`).
  - Performs slow VFS operations (filesystem inspection, subpath existence checks, APFS container enumeration, canary probes, Dark Wake deferral) outside `engineLock`.
- **`src/engine/PersistentStateStore.swift`**:
  - Encapsulates `flock(LOCK_EX)` synchronized `state.json` load/migration (`loadStateIfAvailable()` returning `nil` on missing/unreadable/corrupt/lock failure; `loadState()` wrapper with `.corrupt` backup) and fail-closed `0600` persistence on `state.lock` (`O_NOFOLLOW`, `EINTR`-safe `flock` and `read`, regular-file `fstat`, 64 MiB cap). Uses 3-way `mergeStates(onDisk:incoming:base:)` (preserving disjoint edits, intentional deletions, non-nil `mediaUUID`, newer `lastVerifyTimestamp`, max fault counts, cooldown recovery rules, and newer on-disk damage / verify timestamps; falling back to initial disjoint 2-way merge when `base == nil`). `saveState` returns committed state or `nil` without advancing `lastSavedState`; `updateStateWithStatus` returns `(state, committed)` (wrapped by `updateState`), applying explicit mutations (snooze/unsnooze, acknowledge, audit clear, `resetBaselines`, scan/verify updates) last within scope while keeping pending edits separate from uncommitted disk state and `lastSavedState` on write failure. `DiskHealthMonitor.resetBaselines()` gates sample clearing and success logging on `committed`. Also handles `latest_status.json` snapshot writes, baseline synchronization (with reboot/replug decrease re-baselining including `baselineUnsafeShutdowns`), and `MISSED-02`-safe `resetBaselines()`.
- **`src/engine/PowerManagementService.swift` (`PWR-01`, `PWR-02`, `DA-02`)**:
  - Bridges IOKit Power Management and CoreGraphics session states on a dedicated serial `powerQueue` under synchronized `lock` (`rootPowerPort`), detecting Dark Wake (`DiskIsDarkWakeActive`) and sharing a 20s pre-sleep deadline across `noteSystemWillSleep` rules and external unmount shielding (clamped `6.0s`/drive within `18.0s`).
  - Traps `kIOMessageSystemWillSleep` (`0xe0000280`) and `kIOMessageSystemHasPoweredOn` via `IORegisterForSystemPower` with barrier-drained teardown (`stopPreSleepShield()`).
  - Implements `withPreventIdleSleepAssertion(name:work:)` utilizing `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep)` with verified `Bool` acquisition before release.
- **`src/engine/ApfsSnapshotService.swift` (`APFS-02`)**:
  - Manages APFS local snapshots (`tmutil listlocalsnapshots` and `tmutil thinlocalsnapshots` with configurable `timeoutSeconds`).
  - Implements `validatedApfsMountPoint` to normalize paths, reject `".."` path components and NUL bytes, verify `statfs` `fstype == "apfs"`, and clamp `targetPurgeBytes` (100MB to 500GB) and urgency (1 to 4).
- **`src/diagnostics/OpenFileBlockerInspector.swift` (`DA-01`)**:
  - Bridges `DiskListOpenFileBlockers` with `startTimeSec` and fail-closed `isTerminatable` (`default: false`), memoizing `DiskVerifyBlockerForTermination` per unique PID.
  - Restricts `unmountVolume(mountPath:force:timeoutSeconds:)` strictly to external `/Volumes/<name>` mounts and validates PID-reuse-safe `SIGTERM`/`SIGKILL` termination (`startTimeSec > 0`).
- **`src/security/PathSafety.swift`**: Canonicalizes mount paths (`canonicalMountKey`), enforces strict boot/system volume guards (`isBootOrSystemVolumePath`) via `statfs` + BSD `disk0` + `/System/Volumes/*` checks, and validates `/Volumes/<name>` external targets.
- **`src/notifications/AlertOutboxStore.swift` (`v3.7`)**: `flock`-synchronized persistent `alert_outbox.jsonl` (`0600`) with per-channel dedup, exponential backoff honoring HTTP `Retry-After` / Telegram `retry_after`, locked Keychain deferral (`isKeychainLockedWarning`), 24h TTL expiry, `shouldAttempt` per-item eligibility skipping without advancing retry counts, and a dedicated nonblocking process-shared drain lease (`alert_outbox.jsonl.drain.lock`, `O_NOFOLLOW | O_CLOEXEC`, `0600`) shared by GUI, CLI, and metrics drains while keeping `alert_outbox.lock` free during network calls. Delivery semantics are **at-least-once after a crash** (a crash between remote acceptance and atomic outbox commit may redeliver on the next eligible drain).
- **`src/engine/DiskArbitrationMonitor.swift`**: `DARegisterDiskUnmountApprovalCallback` / `DARegisterDiskEjectApprovalCallback` observer recording orderly unmount timestamps to distinguish clean unmounts from unexpected cable pulls / dirty disconnects (`HW_DISCONNECTED`).
- **`src/engine/TimeMachineMonitorService.swift`**: Queries `tmutil destinationinfo -X` and `tmutil latestbackup` via `SubprocessRunner` (5s timeout, 15m cache, Dark Wake skip) for fleet-level `TM_BACKUP_STALE` evaluation (escalating to `CRITICAL` when any monitored drive shows media/spare degradation).
- **`src/network/OpenMetricsServer.swift` (`METRICS-01`)**:
  - Serial `lifecycleQueue` dual-stack loopback (`127.0.0.1` + `::1`) HTTP server utilizing `Network.framework` (`NWListener`), fail-closed on non-loopback bind addresses without a Bearer auth token (`resolvedMetricsServerAuthToken`), constant-time Bearer auth on `/metrics`/`/status.json`/`/` while `/healthz` stays unauthenticated, 32-connection cap, graceful FIN close, `431` on `>4096`B headers, `405` with `Allow: GET, HEAD`, overflow-safe counters, and full operational gauges (`disk_health_build_info`, `disk_health_snapshot_timestamp_seconds`, `disk_health_severity`, `disk_smart_valid`, `disk_smart_age_seconds` omitted when unknown/unavailable, `disk_is_mounted`, `disk_is_read_only`, `disk_is_quarantined`, `disk_capacity_total_bytes`, `disk_link_speed_bps`, `disk_damaged_extents_count`, `disk_fleet_issues_total`). Redacted `/status.json` preserves `smartFreshness` and `smartAgeSeconds`.
- **`src/engine/TelemetryProvider.swift`**:
  - `DiskTelemetryProvider` protocol (`inspectFilesystem`, `checkSubpaths`, `runCanaryProbe`, `isDarkWakeActive`, `inspectApfsContainer`, plus shared `physicalDeviceInventory(maxCount:)`) + live `IOKitTelemetryProvider` + testable `MockTelemetryProvider`.
- **`src/engine/HealthRules.swift`**:
  - 16 pure functional per-drive `HealthRule` structs (`StandardHealthRulePipeline.defaultRules`, adding `DamagedExtentsRule` for persisted surface read errors and dedicated ATA SMART evaluation in `SMARTIntegrityAndShutdownRule`) plus `FleetHealthRulePipeline.evaluateFleetIssues` (deduplicated fleet-level `HOST_THERMAL_CRITICAL` and `TM_BACKUP_STALE` with failing-drive `CRITICAL` escalation). Permanent faults (`MEDIA_ERRORS`, `SURFACE_READ_ERRORS`) stay `CRITICAL` (never silenced by baseline advancement) and downgrade to `WARNING` with `"Acknowledged"` badge when explicitly acknowledged until the count increases.
- **`src/engine/CanaryProbeService.swift`**:
  - Per-mount 300s cache (`cacheByMount`). Allocates 4096-byte page-aligned buffers for `F_NOCACHE` DMA compatibility.
- **`src/engine/VolumeVerifierService.swift` (`PROC-04`)**:
  - Runs `/usr/sbin/diskutil verifyVolume <target>` via `SubprocessRunner` with a 180s watchdog and process-group isolation.
- **`src/engine/SurfaceScannerService.swift` (`SCAN-02`)**:
  - Non-destructive direct read scanner (`O_RDONLY | O_NOFOLLOW | O_CLOEXEC` + `fcntl(fd, F_NOCACHE, 1)`), recording `DamagedPhysicalExtent` (capped at 256 per scan even if `F_LOG2PHYS` fails), skipping `SF_DATALESS` files, and aborting immediately on quarantined controllers. Produces explicit `ScanCoverage` (`sampled`, `complete`, `partial`, `cancelled`, `failed`) via `classifyCoverage(...)`, tracking `skippedPermissionFiles`, `skippedDatalessFiles`, `skippedFiles`, `traversalErrors`, `unexpectedEOFCount`, `wasCancelled`, `wasCapped`, and `identityChanged`. Only an uncapped, fully traversed, nonempty, error-free `.full` scan with unchanged identity classifies as `.complete`; `.quick`/`.standard` clean reads classify as `.sampled`.
- **`src/engine/TelemetryHistoryStore.swift` (`HIST-01`, `v3.8`)**:
  - Bounded 180-point ring buffer in `history.json` (same-second dedup keyed by `(tsSec, overallSeverity, sessionId)` with deterministic order in `saveLocked` so zero-elapsed severity transitions and session splits survive), streaming JSONL archive (`O_NOFOLLOW | O_CLOEXEC`, `0600`) isolated per `customFilePath` (`<customFilePath>.archive` or `<configDir>/history`), `TelemetrySampleMetadata` + optional v3.8 `TelemetryHistoryPoint` fields (`smartFreshness`, `temperatureValid`, `temperatureFromHid`, `readThroughputMBps`, `writeThroughputMBps`, `intervalDurationSeconds`, `intervalReadOps`, `intervalWriteOps`, `percentageUsed`, `sessionId`, `probeFailed` — all decoded via `decodeIfPresent` so legacy Build 19/20 rows stay readable for charts without becoming trend evidence).
  - `TelemetryHistoryPoint.from(snapshot:metadata:)` gates wear (`percentageUsed`) strictly on `smartValid && smartFreshness == .live && smartSourceType == 1` (and optional `wearSupported` cannot override non-NVMe sources `0`/`2`/`3`), marks HID temperature independently of SMART, and suppresses failed probes, cached SMART, and unknown/reset intervals. `mergeHourlyBucket(existing:incoming:)` persists one comparable point per UTC hour using the latest eligible sample per metric while never mixing session-relative I/O across distinct `sessionId` values or overwriting valid points with failed probes.
  - `baselinePoints(for:before:)` copies prior 30 days strictly before the current UTC hour from `archiveHourlyByDriveKey` under `lock` and computes outside `lock`; returns `[]` (calibrating) when cold until `preloadArchivesAsync(driveKeys:completion:)` finishes (no synchronous cold disk I/O on hot paths). `pruneArchiveFileIfNeeded` (`minSizeBytes: 128 KB`, 512KB/24h gated) enforces 90-day retention and compacts same-hour entries via `mergeHourlyBucket`.
- **`src/diagnostics/ProcessIoInspector.swift` (`PROC-03`)**:
  - Samples Darwin `DiskSampleProcessIoMetrics` across a configurable interval; `throttleRunawayProcess(forMount:)` samples active I/O culprits first then queries `DiskListProcessOpenFilesOnMount`, protecting system mounts and critical PIDs $\le 100$.
- **`src/engine/DiskHealthMonitor.swift`**:
  - Orchestrates 3-phase lock-split multi-disk evaluations: unlocked Phase A (`collectPhaseATelemetry` with shared `DriveIdentity.resolve` inventory check and `applyTransientSmartRecovery` tracking true `CLOCK_UPTIME_RAW` sample origin in `lastLiveSmartOrigins` under `engineLock`, including SATA/ATA fault counters, `warningTempThresholdC`/`criticalTempThresholdC`, and `protocolType` so `<15s` Swift recovery preserves full health state while excluding cached/recovered samples from new `synchronizeBaselines` SMART anchors, `recentTemperatureSamples`, and `TelemetryHistoryStore` trend evidence), `engineLock` Phase B (`evaluatePreparedTargetLocked` resolving against live `state.knownDrives`, skipping durable `drives`/`knownDrives`/`history`/baseline/verification writes and automated actions for `identityUnresolved` devices, plus batched `TelemetryHistoryStore.flushBatch`), immediate UI publication preserving concurrent `selectDashboardDrive`, and unlocked Phase C (`ActionRuleEngine.executePlannedActions` + gated `recordActionExecutions` + async scheduled verify). `noteSystemDidWake` clears `lastLiveSmartOrigins` and calls `DiskInvalidateSmartCache()`. `runSurfaceReadScan` uses `resolveIdentityForScan` before and after I/O (checking `resolvedKey`, `mediaUUID`, `serialNumber`, `bsdName`): skips `applyScanResult` on unresolved/changed identity (downgrading `.complete` to `.partial`, never assigning replacement-drive errors) and commits `applyScanResult` via `PersistentStateStore.updateStateWithStatus` only when identity is unchanged, leaving `state` intact and returning `ok: false` (downgrading `.complete` to `.partial` so CLI exits `2`) if durable commit fails. `PersistentStateStore.applyScanResult` clears `damagedExtents` and `acknowledgedFaults["\(driveKey):SURFACE_READ_ERRORS"]` only on `.complete` clean scans.
  - Computes independent interval read/write latency (`RULE-01`), interval operation counts and throughput validity (`TelemetrySampleMetadata`), and reconnect/reset-split `sessionId` tracking in `throughputSamplesByDrive` (rotating on `bsdName` change, any counter decrease, backward clock step, or fleet disappearance; preserving baseline with unknown deltas on zero elapsed time; clearing on quarantine/`!hw.found`/`!hw.statsValid`), passing metadata into `TelemetryHistoryStore.recordSnapshot` and `flushBatch` alongside `hidTemperatureValid` (`smartFreshness == .unavailable && hw.temperatureValid && !prepared.isQuarantined`). Computes session-aware baselines (`RULE-02`) and final consolidated `DiskHealthSnapshot` before delegating notification hysteresis/cooldowns (preserving `DAILY_DIGEST` across recovery purges) and dispatch to **`src/notifications/AlertCoordinator.swift`**.
- **`src/diagnostics/DiagnosticExporter.swift`**:
  - Generates JSON diagnostic bundles (masking `telegramChatId` and sanitizing non-finite floats) and 15-check dark-mode HTML RMA reports using full 5-entity `DiagnosticExporter.escapeHTML`, plus UTF-8 boundary-safe reverse-seek log tailing (`readLastLogLines`).
- **`src/notifications/`**:
  - `AlertCoordinator.swift` (adds `scheduleOutboxDrain(now:)` coalesced utility drain with 5s scheduling budget, per-item budget capping, and skip rules for sleeping sessions, disabled channels, locked credentials, and snoozed alerts; shares `AlertOutboxStore` drain lease; at-least-once after crash), `MacOSNotifier.swift` (`UNUserNotificationCenter`), `TelegramNotifier.swift`, and `WebhookNotifier.swift`.

### Layer 4: Presentation & CLI Entrypoint (`src/ui/`, `src/main.swift`)
- **`src/main.swift`**:
  - Validates CLI flags (including `--verify-volume` / `--verify-apfs`, exits `64` on unknown flags while ignoring `-psn_*`, `-NS*`, `-Apple*` LaunchServices args). Exposes SMART source, freshness (`live`/`cached`/`unavailable`), and age (omitted when unknown) across `--list-disks`, `--status`/`--check`, and `--json`. `--surface-scan` prints `ScanCoverage`, skipped/traversal/EOF counts, exits `0` for clean `.sampled` (quick/standard) or `.complete` (full), and exits `2` for incomplete requested `.full` scans or failures.
  - `--metrics-server` executes an initial evaluation and schedules a `DispatchSourceTimer` polling loop so Prometheus gauges stay fresh without launching the GUI.
  - Detaches GUI launches via `POSIX_SPAWN_SETSID` using sanitized `makeDetachedGuiEnvironment`.
- **`src/ui/AppDelegate.swift` & `src/ui/DashboardMenuView.swift`**:
  - Uses `snap.hasTemperature` for menu bar title & UI thermal display (exposing Apple Silicon HID die temp even when full NVMe SMART is unavailable), coalesces concurrent refreshes, calls `AlertCoordinator.shared.scheduleOutboxDrain(now:)` after awake background refreshes (no second timer), and clears mount quarantine/stale probe generation strictly on `NSWorkspace.didMountNotification` remount.
- **`src/ui/SettingsView.swift`, `SettingsViewModel.swift`, `SettingsComponents.swift` & `src/ui/tabs/*.swift`**:
  - 7 tabs (`820x700`), ephemeral `NSWindowDelegate`, shared `SmartAttributeRow` and `SmartAttributesTableView` (reused across `SmartInspectorTab` and `StatisticsAndInsightsTab`), `apfsSnapshotsMount` context tracking, `SubprocessRunner`-based `toggleLaunchAgent`, offloaded unmount/blocker actions, fail-closed `blocker.isTerminatable`, `.onReceive` drive selection reset in `DiagnosticsAndExportTab`, and `.systemWillSleep` condition UI in `AutomationRulesTab`.

---

## 3. HARDENED INVARIANTS & CONCURRENCY HIERARCHY

### Acyclic Lock Order (Never Violate)
```text
Main Thread (@MainActor: reads publishedSnapshot / publishedMultiSnapshot / publishedActionLog lock-free)
  ├─> DiskHealthMonitor.snapshotLock (NSLock, leaf lock for currentSnapshot/currentMultiSnapshot/selectedDashboardDriveKey/isSystemSleeping)
  ├─> AppDelegate.cacheLock (NSLock, leaf lock for icon/menu title refresh coalescing)
  ├─> SettingsViewModel.debounceLock (NSLock, leaf lock, released before SecretStore/ConfigManager)
  ├─> OpenMetricsServer.lock (NSLock, leaf lock for server lifecycle; local bindStateLock/stateLock per listener/connection)
  ├─> SingleInstanceLock.stateLock (NSLock, leaf lock for menubar.lock lifecycle)
  ├─> PowerManagementService.lock (NSLock, leaf lock for rootPowerPort / IOPMAssertion state; serial powerQueue)
  ├─> SurfaceScanCancellationToken.lock (NSLock, leaf lock for cancellation only)
  ├─> Phase A Unlocked Pre-Probe (DiskHealthMonitor.collectPhaseATelemetry — runs OUTSIDE engineLock):
  │     ├─> ParallelDriveProber.lock (NSLock, protectedProbeQueue + external worker pool / inFlightMounts / quarantine TTL; local resultLock)
  │     ├─> TelemetryProvider / DiskHealthBridge.sSmartClientMutex (pthread_mutex_t) -> DiskHealthBridge.sStaticCacheMutex (pthread_mutex_t, leaf)
  │     ├─> DiskPowerHidBridge.sHidCacheMutex (pthread_mutex_t, leaf)
  │     └─> CanaryProbeService.lock (NSLock) -> CanaryProbeService.mountExecutionLocks (NSLock per mount)
  ├─> Phase B DiskHealthMonitor.engineLock (NSRecursiveLock):
  │     ├─> ConfigManager.configLock (NSRecursiveLock)
  │     │     └─> SecretStore.lock (NSRecursiveLock; released during interactive SecItem* calls)
  │     ├─> ConfigManager.logLock (NSLock, leaf lock)
  │     └─> TelemetryHistoryStore.lock (NSLock, leaf lock; async prunes serialized on archivePruneQueue)
  └─> Phase C Unlocked Action Execution (ActionRuleEngine.executePlannedActions — runs OUTSIDE engineLock after UI snapshot publish)
```
1. **Never acquire `engineLock` on the main UI thread**: UI views and `AppDelegate` read `monitor.publishedMultiSnapshot` and `monitor.publishedSnapshot` lock-free or read snapshot copies via leaf `snapshotLock`. `selectDashboardDrive(key:)` updates `@Published` properties immediately on the main thread and syncs internal keys via leaf `snapshotLock`.
2. **Never call `DiskHealthMonitor` while holding `ConfigManager.configLock`**: `ConfigManager` always unlocks `configLock` *before* calling `notifyObjectWillChangeOnMain()`.
3. **Zero Unprompted Keychain Popups**: Never call `SecretStore.getSecret` or `setSecret` with `allowInteractiveKeychain: true` outside `SettingsViewModel.onboardCredentialsToKeychainAction()`.
4. **Strict POSIX `0600` File Creation**: All state, config, secret, log, and exported report files must use `AtomicFileWriter.writeRestricted(..., permissions: 0o600)` or `open(..., O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)`.

---

## 4. EVOLUTION & AUDIT CHRONOLOGY (`v1.0.0` $\rightarrow$ `v3.7.0`)

- **v1.0.0 – v2.1.0 (Rounds 1–8)**: Initial C11 IOKit/NVMe SMART bridge, 12-point health engine, Menu Bar UI, LaunchAgent installer, `SingleInstanceLock` (`O_NOFOLLOW`), Universal Binary (`arm64` + `x86_64`) packager, and GitHub Actions CI.
- **v2.2.0 – v2.3.0 (Rounds 9–12)**: Added multi-tier `F_NOCACHE` surface scanner (`quick`, `standard`, `full`), hardware S.M.A.R.T. inspector (`⌘I`), SSD endurance forecasting, APFS purgeable space accounting, universal webhooks, standalone HTML RMA reports (`⌘H`), `POSIX_SPAWN_SETSID` terminal detachment, 4-layer modular decomposition (25 files), opt-in Keychain state machine (`SecretStore`), `AtomicFileWriter`, and Round 12 pipe-drain/watchdog hardening (15 C tests + 37 Swift tests).
- **v2.4.0 (Pass 1 & Pass 2 Argon Audits)**: Added simultaneous multi-disk monitoring (`monitorAllDisks`, `monitoredTargets`, `--all`), `MultiDiskHealthSnapshot`, 6th Settings tab (`StatisticsAndInsightsTab`, `⌘S`), 32-entry C static registry cache (`sStaticCache`), in-place sector-aligned canary probes, `0400` orphan self-healing, reverse-seek UTF-8 boundary-safe log tailing, and grandchild subprocess termination (`pkill -P`) (15 C tests + 40 Swift tests).
- **v2.5.0 (Adversarial Security & Signal Quality Hardening)**: Fixed cwd `.env` injection (`SEC-01`, `isSecureUserOwnedFile`), pinned `stateDir` to `configDir` (`STATE-01`), added `state.lock` inter-process `flock` and read-only CLI non-mutation (`STATE-02`), alert poll/value hysteresis (`ALERT-01`), interval latency $\Delta\text{time}/\Delta\text{ops}$ (`RULE-01`), session-aware error re-baselining (`RULE-02`), natural read-only FS exemptions (`RULE-03`), duplicate/placeholder serial composite keys (`RULE-05`), and alert script environment scrubbing (`MISSED-03`).
- **v2.6.0 (Build 9 — Full-Timeline Production Hardening)**: Guarded non-USB link speeds against PCIe Gen `1..5` enum collisions (`BRIDGE-02`), filtered virtual `.dmg` disk images and expanded `sStaticCache` to 64 entries (`BRIDGE-04`), unified `DiskHealthSnapshot.isPlaceholderSerial` and composite `snap.driveKey` across `resetBaselines()` and `runVolumeVerification()` (`STATE-03`), added automatic token/webhook regex redaction + 2s burst deduplication in `ConfigManager.log` (`LOG-01`), upgraded canary probe to 4096B page-aligned buffers with `F_FULLFSYNC` (`CANARY-02`), gated APFS purgeable space lookup (`PERF-01`), scoped `HOST_THERMAL_CRITICAL` to internal drives (`RULE-06`) and internal Apple SSD error log delta $\ge 5$ (`RULE-07`), exposed multi-disk checklist in `GeneralSettingsTab` (`UI-03`), and added `NSLocalNetworkUsageDescription` to `Info.plist` (`BUILD-01`). Certified with 16 C tests + 48 Swift tests.
- **v2.7.0 (Build 10 — Argon Architecture & Concurrency Hardening)**: Guarded CoreFoundation in `DiskHealthBridge.h` for pure C11 cross-platform portability (`C11-PORT`), added fast registry ID / partition prefix mount resolution and raw disk caching in `sStaticCache` (`BRIDGE-05`), prioritized physical devices over virtual `.dmg` images in `DiskListAllDevices` (`BRIDGE-06`), added leaf `snapshotLock` decoupling `currentSnapshot`/`currentMultiSnapshot` from `engineLock` (`CONC-01`), disambiguated cloned bridge serials via `customDriveKey` (`STATE-04`), added per-mount canary serialization in `CanaryProbeService` (`CANARY-04`), de-inverted `debounceLock` in `SettingsViewModel` and offloaded diagnostic export I/O (`UI-04`), applied `AtomicFileWriter.writeRestricted` (`0600`) to LaunchAgent generator (`SEC-03`), pre-compiled log redaction regexes and added `EINTR`-safe log write loop (`LOG-02`), and added side-effect-free diagnostic exports (`persistState: false`). Certified with 16 C tests + 49 Swift tests + 5 CLI integration stages passing.
- **v2.8.0 (Build 11 — Declarative Rule-Based Automation Engine, Process I/O Culprit Detector & Historical Sparklines)**: Added `ActionRuleEngine` (`When [Trigger] on [Drive Scope] for [Consecutive Polls] -> Do [Action]`) supporting 13 trigger metrics, 6 drive scopes, poll hysteresis, per-rule cooldowns, boot/system volume safety guards (`isSystemProtectedMount`), dry-run mode, 5 curated presets, and 12 built-in actions (`safeUnmountDrive`, `safeEjectDrive`, `remountReadOnly`, `startTimeMachineBackup`, `thinApfsSnapshots`, `captureTopIoProcesses`, `runMacShortcut`, etc.); added Darwin `<libproc.h>` `DiskSampleProcessIoMetrics` and `ProcessIoInspector` (`--top-io`); added `TelemetryHistoryStore` (`history.json`, 180-point ring buffer, rate-of-change triggers, and SwiftUI trend sparklines in `StatisticsAndInsightsTab`); added USB bus power (`usbCurrentAvailableMa`, `usbCurrentRequiredMa`) and PCIe/TB lane width (`linkWidthLanes`) in `DiskHealthBridge.c` and `SmartInspectorTab`; added 7th Settings tab `AutomationRulesTab` (`⌘A`) and CLI flags `--list-rules`, `--simulate-rule`, and `--top-io`. Certified with 17 C tests + 52 Swift tests + 5 CLI integration stages passing.
- **v2.9.0 – v3.0.0 (Build 12–13 — Parallel Circuit Breakers, SAT SMART, Pre-Sleep Shield, Bad Extent LBA Pinpointer, APFS Container Roles, 90d Wear Forecaster, PHY Link Telemetry & Process I/O Throttler)**:
  1. `CONC-03`: Added `ParallelDriveProber` with bounded concurrency (4 workers) and 3.0s circuit breaker per device, quarantining hung controllers (`IO_CONTROLLER_UNRESPONSIVE`, -55 penalty) without stalling fleet polling.
  2. `BRIDGE-07` & `BRIDGE-08`: Added USB UASP / SAT ATA source tagging (`smartSourceType`) and USB/Thunderbolt PHY error & bus reset counters (`BusSignalIntegrityRule`).
  3. `BRIDGE-09`: Serialized `IONVMeSMARTUserClient` access via `sSmartClientMutex` with contention retry (`kIOReturnNotPermitted` `0xe00002be`), cached last-valid NVMe SMART telemetry in `sStaticCache`, and unified `AppDelegate.menuWillOpen` cache + health refresh to prevent menu bar clicks from alternating between `"OK"` and disk temperature.
  4. `DA-01` & `DA-02`: Added `DiskListOpenFileBlockers` (`--who-blocks`) and `PowerManagementService` pre-sleep external drive shield (`--pre-sleep-shield`).
  5. `APFS-02` & `APFS-03`: Added `ApfsSnapshotService` (`--snapshots`, `--thin-snapshots`) and `DiskListApfsContainerVolumes` (`--container-info`, `ApfsSwapPressureRule`).
  6. `SCAN-02`, `HIST-01`, `PROC-03`: Added `DiskResolvePhysicalExtent` bad-sector LBA pinpointer, 90-day JSONL archive with OLS wear regression, and `DiskSetProcessBackgroundIoPriority` (`PRIO_DARWIN_BG`) throttler.
  7. `METRICS-01` & `PROC-02`: Added native Swift loopback OpenMetrics HTTP server (`127.0.0.1:<port>`) with exact route matching and 404/405 guards; upgraded `SubprocessRunner` (`POSIX_SPAWN_SETPGROUP`) with 1 MiB stream memory capping, EOF pipe drain to prevent deadlocks, and zombie-state process group termination eliminating PGID recycling races; added `validatedApfsMountPoint` to `ApfsSnapshotService` with traversal and byte clamping guards; and added `--sync-apps` / interactive prompts to `build_and_install.sh` to protect installed applications.
  8. Certified with **24 C tests + 66 Swift tests + 5 CLI integration stages passing**.
- **v3.1.0 (Build 14 — Menu Bar SMART Contention Serialization & Concurrency Coalescing)**:
  1. `BRIDGE-09`: Serialized `IONVMeSMARTUserClient` creation and `SMARTReadData` execution inside `sSmartClientMutex` with a 2.0s TTL rate-limit (`kSmartCacheTtlNs = 2000000000ULL` via `CLOCK_UPTIME_RAW`), 6-attempt bounded retry with 25ms backoff, and automatic fallback to `sStaticCache` on driver contention drops.
  2. `UI-05`: Implemented request coalescing in `AppDelegate.refreshHealth` via `pendingForceCanary` and `pendingRefreshDiskCache` flags in a serialized background execution loop, strictly eliminating concurrent menu open races and title flapping between `OK` and disk temperature.
  3. `RULE-06`: Added transient driver contention fallback in `DiskHealthMonitor.evaluateSingleTargetLocked` preserving recent valid SMART telemetry (<15s) from `latestMultiSnapshotInternal`.
  4. `CLI-04`: Auto-detection in `DiskReadHardwareMetrics` strictly guards against dangling devices without BSD names (`metrics.bsdName[0] != '\0'`).
  5. Certified with **24 C tests + 66 Swift tests + 5 CLI integration stages passing**.
- **v3.2.0 (Build 15 — Full-Repo Refactor, Lock-Split Probing & End-to-End Hardening Audit)**:
  1. Modular decomposition across Layers 1–4: split `DiskProcessBridge.c` & `DiskPowerHidBridge.c`, extracted `AutomationModels.swift`, `PersistentStateStore.swift`, `AlertCoordinator.swift`, and shared UI components (`SmartAttributeRow`, `SmartAttributesTableView`, `MetricStatPill`, `DriveSelectorPicker`, `HealthSeverity.statusColor`).
  2. 3-phase lock-split `DiskHealthMonitor.evaluateAllMonitoredDisks`: unlocked Phase A (`ParallelDriveProber` with dedicated `protectedProbeQueue`, `inFlightMounts`, 120s quarantine TTL, internal/`/` non-quarantine guarantee), `engineLock` Phase B (`evaluatePreparedTargetLocked` + batched `TelemetryHistoryStore.flushBatch`), immediate UI publish, and unlocked Phase C (`ActionRuleEngine.executePlannedActions` + gated `recordActionExecutions`).
  3. End-to-end bug & security hardening: fixed `proc_listallpids` PID count double-division (`listAllSystemPids`), `DiskListApfsContainerVolumes` `"disk"` prefix extraction (`extractDiskContainerPrefix`), `DiskResolvePhysicalExtent` FD offset preservation, `getCFNumberU64` float `NaN`/`±Inf` clamping, `IOHID` ABI typedefs, SMART cache commit before `sSmartClientMutex` unlock, `SubprocessRunner` `/dev/null` stdin + unconditional PGID `SIGKILL` + loop-head drain cutoff, `SecretStore` fail-closed mutation/cache ordering, `OpenMetricsServer` synchronous bind handshake + RFC 9110 `HEAD` + `503` + gated gauges, `OpenFileBlockerInspector` `/Volumes/*`-only unmount guard, `SettingsViewModel` zero-jank in-memory slider edits + serial `configCommitQueue` offloading, `AppDelegate` serial `powerStateQueue` + `dismissStatusMenu()`, unified `CLIFlagSpec`, and `build_and_install.sh` verified PID handoff.
  4. Certified with **27 C tests + 69 Swift tests + 5 CLI/Exporters/Bundle verification stages passing with 0 compiler warnings**.
- **v3.3.0 – v3.6.0 (Builds 16–19 — Full Reliability & Robustness Overhaul)**:
  1. **Milestone 1 (`v3.3.0` — Zero Silent False-Healthy & Durable Cross-Process State/Alerting)**: Preserved permanent `MEDIA_ERRORS` & `SURFACE_READ_ERRORS` (`DamagedExtentsRule`, explicit acknowledgment downgrading to `WARNING` until count grows); centralized `PathSafety` boot/system guards; eliminated `ParallelDriveProber` false quarantine on concurrent overlap; fail-closed `.specificTarget` rule scope; `flock` read-modify-write merge on `state.json` & `history.json`; `AlertOutboxStore` durable per-channel retry queue with `Retry-After` & locked Keychain deferral; `LocalAuthentication` `LAContext` non-interactive Keychain mode (zero deprecation warnings, zero unprompted popups).
  2. **Milestone 2 (`v3.4.0` — Honest macOS Telemetry & Zero False Alarms)**: Removed bogus NVMe-offset SAT parsing; added native ATA SMART (`IOATASMARTInterface` + dedicated `ataReallocatedSectors`/`ataPendingSectors`/`ataUncorrectableSectors`/`ataThresholdExceeded`), `temperatureValid` flag supporting 0°C, rotational HDD detection (`isRotational`/`rotationRateRpm`, 50°C/58°C smart defaults, canary auto-skip), accurate Dark Wake via `IOPMrootDomain` + console session, honest `DiskThrottleProcess` with CPU `renice +15` fallback, CWD open-file blocker detection (`PROC_PIDVNODEPATHINFO`), per-rule `activeIssueCodes` hysteresis, `CanaryStatus` enum, `SubprocessRunner` pipe-overflow/close hardening, unified `PowerManagementService` sleep listener, and root `/` surface scan fix.
  3. **Milestone 3 (`v3.5.0` — Per-Drive Profiles, Offline Detection, Snooze, Time Machine & Redacted Exports)**: Schema v2 unified `MonitoringTargetMode` + `DriveProfile` overrides + `ConfigManager` `DispatchSourceFileSystemObject` hot-reload; `DiskArbitrationMonitor` orderly unmount tracking vs dirty disconnect `HW_DISCONNECTED` synthesis; alert snooze/unsnooze + interactive `UNNotificationCategory` actions (`Inspect`, `Snooze 4h`, `Snooze 24h`); `TimeMachineMonitorService` + `MultiDiskHealthSnapshot.fleetIssues` (deduplicated `HOST_THERMAL_CRITICAL` + `TM_BACKUP_STALE` with failing-drive `CRITICAL` escalation); async archive preload + 60m drop window + archive-backed 24h TBW + calendar-time endurance forecasting + consolidated single fleet Daily Digest across all channels + `--redact` PII/secret stripping & fixed HTML print CSS.
  4. **Milestone 4 (`v3.6.0` Build 19 — UI/CLI Ergonomics, OpenMetrics Hardening, Build/Signing & Modular Tests)**: Off-main `configCommitQueue` UI commits, live OpenMetrics bind error banner, dynamic popover resizing, `DriveSelectorPicker` across tabs, `1h/24h/7d/30d/90d` lock-free history charts, native `NSAlert` confirmations before destructive actions, Snooze/Ack buttons on issue rows, manual process throttle button, Permissions & System Status card, `⌘1–⌘7` shortcuts + clean `windowWillClose` VM reset; dual-stack loopback `OpenMetricsServer` with fail-closed non-loopback Bearer auth, 32-conn cap, `431`/`405 Allow`, saturating counters & full gauges; uniform declarative CLI flag parser (`exit 64` on unknown/stray args, `--history`, `--validate-config`, `--audit-log`, `--snooze`, `--acknowledge`, `--reset-baselines`, `--test-telegram`, `--test-webhook`, `--quiet`, `--format json`, `--redact`, `--dry-run`, `--no-alerts`, `--force-notify`, `--local-secrets`); hardened `build_and_install.sh` (version sync, `-strict-concurrency=targeted`, C11 hardening, atomic `.app` swap, optional `SIGN_IDENTITY`/`NOTARY_PROFILE`, `--sanitize` ASan/UBSan tests); modularized Swift tests into 7 files under `tests/swift/` (aggregating assertions + `--filter`).
  5. Certified with **29 C tests (ASan+UBSan clean) + 923 Swift assertions across 6 modular suites (`tests/swift/*.swift`) + 5 CLI/Exporters/Signing/0600 verification stages passing with 0 compiler warnings**.
- **v3.7.0 (Build 20 — Reliability Release)**:
  1. **Conservative Replug Identity**: Live whole-physical-media `kIOMediaUUIDKey` extraction in `DiskHealthBridge.c` (APFS excluded, never cached), `DriveIdentity.resolve(...)` across fleet/explicit-device/scan acquisition, `KnownDriveRecord.mediaUUID` (`decodeIfPresent`), and session-only `session:` isolation with `IDENTITY_UNRESOLVED` warning (skipping durable writes/alerts/actions on ambiguous clones or lone legacy composite keys).
  2. **3-Way Concurrent State Merge**: `PersistentStateStore.mergeStates(onDisk:incoming:base:)` and `updateStateWithStatus` under `state.lock` preserving disjoint edits and intentional deletions (unsnooze, audit clear, damage/ack clear) while failing closed on lock/read/decode/write errors.
  3. **Actual SMART Sample Age & Freshness**: End-to-end `CLOCK_UPTIME_RAW` origin tracking (`SmartFreshness`: `live`/`cached`/`unavailable`, `smartAgeSeconds`, `disk_smart_age_seconds`), invalidation on wake/identity-change/reversed-clock/ceilings (`2s`/`60s`/`<15s`) clearing stale payloads while keeping independent HID temperature visible, ATA/threshold preservation during `<15s` Swift recovery, and trend exclusion for recovered samples.
  4. **Wake/Remount Alert Drain & Probe Isolation**: Process-shared nonblocking `0600` `O_NOFOLLOW | O_CLOEXEC` drain lease (`alert_outbox.jsonl.drain.lock`), 5s utility drain scheduled after awake refreshes, documented at-least-once crash semantics, and remount probe generation + `ProbeAttemptState` semaphore-timeout isolation in `ParallelDriveProber`.
  5. **Evidence-Gated Damage Clearing**: `ScanCoverage` (`sampled`/`complete`/`partial`/`cancelled`/`failed`) replacing `completedFullScan`, permission/dataless/EOF/traversal/cap accounting, post-scan physical identity recheck, commit-gated `runSurfaceReadScan`, GUI/CLI coverage banners, and exit `2` on incomplete requested full verification or missing-device `--surface-scan`/`--verify`.
  6. Certified with **30 C tests (ASan+UBSan clean) + 1195 Swift assertions across 6 modular suites + CLI/Exporters/Signing/0600 verification passing with 0 compiler warnings**.

---

## 5. VERIFICATION & RUNBOOK COMMANDS

### Build, Test & Package
```bash
# 1. Compile DiskHealthMonitor.app and ./disk-health CLI symlink
./build_and_install.sh

# 2. Run full 5-stage verification suite (30 C tests + 6 Swift suites + CLI + Exporters + Signing/0600)
./build_and_install.sh --test

# 2b. Run full suite with AddressSanitizer + UndefinedBehaviorSanitizer on C bridge
./build_and_install.sh --test --sanitize

# 3. Run C11 / IOKit Bridge unit tests standalone (30 tests)
mkdir -p .build-cache
clang -O2 -Wall -Wextra -c src/bridge/DiskHealthBridge.c -o .build-cache/DiskHealthBridge_test.o
clang -O2 -Wall -Wextra -c src/bridge/DiskProcessBridge.c -o .build-cache/DiskProcessBridge_test.o
clang -O2 -Wall -Wextra -c src/bridge/DiskPowerHidBridge.c -o .build-cache/DiskPowerHidBridge_test.o
clang -O2 -Wall -Wextra -Isrc/bridge -I. tests/test_disk_health_bridge.c .build-cache/DiskHealthBridge_test.o .build-cache/DiskProcessBridge_test.o .build-cache/DiskPowerHidBridge_test.o -framework IOKit -framework CoreFoundation -o .build-cache/test_disk_health_bridge
./.build-cache/test_disk_health_bridge

# 4. Build Universal Binary (arm64 + x86_64) release DMGs, ZIPs, and SHA256SUMS in dist/
./build_and_install.sh --package

# 5. Regenerate AppIcon.png and AppIcon.icns from CoreGraphics vector script
./build_and_install.sh --regenerate-icon
```

### LaunchAgent & CLI Management
```bash
# Install / Uninstall LaunchAgent (~/Library/LaunchAgents/io.github.disk-health-monitor.plist)
./build_and_install.sh --install-service
./build_and_install.sh --uninstall-service

# Install CLI symlink to /usr/local/bin/disk-health
./build_and_install.sh --install-cli
```

### CLI Flags Cheat Sheet
```bash
./disk-health --status                     # Human-readable health report (read-only)
./disk-health --status --all               # Fleet health report across all physical disks
./disk-health --json [--all]               # Pretty-printed JSON telemetry snapshot
./disk-health --list-disks                 # Enumerate all block devices, buses, and SMART status
./disk-health --check [--all] [--deep]     # Daemon check cycle (persists state & dispatches alerts)
./disk-health --watch-mounts               # Mount-triggered evaluation cycle
./disk-health --surface-scan [quick|standard|full] # Direct F_NOCACHE physical media read scan
./disk-health --verify [--notify]          # Run diskutil verifyVolume with 180s watchdog
./disk-health --test-alert-script          # Validate & run custom alert script with 15s watchdog
./disk-health --export-diagnostics [path]  # Save sanitized JSON diagnostic bundle
./disk-health --export-html [path]         # Save standalone HTML health & RMA report
./disk-health --export-config [--unmasked] # Print sanitized (or unmasked) config.json
./disk-health --import-config <file>       # Import configuration JSON profile
./disk-health --list-rules                 # List configured automation rules & recent audit log
./disk-health --simulate-rule [id|index]   # Dry-run simulate an automation rule
./disk-health --top-io                     # Sample top disk I/O processes over 1.2s via libproc
./disk-health --who-blocks [mount]         # List active PIDs and open file paths locking volume
./disk-health --snapshots [mount]          # List APFS local snapshots on targeted volume
./disk-health --thin-snapshots [mount] [bytes] # Request APFS local snapshot thinning
./disk-health --metrics-server             # Run standalone Prometheus OpenMetrics HTTP server
./disk-health --metrics-port <port>        # Set port for OpenMetrics HTTP server (default: 9102)
./disk-health --container-info [bsd]       # Inspect APFS container volume pool and role breakdown (APFS-03)
./disk-health --pre-sleep-shield [on|off|status|trigger] # Configure or test pre-sleep drive unmount shield (DA-02)
./disk-health --volume <path>              # Override target mount path (e.g. / or /Volumes/T7)
./disk-health --device <query>             # Override target BSD name (disk4), model, or serial
./disk-health --menubar                    # Launch persistent Menu Bar GUI agent
./disk-health --version | --help           # Version & usage manual
```

---

## 6. KNOWN PITFALLS & FUTURE ROADMAP

See the [v3.7–v4.0 release roadmap](docs/superpowers/roadmap.md) for proposed implementation plans, acceptance tests, migration and rollback. `v3.7.0` (Build 20) is implemented; `v3.8`–`v4.0` remain planned.

### What Must NEVER Be Done (Anti-Patterns)
- **DO NOT** call `monitor.currentSnapshot`, `monitor.currentMultiSnapshot`, or `evaluateAllMonitoredDisks` synchronously on the main thread (`@MainActor` / SwiftUI `body` / `NSMenuDelegate.menuWillOpen`). Always read `monitor.publishedMultiSnapshot` and `monitor.publishedSnapshot`.
- **DO NOT** use `Data.write(to:options:.atomic)` for config, state, secrets, or reports. Always use `AtomicFileWriter.writeRestricted(data:toPath:permissions: 0o600)`.
- **DO NOT** remove the APFS subtree pruning check (`AppleAPFSContainerScheme`, `AppleAPFSContainer`, `AppleAPFSMedia`, `AppleAPFSVolume`) in `DiskHealthBridge.c`.
- **DO NOT** restore `bsdName` from `sStaticCache` on cache hits in `DiskHealthBridge.c`; live `IOMedia` child traversal is required to detect BSD device renumbering after hot-replug.
- **DO NOT** add Swift 5.9+ macro attributes (`@Observable`) or external packages; the project must compile with standalone `swiftc` and `clang`.

### Build 19 review follow-up
- The bridge rejects unresolved /dev/ paths, truncated mount and blocker paths, and erased ATA attribute slots. Vendor attributes remain supported.
- Surface scans honor device selection and report `ScanCoverage` (`sampled`, `complete`, `partial`, `cancelled`, `failed`) plus skipped/traversal/EOF counts in GUI (`SettingsViewModel`) and CLI (`--surface-scan`). Cancelled, capped, partial, and zero-read scans retain damage and `SURFACE_READ_ERRORS` acknowledgements. Post-scan physical identity recheck preserves old evidence and prevents cross-drive attribution on uncertainty or change. Only an uncapped, fully traversed, nonempty, error-free `.full` scan with unchanged identity clears damage and its acknowledgement. CLI returns exit `2` on incomplete requested `.full` verification while preserving exit `0` for clean sampled scans; missing-device checks assert exit `2` for both `--surface-scan` and `--verify`.
- Verification and automation reject unavailable targets. APFS actions require the actual mount root. Settings invalidates stale inspection results across selections and tabs, gates thinning, and flushes keyed edits on close.
- Fleet evaluation reuses mount resolution and one host thermal reading per poll. Snooze replacements apply after state merge. Outbox retries reconcile only unchanged entries. Metrics listeners retain the validated startup token until restart or rotation.
- Regression coverage extends bridge, engine, Settings, notification, metrics and CLI tests.

### Completed in `v3.2.0`
1. **Controller Quarantine Circuit Breaker Integration (`CHG-01`)**: Connected `ParallelDriveProber.shared.isMountQuarantined` to `ControllerQuarantineRule` (`IO_CONTROLLER_UNRESPONSIVE`, -55 penalty) in `DiskHealthMonitor.swift` and `HealthRules.swift`; clears quarantine on volume remount in `AppDelegate.swift`.
2. **Interactive GUI Blocker Inspector & Safe Eject (`CHG-02`)**: Integrated `OpenFileBlockerInspector` into `DiagnosticsAndExportTab.swift` (showing PID, process name, and locked paths with safe/force unmount) and deep-linked from Dashboard Popover's external drive button.
3. **Physical Bad Extent Diagnostic Export (`CHG-03`)**: Propagated damaged LBA physical extents (`DamagedPhysicalExtent`) from surface scans to `DiskHealthSnapshot`, JSON diagnostic bundles, and standalone HTML RMA reports.
4. **Daemon Service Auto-Start & Sleep Rule Actions (`CHG-04`)**: Automatically starts Pre-Sleep Shield and OpenMetrics Server on GUI agent launch; added `.preSleepShield` action trigger to `ActionRuleEngine.swift` hooked into `PowerManagementService`.
5. **Comprehensive Prometheus / OpenMetrics Gauges (`CHG-05`)**: Expanded `OpenMetricsServer.swift` with TBW, POH, power cycles, unsafe shutdowns, PHY errors, bus resets, canary latency/status, driver errors/retries, 30d TBW slope, and p95 latency.
6. **Context-Aware APFS Snapshot Management (`CHG-06`)**: Scoped APFS snapshot listing and thinning in `StatisticsAndInsightsTab.swift` directly to currently selected disk's mount point (`selectedDisk?.mountPoint ?? "/"`).
7. **90-Day Telemetry Archive Pruning (`CHG-07`)**: Implemented automatic 90-day retention pruning (`pruneArchiveFileIfNeeded`) in `TelemetryHistoryStore.swift` using atomic `0600` file rewrites.
8. **Hardened Alert Script Execution & Root User Process Throttling (`CHG-08`)**: Migrated alert script execution to isolated `SubprocessRunner.run()` with 15s timeout; allowed safe throttling of runaway user processes (`/Users/*`, `pid > 100`) on `/` in `ProcessIoInspector.swift`.

### Completed in `v3.0.0`
1. **Pre-Sleep External Drive Shield (`DA-02`, `PWR-02`)**: Registered for `kIOMessageSystemWillSleep` (0xe0000280) via `IORegisterForSystemPower` to safely unmount external USB/Thunderbolt drives before macOS cuts the 5V bus rail, preventing dirty unmount panics and corruption.
2. **Physical LBA Bad-Sector & File Extent Pinpointer (`SCAN-02`)**: Integrated Darwin `fcntl(fd, F_LOG2PHYS)` to translate filesystem logical read errors into exact physical block byte offsets and contiguous extent lengths.
3. **APFS Container Space-Sharing & Volume Role Inspector (`APFS-03`)**: Traverses `AppleAPFSContainer` in IOKit and extracts per-volume role pools (`Data`, `System`, `VM`, `Recovery`, `Preboot`) with `ApfsSwapPressureRule` alerting on runaway VM swap bloat.
4. **90-Day Telemetry Archive & Rolling Wear Forecaster (`HIST-01`)**: Implemented streaming `history/<driveKey>.jsonl` with 30-day OLS linear regression slope, $p95$ tail latency, and $p95$ operating thermal percentiles.
5. **USB / Thunderbolt PHY Link Error & Bus Reset Telemetry (`BRIDGE-08`)**: Extracted hardware port error packets and recovery reset counts (`BusSignalIntegrityRule`).
6. **Per-Mount Runaway Process I/O Throttler (`PROC-03`)**: Implemented `setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG)` with strict system protections (protecting `/`, system roots, and critical PIDs $\le 100$).
7. **Unified Process-Group Subprocess Runner (`PROC-04`)**: Standardized all child process executions (`ActionRuleEngine`, `VolumeVerifierService`, alert hooks) through `SubprocessRunner` with `POSIX_SPAWN_SETPGROUP` and pipe-before-wait draining.

---

> [!IMPORTANT]
> **REMINDER**: Keep `AGENTS.md` synchronized with every code, test, CLI, or architectural change. Run `./build_and_install.sh --test` before concluding any task.
