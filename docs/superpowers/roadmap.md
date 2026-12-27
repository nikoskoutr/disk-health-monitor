# Disk Health Monitor release roadmap

**Proposed implementation sequence · 27 December 2026 · starting point v3.6.0 Build 19**

Open the plan for the release you are delivering. Each plan ends with a release decision. Later work depends on the named contracts, and each release must remain independently usable.

| Release | Implementation guide | Shipping criterion |
|---|---|---|
| v3.7 | [Reliability](plans/2026-12-27-v3.7-reliability.md) | Reconnects, retries and incomplete scans preserve the right evidence. |
| v3.8 | [Health insights](plans/2026-12-27-v3.8-health-insights.md) | Every recommendation shows evidence, uncertainty and a next action. |
| v3.9 | [Efficiency](plans/2026-12-27-v3.9-efficiency.md) | Measured reductions in idle work preserve fault detection and scan coverage. |
| v4.0 | [macOS interface](plans/2026-12-27-v4.0-macos-interface.md) | All seven former sections remain reachable through five accessible destinations. |

These guides describe planned work. The [agent guide](../../AGENTS.md) and [architecture](../../ARCHITECTURE.md) describe the running system. Existing historical roadmaps remain available. No version number, release date or benchmark result changes with this proposal.

## v3.7

### Reliability

Build 19 already captures scan results by drive key, rejects absent targets, guards stale outbox writes and distinguishes HID temperature from SMART. It also has a 3s probe timeout, 120s external quarantine and 8s wake grace. Retain those safeguards.

- Carry a physical identity across reconnects only with sufficient evidence. Never silently merge ambiguous histories.
- Preserve disjoint changes and intentional deletions across GUI, LaunchAgent and CLI writers.
- Report the true age of SMART data. Recover from wake, remount and network outages without duplicate in-flight retries.
- Clear prior damage only after confirmed complete verification of the same device. Surface partial coverage and skipped files.

## v3.8

### Health insights

Build 19 already has a 180-point ring, 90-day archives, 30-day regression, percentile summaries and fleet backup checks. Extend these stores and the existing 16-rule pipeline.

- Use local robust statistics for temperature, read/write latency and throughput. Explain missing or insufficient evidence. Treat the numerical thresholds in the plan as calibration proposals.
- Compare recent workload with measured wear. Keep estimates advisory. Avoid exact failure dates.
- Relate USB transport symptoms while keeping media failures independent. Preserve notification controls and publish incident transitions.
- Explain backup uncertainty and replacement priorities. Never initiate repair, replacement, backup or destructive automation from a heuristic.

## v3.9

### Efficiency

Start with the existing mount debounce, poll coalescing and hardware cache. Measure first. The standard polling default is 30s. Automatic scheduling must preserve operator-configured deadlines and explicit checks.

- Invalidate topology on events and reconcile missed events. Reduce optional probes on idle or sleeping external drives.
- Stream full scans, preserve bounded quick and standard sampling, and avoid duplicate UI and history work.
- Evaluate mean idle CPU <0.1% of one core, median idle RSS <50 MB, warm menu p95 <100 ms, zero avoidable external wakeups and zero unsolicited idle network traffic. These are proposed targets with a defined workload, not measured results.

## v4.0

### macOS interface

Preserve the menu bar agent and the 820×700 default Settings window. Keep the CLI, LaunchAgent, bundle ID and user data compatible. The primary navigation changes as follows.

| Destination | Content and entry points |
|---|---|
| Overview | Fleet, active incidents, timeline, host backup evidence, selected drive |
| Health | SMART (⌘I), Statistics (⌘S), trend confidence, 1/7/30/90-day comparisons, advice |
| Diagnostics | Verification, scans, blockers, APFS, processes, reports |
| Automation | Rules (menu ⌘A), audit, simulation, notifications, integrations |
| Settings | Monitoring, thresholds, startup, permissions, storage and configuration (⌘,) |

The compact menu shows per-drive status, available temperature, a short explanation, last check, Refresh and Diagnostics. Preserve advanced commands. Keyboard and VoiceOver users must be able to inspect a drive and return to their original selection.

## Delivery

### Working rules

