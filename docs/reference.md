# Disk Health Monitor reference

[Back to the README](../README.md)

## Build and install

Install the Xcode Command Line Tools with `xcode-select --install` if needed. Run the following commands from the repository root. Choose only the steps you need.

```bash
# Compile and create DiskHealthMonitor.app + ./disk-health CLI
./build_and_install.sh

# Run the automated test suite
./build_and_install.sh --test

# Cross-compile release DMGs, ZIPs, and standalone CLI binaries in dist/
./build_and_install.sh --package

# Install the CLI in /usr/local/bin or ~/.local/bin
./build_and_install.sh --install-cli

# Install the background LaunchAgent
./build_and_install.sh --install-service

# Unload and remove the background LaunchAgent
./build_and_install.sh --uninstall-service
```

---

## Command-line options

Run `./disk-health --help` for the options supported by your build. Use `--all` to check every connected disk. Use `--redact` when sharing diagnostic output and review it before sending.

**Actions that change your system** include thinning snapshots, importing configuration and triggering the pre-sleep shield. The shield attempts to unmount external drives. Use `--pre-sleep-shield status` to inspect its setting.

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

## Exit codes

Health checks return `0` for healthy, `1` for warning and `2` for critical. Command errors can also return `1` or `2`. Unknown flags return `64`.

## Configuration

Settings are stored in `~/.config/disk-health-monitor/config.json`. For options with multiple sources, the first applicable value wins.

1. Command-line overrides such as `--volume` and `--device`
2. Process environment
3. A file specified by `DISK_HEALTH_ENV_FILE` or the configuration directory’s `.env`
4. Saved JSON settings
5. Built-in defaults

The working directory’s `.env` is read only with `DISK_HEALTH_DEV_DOTENV=1`. Keep credentials out of the repository. Local secret storage uses a restricted `.secrets.json` file by default. Keychain storage is opt-in. See [configuration](../src/config/README.md) and [secret storage](../src/security/SecretStore.swift).

### Common settings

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
