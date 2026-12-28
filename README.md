# Universal Disk Health Monitor

Keep an eye on your Mac’s internal SSD and external drives from the menu bar. Check temperature, free space, and drive health at a glance. Get a notification when a drive runs hot, fills up, or disconnects unexpectedly.

**[Download for macOS](https://github.com/nikoskoutr/disk-health-monitor/releases/latest)** · macOS 13 or later · Apple silicon and Intel

<p align="center">
  <img src="assets/MainWindow.png" width="420" alt="Menu showing an Apple SSD at 36°C and a Samsung T7 at 31°C, both monitored and healthy">
</p>

## Get started

1. Download **DiskHealthMonitor-macOS-universal.dmg**. Open it and drag **DiskHealthMonitor** into Applications.
2. Launch the app and click its icon in the menu bar.
3. Open **Settings → General**. Choose a drive or turn on **Monitor All Connected Disks**.

Click any drive in the menu to open **Health**. If you’re monitoring two drives, both stay monitored while you inspect one.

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

**Automation → Notifications** lets you choose where alerts go. If a drive won’t eject, open **Diagnostics → Open File Blockers** to see which apps still have files open.

*Screenshots show the app with sample drive data.*

## From Terminal

With the Xcode Command Line Tools installed, run these commands from the repository root.

```sh
./build_and_install.sh
./disk-health --list-disks
./disk-health --status --all
```

[CLI and configuration](docs/reference.md) · [Architecture](ARCHITECTURE.md) · [Tests](tests/README.md) · [Performance](docs/performance.md) · [MIT license](LICENSE)
