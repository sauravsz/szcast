---
title: Calendar, Display, Focus & Utilities
description: Reference for Calendar & Meeting Join, Display Tweaks, Eye Breaks, Focus Timer, System Stats, Wrapped 2026, Clean Keyboard, System Actions, and App Uninstall.
---

Beyond the core launcher and dictation pipeline, szcast includes optional Mac utilities under **Extended Features** and **Systems & About**. Most stay off until you turn them on so idle Macs carry zero unnecessary timers or permissions.

## Defaults at a Glance

| Tool | Default | Settings slug |
| --- | --- | --- |
| Calendar & Meeting Join | Off (requires Calendar access) | `szcast://settings/calendar` |
| Display Tweaks | Off | `szcast://settings/display-tweaks` |
| Eye Breaks | Off | `szcast://settings/eye-breaks` |
| Focus Timer | Available via command | Launcher command `focus-timer` |
| System Stats | On | `szcast://settings/stats` |
| Wrapped 2026 | Available via command | Launcher command `wrapped-2026` |
| Clean Keyboard | Off | `szcast://settings/clean-keyboard` |
| System Settings & Actions | On | `szcast://settings/system-settings`, `szcast://settings/system-actions` |
| Uninstall Application | Available via `⌘K` on app rows | None (per-app action) |

## Calendar & Meeting Join

Calendar connects to EventKit using `.EKEventStoreChanged` notifications and a single minute-boundary timer that runs only while the palette, menu bar item, or auto-join is active.

- **Surfaces:** Upcoming join card on empty root search, **Join Next Meeting** global shortcut, **My Schedule**, **Create Event**, **Copy Meeting Link**, **Open in Calendar**, a per-meeting details screen (`⌘I`), and an independent menu bar item (defaults to **Meeting Title**; launcher limit defaults to `5 next`; span defaults to `Today and Tomorrow`; **Hide Current Event** defaults to keeping started meetings visible with time remaining).
- **Meeting links:** Rewrites Zoom links to `zoommtg://` and Microsoft Teams links to `msteams:`, appends `authuser` on Google Meet invites from the matching attendee account, and falls back to your chosen browser or default browser.
- **Auto-join & camera preview:** Opt-in, fires at most once per meeting per launch, and can restrict itself to known meeting services so generic booking links are skipped. Optional camera preview acts as confirmation before joining. Both flags and Calendar enablement are excluded from settings backups.

## Display Tweaks

Adjust hardware GPU gamma look-up tables per connected display in **Settings > Display Tweaks**:

- **3-point editor:** Separate **Black** (0.00–0.40 luminance), **Middle** (0.50–2.00 gray balance), and **White** (0.50–1.00 luminance) tabs with independent Red, Green, and Blue sliders.
- **Calibration aids:** Live RGB transfer curve canvas, optical reference bar, and `.gammaset` profile import.
- **8 presets:** `Default`, `Gamma Control`, `S-Curve`, `Shadow Lift`, `Night Warm`, `High Contrast`, `Soft Reading`, and `See Dark`.

Run **Reset Display Gamma** (`szcast://system-action/reset-display-gamma`) anytime to restore stock linear output.

## Eye Breaks & Focus Timer

### Eye Breaks

Configure break reminders in **Settings > Eye Breaks** or control them via `eye-breaks`, `take-eye-break`, and `toggle-eye-breaks`:

- **Defaults:** `20`-minute break interval (1–120), `20`-second break duration (10–120), **Smart pause** on (waits during detected calls, full-screen apps, and sharing apps; resets countdown after 5 minutes idle), **Strict mode** off (when on, only Emergency Exit ends a break early).
- **Micro-reminders:** Optional **Blink reminder** and **Posture reminder** intervals (0–60 minutes; `0` disables).
- **Tracking:** Displays today's active screen time, completed breaks, and skipped breaks locally.

### Focus Timer

