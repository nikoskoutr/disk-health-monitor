# Universal Disk Health Monitor

[![Build, Test & Release](https://github.com/nikoskoutr/disk-health-monitor/actions/workflows/ci-release.yml/badge.svg)](https://github.com/nikoskoutr/disk-health-monitor/actions/workflows/ci-release.yml)
[![Release](https://img.shields.io/github/v/release/nikoskoutr/disk-health-monitor?color=blue&label=release)](https://github.com/nikoskoutr/disk-health-monitor/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey?logo=apple)](https://apple.com/macos)
[![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20%7C%20Intel-orange)](https://github.com/nikoskoutr/disk-health-monitor/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138.svg?logo=swift&logoColor=white)](https://swift.org)

A zero-dependency, high-performance macOS hardware telemetry daemon, menu bar monitor, and CLI utility for internal Apple Silicon / Intel SSDs and external USB, Thunderbolt, NVMe, and SATA storage devices.

Directly built on **IOKit**, **DiskArbitration**, **CoreFoundation**, and **Security.framework**, the engine queries hardware S.M.A.R.T. registers, physical link speeds, APFS purgeable space, kernel I/O error counters, and filesystem integrity in real time—requiring no third-party daemons, drivers, or kernel extensions.

### Efficiency changes in development (v3.9)

The menu displays the latest snapshot immediately. Use the deep check for an immediate refresh. With the default automation rules, polling stays at the configured interval. Eligible healthy, idle drives can use longer intervals when no poll-dependent rules or other scheduled work require the base cadence. Deferred checks during sleep leave some data unavailable. Raw free space can be lower than the usual estimate including purgeable space.

Full scans now read files as they are discovered. History reuses unchanged chart data while keeping current rates and alerts live. See [measurements and limitations](docs/performance.md).

<p align="center">
  <img src="assets/MainWindow.png" alt="Universal Disk Health Monitor Telemetry View" width="380">
</p>

---

## Key Features

- **Pre-Sleep External Drive Shield (`DA-02`, `PWR-02`)**: Uses `IORegisterForSystemPower` to catch sleep notifications (`kIOMessageSystemWillSleep`) and gracefully unmount external USB/Thunderbolt storage before macOS cuts the 5V power bus, preventing dirty unmounts, corrupted APFS superblocks, and kernel panics.
- **Physical LBA Bad-Sector & File Extent Pinpointer (`SCAN-02`)**: Directly interrogates the Darwin kernel with `fcntl(fd, F_LOG2PHYS)` to pinpoint exact physical device LBA byte offsets and contiguous block lengths when media read corruptions occur.
- **APFS Container Space-Sharing & Volume Role Inspector (`APFS-03`)**: Traverses `AppleAPFSContainer` topologies to map pooled storage allocation across dynamic roles (`Data`, `System`, `VM`, `Recovery`, `Preboot`), featuring an automated `ApfsSwapPressureRule` to detect and alert on bloated VM swap exhaustion.
- **90-Day Telemetry Archive & Rolling Wear Forecaster (`HIST-01`)**: Appends rate-limited 5-minute telemetry snapshots to `history/<driveKey>.jsonl` with rolling 7-day and 30-day OLS linear regressions to forecast SSD exhaustion dates alongside $p95$ write latency and thermal percentiles.
- **USB / Thunderbolt PHY Link Error & Bus Reset Telemetry (`BRIDGE-08`)**: Extracts physical port error counts and link recovery resets (`BusSignalIntegrityRule`), identifying faulty cables, failing docks, or defective USB hubs before hardware disconnects occur.
- **Per-Mount Runaway Process I/O Throttler (`PROC-03`)**: Leverages `setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG)` to throttle rogue background processes thrashing disk queues without killing them, protected by strict system mount and process whitelist guards.
- **Zero-Dependency Native IOKit & C11 NVMe Bridge**: Direct kernel communication via `IONVMeSMARTUserClient`, SAT ATA / USB pass-through (`BRIDGE-07`), and `IOBlockStorageDriver`. Decodes full 128-bit little-endian NVMe counters without integer truncation.
- **Lock-Split Parallel Probing & 3s Circuit Breaker (`CONC-03`)**: Bounded worker pool (max 4 concurrent probers) with per-drive 3-second timeout circuit breakers. Isolates hung USB controllers into quarantine (`IO_CONTROLLER_UNRESPONSIVE`) so dying drives never freeze fleet polling.
- **Open File Blocker Inspector & Safe Eject (`DA-01`)**: Darwin `<libproc.h>` vnode file descriptor resolver identifying active processes and file paths locking a disk (`--who-blocks`, UI popover), eliminating unmount stalls and unsafe eject warnings.
- **APFS Local Snapshot Inventory & Cleaner (`APFS-02`)**: Discover and thin APFS local snapshots (`--snapshots`, `--thin-snapshots`) directly from the CLI or **Diagnostics** (`⌘3`) with system volume protection guards.
- **Dark Wake Awareness & Sleep Prevention Assertions (`PWR-01`)**: Detects macOS Dark Wake (`DiskIsDarkWakeActive`) to defer heavy background tasks, and takes `IOPMAssertion` power locks (`kIOPMAssertionTypePreventUserIdleSystemSleep`) during deep surface scans and volume verification.
- **Prometheus & OpenMetrics HTTP Server (`METRICS-01`)**: Built-in loopback HTTP server (`127.0.0.1:<port>`) exposing standard `/metrics` for Prometheus/Grafana, `/status.json` live telemetry, and `/healthz`, with UI toggle and port selection.
- **Subprocess-Group Isolation (`PROC-02`)**: Spawns external tools (`diskutil`, `tmutil`, scripts) into isolated process groups (`POSIX_SPAWN_SETPGROUP`) with async pipe draining and clean group termination (`kill(-pid)`).
- **Declarative Rule-Based Automation Engine (`⌘A`)**: `"When [Trigger] on [Drive Scope] for [Consecutive Polls] → Do [Action]"` automation engine supporting 13 trigger metrics (26 issue codes, numeric thresholds, severity transitions, and rate-of-change triggers), 6 drive scopes, poll hysteresis, per-rule cooldowns, boot-volume safety guards, dry-run simulation, 5 curated presets, and 12 automated actions (safe unmount/eject, read-only remount, Time Machine backup, APFS snapshot thinning, surface scans, Shortcuts, custom scripts, and top I/O process capture).
- **Process Disk I/O Culprit Detector (`--top-io`)**: Kernel-level `<libproc.h>` (`proc_pid_rusage` `RUSAGE_INFO_V4`) process I/O sampler that identifies and ranks the top processes generating disk read/write throughput during latency spikes or high write burn.
- **Historical Telemetry Ring Buffer & Trend Sparklines (`⌘S`)**: Persistent 180-point ring buffer (`history.json`) tracking temperature, free space, health score, latency, and cumulative TBW with native SwiftUI sparklines and rate-of-change calculations (`GB/hr` free space drop and `24h TBW`).
- **Hardware S.M.A.R.T. & Bus Power Inspector (`⌘I`)**: Detailed inspector displaying all raw NVMe registers, normalized attributes, critical warning bitmasks, USB bus power allocation (`mA`), and PCIe/Thunderbolt lane width (`x4`).
- **SSD Lifetime & Endurance Forecasting**: Real-time projection of remaining SSD operational lifespan and daily write burn rate ($\text{TB/day}$) derived from Power-On Hours (POH) and cumulative Terabytes Written (TBW).
- **Multi-Tier Physical Surface Scans**: Non-destructive direct unbuffered media read testing (`F_NOCACHE`) with 3 operational tiers (`quick`, `standard`, `full`), live terminal progress bar, throughput monitoring, error accounting, and cancellation.
- **APFS Physical Store Resolution & Purgeable Space Accounting**: Recursively traverses the `kIOServicePlane` registry tree from synthesized APFS volumes (`diskXsY`) to underlying physical block devices, distinguishing between nominal free space and opportunistic APFS purgeable capacity.
- **Active Canary Filesystem Probe**: Periodic non-destructive write, `fsync(2)`, read-back verification, and unlink checks detecting silent read-only transitions or stalled controller queues before metadata corruption occurs.
- **Scheduled Volume Verification**: Background filesystem integrity checking via `diskutil verifyVolume` with privilege classification (preventing false alerts on unprivileged runs), 180s watchdog, and configurable execution intervals.
- **Multi-Platform Alerting & Webhooks**: Transition-aware notifications (`HEALTHY` ↔ `WARNING` ↔ `CRITICAL`) with per-drive cooldowns via macOS Notification Center, audible critical beeps, custom shell scripts, Telegram Bot API, and universal webhooks (Discord, Slack, Mattermost, Home Assistant).
- **Standalone HTML Health & RMA Reports (`⌘H`)**: Generates self-contained, responsive HTML diagnostic reports ready for offline inspection, browser viewing, or hardware RMA warranty submissions.
- **POSIX Single-Instance Locking**: Non-blocking `flock(2)` with `O_NOFOLLOW | O_CLOEXEC` preventing duplicate menu bar instances while allowing unrestricted concurrent headless CLI executions.
- **macOS Keychain Credential Security**: Notification tokens stored securely in `Security.framework` Keychain with automatic restricted `0600` file fallback for headless SSH sessions.

---

## Dashboard navigation

The status bar menu shows a compact fleet summary with a Settings button, scrollable per-drive rows (up to five initially visible), severity text, valid temperature, short explanation, last check time, Refresh, and Diagnostics. Select a connected drive row to open Health, or choose **Open Dashboard** to restore the last section until the app quits (initially Overview).

Overview lists critical drives first, followed by warnings and healthy drives. Select a connected drive to inspect it in Health. Offline drives remain visible with reconnection guidance. The Time Machine summary describes host backups. Check individual drive coverage separately.

Expand an event in the 90-day incident timeline to see its codes without switching drives. “Recovery unconfirmed” means a previous fault still needs a successful check.

Use ⌘1 for Overview, ⌘2 for Health, ⌘3 for Diagnostics, ⌘4 for Automation and ⌘5 for Settings. Select a section below the toolbar. ⌘I opens SMART, ⌘S opens History and ⌘, opens General. In the status menu, ⌘A opens Rules. In text fields, ⌘A selects all text.

Health keeps the same drive selected across SMART, History and Advice. History compares hourly temperatures over 1, 7, 30 and 90 days. Each row shows both reading times. A missing or stale endpoint shows “Insufficient history”. The chart range changes the sparklines independently. Advice contains backup guidance and sustained trends.

Diagnostics groups filesystem verification, surface scanning, process I/O throttling, APFS container and snapshot controls, open file blockers, safe unmount, and diagnostic exports. Automation groups rules, simulation, audit history, notifications, and integrations. Settings groups monitoring targets, drive profiles, thresholds, permissions, Keychain storage, LaunchAgent startup, and configuration import/export.

## System Architecture

See the [v3.7–v4.0 implementation roadmap](docs/superpowers/roadmap.md) for proposed releases and verification criteria.

> [!TIP]
> For the comprehensive architectural specification including arc42 sections, C4 Model-as-Code diagrams, runtime sequence diagrams, lock hierarchies, and ADRs, consult the [System Architecture Specification](ARCHITECTURE.md).

```text
disk-health-monitor/
├── build_and_install.sh          # Build, test, packaging, and LaunchAgent installer script
├── .env.example                  # Template environment variable configuration
├── assets/                       # AppIcon.png (1024x1024), AppIcon.icns, and UI previews
├── scripts/                      # CoreGraphics vector icon generator
├── logs/                         # Runtime logs, latest JSON telemetry snapshot, and state persistence
├── tests/                        # 30 C11/IOKit tests (ASan/UBSan) and 6 modular Swift suites (1550 assertions)
└── src/                          # Modular C11 + Swift source tree
    ├── main.swift                # Process exit routing and NSApplication / Menu Bar bootstrap
    ├── cli/                      # Extracted declarative CLI flag parser (CLIArguments) and status/advice formatter (HealthOutput)
    ├── bridge/                   # Low-level C11 IOKit / NVMe & ATA SMART, HID/power, and libproc bridges
    ├── models/                   # Domain models (v4.0.0), automation schemas, trends, wear forecasts, incidents, advice, and POSIX formatters
    ├── security/                 # PathSafety, SubprocessRunner, Keychain SecretStore, and SingleInstanceLock
    ├── config/                   # Schema v2 ConfigManager (per-drive profiles, hot-reload), .env parser, and logger
    ├── notifications/            # AlertCoordinator, AlertOutboxStore, Notification Center (interactive), Telegram, Webhook
    ├── network/                  # Dual-stack loopback OpenMetrics HTTP server with Bearer auth & fail-closed LAN guard
    ├── diagnostics/              # Redactable JSON/HTML report exporters, OpenFileBlockerInspector & ProcessIoInspector
    ├── engine/                   # 16 per-drive rules + fleet rules, DiskArbitrationMonitor, TimeMachineMonitorService, PersistentStateStore, ParallelDriveProber, ActionRuleEngine, ApfsSnapshotService, canary & scanner
    └── ui/                       # Menu bar controller, dashboard card (Snooze/Ack), shared components, and five-destination Settings window (⌘1–⌘5)
```

```mermaid
flowchart TD
    Main["src/main.swift<br/>CLI Router & Entrypoint"]
    UI["src/ui/<br/>Menu Bar, Dashboard, Settings (⌘,)"]
    Engine["src/engine/<br/>DiskHealthMonitor (12 Rules & Scans)"]
    Diag["src/diagnostics/<br/>JSON & HTML Report Exporters"]
    Notif["src/notifications/<br/>macOS, Telegram, Webhook, Scripts"]
    Config["src/config/<br/>ConfigManager & Thread-Safe Logger"]
    Security["src/security/<br/>Keychain Store & Single-Instance Lock"]
    Models["src/models/<br/>HealthModels, Endurance & Formatters"]
    Bridge["src/bridge/<br/>C11 IOKit & NVMe SMART Bridge"]

    Main --> UI
    Main --> Engine
    Main --> Diag
    UI --> Engine
    UI --> Config
    UI --> Notif
    UI --> Diag
    Engine --> Bridge
    Engine --> Config
    Engine --> Models
    Engine --> Notif
    Diag --> Bridge
    Diag --> Config
    Diag --> Models
    Notif --> Config
    Notif --> Models
    Config --> Security
```

### Module Documentation Index

| Directory | Scope |
| :--- | :--- |
| [`src/`](src/README.md) | Source architecture, compilation pipeline, and module dependencies |
| [`src/bridge/`](src/bridge/README.md) | C11 IOKit registry traversal, APFS physical store resolution, NVMe SMART, HID thermal & libproc bridges |
| [`src/models/`](src/models/README.md) | Domain models (`HealthModels.swift`), automation rule schemas (`AutomationModels.swift`), and synchronized formatters |
| [`src/security/`](src/security/README.md) | Process-group `SubprocessRunner`, macOS Keychain `SecretStore`, and POSIX `SingleInstanceLock` |
| [`src/config/`](src/config/README.md) | Multi-source configuration resolution (`applyKeyValueMap`), `.env` parser, and structured logging |
| [`src/notifications/`](src/notifications/README.md) | `AlertCoordinator`, Notification Center, Telegram Bot, Webhooks (Discord/Slack/HA), and script hooks |
| [`src/diagnostics/`](src/diagnostics/README.md) | Sanitized JSON diagnostic exporter, HTML RMA report generator, `OpenFileBlockerInspector`, and `ProcessIoInspector` |
| [`src/network/`](src/network/OpenMetricsServer.swift) | Native loopback OpenMetrics / Prometheus HTTP server (`127.0.0.1:<port>`) |
| [`src/engine/`](src/engine/README.md) | 15-rule lock-split evaluation engine, `PersistentStateStore`, `ParallelDriveProber`, `ActionRuleEngine`, `ApfsSnapshotService`, `PowerManagementService`, canary I/O probe, surface scanner |
| [`src/ui/`](src/ui/README.md) | Menu bar status controller, telemetry card, and five-destination Settings window (`⌘,`, `⌘A`, `⌘I`, `⌘S`) |
| [`tests/`](tests/README.md) | 29 C11/IOKit unit tests (ASan/UBSan), 6 modular Swift suites (`tests/swift/`, 912 assertions), and 5 CLI/bundle test stages |
| [`scripts/`](scripts/generate_app_icon.swift) | CoreGraphics vector application icon generator |
| [`assets/`](assets/README.md) | Application branding and icon assets |
| [`logs/`](logs/README.md) | Runtime log files, telemetry snapshots, and state persistence |

---

## 15-Point Health Evaluation Engine

Each polling cycle evaluates a `DiskHealthSnapshot` against 15 deterministic rules (`StandardHealthRulePipeline`):

| # | Rule Category | Telemetry Source | Trigger Condition | Severity |
| :--- | :--- | :--- | :--- | :--- |
| **1** | **Mount & Subpaths** | `statfs(2)`, `FileManager` | Target volume unmounted, device missing, or required subpaths absent | `CRITICAL` |
| **2** | **Hardware S.M.A.R.T.** | `IONVMeSMARTUserClient` | SMART failure or Critical Warning bitmask `!= 0` | `CRITICAL` |
| **3** | **Available Spare** | NVMe SMART Log `02h` | Available spare `< 25%` (`WARNING`) or `<= threshold` / `< 10%` (`CRITICAL`) | `WARNING` / `CRITICAL` |
| **4** | **SSD Wear Level** | NVMe SMART Log `02h` | Wear percentage `>= 80%` (`WARNING`) or `>= 95%` (`CRITICAL`) | `WARNING` / `CRITICAL` |
| **5** | **Drive Temperature** | NVMe SMART / HID Die Sensor | Temperature `>= tempWarningCelsius` or `>= tempCriticalCelsius`, or rapid thermal rise | `WARNING` / `CRITICAL` |
| **6** | **Host Thermal State** | `ProcessInfo.processInfo` | macOS host thermal state enters `.critical` (internal only) | `WARNING` |
| **7** | **Media & Kernel Errors** | NVMe Log `02h` & Driver Stats | Delta in media errors, error log entries, driver read/write errors or retries | `WARNING` / `CRITICAL` |
| **8** | **I/O Latency Spikes** | `IOBlockStorageDriver` | Average read/write latency exceeds threshold (`> 50 ms` warn, `> 200 ms` crit) | `WARNING` / `CRITICAL` |
| **9** | **Bus Link Speed** | `IOUSBHostDevice` | External link negotiates below expected speed (e.g., USB 3.0 on USB 2.0 port) | `WARNING` |
| **10** | **Unsafe Shutdowns** | NVMe SMART Log `02h` | Unsafe shutdown counter incremented relative to persisted baseline | `WARNING` |
| **11** | **Capacity & Free Space** | `statfs(2)` | Usage `%` above ceiling or free space below warning/critical floor (skipped if quarantined) | `WARNING` / `CRITICAL` |
| **12** | **Canary & Verification** | Active Canary & `diskutil` | Read-only mount, canary probe failure, or filesystem metadata corruption | `WARNING` / `CRITICAL` |
| **13** | **Controller Quarantine** | `ParallelDriveProber` | Device prober circuit breaker tripped (hung controller, 3.0s timeout) | `CRITICAL` |
| **14** | **Bus PHY Integrity** | IOKit Bus / PHY Counters | Physical layer CRC errors or link recovery resets increased over baseline | `WARNING` / `CRITICAL` |
| **15** | **APFS Swap Pressure** | `AppleAPFSContainer` | VM swap volume `>= 16 GB` with `< 10%` container free space | `WARNING` |

### SSD Wear & Endurance Forecasting

For NVMe storage devices, remaining lifespan and wear rates are calculated as:

$$\text{Remaining Lifespan (\%)} = \max(0, 100 - \text{Percentage Used})$$

$$\text{Daily Burn Rate} = \frac{\text{Total TBW}}{\max(1, \text{POH} / 24)} \quad (\text{TB/day})$$

- Lifetime forecasts project operational longevity based on active write velocity and accumulated Power-On Hours.
- For external enclosures lacking NVMe pass-through (`smartValid = false`), health is tracked via mount, driver stats, latency, link speed, capacity, canary/verification, quarantine, PHY signal integrity, and Apple Silicon HID die thermal rules (`hasTemperature`).

---

## Quick Start & Build

### Requirements
- **macOS 13.0 (Ventura)** or newer (`arm64` Apple Silicon or `x86_64` Intel).
- Xcode Command Line Tools (`xcode-select --install`).

### Build & Run

```bash
# Compile and create DiskHealthMonitor.app + ./disk-health CLI
./build_and_install.sh

# Run the automated test suite (26 C tests + 68 Swift tests + CLI integration)
./build_and_install.sh --test

# Cross-compile release DMGs, ZIPs, and standalone CLI binaries in dist/
./build_and_install.sh --package

# Install CLI binary into /usr/local/bin
./build_and_install.sh --install-cli

# Register background LaunchAgents (periodic daemon + mount watcher)
./build_and_install.sh --install-service

# Unload and remove background LaunchAgents
./build_and_install.sh --uninstall-service
```

---

## Command-Line Interface (CLI) Reference

```bash
./disk-health [FLAG] [OPTIONS]
```

| Flag | Description |
| :--- | :--- |
| `--status` | Print human-readable disk health summary and active issues |
| `--json` | Serialize complete telemetry snapshot as pretty-printed JSON |
| `--list-disks` | List all detected block devices, buses, and S.M.A.R.T. readiness |
| `--check` | Execute a single daemon check cycle (evaluates rules and sends alerts) |
| `--watch-mounts` | Run a check cycle triggered by a mount event (invoked by LaunchAgent) |
| `--deep` | Append `diskutil verifyVolume` filesystem verification to check cycle |
| `--surface-scan [mode]` | Run non-destructive unbuffered physical read scan (`quick`, `standard`, `full`) |
| `--verify` | Run immediate volume filesystem verification (`diskutil verifyVolume`) |
| `--who-blocks [mount]` | Inspect processes and file descriptors locking volume unmount |
| `--snapshots [mount]` | List APFS local snapshots on targeted volume |
| `--thin-snapshots [mount] [bytes]` | Request APFS local snapshot thinning |
| `--metrics-server` | Run standalone Prometheus OpenMetrics HTTP server loopback |
| `--metrics-port <port>` | Configure port for Prometheus OpenMetrics server (default 9102) |
| `--container-info [bsd]` | Inspect APFS container space-sharing and volume role breakdown |
| `--pre-sleep-shield [action]` | Configure or test pre-sleep drive unmount shield (`on`, `off`, `status`, `trigger`) |
| `--export-html [path]` | Generate standalone responsive HTML health & RMA report |
| `--export-diagnostics [path]` | Export comprehensive JSON diagnostic bundle |
| `--export-config [path]` | Export current configuration as sanitized JSON (`--unmasked` for secrets) |
| `--import-config <path>` | Import and apply configuration profile from a JSON file |
| `--list-rules` | Print configured automation rules (`When → Do`) and recent execution audit log |
| `--simulate-rule [id\|index]` | Dry-run simulate an automation rule against a synthetic matching snapshot |
| `--top-io` | Sample and rank the top disk I/O processes over 1.2s via `<libproc.h>` |
| `--test-alert-script` | Test execution of the configured custom alert shell script |
| `--send-report` | Dispatch an on-demand HTML health report to Telegram |
| `--volume <path>` | Target a specific mount point (e.g., `--volume /` or `--volume /Volumes/SSD`) |
| `--device <query>` | Target a specific device BSD identifier (e.g., `disk4`), model, or serial |
| `--menubar` | Launch persistent menu bar status item application (default with no flags) |
| `--version`, `-v` | Display version and binary architecture |
| `--help`, `-h` | Display CLI usage manual |

### Exit Codes
- `0`: `HEALTHY` — All evaluated rules passed cleanly.
- `1`: `WARNING` — One or more warning thresholds exceeded; no critical risk.
- `2`: `CRITICAL` — Hardware SMART warning, unmounted target, I/O error, or critical threshold breached.

---

## Configuration Schema & Precedence

Parameters resolve in descending priority:
1. **CLI Flags** (`--volume`, `--device`, `--deep`)
2. **Process Environment Variables**
3. **Local `.env` File** (`$DISK_HEALTH_ENV_FILE`, `~/.config/disk-health-monitor/.env`, or `./.env`)
4. **JSON Configuration File** (`~/.config/disk-health-monitor/config.json`)
5. **Compiled Defaults**

### Configuration Reference

| JSON Key | Environment Variable | Type | Default | Description |
| :--- | :--- | :--- | :--- | :--- |
| `targetVolumePath` | `DISK_HEALTH_VOLUME` | `String` | `""` (Auto) | Explicit mount point to monitor (empty auto-selects primary external or `/`) |
| `targetDeviceQuery` | `DISK_HEALTH_DEVICE` | `String` | `""` | Target device match by BSD name (`disk4`), model, or serial |
| `monitorAllDisks` | `MONITOR_ALL_DISKS` | `Bool` | `false` | Simultaneously monitor all connected internal and external physical drives |
| `monitoredTargets` | `DISK_HEALTH_TARGETS` | `[String]` | `[]` | Explicit list of mount points or BSD names to monitor in multi-disk mode |
| `useKeychainStorage` | — | `Bool` | `false` | Opt-in flag enabling macOS Keychain storage for interactive desktop sessions |
| `requiredSubpaths` | `DISK_HEALTH_REQUIRED_SUBPATHS` | `[String]` | `[]` | Comma-separated relative paths that must exist on mounted target |
| `enableActiveCanary` | `ENABLE_ACTIVE_CANARY` | `Bool` | `true` | Periodic write, `fsync()`, read-back, and unlink probe |
| `pollIntervalSeconds` | `POLL_INTERVAL_SECONDS` | `Double` | `30.0` | Base polling interval in seconds (`5`–`86400`) |
| `alertCooldownSeconds` | `ALERT_COOLDOWN_SECONDS` | `Double` | `3600.0` | Cooldown window (seconds) before repeating an identical alert |
| `tempWarningCelsius` | `TEMP_WARNING_CELSIUS` | `Int` | `58` | Temperature warning threshold (`°C`) |
| `tempCriticalCelsius` | `TEMP_CRITICAL_CELSIUS` | `Int` | `68` | Temperature critical threshold (`°C`) |
| `diskUsedWarningPercent` | `DISK_USED_WARNING_PERCENT` | `Double` | `85.0` | Volume capacity warning threshold (`%`) |
| `diskUsedCriticalPercent` | `DISK_USED_CRITICAL_PERCENT` | `Double` | `93.0` | Volume capacity critical threshold (`%`) |
| `minFreeSpaceWarningGB` | `MIN_FREE_SPACE_WARNING_GB` | `Double` | `30.0` | Minimum free space warning floor (`GB`) |
| `minFreeSpaceCriticalGB` | `MIN_FREE_SPACE_CRITICAL_GB` | `Double` | `15.0` | Minimum free space critical floor (`GB`) |
| `minExpectedUsbSpeedBps` | `MIN_EXPECTED_USB_SPEED_BPS` | `UInt64` | `5000000000` | Minimum expected USB link speed (`5000000000` = 5 Gbps USB 3.0) |
| `preSleepShieldEnabled` | `DISK_HEALTH_PRE_SLEEP_SHIELD` | `Bool` | `false` | Pre-sleep external drive auto-unmount shield |
| `metricsServerEnabled` | `DISK_HEALTH_METRICS_SERVER` | `Bool` | `false` | Enable built-in OpenMetrics / Prometheus loopback HTTP server |
| `metricsServerPort` | `DISK_HEALTH_METRICS_PORT` | `Int` | `9102` | Port for OpenMetrics / Prometheus HTTP server (`1024`–`65535`) |
| `enableNativeNotifications`| `ENABLE_NATIVE_NOTIFICATIONS`| `Bool` | `true` | Native macOS Notification Center alerts |
| `enableCriticalSoundAlert` | `ENABLE_CRITICAL_SOUND_ALERT` | `Bool` | `false` | System audio beep on critical health transitions |
| `scheduledVerifyIntervalHours` | `SCHEDULED_VERIFY_INTERVAL_HOURS` | `Int` | `0` (Off) | Periodic `diskutil verifyVolume` interval (`0`, `6`, `12`, `24`, `48`, `168`) |
| `telegramBotToken` | `TELEGRAM_BOT_TOKEN` | `String` | `""` | Telegram Bot token (persisted in Keychain, redacted in config) |
| `telegramChatId` | `TELEGRAM_CHAT_ID` | `String` | `""` | Target Telegram chat or channel ID |
| `webhookUrl` | `WEBHOOK_URL` | `String` | `""` | Universal webhook URL (Discord, Slack, Mattermost, Home Assistant) |
| `alertScriptPath` | `ALERT_SCRIPT_PATH` | `String` | `""` | Executable shell script hook invoked on alerts |

---

## Credential Security & Headless Support

- **macOS Keychain Integration**: Sensitive tokens (`telegramBotToken`, `webhookUrl`) are stored in the macOS Keychain (`Security.framework`, service `io.github.disk-health-monitor`). On-disk `config.json` stores `"REDACTED_IN_KEYCHAIN"`.
- **Headless & SSH Fallback**: When running headlessly over SSH where the Keychain is inaccessible, `SecretStore` automatically falls back to `~/.config/disk-health-monitor/.secrets.json` enforced with POSIX `0600` (`rw-------`) permissions, or reads credentials directly from environment variables or `.env`.

---

## License

Released under the [MIT License](LICENSE).
