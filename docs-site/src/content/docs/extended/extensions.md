---
title: Raycast Extensions
description: Run prebuilt Raycast extensions natively in JavaScriptCore, install from four sources, customize icons, and review known compatibility gaps.
---

szcast executes prebuilt Raycast extension bundles natively using macOS JavaScriptCore with React 19, a `@raycast/api` shim, and bundled Node/web polyfills. No Electron, browser engine, or Node.js runtime is needed to run installed extensions.

Both `extensionsEnabled` and `extensionsShowInLauncher` ship enabled by default. Manage everything in **Settings > Extensions** (`szcast://settings/extensions`).

## Installing Extensions

Four install paths are available under **Install New**:

1. **Search extensions:** Searches the Raycast Store frontend API and installs prebuilt bundles directly (no build toolchain required).
2. **Install from GitHub:** Accepts `owner/repo`, a clone URL, or a `/tree/<ref>/<path>` folder link. Fetches only the target extension folder, installs dependencies with `--ignore-scripts`, and runs `ray build -e dist` into a sibling build directory so `assets/` stays intact. Requires a local package manager (npm, pnpm, yarn, or bun).
3. **Import from Raycast:** Scans both `~/.config/raycast` and `~/.config/raycast-x` (Raycast v2) and copies already-built bundles without touching the network or compiling.
4. **Add from folder:** Loads any local directory containing `package.json` and built command files.

:::note[Store-only policy by default]
`ExtensionInstallPolicy` restricts installs to the Raycast Store out of the box and checks that download hosts belong to `raycast.com`. Turn off the store-only limit in **Settings > Extensions** before using GitHub, Raycast import, or local folder installs. This is a provenance gate, not a sandbox.
:::

Opening a `raycast://` link with `source=webstore` triggers szcast's confirmation panel before installing. Links requesting `launchType=background` are always ignored.

## Command Modes & Management

- **Supported modes:** `view` commands render natively in the palette (`List`, `Grid`, `Detail`, `Form`, dropdown accessories, `ActionPanel`, toasts, HUDs, confirmations, and inline arguments). `no-view` commands run headless and support scheduled `interval` background refreshes. `menu-bar` commands render native `NSStatusItem` extras (`MenuBarExtra`) with a 10-second minimum refresh interval and release their JavaScript context while idle.
- **Visibility & shortcuts:** Toggle **Show in launcher** globally, per extension, or per command. Hiding a command from search leaves its global shortcut active.
- **Launcher icons:** Override any extension's artwork with an SF Symbol (drawn from macOS `CoreGlyphs.bundle`) and one of 18 pinned sRGB tints under **Settings > Extensions > Configure > Launcher icon**. Icon overrides travel in settings backups.
- **Storage & cleanup:** Extensions and their state live per release channel under `~/Library/Application Support/<bundle-id>/` (`extensions/`, `extension-data/`, `extension-support/`, `extension-commands.json`, and `extension-versions.json`). Source builds run in `$TMPDIR/szcast-install-<UUID>/` and are deleted automatically when the install finishes or on app launch. Reclaim any orphaned build directories under **Settings > Extensions > Storage**.
- **Uninstall:** Removing an extension clears its files, stored preferences, `LocalStorage`, `Cache`, icon override, aliases, favorites, ranking, and command shortcuts.

## Compatibility & Known Gaps

Tested against 37 real Raycast extensions, **32 extensions (114 of 147 view commands)** booted and rendered natively.

| Area | Current limitation |
| --- | --- |
| Raycast-only APIs | `AI`, `BrowserExtension`, and `WindowManagement` modules resolve on import but throw an unsupported error when called. |
| AI tool entry points | `tools/` extension entry points are not surfaced. |
| Raw `net` / `tls` sockets | Throw on use (a stub `tls.TLSSocket` exists only so packages like `got` can import cleanly). Bundled `ws` clients route through szcast's WebSocket bridge instead. |
| Streaming HTTP | Requests return buffered full bodies; SSE streams and socket-level backpressure are unsupported. |
| Aborting in-flight `fetch` | `AbortSignal` throws `AbortError` to the caller, but does not cancel the underlying `URLSessionTask`. |
| Interactive `spawn` stdin | Data written at launch is sent; later writes to `stdin` are dropped. |
| Untrusted WebSocket TLS | `rejectUnauthorized: false` is ignored; `URLSession` always validates certificates. |
| `.local` DNS | Supported via system `getaddrinfo` for address lookups only (not multicast service enumeration). |

For migration details from an existing Raycast setup, see [Migrate from Raycast](/guides/migrate-from-raycast/).
