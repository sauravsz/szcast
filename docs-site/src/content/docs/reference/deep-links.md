---
title: Deep Links
description: Complete szcast:// URL scheme reference, parameters, consent rules, Settings slugs, and automation examples.
---

Every launcher row that can take a global shortcut can also be invoked through a URL, along with notes, saved AI chats, new AI chats, one-off window sizes, Settings sections, and installed Raycast extensions.

## URL Schemes

| Channel | Scheme | Notes |
| --- | --- | --- |
| Release | `szcast://` | Primary scheme registered by `/Applications/szcast.app` |
| Debug | `szcast-dev://` | Separate scheme so local builds never collide with Release |
| Interop | `raycast://`, `com.raycast:` | Registered in `Info.plist` for extension store install links (`source=webstore`) and foreground extension commands. `launchType=background` is always ignored. |

Use `open -g` from scripts, Karabiner-Elements, or Raycast/Shortcuts workflows when you want the target app to stay focused (for example, when expanding a snippet or running Paste Sequentially):

```sh
open -g "szcast://command/clipboard-history"
open -g "szcast://command/search-files?fallbackText=~/Downloads/"
```

## Supported Routes

| Route | Purpose |
| --- | --- |
| `szcast://` | Opens the launcher |
| `szcast://search?fallbackText=<text>` | Opens the launcher pre-filled with `<text>` |
| `szcast://command/<slug>` | Runs a built-in command |
| `szcast://window-command/<id>` | Runs one of the 39 window commands |
| `szcast://system-action/<id>` | Runs a system action |
| `szcast://window-size/<uuid>` | Applies a saved custom window size |
| `szcast://window-size?arguments=<json>` | Applies a one-off window size |
| `szcast://window-layout/<uuid>` | Runs a saved Window Layout |
| `szcast://window-room/<uuid>` | Enters a saved Room |
| `szcast://quick-action/<uuid>` | Runs a custom Quick Action |
| `szcast://custom-command/<uuid>` | Runs a custom shell command |
| `szcast://quicklink/<uuid>` | Opens a saved Quicklink |
| `szcast://apple-shortcut/<uuid>` | Runs an Apple Shortcut |
| `szcast://snippet/<percent-encoded-path>` | Expands a snippet by its file path ID |
| `szcast://note/<filename>` | Opens a note by its `.md` filename (`.` and `..` and `/` are rejected) |
| `szcast://chat/<uuid>` | Opens a saved conversation in the AI Chat window |
| `szcast://chat?<params>` | Starts a new AI Chat with pre-filled options |
| `szcast://settings/<slug>` | Opens a Settings section |
| `szcast://extensions/<owner>/<ext>/<cmd>` | Runs an installed Raycast extension command (or opens install prompt when `source=webstore`) |

Applications and System Settings panes do not have `szcast://` routes; use `open -a` or `x-apple.systempreferences:`.

## Query Parameters

Parameter names are case-insensitive. All parameters enforce a **64 KB (65,536 UTF-8 byte)** limit. Malformed JSON, nested JSON values inside `arguments`/`context`, or oversized inputs reject the entire link instead of running without its arguments.

- **`fallbackText`**: Plain text for the target's first input field.
- **`arguments`**: URL-encoded JSON object (named fields) or array (positional fields). Scalars convert to strings; `null` becomes empty string.
- **`context`**: URL-encoded JSON object (pre-fills editor) or array of objects (batch import with confirmation) for `create-quicklink`, `create-snippet`, and `create-note`.

### Target-Specific Input

| Target | Accepted parameters |
| --- | --- |
| `search` | `fallbackText` typed into root search |
| Search screens (`clipboard-history`, `search-emoji`, `calculator-history`, `search-quicklinks`, `search-files`, `define`, `search-snippets`, `search-custom-commands`, `search-menu-items`, `switch-windows`) | `fallbackText` seeds the screen's filter and never toggles it shut |
| `command/ai-chat` | `fallbackText` drafted into Quick AI (never auto-sent) |
| `command/ai-chat-window` | `fallbackText` appended to the AI Chat window draft (never auto-sent) |
| `command/create-quicklink` | `context` `{name, link, openWith}` (or array for batch import); `fallbackText` fills `link`. `openWith` must be an installed app's bundle ID. |
| `command/create-snippet` | `context` `{name, text, keyword}` (or array for batch import); `fallbackText` fills `text` |
| `command/create-note` | `context` `{text}` or `fallbackText` sets the new note body |
| `quicklink/<uuid>` | `arguments` by argument name; `fallbackText` fills the first required argument |
| `custom-command/<uuid>` | `arguments` array (`["a","b"]`) or object by name; `fallbackText` fills `$1` |
| `system-action/set-volume` | `arguments` `{volume}` or `["50"]` or `fallbackText` (`0`–`100`, `%` optional) |