- Start with `git status --short`. Keep earlier work separate. Plan commit examples assume an isolated clean starting point. Stage only the intended hunks if other edits exist. Never stage credentials, archives, raw traces or local configuration.
- Keep macOS 13.0+, arm64 and x86_64, native Apple frameworks, standalone C11 and Swift builds. Avoid new package dependencies, cloud services, background agents and Swift macros. Keep the three evaluation phases and lock hierarchy in [AGENTS.md](../../AGENTS.md).
- Read interface names under “Produces” as proposed internal contracts. Create files explicitly marked new. All paths in the plans are repository-relative. Each test name describes a new local case in the indicated suite. Use the existing `assertTrue` harness. Check for the exact suite banner because the filter matches suite names, not individual tests. The runner also executes C and CLI stages.
- Keep tests isolated in the runner sandbox, use temporary configuration and synthetic histories, and inject senders and clocks. Never transmit a real alert, damage media, delete snapshots or force a live disconnect for verification.
- Update `AGENTS.md` with every implementation change. Update architecture and user documentation when behavior changes. Keep the release number unchanged until release preparation.

### Compatibility and rollback

1. Save an isolated Build 19 fixture with state, history, JSONL, outbox, legacy config and no live credentials. Test both empty and populated installs. Make a restricted backup with the monitor and other writers stopped before upgrading a real installation.
2. Prefer additive optional fields and explicit decoding defaults. Preserve unknown evidence as unknown. Exercise old input, new output, a second load and prior-version readback on copies. Preserve CLI exit codes 0, 1, 2 and 64 and existing metric names.
3. For incompatible formats, require versioned migration, validated output, atomic 0600 replacement and an untouched recovery copy. A failed load or lock must never overwrite the source. Keep Keychain access noninteractive outside explicit onboarding.
4. On rollback stop writers, preserve post-upgrade changes separately, then use the prior binary against a compatible copy. Reconcile new faults, acknowledgements and pending deliveries before resuming. Never blindly replay an old outbox or overwrite newer evidence.

### Release checks

- [ ] Run `git diff --check` and `./build_and_install.sh --test`. Require exit 0, all six named Swift suites, bridge tests, CLI integration, exporters, signing and 0600 checks. Inspect warnings. Run `./build_and_install.sh --test --sanitize` after C changes.
- [ ] Run `CI=1 ./build_and_install.sh --universal` in a clean release workspace. Check `lipo -archs DiskHealthMonitor.app/Contents/MacOS/DiskHealthMonitor` for both architectures and `codesign --verify --deep --strict DiskHealthMonitor.app`. Distinguish cross-compilation from an actual Intel run.
- [ ] Record revision, OS, hardware, measured results, missing evidence and rollback rehearsal. Separate synthetic, physical-device and manual accessibility evidence. Do not mark unchecked targets as passed.

### Architecture work by release

Keep structural changes independently reviewable. Extract code only when the release crosses that boundary. Preserve existing behavior with characterization tests before moving it.

| Release | Boundary | Proof |
|---|---|---|
| 3.7 | Keep acquisition, evaluation and delivery separate in `src/engine/DiskHealthMonitor.swift`. Move bridge SMART parsing into `src/bridge/DiskSmartBridge.c` only if cache ownership can stay single. Keep APFS and registry traversal together while they share private helpers. | Concurrency, cache expiry and sanitized bridge cases |
| 3.8 | When advice adds CLI formatting, move `ParsedCLI` and `CLIFlagSpec` from `src/main.swift` to `src/cli/CLIArguments.swift`. Keep process exit and GUI startup in main. Extract report formatting into `src/cli/HealthOutput.swift`. | Compare flags, stdout, stderr, JSON and exit codes on identical fixtures |
| 3.9 | If profiling identifies configuration or logging contention, move validation to `src/config/DiskHealthConfig.swift` and restricted rotation to `src/config/HealthLog.swift`. Preserve the ConfigManager facade and lock order. | Precedence, redaction, burst suppression and rotation tests |
| 4.0 | Split inspection state from `src/ui/SettingsViewModel.swift` only when the new tabs require separate lifetimes. Keep one settings window owner. Move historical chronology to `docs/audit-history.md` with a link from AGENTS.md, retaining all active invariants. | Window reopen, stale-result and cross-tab tests plus documentation link checks |

Trial `-strict-concurrency=complete` on a separate build after each phase. Track warnings by owner. Keep targeted checking until all supported builds pass without new unsafe annotations.
