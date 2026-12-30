---
title: Install & First Launch
description: Install the szcast self-signed beta on Apple silicon running macOS 26 or later.
---

szcast runs on **Apple silicon Macs (arm64)** with **macOS 26 or later**. Intel Macs and macOS 15 are not supported.

It is currently distributed as a **self-signed technical beta** (not notarized with an Apple Developer ID). There is no Homebrew cask right now because Homebrew requires notarization.

## Install

1. Open the [latest GitHub release](https://github.com/sauravsz/szcast/releases/latest) and download the `.dmg` file.
2. Open the `.dmg` and drag **szcast** into **Applications**.
3. Open **szcast** from **Applications**. Because the beta is self-signed, macOS will block the first launch.
4. Open **System Settings > Privacy & Security**, scroll to the blocked notice for **szcast**, and click **Open Anyway**. You can also follow [Apple's guide to opening apps from unidentified developers](https://support.apple.com/en-us/102445).

If macOS still refuses to open the app after that, clear the download quarantine flag once in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/szcast.app
```

## Permissions

szcast asks for macOS permissions only when a feature needs them:

| Permission | Needed for |
| --- | --- |
| **Accessibility** | Global shortcuts, pasting dictation, window snapping, and autofill |
| **Microphone** | Offline dictation and meeting audio notes |
| **Full Disk Access** (optional) | Broader file search coverage if you turn it on |
| **Calendars** (optional) | Showing upcoming meetings in the launcher and Notetaker |

You can skip optional permissions during setup and turn them on later in **System Settings > Privacy & Security**.

## Telemetry & Privacy

Anonymous daily usage counting is on by default so we can see how many Macs actively use szcast. You can turn it off anytime in **Settings > General > Share daily usage count**. See [Privacy & Usage Count](/privacy/) for the exact payload.