### New AI Chat (`szcast://chat`)

`szcast://chat` (with no UUID path) accepts these dedicated parameters:

| Parameter | Alias(es) | Purpose |
| --- | --- | --- |
| `input` | `fallbackText`, `text` | Initial message draft |
| `prompt` | — | Prompt template name/text |
| `assistant` | `preset` | Chat preset / assistant |
| `model` | — | Model identifier |
| `files` | — | JSON array of paths or comma/newline-separated list |
| `workdir` | `directory`, `cwd` | Working directory for agent workspace tools |

### One-Off Window Size (`szcast://window-size`)

Pass URL-encoded JSON via `arguments` with `width` and `height` (points like `"1200"` or percentage like `"60%"`), plus optional `anchor` (`top-left`, `top`, `top-right`, `left`, `center`, `right`, `bottom-left`, `bottom`, `bottom-right`; defaults to `center`) and `x`/`y` point offsets (default `0`). Out-of-range values are rejected rather than clamped.

```sh
open -g 'szcast://window-size?arguments=%7B%22width%22%3A%2270%25%22%2C%22height%22%3A%2280%25%22%2C%22anchor%22%3A%22center%22%7D'
```

## Settings Slugs

All 34 public `szcast://settings/<slug>` routes use kebab-case (matching `SettingsTab.slug` in source):

| Group | Slugs |
| --- | --- |
| **Launcher & Search** | `general` (also accepts `fallbacks`, `navigation`, `permissions`), `appearance`, `applications`, `commands`, `quicklinks`, `file-search`, `widgets`, `emoji`, `system-settings`, `system-actions` |
| **Dictation & Meetings** | `dictation`, `notetaker`, `model-library` |
| **Notes & Clipboard** | `notes`, `clipboard`, `snippets`, `systems-reader` |
| **AI Assistant** | `ai`, `quick-actions` |
| **Accounts, Privacy & Reference** | `bitwarden`, `autofill`, `duckduckgo-email`, `backup`, `changelog`, `about` |
| **Mac Tools & Extensions** | `window-management`, `display-tweaks`, `eye-breaks`, `clean-keyboard`, `stats`, `calendar`, `apple-shortcuts`, `extensions`, `extended-features` |

## Built-In Command Slugs

Pass any slug below to `szcast://command/<slug>`:

- **Core Productivity:** `calculator-history`, `clipboard-history`, `paste-sequentially`, `search-emoji`, `search-files`, `search-menu-items`, `switch-windows`, `switch-windows-backwards`, `define`, `show-notes`, `create-note`, `create-daily-note`, `search-notes`, `search-snippets`, `create-snippet`, `create-quicklink`, `search-quicklinks`, `import-quicklinks`, `export-quicklinks`, `manage-widgets`, `hide-widgets`, `show-widgets`, `toggle-widget-visibility`, `clean-clipboard-url`
- **Window Management:** `create-window-layout`, `capture-window-layout`, `switch-room`, `create-room`, `switch-to-previous-room`, `tidy-current-room`
- **AI & Quick Actions:** `ai-chat` (Quick AI), `ai-chat-window` (AI Chat window), `fix-grammar`, `rewrite`, `make-shorter`, `make-longer`, `simplify`, `change-tone`, `tone-professional`, `tone-casual`, `tone-direct`, `tone-academic`, `tone-diplomatic`, `translate`, `summarize`, `explain`, `find-action-items`, `convert-typescript`, `slack-reply`, `email-reply`, `summarize-youtube`, `ask-ai-about-screen-area`
- **Dictation & Notetaker:** `dictation-insights`, `switch-transcription-model`, `transcript-studio`, `record-meeting`, `transcribe-media-url`
- **Automation, Media & Tools:** `create-custom-command`, `search-custom-commands`, `open-camera`, `capture-screen-text`, `scan-qr-code`, `focus-timer`, `eye-breaks`, `take-eye-break`, `toggle-eye-breaks`, `clean-keyboard`, `system-stats`, `wrapped-2026`, `join-next-meeting`, `my-schedule`, `create-event`, `copy-meeting-link`, `open-in-calendar`, `generate-duck-address`, `save-to-systems-reader`, `save-browser-tab-to-systems-reader`, `save-clipboard-to-systems-reader`, `save-selection-to-systems-reader`, `bitwarden`, `autofill-login`
- **Backup, Updates & App:** `export-settings`, `import-settings`, `import-from-raycast`, `check-for-updates`, `settings`, `about`, `changelog`

