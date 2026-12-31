---
title: Migrate from Raycast
description: Import your Raycast .rayconfig data, script commands, and extensions into szcast, plus what differs between the two apps.
---

szcast imports Raycast v2.x exports directly and runs many prebuilt Raycast extensions natively using JavaScriptCore (no Electron or Node.js required).

## 1. Export & Import Your `.rayconfig`

1. In Raycast, run **Export Settings & Data**. Raycast encrypts the archive (`RAYCFG3` format, AES-256-GCM with scrypt) using a passphrase of at least 8 characters (configured in **Raycast > Settings > Advanced > Export**).
2. In szcast, either import during first-run onboarding, run the **Import from Raycast** command, or open **Settings > Backup > Raycast Export**.
3. Pick the `.rayconfig` file and enter your passphrase. szcast never reads your macOS Keychain.
4. Select which categories to import.

| Category | What imports | Notes |
| --- | --- | --- |
| **Shortcuts** | Combo hotkeys, Hyper Key, Include Shift | Raycast has no double-tap bindings, so all import as combos |
| **Favorites & Aliases** | App favorites and launcher aliases | Resolved from app paths to bundle IDs |
| **General Preferences** | Emoji skin tone, Launch at Login, menu bar visibility, Pop to Root timeout, Compact Mode | Optional per category |
| **Clipboard History** | Text entries, pinned flags, excluded apps, and existing image files | Missing image files are counted and reported; pins stay exempt from retention pruning |
| **Snippets** | Titles, text, keywords, group/folder names, icons | Added without overwriting existing snippets; duplicate names receive suffixes |
| **Quicklinks** | Names, links, creation dates, `openWith` app paths | `{Query}` is rewritten to `{argument}` automatically; `{selectedText}` works as an alias |

## 2. Import Raycast Script Commands

Script commands live in a folder rather than inside `.rayconfig`. Open **Settings > Commands > Import Raycast Scripts** and pick your scripts directory (non-recursive scan, like Raycast).

- Reads the shebang and `@raycast.*` header directives (`title`, `mode`, `needsConfirmation`, `currentDirectoryPath`, and `argument1` through `argument3`).
- `compact` and `fullOutput` modes display output in szcast's command output window.
- Arguments forward as positional parameters (`"$@"`) to the script interpreter.

## 3. Raycast Extensions Compatibility

Enable Extensions in **Settings > Extensions**, then install from the store search, GitHub URL, local folder, or import an existing Raycast extension directory. Because szcast registers the `raycast://` and `com.raycast:` URL schemes alongside `szcast://` in `Info.plist`, store links with `source=webstore` open szcast's confirmation panel and foreground extension links route directly into the installed command. Any URL requesting `launchType=background` is ignored.

Measured against 37 real Raycast extensions during runtime testing, **32 extensions (114 of 147 view commands)** booted and rendered natively. `view`, `no-view` (including scheduled `interval` refreshes), and `menu-bar` commands are supported.

### Known Gaps

- **Raycast-only cloud/system APIs:** `AI`, `BrowserExtension`, and `WindowManagement` module calls throw a clear unsupported error.
- **Tool/AI-extension entry points (`tools/`):** Not currently surfaced.
- **Low-level networking & streams:** Raw `net`/`tls` sockets, streaming HTTP/SSE bodies, aborting an in-flight `fetch` at the socket layer, interactive `spawn` stdin after launch, and `rejectUnauthorized: false` WebSockets are not supported.

## Workflow Equivalents

| Raycast concept | szcast equivalent |
| --- | --- |
| Root Search / Compact Mode | Default Compact Mode with up to 4 configurable quick-action slots |
| Hyper Key | Built-in **Hyper Key** (`Caps Lock` -> `⌃⌥⇧⌘` by default, shown as `✦`) |
| Dynamic Placeholders (`{query}`, `{selectedText}`, `{clipboard}`) | Shared template engine in Snippets & Quicklinks (`{argument}`, `{selection}`, `{clipboard}`) |
| Clipboard History | Built-in SQLite + trigram FTS5 history with pins, filters, and OCR search |
| Window Management | 39 built-in commands + multi-display Layouts + project Rooms + Custom Sizes |
| Deeplinks (`raycast://...`) | `szcast://...` routes with per-input consent rules ([Deep Links](/reference/deep-links/)) |
| Cloud Sync & Teams | Not included; use **Settings > Backup** (`.szcast`) or opt-in `~/.config/szcast/settings.json` |

If you rely on Raycast cloud sync, team shared commands, Intel Mac support, or an Apple-notarized build, see [How szcast Compares](/compare/) for an honest trade-off summary.