Open **Focus Timer** (`szcast://command/focus-timer`) for a Pomodoro timer inside the palette and menu bar. Default durations are **Focus** (`25` minutes, up to 240), **Short Break** (`5` minutes, up to 120), and **Long Break** (`15` minutes, up to 180). Start, pause, resume, reset, or switch modes directly from the screen.

## System Stats & Wrapped 2026

### System Stats

System Stats (`szcast://settings/stats`, palette command `szcast://command/system-stats`) monitors CPU, Memory, Disk, Battery & Power, and Network locally with clickable popovers.

- **Menu bar defaults:** CPU, Memory, and Network start on; Disk and Battery start off.
- **Tuning:** Menu bar spacing defaults to `4 pt` (`0–12 pt`). Refresh cadence defaults to `1 s` (selectable: `1s`, `2s`, `3s`, `5s`).

### Wrapped 2026

Run **Wrapped 2026** (`szcast://command/wrapped-2026`) to generate an annual recap purely from local data on your Mac: dictation words, takes, average and peak WPM, estimated time saved (against a 45 WPM typing baseline), active days, longest streak, busiest month, peak hour, top dictation apps, top launcher items (from frecency), notes count, snippets count, cached clipboard count, and an activity persona. Nothing leaves your Mac.

## Clean Keyboard

**Clean Keyboard** (`szcast://settings/clean-keyboard`, command `clean-keyboard`) temporarily locks physical keyboard input so you can wipe keys without triggering shortcuts or typing.

- Requires macOS Accessibility permission.
- Default duration is `60 seconds` (selectable: `30`, `60`, `90`, or `120` seconds).
- Unlock early anytime by holding **Escape for 3 seconds** or pressing **⌃U**.

## System Settings & System Actions

Search macOS **System Settings** panes directly in root search (`szcast://settings/system-settings`) and run **43 built-in System Actions** (`szcast://settings/system-actions`) covering:

- **Power & Session:** Lock Screen, Sleep, Sleep Displays, Restart, Shut Down, Log Out, Show Screen Saver
- **Audio & Media:** Play/Pause, Next/Previous Track, Toggle Mute, Toggle Microphone Mute, Volume Up/Down, Set Volume (`0%`–`100%` or custom), Switch Audio Output/Input
- **Display:** Brightness Up/Down, Set Brightness `50%`/`100%`, Display Tweaks, Reset Display Gamma, Toggle Display Mirroring
- **Desktop & Finder:** Show Desktop, Toggle System Appearance, Toggle Stage Manager, Open Trash, Empty Trash, Eject All Disks, Toggle Hidden Files, Hide Other Apps, Unhide All Apps, Quit All Applications, Dismiss Notifications
- **Utilities:** Toggle Bluetooth, Clean URL in Clipboard, Clean Keyboard

Destructive or session-ending actions (`Restart`, `Shut Down`, `Log Out`, `Quit All Applications`, and `Empty Trash` when Finder's warning is enabled) always confirm before executing.

## Uninstall Application

Select any app in root search, open Actions (`⌘K`), and choose **Uninstall Application**.

- **Trash only:** Moves the app bundle and matched files strictly via `FileManager.trashItem` (never permanent deletion).
- **Attribution rules:** Scans `~/Library` and `/Library` subdirectories (never directly inside `~` so source folders like `~/Code` are never touched) using exact/namespaced bundle IDs with sibling-app protection, group container normalization, guarded display-name matching, and symlink-target CLI launchers in `/usr/local/bin`, `/opt/homebrew/bin`, `~/.local/bin`, and `~/bin`.
- **Safety & permissions:** szcast refuses to plan its own uninstall. Locked or TCC-protected items (such as `Containers` without Full Disk Access or root-owned App Store bundles) stay unchecked with an explanation. Full Disk Access is probed silently and never requested.
- **Background sizing:** Lists candidates immediately while directory sizes stream in as logical bytes. Waits for the app to exit before trashing, and moves the bundle last.