`open-in-browser`, `run-shell-command`, and `quit` intentionally have no deep links.

## Window Commands & System Actions

- **Window commands** (`szcast://window-command/<id>`): `left-half`, `right-half`, `top-half`, `bottom-half`, `top-left-quarter`, `top-right-quarter`, `bottom-left-quarter`, `bottom-right-quarter`, `first-three-fourths`, `last-three-fourths`, `first-third`, `center-third`, `last-third`, `first-two-thirds`, `last-two-thirds`, `maximize`, `almost-maximize`, `reasonable-size`, `maximize-height`, `maximize-width`, `center`, `center-half`, `center-two-thirds`, `make-larger`, `make-smaller`, `restore`, `move-left`, `move-right`, `move-up`, `move-down`, `move-to-left-edge`, `move-to-right-edge`, `move-to-top-edge`, `move-to-bottom-edge`, `next-display`, `previous-display`, `toggle-fullscreen`, `previous-space`, `next-space`.
- **System actions** (`szcast://system-action/<id>`): `lock-screen`, `sleep`, `sleep-displays`, `restart`, `shut-down`, `log-out`, `show-screen-saver`, `play-pause`, `next-track`, `previous-track`, `toggle-mute`, `toggle-microphone-mute`, `volume-up`, `volume-down`, `set-volume`, `volume-0`, `volume-25`, `volume-50`, `volume-75`, `volume-100`, `show-desktop`, `toggle-system-appearance`, `toggle-stage-manager`, `open-trash`, `empty-trash`, `eject-all-disks`, `toggle-hidden-files`, `hide-all-apps-except-frontmost`, `unhide-all-hidden-apps`, `quit-all-apps`, `dismiss-notifications`, `toggle-bluetooth`, `switch-audio-output`, `switch-audio-input`, `brightness-up`, `brightness-down`, `brightness-50`, `brightness-100`, `clean-clipboard-url`, `display-tweaks`, `reset-display-gamma`, `toggle-display-mirroring`, `clean-keyboard`.

## Security & Consent Rules

External links pass through `DeepLinkConsentPolicy`:

- **No prompt (without input):** Opening benign szcast screens and editors (search screens, Settings, Notes, AI Chat, create editors, Quick AI).
- **Always asks first:** Any link carrying input (`fallbackText`, `arguments`, `context`), non-empty `szcast://chat?...` links, and any command that acts outside szcast (window commands, sizes, layouts, rooms, system actions, quicklinks, snippets, custom commands, Apple Shortcuts, Quick Actions, AI text actions, Paste Sequentially, camera/screen capture, meeting commands, and destructive actions).
- **Cancel is the default:** Pressing `Return` on the consent dialog will not accidentally run a link.
- **Always Allow scope:** Stored per exact target plus exact input key under **Settings > General > Deeplinks** (where you can revoke grants anytime). A grant for one input value never authorizes different input. Consent records are never exported in backups or `settings.json`.
- **Quicklink loop protection:** A `szcast://` link launched from inside a szcast Quicklink runs without prompting, but cannot invoke another Quicklink.

## Copying Links & Karabiner Example

- **Launcher rows:** Press `⇧⌘C` or open Actions (`⌘K`) and choose **Copy Deeplink** (includes currently typed argument values).
- **Settings:** Right-click any shortcut recorder field.
- **Notes / AI Chat:** Use the link action in the note switcher row or the AI Chat sidebar/window menu.

```json
{
  "description": "Hyper+V opens szcast clipboard history",
  "manipulators": [
    {
      "type": "basic",
      "from": {
        "key_code": "v",
        "modifiers": { "mandatory": ["left_command", "left_control", "left_option", "left_shift"] }
      },
      "to": [{ "shell_command": "open -g 'szcast://command/clipboard-history'" }]
    }
  ]
}
```
