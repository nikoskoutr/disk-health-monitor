# v3.9 Phase 1 measurements

## Workload

Baseline revision `0909f96` and the Phase 1 changes on Apple M4, macOS 27.3.1 (26C91), arm64.
Each run used a fresh private configuration, one AppKit agent built with Swift `-O -whole-module-optimization` and C `-O2`, and the same temporary measurement entry point. Settings stayed closed. Polling targeted `/` every 30 seconds with external storage attached. Metrics, action rules, native alerts and active canary writes were disabled. No remote destinations or pending retries were configured.

After five minutes of warmup, collect three successive 15-minute windows. Sample resident bytes with Mach task info every ten seconds. Divide the change in process user plus system CPU seconds by 900 and multiply by 100. Observe top-level JSON modification times every five seconds. Multiple changes between observations can count once. These counts exclude archives, logs and physical I/O. The process block-output counter was uninformative.

After idle sampling, invoke the real menu delegate on the main thread with its dashboard and cached devices. Discard one warmup, then time 50 consecutive `menuWillOpen` callbacks with the monotonic clock, closing between calls. Report sorted sample 48. This measures synchronous work only. Background evaluations and display presentation can finish later.

## Results

| Measure | Baseline | Phase 1 |
| --- | --- | --- |
| CPU per window (% of one core) | 0.0774, 0.0810, 0.0805 | 0.0726, 0.0748, 0.0727 |
| Mean CPU (%) | 0.0797 | 0.0733 |
| Median resident MB per window | 71.6, 69.0, 37.9 | 64.4, 33.1, 32.9 |
| State / latest status / history updates in 45 minutes | 90 / 90 / 9 | 90 / 90 / 9 |
| Observed JSON updates per hour, extrapolated | 252 | 252 |
| Menu callback p95 (ms) | 0.0393 | 0.0403 |

Both runs stayed below the proposed 0.1% mean CPU budget. Resident memory varied considerably and exceeded 50 MB in some windows. Idle sampling excluded menu opens, so the CPU and memory differences cannot be attributed to the menu change. Callback time was effectively unchanged.

Both runs recorded ten history points with successive intervals rounding to 300 seconds. The engine already skipped rejected batches. The new store guard also prevents direct empty calls from opening a lock file. The menu decision test simulates 20 opens and admits zero warm evaluations, one cold or expired evaluation and no pending repeat during active work. Scheduled and manual callers bypass this decision. A newly arising fault may now wait until the scheduled poll instead of being detected by an incidental warm open.

## Remaining release evidence

Instruments and xctrace were unavailable. Repeat with Time Profiler, Allocations, File Activity and Network traces, an agent-off control, separate internal-only and USB workloads, and 50 event-to-visible menu timings. Actual fault latency, drive wakes, outbound traffic, first-visible p95, Intel behavior and causes of RSS variability remain unverified. Keep raw traces private.

## Phase 2 discovery comparison

On the same M4 with two devices, a temporary optimized C harness primed the bridge with one enumeration. Five paired rounds alternated call order and timed each strategy with `CLOCK_UPTIME_RAW` outside the sandbox. Mean elapsed time was 850 µs for one `DiskListAllDevices` versus 2,369 µs for two `DiskReadHardwareMetrics` calls using explicit `/dev/` paths. This short warm-cache comparison measures elapsed time only. Instruments registry walk counts remain unavailable.

Retain full physical enumeration on each poll to detect identity changes and fresh counters. The menu now shares that pass on startup and refreshes that previously enumerated twice. Mount discovery is reused for up to 300 seconds between invalidations, with reconciliation on the next poll. Target-specific reads still run where needed. No whole-agent CPU reduction is inferred from this comparison.

## Phase 4 full scan peak memory

Compared the scanner at `1164092` with the streaming implementation on the M4. Each row used the same temporary APFS tree for both builds, baseline first. Each scan ran in a fresh optimized arm64 process with one 1 MiB read buffer. The harness checked complete coverage, exact file counts and exactly 102,400,000 bytes read. Peak RSS comes from Darwin `getrusage(RUSAGE_SELF)` and includes the whole benchmark process.

| Files | Bytes per file | Baseline peak RSS (bytes) | Streaming peak RSS (bytes) | Baseline time | Streaming time |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 102,400 | 9,175,040 | 9,027,584 | 104 ms | 63 ms |
| 100,000 | 1,024 | 28,327,936 | 8,994,816 | 14.26 s | 14.95 s |

The larger fixture used 68% less peak memory with streaming. It took about 5% longer in this single comparison. Cache state and concurrent builds were uncontrolled. These results do not establish a throughput trend. Directory fan-out was limited to 100 entries per directory. FTS can retain more traversal state in a wider or deeper tree.

## Phase 5 profile and chart verification

Repeated the Phase 1 workload at `7d26579` with the same five-minute warmup, three 15-minute windows and 50 timed menu callbacks. The harness also sampled peak RSS and process interrupt wakeups. These extra counters had no Phase 1 baseline. This profile preceded the review fixes to deferred recovery and metrics.

| Measure | Phase 1 baseline | Phase 5 |
| --- | --- | --- |
| Mean CPU (% of one core) | 0.0797 | 0.0833 |
| Window median RSS (MB) | 71.6, 69.0, 37.9 | 64.7, 64.9, 64.8 |
| Observed JSON updates per hour | 252 | 252 |
| Synchronous menu callback p95 (ms) | 0.0393 | 0.0384 |
| Peak RSS including warmup (MB) | unavailable | 79.2 |
| Process interrupt wakeups per window | unavailable | 214, 154, 194 |

Mean CPU met the proposed 0.1% budget. The 50 MB median target was missed in every window. Without an allocation trace the cause is unresolved. The CPU difference is small and does not demonstrate an improvement. State and latest status each changed 90 times and history changed nine times. Process interrupts cannot establish whether an external disk woke.

Settings remained closed for the idle run. The separate deterministic chart test recorded one series reload for 100 unchanged sequential ticks. It also verified expiry, stale range and drive completions, forced refresh, clear and dismissal. Live rates still use each incoming snapshot. Neither benchmark measures time to visible content or physical failure detection.

## Compatibility and release evidence

A temporary harness used Build 19 (`572cc70`) to create synthetic configuration, state, ring history, one hourly archive row and one pending outbox item. The Phase 5 code initialized an empty directory, decoded and re-encoded a separate populated copy, then reloaded it. Build 19 read the rewritten copy and verified the seeded fields. No real credentials, alert delivery or installed data were used. This exercises format compatibility only.

A clean universal build after review produced signed arm64 and x86_64 slices. The Apple command-line toolchain warned that `libswiftCompatibilityPacks.a` lacks an x86_64 slice. An Intel smoke test on this M4 returned `Bad CPU type in executable`. Intel runtime behavior remains unverified. No tag or installation was made.
