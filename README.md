# szcast

**Fast, private native Mac launcher — Contextual Completion, offline dictation, branching workflows, live Markdown notes, and autofill with no account required.**

Unlike Spotlight or cloud-gated launchers, szcast runs locally on your Mac. Press **⌘ Space** for apps, files, clipboard history, window management, and branching workflows; trigger Contextual Completion with **;;**; dictate offline with 10 vocabulary packs; write in live Markdown notes and Notetaker; and fill logins locally.

[Download](https://github.com/sauravsz/szcast/releases/latest) (**Apple Silicon · macOS 26+ · self-signed technical beta**) · [Website & Interactive Previews](https://szcast.vercel.app) · [Documentation](https://szcast-docs.vercel.app)

![The szcast launcher showing a “Who am I?” search](docs/screenshot.png)

## What You Get

- **Launcher & workflows:** Apps, files, links, calculator, currencies, crypto, time zones, emoji, window management, and branching workflows (`If`/`Otherwise`/`End If` plus `Repeat` and `For Each` loops) with Apple Shortcuts integration.
- **Contextual Completion & snippets:** Inline **;;** trigger for snippets, project paths, Git refs, and skills with a live caret popup, Rex typed insertion, layered config, and a resizable three-pane Snippets library.
- **Dictation & Notetaker:** Offline dictation in 65+ languages with rules-first cleanup (**Fast (Rules Only)**, **Smart**, and **Polish Every Time**) and 10 vocabulary packs, file transcription, and an embedded Notetaker with native Markdown rendering and speaker labels.
- **Notes, clipboard & Quick AI:** Live Markdown notes, searchable clipboard history (**⌘⇧V**), focused Quick AI and local Pi CLI integration (BYOK or local models), and a reading list.
- **Passwords & autofill:** Bitwarden or self-hosted Vaultwarden (encrypted attachments, SSH keys, and passkey metadata), KeePass vaults via KeeSZ with Touch ID, credential Auto-Type with opt-in Return, offline two-factor codes (**Hyper+T**), and Browser Link autofill (**⌘K** Actions, **⇧⌘U** Add Current Site, optional user-configured shortcut).
- **Mac tools & extensions:** Display tweaks, screen text and QR capture (**⌥⇧2**), keyboard cleaning lock, system stats, Raycast extensions, scheduled encrypted HPKE backups, flattened Settings, and six adaptive themes.

## Privacy

- **Autofill:** Requires Accessibility access and never submits forms. If a login has a one-time code, szcast copies it locally, skips clipboard history, and clears it after 30 seconds or on quit.
- **Daily usage count:** On by default to count active Macs anonymously (random ID + app version, once per active day, no activity details). Turn it off anytime in **Settings → General → Share daily usage count**. [Read the full privacy details](https://szcast-docs.vercel.app/privacy).

## Quick Install

Requires **Apple silicon (arm64)** and **macOS 26 or later**. Currently distributed as a **self-signed technical beta** (not notarized — no Apple Developer ID).

1. Download the `.dmg` from the [latest release](https://github.com/sauravsz/szcast/releases/latest) and drag **szcast** to **Applications**.
2. First launch is self-signed — follow [Apple’s steps to open it](https://support.apple.com/en-us/102445) if prompted.
3. Grant **Accessibility** and **Microphone** access when asked.

To build from source, see the [development guide](docs/development.md).

## Acknowledgements & License

- Based on [Tinycast](https://github.com/abue-ammar/tinycast) by Abue Ammar.
- [Third-party credits and licenses](NOTICE.md) · [GNU AGPL v3 or later](LICENSE)
