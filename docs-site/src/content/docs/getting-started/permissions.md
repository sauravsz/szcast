---
title: Permissions Explained
description: Why szcast asks for each macOS permission, when it prompts, and what stays optional.
---

szcast never prompts for macOS permissions just because you opened the app or browsed Settings. Each permission is requested only when you turn on or use a feature that needs it.

## Permission Breakdown

| Permission | Required? | What it unlocks | What works without it |
| --- | --- | --- | --- |
| **Accessibility** | Recommended | Global shortcuts, pasting dictated text into other apps, window management, and Autofill | Launching from the menu bar, viewing clipboard/notes, copying dictation via the fallback card |
| **Microphone** | Only for dictation & meetings | Recording speech for local transcription or meeting notes | Every other launcher feature |
| **Screen Recording** | Optional | Screen OCR fallback inside Word Atlas when an app hides focused text from Accessibility | Dictation, standard window-title context, and all non-OCR features |
| **Full Disk Access** | Optional | Broader file search inside protected folders | Standard Spotlight/home folder file search |
| **Calendars** | Optional | Showing upcoming meetings inside the launcher and Notetaker | Manual meeting recordings and notes |

## How Permissions Work With Self-Signed Builds

Because szcast is distributed as a self-signed Apple silicon beta rather than an Apple-notarized app, macOS ties permissions to the app's signing certificate (`Szcast Self-Signed`). Updating to another build signed with the same certificate keeps your permissions intact. If you ever compile your own build with ad-hoc signing, macOS treats it as a new identity and you will need to re-enable Accessibility and Microphone once.

## Checking or Revoking Access

Open **System Settings > Privacy & Security** to inspect or revoke any permission at any time. Inside szcast, revoked Microphone and Accessibility statuses refresh automatically when you return to **Settings > Dictation** or **Permissions**.
