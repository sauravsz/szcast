---
title: Migrate from Alfred
description: Bring Alfred snippets and launcher habits into szcast, including file search, clipboard history, web searches, and workflow alternatives.
---

szcast imports Alfred snippet packs directly and mirrors several familiar Alfred habits (like quick-jumping to files with a leading space and `⌘1`–`⌘0` slots) while keeping all data local.

## 1. Import Alfred Snippets

1. In Alfred Preferences, go to **Features > Snippets**, right-click a collection, and export it as an `.alfredsnippets` file.
2. In szcast, open **Settings > Snippets > Import… > Alfred Snippets…**.
3. Pick any `.alfredsnippets` archive, `.zip` archive, loose `.json` file, or folder of snippet JSON files.
4. Review the confirmation preview and click **Add**.

What gets preserved:

- Folder/category names become real subdirectories inside your `Snippets/` folder (up to three levels deep).
- Snippets marked `dontautoexpand` keep their body text without registering an auto-expanding keyword.
- Duplicate entries matching both name and text are skipped automatically so re-importing is safe.

If you want Alfred-style collection prefixes (such as `;` before every keyword in a collection), select the folder in **Settings > Snippets**, click **Configure Folder**, and set a **Keyword prefix**. Ancestor prefixes stack top-down.

Also using macOS System Settings text replacements? Import them in one click from **Settings > Snippets > Import… > macOS Text Replacements…**.

### Updating Alfred Dynamic Placeholders

szcast uses the Raycast-style brace placeholder engine ([full placeholder table](/features/clipboard-and-snippets/#template-placeholders)). After importing, replace any Alfred-specific tokens:

| Alfred placeholder | szcast equivalent |
| --- | --- |
| `{clipboard}` | `{clipboard}` (unchanged) |
| `{clipboard:1}` | `{clipboard offset=1}` |
| `{date:yyyy-MM-dd}` | `{date format="yyyy-MM-dd"}` |
| `{time}` / `{datetime}` | `{time}` / `{datetime}` (unchanged) |
| `{cursor}` | `{cursor}` (unchanged) |
| `{random}` (UUID) | `{uuid}` |

## 2. Recreating Alfred Habits & Features

| Alfred workflow | szcast equivalent |
| --- | --- |
| Spacebar quick file search (`'report` or ` report`) | Press a leading **Space** in root search (` report`) to open [File Search](/features/calculator-emoji-quicklinks/#file-search) |
| `⌘1`–`⌘9` quick picks | Assign Favorites (`⇧⌘F`) for `⌘1`–`⌘9`/`⌘0` slots on a blank launcher (or pinned Clipboard items) |
| Custom Web Searches (`{query}`) | Create a [Quicklink](/features/calculator-emoji-quicklinks/#quicklinks) using `{argument}` (appears in Fallbacks automatically) |
| Clipboard History (`⌥⌘C`) | Bind **Clipboard History** in **Settings > Clipboard**; includes OCR search, pins, and type filters |
| Calculator & conversions | Inline math, units, live currencies, dates, and time zones directly in root search |
| System commands (`lock`, `emptytrash`, `ejectall`) | Built-in **System Actions** in **Settings > System Actions** (each bindable to a global shortcut) |
| Terminal / Shell (`>cmd`) | Built-in **Run Shell Command** fallback or saved **Custom Commands** in **Settings > Commands** |
| Snippets viewer | **Search Snippets** (default `✦S`) |

## 3. What About Alfred Powerpack Workflows?

szcast does not import `.alfredworkflow` bundles. To replace a workflow:

- **URL/search launchers:** Turn into **Quicklinks** with `{argument}`, `{clipboard}`, or `{selection}`.
- **Shell/Python/Node scripts:** Add as **Custom Commands** (supports up to 3 arguments and an output window) or import scripts with `@raycast.*` headers.
- **macOS automations:** Call existing Shortcuts directly through **Settings > Apple Shortcuts**.
- **Third-party integrations:** Search or install compatible extensions in **Settings > Extensions**.
- **External triggers:** Use `szcast://` [Deep Links](/reference/deep-links/) from Karabiner-Elements, Stream Deck, or shell scripts.
