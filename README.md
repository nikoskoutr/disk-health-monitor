# Universal Disk Health Monitor

Keep an eye on your Mac’s internal SSD and external drives from the menu bar. Check temperature, free space, and drive health at a glance. Get a notification when a drive runs hot, fills up, or disconnects unexpectedly.

**[Download for macOS](https://github.com/nikoskoutr/disk-health-monitor/releases/latest)** · macOS 13 or later · Apple silicon and Intel

<p align="center">
  <img src="assets/MainWindow.png" width="420" alt="Menu showing an Apple SSD at 36°C and a Samsung T7 at 31°C, both monitored and healthy">
</p>

[Settings](#get-started) · [Health](#read-a-drives-health-report) · [Thresholds](#choose-when-to-get-a-warning) · [Automation](#automate-a-response) · [Notifications](#choose-where-alerts-go) · [Diagnostics](#diagnose-a-drive)

## Get started

1. Download **DiskHealthMonitor-macOS-universal.dmg**. Open it and drag **DiskHealthMonitor** into Applications.
2. Launch the app and click its icon in the menu bar.
3. Open **Settings → General**. Choose a drive or turn on **Monitor All Connected Disks**.

Click any drive in the menu to open **Health**. If you’re monitoring two drives, both stay monitored while you inspect one.

<details>
<summary>Settings → General · Monitoring, schedules and startup</summary>

| Setting | What it does |
| --- | --- |
| Monitor All Connected Disks | Includes internal and external drives as they connect. |
| Target Drive or Volume | Picks one disk or volume, or automatically finds the first external volume. |
| Monitored Drive Checklist | Lets you select several specific targets. |
| Background Poll Interval | Sets the base time between health checks. Healthy, idle drives may be checked less often. |
| Active Filesystem Canary Probe | Writes and reads back a small test file to detect slow or failed I/O. Turn it off to avoid these writes. |
| Scheduled Background Volume Verification | Runs filesystem checks at the selected interval. **Manual Only** leaves checks to you. |
| Time Machine Backup Freshness Alert | Warns when the Mac’s latest backup is older than the selected limit. |
| Required Volume Subpaths | Checks that each folder in a comma-separated list exists on the volume. |
| Pre-Sleep External Drive Shield | Attempts to unmount external drives before the Mac sleeps. Save open work first. |
| Expected / Critical if Missing / Exclude | **Expected** flags a missing drive. **Critical if Missing** raises the severity. **Exclude** skips the expected-drive check. |
| Notification Settings / Full Disk Access | Opens macOS permissions for banners or access to protected files during backup checks and scans. |
| Credential Storage | Uses a restricted local file by default. Choose Keychain to store credentials there, or unlock and sync it. |
| LaunchAgent Service | Register to start monitoring at login. Uninstall to remove automatic startup. |
| Configuration File | Reveal the file in Finder, export a copy with secrets masked, or import settings from JSON. |

</details>

## Read a drive’s health report

The **SMART** tab shows what the drive reports about itself. For example, the SSD below has used 1% of its rated endurance. That’s different from the 50% of storage space used in the menu above.

<p align="center">
  <img src="assets/SMART.png" width="780" alt="Health tab showing the SSD’s temperature, available spare capacity, wear indicator, and total reads and writes">
</p>

Some USB enclosures don’t pass SMART data through to macOS. If you see **SMART unavailable**, you can still check free space, mount status, and I/O errors. Open **History** to see how readings have changed over time.

## Choose when to get a warning

Under **Settings → Thresholds**, set limits for temperature, disk usage, and free space. If you work with large video files, for example, you might want a warning while you still have 100 GB free.

<p align="center">
  <img src="assets/Thresholds.png" width="780" alt="Warning and critical limits for temperature, disk usage, and remaining space, plus the minimum USB speed">
</p>

| Limit | Warning | Critical | What triggers it |
| --- | ---: | ---: | --- |
| Temperature | 58°C | 68°C | The drive reaches the selected temperature. |
| Disk Used | 85% | 93% | The volume reaches the selected percentage of occupied space. |
| Min Free | 30 GB | 15 GB | Remaining space falls below the selected amount. |

**Minimum Expected USB / Bus Speed** warns when a connection negotiates a slower link than expected. For example, a 5 Gbps drive connected at 480 Mbps may need a different cable or hub. **Reset to Defaults** restores the limits above and the 5 Gbps minimum.

## Automate a response

Open **Automation → Rules**. For example, if writes stay slow for two checks, capture the busiest processes while the slowdown is happening. Select **Simulate** to preview a saved rule, then check the **Execution Audit Log** for the result.

<p align="center">
  <img src="assets/Rules.png" width="780" alt="Automation rules for overheating, media errors, slow writes, low space and SSD wear, with Simulate buttons and an audit log">
</p>

<details>
<summary>Rule settings and available actions</summary>

| Setting | What it does |
| --- | --- |
| Enable Automated Remediation & Action Rules | Turns automatic evaluation on or off for all rules. Each rule also has its own switch. |
| New Rule / Add Preset Template | Starts a blank rule or fills in a common scenario. Give it a name you’ll recognize in the log. |
| Drive Scope | Applies the rule to all monitored drives, internal or external drives, USB or Thunderbolt devices, or one target identified by disk name, mount path or serial number. |
| When Trigger | Choose an issue, a health status change, system sleep or a measurement. For a measurement, choose a comparison and a value, such as temperature ≥ 68°C. |
| Confirmation | Requires consecutive matching checks before acting on a reading. |
| Cooldown | Sets how long the rule waits before it can run again. |
| Do Action | Sends a notification, exports an HTML report, verifies a volume, runs a quick scan, or captures or throttles busy processes. Other actions start a backup, thin snapshots, unmount, eject, remount read-only or prepare external drives for sleep. |
| Shortcut Name / Script Path | Identifies the Mac shortcut or executable to run when you select a custom action. |
| Dry-Run Only | Logs what would happen without executing the action. **Test / Dry-Run Draft** previews an unsaved rule. |
| Execution Audit Log | Shows triggers, simulations and outcomes. **Clear History** removes these records. |

</details>

## Choose where alerts go

Open **Automation → Notifications**. For a Mac you rarely sit in front of, configure Telegram or a webhook and send a test message before relying on it.

<p align="center">
  <img src="assets/Notifications.png" width="780" alt="Notification controls for desktop banners, sound, repeat timing, serial number redaction, OpenMetrics and Telegram">
</p>

<details>
<summary>Notification, integration and privacy settings</summary>

| Setting | What it does |
| --- | --- |
| Desktop Alert Banners / Audible System Beep | Shows warnings, critical alerts and recoveries on the Mac. The optional beep sounds for critical faults. |
| Alert Repeat Cooldown | Limits repeat alerts for the same issue on the same drive. |
| Redact Serial Numbers | Masks serial numbers in Telegram, webhook and OpenMetrics status JSON output. |
| OpenMetrics HTTP Server | Makes disk metrics available to tools such as Prometheus. **Bind Address & Port** sets where it listens. Loopback keeps it local. Other addresses require a **Bearer Auth Token**. The health check at `/healthz` stays public to clients that can reach it. |
| Telegram Bot Token / Chat ID | The token authenticates the bot. The chat ID selects the recipient or channel. |
| Consolidated Daily Fleet Digest | Sends one summary of all drives at the chosen local hour through configured Telegram, webhook and script destinations. |
| Webhook Endpoint URL | Sends alert data to the specified service. |
| Alert Hook Script Path | Runs a local executable on an alert or recovery. **Test** runs the script, so check what it does first. |

</details>

## Diagnose a drive

Choose the affected drive under **Diagnostics → Tools**. If an app stalls while saving, start with **Sample Active I/O** to see which processes are reading or writing heavily. If you suspect filesystem damage, use **Verify Volume**.

<p align="center">
  <img src="assets/Tools.png" width="780" alt="Diagnostics for a selected SSD with filesystem verification, three surface scan modes, process I/O sampling and local snapshot controls">
</p>

| Tool | What it does |
| --- | --- |
| Verify Volume | Checks filesystem integrity with `diskutil verifyVolume`. It performs no repairs. |
| Surface Scan | Reads files to find read errors. **Quick** samples up to 64 MB, **Standard** up to 2 GB, and **Full** reads accessible files across the volume. **Stop Scan** ends the current scan. |
| Sample Active I/O / Throttle | Lists busy processes across the Mac. **Throttle** lowers a selected process’s I/O priority. |
| APFS Container | Shows which volumes share storage and how much space each consumes. |
| Scan Snapshots / Thin | Lists local Time Machine snapshots. **Thin** asks macOS to remove snapshots to reclaim the selected number of GB. This can remove local restore points. |
| Export JSON / HTML | Saves machine-readable data or a report you can open in a browser. Select **Redact PII** to mask identifying details before sharing. |
| Historical Event Log | Opens the app’s log so you can review earlier events. |
| Reset Baselines | Resets recorded peaks, error comparisons and alert cooldowns. Hardware counters remain unchanged. |

**Drive won’t eject?** Open **Diagnostics → Open File Blockers** and select **Scan Blockers**. Save your work, close the listed files and try **Unmount** again. Terminating an app or forcing an unmount can lose unsaved changes.

*Screenshots show the app in dark mode with sample drive data.*

## From Terminal

With the Xcode Command Line Tools installed, run these commands from the repository root.

```sh
./build_and_install.sh
./disk-health --list-disks
./disk-health --status --all
```

[CLI and configuration](docs/reference.md) · [Architecture](ARCHITECTURE.md) · [Tests](tests/README.md) · [Performance](docs/performance.md) · [MIT license](LICENSE)
