# szcast

**One fast, private Mac app for launching, dictating, writing, and everyday tools.**

Press **⌘ Space** to open apps, find files, paste something you copied earlier, or check your home widgets. Speak instead of typing with offline dictation, get automatic meeting notes, or highlight text to rewrite it with AI. Everything stays on your Mac by default, with no account required and no tracking.

[Download](https://github.com/sauravsz/szcast/releases/latest) · [Website & Interactive Previews](https://szcast.vercel.app) · [Docs](docs/README.md)

<a href="https://szcast.vercel.app/#usage">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://szcast.vercel.app/api/active-installations?format=svg&amp;theme=dark" />
    <img alt="Estimated active installations (UTC)" src="https://szcast.vercel.app/api/active-installations?format=svg&amp;theme=light" width="640" />
  </picture>
</a>

![The szcast launcher showing a “Who am I?” search](docs/screenshot.png)

## What You Get

- **Launcher & widgets:** Press **⌘ Space** for apps, files (press Space to preview), saved links, calculator, 150+ currencies, live crypto prices, time zones, and emoji search. Pin music, weather, flights, notes, or shortcuts as home widgets that switch with your Mac’s Focus mode.
- **Voice dictation & meetings:** Dictate in 65+ languages with seven built-in offline models (including English, Hindi, Hinglish, and Bengali). Pick **Accurate** for spelling checks on your Mac or **Instant** for faster pasting, turn audio or video files into text, and record both sides of calls with speaker labels and action items.
- **Notes, clipboard & snippets:** Write Markdown notes with live preview, tables, callouts, and linked notes. Search your clipboard history (**⌘⇧V**) and paste items in order, save reusable text snippets in folders, and keep articles or YouTube transcripts in a reading list.
- **AI assistant:** Chat anytime (**⌥ Space**) or highlight text in any app to rewrite or explain it. Search the web with source links, reuse saved prompts with `@`, and connect Apple Intelligence, OpenAI, Gemini, Groq, Ollama, or local offline models.
- **Passwords & privacy:** Connect Bitwarden or your own Vaultwarden server, open KeePass vaults in KeeSZ with Touch ID unlock, keep offline two-factor codes (**Hyper+T**) with QR scanning, and create disposable `@duck.com` email aliases.
- **Mac tools & extensions:** Snap windows into place or rooms, adjust brightness and warmth per monitor, copy text or QR codes from your screen (**⌥⇧2**), lock keys while cleaning your keyboard, check live system stats, run Raycast Store extensions, and pick from six adaptive themes.

## Autofill and privacy

For Bitwarden, choose **US**, **EU**, or **Self-hosted** and sign in right in **Settings → Bitwarden** or in the **Bitwarden** launcher screen, including any two-step verification. For self-hosted servers, **Test** checks connectivity, not your password.

Choose Bitwarden or KeeSZ in **Settings → Autofill**. Focus the login form, press **⌘⇧L**, select a matching login, and press **Return** to fill it immediately. Type to search all logins in the selected vault. Current-site matches come first. Return opens other logins without filling. To link one, use **⌘K → Add Current Site to Login**, review the HTTPS address, and save. Clear the search to return to site suggestions. Autofill never submits the form. Vault unlock and item-specific authentication still apply.

Autofill requires macOS Accessibility access and writable login fields. Save the exact HTTPS origin or `macosapp://com.example.App` for a signed Mac app. Mismatched destinations and ambiguous forms are refused.

Usernames and passwords go directly into the form. After a successful fill, an available one-time code is copied locally for the next screen. The copy is marked as sensitive and transient so szcast skips it in clipboard history. It clears after 30 seconds or when szcast quits, unless you’ve copied something else.

**Settings → General → Share daily usage count** is on by default. After a first-use notice and a five-minute delay, release builds send a random per-installation ID and app version on days the launcher, a command or Settings is used. The counter keeps rolling estimates for 30 UTC days, not IDs, URLs, logins, or command names. Vercel handles network metadata such as IP addresses. Turning this off cancels pending reports and clears the local ID.

## Quick Install

Requires **macOS 26 or later**.

1. Download the `.dmg` from the [latest release](https://github.com/sauravsz/szcast/releases/latest), open it, and drag **szcast** to **Applications**.
2. Open **szcast**. Because it is free and self-signed, macOS may ask for permission the first time: follow [Apple’s steps to open it](https://support.apple.com/en-us/102445).
3. Allow **Accessibility** and **Microphone** access when asked so shortcuts and dictation work across your apps.

To build from source, see the [development guide](docs/development.md).

## Acknowledgements & License

- Based on [Tinycast](https://github.com/abue-ammar/tinycast) by Abue Ammar.
- [Third-party credits and licenses](NOTICE.md)
- [GNU AGPL v3 or later](LICENSE)
