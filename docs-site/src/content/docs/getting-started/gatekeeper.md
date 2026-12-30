---
title: Gatekeeper & First-Launch Help
description: Clear the macOS warning for the self-signed szcast beta and verify downloads cleanly.
---

szcast is currently distributed as a **$0 self-signed technical beta** for **Apple silicon (arm64)** Macs running **macOS 26 or later**. It does not use a paid Apple Developer ID certificate, so macOS Gatekeeper blocks the first launch by default.

## Why This Happens

Apple requires an annual Developer ID membership to notarize macOS apps distributed outside the Mac App Store. Because this fork is free and self-funded without a Developer ID:

- macOS shows an unidentified-developer prompt the first time you open **szcast**.
- There is no Homebrew cask right now because Homebrew requires notarization.
- Automatic over-the-air updates remain disabled until a notarized update feed is published.

## Clearing Gatekeeper Safely

1. Download the `.dmg` only from the [official GitHub Releases page](https://github.com/sauravsz/szcast/releases/latest).
2. Drag **szcast** into `/Applications`.
3. Launch **szcast** once so macOS records the blocked attempt.
4. Open **System Settings > Privacy & Security**, scroll down to the notice for **szcast**, and click **Open Anyway**.

If macOS still refuses to open the bundle after clicking **Open Anyway**, remove the download quarantine attribute once in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/szcast.app
```

## Verifying the Release Locally

You can inspect the bundle signature and SHA-256 checksum before clearing quarantine:

```sh
shasum -a 256 ~/Downloads/szcast-*.dmg
codesign --verify --deep --strict /Applications/szcast.app
```

You can also inspect every line of source code on [GitHub (`sauravsz/szcast`)](https://github.com/sauravsz/szcast) or build locally in Xcode.
