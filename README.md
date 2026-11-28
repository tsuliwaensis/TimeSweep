# TimeSweep

A macOS utility for viewing and deleting Time Machine snapshots, based on [TimeMachineTrimmer](https://github.com/ricardoleal/TimeMachineTrimmer) by Ricardo Leal.

---

## Overview

TimeSweep helps you reclaim disk space on APFS Time Machine backup drives by removing older snapshots without waiting for macOS to thin them automatically. It pairs a simple desktop interface for inspecting and trimming backups with a privileged background helper that can run scheduled trims even when the app is closed.

## How It Works

### 1. Inspecting Backups

- **Automatic or on-demand scanning:** On launch (configurable in **Settings → General**), or whenever you click **Scan** (`⌘R`), the app detects connected Time Machine backup drives and lists their snapshots.
- **Drive & backup status:** The top bar displays the selected destination, filesystem and free-space details, and whether Time Machine is currently Idle or Backing up (with an estimated time remaining).
- **Filtering:** Use the search field (`⌘F`) to filter backups quickly.

### 2. Trimming Backups Manually

You can remove snapshots right away in two ways:

- **Main window:** Choose **By Age** (using the slider and unit picker to select snapshots older than a chosen number of hours, days, weeks, or months) or **Manual** (pick specific snapshots directly), then click **Preview Deletion** before confirming removal.
- **Trim Now (`⇧⌘T`):** Available from the **Actions** menu, **Trim Now** walks you through picking a retention age, scanning, previewing how many snapshots match, and confirming deletion.

### 3. Permissions & the Privileged Helper

- **Privileged Helper:** Deleting Time Machine snapshots requires administrator privileges. The app installs **TimeSweep AutoTrim Executor**, a lightweight background helper (managed in **Settings → Helper**), using administrator authorization so you can trim snapshots and run background schedules seamlessly. Use **Update Helper** to replace an older installation with version **2.3.1**; the service identifiers and saved schedules stay the same. Updating the helper disables notification delivery, so enable notifications again afterward if needed.
- **Full Disk Access:** Granting Full Disk Access in macOS **System Settings → Privacy & Security** allows full `tmutil` integration. Without it, the app still operates in a limited mode using APFS snapshot listing.

### 4. Background Auto-Trim

In **Settings → Auto Trim**, you can set up unattended, scheduled trimming that continues working even after you quit the app:

- **Flexible schedules:** Run **Daily**, **Weekly** (on a chosen weekday), or **Monthly** (on days 1–31; in shorter months, the run automatically moves to the last day of the month, including February 29 in leap years), at your chosen time and time zone.
- **Targeted & safe:** You choose the exact Time Machine destination and retention age. The newest backup is always kept, and the helper verifies the specific drive identity so another disk with the same name is never trimmed by mistake.
- **Smart handling of sleep, disconnects, and active backups:**
  - Scheduled trims run near their due time while the Mac is awake (they do not wake or power on a sleeping Mac).
  - Missed runs after sleep or restart are combined into a single catch-up run.
  - If the drive is disconnected or locked, or if a Time Machine backup is currently in progress, the helper retries within an hour (or at the next scheduled time if sooner). The helper does not mount network shares or unlock encrypted drives on its own.
  - Manual deletions and scheduled trims never overlap.
- **On-demand & history:** Use **Run Now** in **Settings → Auto Trim** to execute your saved policy immediately after confirmation. **Settings → History** keeps up to the 100 most recent scheduled runs (including successes, skips, and failures) alongside your last manual trim summary.

### 5. Background Notifications

- **Notifications while closed:** In **Settings → Trim → Notifications**, you can enable **Notify when auto-trim completes** (or click **Enable Notifications**) to receive system alerts whenever a **Scheduled** or **Run Now** trim finishes—even when the main app is closed.
- **Short-lived companion helper:** Notifications are delivered by a lightweight `TimeSweep Notifications` app bundled inside the main app. It launches briefly after a run completes, posts the alert, and exits immediately—without installing a separate always-on background agent, login item, Dock icon, or menu-bar item.
- **Bundled alert tone:** The companion app attaches `TimeSweep-Notification.aiff` from its `Contents/Resources` directory using `UNNotificationSound`. Nothing is installed in `Library/Sounds`. macOS manages playback according to notification authorization, sound settings, Alert volume, and Focus / Do Not Disturb.
- **Per-user privacy & session awareness:** Notifications are opt-in for a single registered user account (authorized by an administrator) and are delivered only when that user is the active logged-in console user, preventing duplicate banners, backlogged bursts on login, or showing backup details to another user.
- **Delivery history & testing:** Use **Send Test Notification** in Settings to verify delivery at any time. Each scheduled run's notification status (`Submitted`, `Skipped`, or `Failed`) is shown alongside its entry in **Settings → History**.
- **Open from an alert:** Clicking a notification opens TimeSweep's main window, launching the app if needed. Dismissing an alert does not open the app. The notification companion exits after handing off the click.

---

## Differences from the Original

Compared to [TimeMachineTrimmer](https://github.com/ricardoleal/TimeMachineTrimmer), this fork adds unattended background scheduling and reworks the app experience around a standard macOS window workflow:

- **True background scheduling (even when closed):** In the original app, auto-trim only runs while the app stays open on a simple 24-hour timer targeting the first available drive. In this fork, the privileged helper runs **Daily**, **Weekly**, or **Monthly** schedules (with a chosen time, time zone, and target drive) in the background even after you quit the app, with sleep/restart catch-up, automatic retries when a drive is disconnected or busy, drive-identity verification, and protection for the newest backup.
- **Standard Dock app & streamlined menu bar:** The original runs as a menu-bar accessory app (`Show main window on launch` toggle). This fork runs as a regular macOS application with a Dock icon, a dedicated **Settings** window (`⌘,`), **Scan backups on launch** in General settings, menu commands for **Open Main Window** (`⇧⌘O`) and **Trim Now…** (`⇧⌘T`), and a cleaned-up menu bar with the unused **View** and **Help** menus removed.
- **100-run History & helper updates:** Replaces the original's single last-run summary with a dedicated **Settings → History** tab keeping the 100 most recent scheduled runs (successes, skips, and failures), and adds helper version checking with an in-app **Update Helper** option in **Settings → Helper**.
- **Background notifications via a bundled companion app:** Unlike the original's in-app-only notifications, this fork embeds a short-lived companion notification app so scheduled-run alerts arrive even when the main app is closed (only for the opted-in, actively logged-in user) and records per-run notification status in History.

---

## Quick Start

1. Open **TimeSweep** and connect your Time Machine backup drive.
2. Install the privileged helper when prompted (or from **Settings → Helper**).
3. Optionally grant **Full Disk Access** in System Settings for full `tmutil` support.
4. Click **Scan** to browse and trim backups manually, or configure a schedule in **Settings → Auto Trim** and review results in **Settings → History**.

---

## License
- TimeSweep is free and open-source software released under the [MIT License](LICENSE).

## Acknowledgements
- [TimeMachineTrimmer](https://github.com/ricardoleal/TimeMachineTrimmer) by Ricardo Leal.
