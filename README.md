# szcast

**Fast, private native Mac launcher — offline dictation, branching workflows, live Markdown notes, and autofill with no account required.**

Unlike Spotlight or cloud-gated launchers, szcast runs locally on your Mac. Press **⌘ Space** for apps, files, clipboard history, widgets, and branching workflows; trigger opt-in Contextual Completion with **;;**; dictate offline with 10 vocabulary packs; write in live Markdown notes; and fill logins locally.

[Download](https://github.com/sauravsz/szcast/releases/latest) (**Apple Silicon · macOS 26+ · self-signed technical beta**) · [Website & Interactive Previews](https://szcast.vercel.app) · [Documentation](https://szcast-docs.vercel.app)

<a href="https://szcast.vercel.app/#usage">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://szcast.vercel.app/api/active-installations?format=svg&amp;theme=dark" />
    <img alt="Estimated active installations (UTC)" src="https://szcast.vercel.app/api/active-installations?format=svg&amp;theme=light" width="756" />
  </picture>
</a>

![The szcast launcher showing a “Who am I?” search](docs/screenshot.png)

## What You Get

- **Launcher & widgets:** Apps, files, links, calculator, currencies, crypto, time zones, emoji, Focus-aware home widgets, and branching workflows (`If`/`Otherwise`/`End If`).
- **Dictation & meetings:** Offline dictation in 65+ languages (**Accurate** or **Instant**) with rules-first cleanup and 10 vocabulary packs, file transcription, and call notes with speaker labels.
- **Notes, clipboard & snippets:** Live Markdown notes, searchable clipboard history (**⌘⇧V**), reusable snippets, opt-in Contextual Completion (**;;**), and a reading list.
- **AI assistant:** Chat anytime (**⌥ Space**) or rewrite selected text with Apple Intelligence, OpenAI, Gemini, Groq, Ollama, or local models.
- **Passwords & autofill:** Bitwarden or self-hosted Vaultwarden (sign in in Settings or the launcher), KeePass vaults via KeeSZ with Touch ID, offline two-factor codes (**Hyper+T**), and **⌘⇧L** login autofill.
- **Mac tools & extensions:** Window snapping, per-monitor brightness, screen text and QR capture (**⌥⇧2**), keyboard cleaning lock, eye breaks, system stats, Raycast extensions, and six adaptive themes.

## Privacy

- **Autofill (⌘⇧L):** Requires Accessibility access and never submits forms. If a login has a one-time code, szcast copies it locally, skips clipboard history, and clears it after 30 seconds or on quit.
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
