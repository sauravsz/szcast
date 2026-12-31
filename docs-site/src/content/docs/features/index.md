---
title: Core Features Overview
description: Native macOS productivity features built into szcast, how they behave by default, and where to configure them.
---

szcast bundles everyday Mac launcher workflows in one native Swift app with no Electron wrapper and no cloud account. Most core productivity tools work immediately after launch and keep their data locally under `~/Library/Application Support/com.sauravsz.szcast/`.

## At a Glance

| Feature | Default | Storage | Settings section |
| --- | --- | --- | --- |
| **App Launcher & Search** | On | Local ranking store (`learning.sqlite` + JSON) | General, Applications, Commands |
| **Inline Calculator & Conversions** | On | Local calculation history | General (number format) |
| **Clipboard History** | On | `clipboard.sqlite3` + PNG blobs | Clipboard |
| **Snippets & Text Expansion** | On | Markdown files in `Snippets/` | Snippets |
| **Contextual Completion** | Off | `~/.config/szcast/completion.{toml,json}` | Completion |
| **Notes** | On | Markdown files in `Notes/` | Notes |
| **Window Management** | On | UserDefaults (commands, layouts, rooms, custom sizes) | Window Management |
| **Emoji & Symbols** | On | Bundled CLDR packs + pinned/recent JSON | Emoji & Symbols |
| **Quicklinks** | On | `quicklinks.sqlite3` + cached favicons | Quicklinks |
| **File Search** | On | Mapped index in `FileIndex/` (out-of-process helper) | File Search |
| **Dictation** | On | Local models + dictation history | Dictation, Model Library |

Turn off any feature you do not use in its Settings pane. Disabling a feature hides its launcher entries and stops its background work and shortcuts.

## What Is Included in Core Features

### Launcher, Calculator, Emoji, Quicklinks & File Search

- **App Launcher & Search:** Fuzzy search over apps, System Settings panes, built-in commands, system actions, and user aliases. Starts in **Compact Mode** with up to four quick-action slots (Clipboard History, Emoji & Symbols, Search Files, and Search Quicklinks by default) and expands as you type.
- **Calculator & Conversions:** Inline math, unit and currency conversions, date arithmetic, time zones, base conversions, spoken math, ingredients, and CSS color swatches directly in root search.
- **Emoji & Symbols:** Searchable CLDR emoji grid with eight bundled non-English keyword packs alongside English, pins, custom keywords, skin tones, and column density from 6 to 10 columns.
- **Quicklinks:** Saved URLs, local files/folders, network paths, and deeplinks with shared template placeholders, inline argument chips, and automatic favicon fetching.
- **File Search:** Fast filename index crawled by an out-of-process helper and kept current with FSEvents (no Spotlight dependency). Type a leading space in root search to jump directly into file search.

Read [Calculator, Emoji, Quicklinks & File Search](/features/calculator-emoji-quicklinks/) for details and workflows.

### Clipboard History & Snippets

- **Clipboard History:** Records text, links, emails, CSS colors, images, and Finder file references. Includes trigram full-text search, pins, type filters, OCR text search inside images and PDFs, and default exclusions for Keychain Access and Passwords.
- **Snippets & Text Expansion:** Plain Markdown files organized up to three folder levels deep with automatic keyword expansion, shared template placeholders, nested snippet references, and one-click imports from macOS Text Replacements, Alfred, and Raycast.

Read [Clipboard History & Snippets](/features/clipboard-and-snippets/) for storage details, template syntax, and import instructions.

### Contextual Completion

- **Contextual Completion (Off by default):** Universal `;;` popup for snippets, project files, Git refs, scripts, AI skills, docs, smart filesystem paths, custom shell providers, and SSH/Rex remote sessions.

Read [Contextual Completion](/features/completion/) for scopes, layered JSON/TOML configuration, and diagnostics.

### Notes & Window Management

- **Notes:** A floating Live Preview Markdown editor over plain `.md` files with autosave, SHA-256 disk-revision conflict protection, formatting bar, slash and `[[wikilink]]` completions, and optional menu bar access.
- **Window Management:** 39 built-in window commands across eight groups, repeat cycling, gap controls, Rectangle/Magnet and Spectacle shortcut presets, multi-display **Window Layouts**, project **Rooms** with live preview and crash recovery, and reusable **Custom Sizes**.

Read [Notes & Window Management](/features/notes-and-windows/) for editing shortcuts, presets, and multi-display behavior.

### Menu Bar & Daily Usage Count

szcast runs as a menu-bar accessory app (`LSUIElement`) so it never crowds your Dock. Click the menu bar icon to open the launcher, manage active dictation or meeting recordings, check for updates, or open Settings. Hide the icon anytime in **Settings > General > Show in menu bar**.

Anonymous daily usage counting is optional and documented in full on [Privacy & Usage Count](/privacy/), including the exact two-field JSON payload and how to turn it off in **Settings > General > Share daily usage count**.

## Beyond Core Productivity

- For offline speech-to-text, cleanup modes, and Word Atlas, see [Dictation Overview](/dictation/).
- For default bindings and in-palette chords, see [Keyboard Shortcuts](/getting-started/shortcuts/).
- For URL automation and Karabiner integration, see [Deep Links](/reference/deep-links/).
- For optional AI, Notetaker, Calendar, Extensions, System Stats, Display Tweaks, Eye Breaks, and Clean Keyboard sections, browse the [Settings Map](/reference/settings-map/).
