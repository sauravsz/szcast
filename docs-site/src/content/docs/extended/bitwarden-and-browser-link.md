---
title: Bitwarden & Browser Link
description: Use the Bitwarden and Vaultwarden palette integration, Autofill Login command, and local Browser Link native messaging extension.
---

szcast includes an optional **Bitwarden** (and self-hosted **Vaultwarden**) integration alongside **Browser Link**, a local native-messaging extension for Chromium browsers and Firefox/Zen (`142+`). Bitwarden ships disabled by default (`bitwardenEnabled`); enable it in **Settings > Bitwarden** (`szcast://settings/bitwarden`).

## Bitwarden Integration

Sign in to Bitwarden or a custom Vaultwarden server directly inside **Settings > Bitwarden** or the palette (`szcast://command/bitwarden`).

### Settings & Controls

| Option | Values | Purpose |
| --- | --- | --- |
| **Unlock with Touch ID** | On / Off | Stores an encrypted unlock credential locally for biometric unlock |
| **Resume Last Item on Reopen** | On / Off | Reopens the last selected item while unlocked |
| **Auto-Lock Timeout** | 5m, 10m, 30m, 1h, 24h, Never | Locks the vault after inactivity |
| **Clear Copied Secrets After** | 15s, 30s, 1m, Never | Clears copied values from the clipboard automatically |

Offline caching lets you browse your synced vault when disconnected, and **Sign Out & Clear Cache** wipes local cached state.

### Search Filters & Shortcuts

Filter items in the palette with plain text or field prefixes: `name:`, `user:`, `site:`, `folder:`, `is:favorite`, and `has:passkey`. Sort by **Name**, **Recently updated**, or **Favorites first**.

| Action | Shortcut |
| --- | --- |
| Autofill Login | `⌘F` |
| Copy Username | `⌘B` |
| Copy Password | `⌘C` |
| Open Website URL | `⌘U` |
| New Vault Item | `⌘N` |
| Edit Selected Item | `⌘E` |
| Sync Vault | `⌘R` |
| Lock Vault | `⌘L` |

## Autofill Login

Choose your default autofill provider in **Settings > Autofill** (`szcast://settings/autofill`). The global **Autofill Login** command (`szcast://command/autofill-login`) has no default shortcut. Record or clear a shortcut under **Settings > Autofill > Commands**. In the Actions menu, use `⇧⌘U` to add the current website when the selected login supports it.

## Browser Link (Native Messaging)

Browser Link connects Chromium browsers and Firefox/Zen (`142+`) to szcast using local native messaging (`Contents/Helpers/BrowserLinkHost` talking to `BrowserLinkBridge` inside the running app). No clipboard, cloud relay, or automatic form submission is involved.

### Setup

Keep szcast running after registering the native messaging host.

1. **Install the browser extension:**
   - **Chromium browsers** (`chrome`, `chromium`, `brave`, `edge`, `vivaldi`, `opera`): load `BrowserLink/extension/` unpacked in Developer mode and copy its 32-letter extension ID.
   - **Firefox / Zen (`142+`):** run `node BrowserLink/package-extension.mjs` to create `build/BrowserLink-extension/szcast-browser-link-<version>.zip`, sign it unlisted on `addons.mozilla.org/developers/`, download the `.xpi`, and install it from `about:addons` > **Install Add-on From File**.
2. **Register the native messaging host** (preview first, then add `--apply`):

```sh
# Chromium example
node BrowserLink/register.mjs --browser chrome --id YOUR_EXTENSION_ID
node BrowserLink/register.mjs --browser chrome --id YOUR_EXTENSION_ID --apply

# Firefox / Zen (uses fixed add-on ID browser-link@szcast.app)
node BrowserLink/register.mjs --browser firefox
node BrowserLink/register.mjs --browser firefox --apply
```

For Chromium or Firefox forks that store `NativeMessagingHosts` in a custom path (such as Zen or other Chromium-based browsers), pass `--directory "/absolute/path/to/NativeMessagingHosts"` alongside `--browser`.

3. **Enable inline checks:** Open the **szcast Browser Link** toolbar popup once per browser, enable **Automatic site checks**, grant HTTPS access, and reload open sign-in tabs.

The manual toolbar popup (**Check sign-in form**) also works without granting broad HTTPS host permissions.

### Inline Autofill Behavior

- Focusing a username or password field (or clicking the lock badge / pressing `⌘\`) shows an inline picker for matching logins on the current HTTPS hostname.
- If the vault is locked, the menu offers an inline **Unlock Bitwarden with Touch ID** row rather than asking for credentials inside the webpage.
- Use clicks or `↑`/`↓` + `Enter` to select a login (`Esc` dismisses). Browser Link fills the form in an isolated script world and never auto-submits.
- Items marked for re-prompt display a lock indicator and require a fresh Touch ID check before releasing values.

### Security Model & Current Scope

- **Hostname matching:** Exact hostname or `www.` equivalence only; sibling subdomains never match. Entries in Trash or with URI match mode set to `Never` are skipped.
- **UI isolation:** The inline icon and menu render inside a closed Shadow DOM and accept only trusted user events (`event.isTrusted === true`).
- **Local IPC:** Uses a `0o600` `AF_UNIX` socket inside a `0o700` per-channel folder (`com.sauravsz.szcast` or `com.sauravsz.szcast.dev`), verified with `getpeereid` so only the same macOS user can connect.
- **Single-use sessions:** Lookup sessions store entry IDs and expiry only, never credential values, and clear immediately when the vault locks.
- **Supported forms:** Top-level same-origin login forms (including SPA forms without `method="post"`, formless login cards, password-only step-2 screens, `type="tel"` usernames, and open Shadow DOM inputs). Cross-origin `action`/`formaction`, `new-password` fields, username-only step-1 screens, and cross-origin iframe forms are skipped.
