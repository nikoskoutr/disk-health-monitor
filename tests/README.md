# Automated Test Suite (`tests/`)

This directory contains the automated test harness for **Universal Disk Health Monitor (`v3.7.0`)**, comprising **30** low-level C11/IOKit tests (with optional AddressSanitizer + UndefinedBehaviorSanitizer via `--sanitize`), **82** Swift unit test groups (**1195 assertions**) organized into 6 modular domain suites under `tests/swift/`, and comprehensive CLI, exporter, code-signing, and `0600` permission integration checks.

All tests run inside an isolated temporary sandbox (`.build-cache/test-sandbox`) so user configuration and production logs are never modified.

---

## Running Tests

```bash
# Run all 5 test stages via the main build script (recommended)
./build_and_install.sh --test

# Run all 5 test stages with ASan + UBSan enabled on the C11 bridge
./build_and_install.sh --test --sanitize

# Run a specific modular Swift suite by filter
./tests/run_tests.sh --filter OpenMetrics
```

---

## Modular Swift Suites (`tests/swift/`)

| File | Coverage |
| :--- | :--- |
| `TestHarness.swift` | Aggregating assertion engine (runs all suites without aborting on first failure), `--filter` routing, and shared mock hardware/snapshot builders |
| `TestHealthRules.swift` | All 16 per-drive rules (`DamagedExtentsRule`, ATA/NVMe SMART, `CanaryStatus`, per-rule hysteresis, `BusSignalIntegrityRule`, `ApfsSwapPressureRule`, `ControllerQuarantineRule`) |
| `TestAlertCoordinator.swift` | Alert hysteresis, per-drive cooldowns, recovery purge, `AlertOutboxStore` retry/TTL/dedup, snooze, permanent fault acknowledgment, Telegram/Webhook redaction |
| `TestPersistenceAndHistory.swift` | `flock` state/history merge, schema v2 per-drive profiles & offline disconnect synthesis, `TelemetryHistoryStore` 60m drop & 24h archive TBW, 90d OLS regression, calendar endurance, `TimeMachineMonitorService` & fleet issues |
| `TestActionRuleEngine.swift` | Declarative rule triggers/scopes (fail-closed `.specificTarget`), `PathSafety`, `SubprocessRunner` PGID isolation, `ParallelDriveProber`, `PowerManagementService`, `ApfsSnapshotService`, `OpenFileBlockerInspector`, `ProcessIoInspector` |
| `TestSecurityAndNetwork.swift` | `ConfigManager` v1→v2 & `.env` parsing, `SecretStore` (`LAContext` Keychain-only mode & `0600` `.secrets.json`), `OpenMetricsServer` dual-stack loopback, Bearer auth, fail-closed LAN, `431`, `405 Allow`, and Prometheus gauges |
| `TestDiagnosticsAndUI.swift` | `DiagnosticExporter` JSON/HTML/`--redact`, `AppDelegate` status bar & menu filtering, `SettingsViewModel` debouncing, OpenMetrics bind error state, LaunchAgent plist, and transient window reset |

---

## Test Stages (`run_tests.sh`)

1. **Stage 1 — C11 / IOKit Bridge Unit Tests (`test_disk_health_bridge.c`)**: Compiles all `src/bridge/*.c` units with `-std=c11 -O2 -Wall -Wextra -Werror=implicit-function-declaration -Wshadow -fstack-protector-strong` (plus `-fsanitize=address,undefined` under `--sanitize`) and runs 29 hardware & parser tests.
2. **Stage 2 — Modular Swift Unit Tests (`tests/swift/*.swift`)**: Compiles with `-DTESTING -strict-concurrency=targeted` and executes all 6 suites (912 assertions).
3. **Stage 3 — End-to-End CLI & JSON Integration Tests**: Verifies `--help`, `--version`, `--list-disks` (text & `--format json`), `--validate-config`, `--history`, `--audit-log`, `--snooze`, `--acknowledge`, `--list-rules`, `--simulate-rule`, `--top-io`, `--who-blocks`, `--snapshots`, `--container-info`, `--pre-sleep-shield`, `--status` (normal & `--quiet`), `--json`, `--check --no-alerts`, `--watch-mounts`, `--deep`, exit `64` on missing/unknown/stray args, `O_NOFOLLOW` symlink lock protection, and `POSIX_SPAWN_SETSID` detachment.
4. **Stage 4 — Config & Diagnostic Exporters**: Validates `--import-config`, masked/unmasked `--export-config`, `--export-diagnostics --redact`, `--export-html --redact`, `--surface-scan` (`quick`/`standard`), and `--test-alert-script`.
5. **Stage 5 — Bundle Signing, Version Sync & File Security Verification**: Verifies `codesign --verify --deep --strict`, `Info.plist` version sync with `HealthModels.swift`, bundled `AppIcon.icns`, and strict `0600` POSIX permissions on `config.json`, `state.json`, and `history.json`.
