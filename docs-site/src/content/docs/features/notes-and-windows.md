---
title: Notes & Window Management
description: Floating Live Preview Markdown notes backed by plain files, plus 39 window commands, multi-display layouts, project rooms, and custom sizes.
---

Notes and Window Management both stay fast and local: Notes writes directly to plain Markdown files with no database, and Window Management operates over macOS Accessibility with resolution-independent math and zero polling.

## Notes

Notes is enabled by default and keeps one plain `.md` file per note inside `~/Library/Application Support/com.sauravsz.szcast/Notes/`. Point **Settings > Notes > Notes Folder** at any other folder (for example, an existing folder synced via dotfiles or iCloud) without moving old files. Subdirectories, hidden files, and symlinks are ignored.

### Commands & Window Behavior

- **Show Notes:** Toggles the floating editor on your last active note.
- **Create Note:** Creates a unique `Untitled.md` (then `Untitled 2.md`, etc.) and opens it immediately.
- **Search Notes:** Opens the floating switcher directly with search focused.
- **Show in Menu Bar (optional):** Toggle in **Settings > Notes** (off by default). Left-click toggles the note window; right-, Control-, or Option-click offers Create Note and Search Notes.

A note still named `Untitled` displays its first visible text line as its title in the switcher and window chrome without modifying the file. Renaming edits the `.md` filename directly.

The window auto-resizes vertically to fit your note between **180 pt** and **860 pt** (capped by screen height). If you manually drag its height, auto-fit pauses until you click **Fit Window to Note** in the title bar. Double-clicking the free title bar snaps the window to the top-right corner of the current display.

### Live Preview Markdown Editor

There is no separate raw/preview mode toggle. The underlying string in TextKit 2 is always the exact Markdown saved to disk; delimiters reveal only while your caret touches them (or inside fenced code blocks):

- Headings 1–6, bold, italic, bold italic, `==highlight==`, strikethrough, inline code
- Links (`http`, `https`, `mailto`), `[[wikilink|alias]]` internal note links, and inline images
- Bullet, numbered, and clickable `- [ ]` task lists (auto-renumbering on edits)
- Blockquotes and callouts (`> [!NOTE]`, `TIP`, `WARNING`, `INFO`, `TODO`, `IMPORTANT`, `EXAMPLE`, `BUG`, `DANGER`)
- YAML frontmatter, fenced code blocks with language labels and syntax highlighting, `$...$` / `$$...$$` math, horizontal rules, and GFM tables (`Tab`/`⇧Tab` cell navigation)
- Slash (`/`) and `[[` completions, plus collapsible heading/list folding

Typing `[] ` or `[ ] ` at the start of a line creates a task item. Pasting an `http`/`https` URL over selected single-line text wraps it as `[text](url)`. Snippets also expand straight inside the editor with full undo support.

### Formatting Bar, Font Size & Autosave

- **Font Size:** `11` to `28` pt (default `15` pt), independent of launcher Interface Size. Adjust live with `⌘+`, `⌘-`, and `⌘0`, or in **Settings > Notes**.
- **Formatting Bar:** On by default (**Show Formatting Bar**), collapsed to a single paintbrush button at the bottom trailing edge. Press `⌥⌘T` or click it to expand heading, inline, block, and list controls.
- **Autosave & Conflict Protection:** Edits autosave after 300 ms. Before writing, szcast compares the file's SHA-256 digest against what it loaded. If another app modified or deleted the file while you have unsaved edits, szcast pauses autosave, preserves both versions, and displays a banner with **Keep My Draft** or **Load Disk Version** (**Discard Draft** if deleted). Switching, renaming, deleting, and quitting wait until you resolve the conflict.

### Notes Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘N` | Create a new note |
| `⌘P` | Open or refocus the note switcher |
| `⌘[` / `⌘]` | Previous / next note in list order |
| `⌘K` | Open searchable Actions menu |
| `⌘O` | Open the Notes folder in Finder |
| `⌘F` | Show find bar inside the active note |
| `⌥⌘T` | Expand or collapse the formatting bar |
| `⌘+` / `⌘-` / `⌘0` | Increase, decrease, or reset font size |
| `⌘W` | Hide Notes and restore focus to the previous app |
| `⇧⌥⌘D` | Move the active note to Trash immediately |
| `⌘⌫` (in switcher) | Move the selected switcher note to Trash |
| `⌘B`, `⌘I`, `⌘E` | Bold, italic, inline code |
| `⇧⌘X`, `⇧⌘H`, `⇧⌘K` | Strikethrough, highlight, link |
| `⌥⌘C`, `⇧⌘B` | Fenced code block, blockquote |
| `⇧⌘7`, `⇧⌘8`, `⇧⌘9` | Numbered, bullet, task list |
| `⌥⌘1`, `⌥⌘2`, `⌥⌘3`, `⌥⌘0` | Heading 1, Heading 2, Heading 3, plain paragraph |
| `⌘Z`, `⇧⌘Z` | Undo, redo |

## Window Management

Window Management is enabled by default in **Settings > Window Management** and uses macOS Accessibility to move, resize, and arrange windows. It stays dormant while disabled, and every command, layout, room, and custom size can take its own global shortcut and launcher alias.

### Built-In Commands (39 Actions)

| Group | Count | Commands |
| --- | --- | --- |
| **Halves** | 4 | Left Half, Right Half, Top Half, Bottom Half |
| **Quarters** | 4 | Top Left, Top Right, Bottom Left, Bottom Right Quarter |
| **Fourths** | 2 | First Three Fourths, Last Three Fourths |
| **Thirds** | 5 | First Third, Center Third, Last Third, First Two Thirds, Last Two Thirds |
| **Sizing** | 11 | Maximize, Almost Maximize, Reasonable Size (60% capped at `1025×900` pt), Maximize Height, Maximize Width, Center, Center Half, Center Two Thirds, Make Larger (+5% screen), Make Smaller (−5% screen), Restore Window |
| **Moving** | 10 | Move Left/Right/Up/Down, Move to Left/Right/Top/Bottom Edge, Move to Next/Previous Display |
| **Fullscreen** | 1 | Toggle Fullscreen |
| **Spaces** | 2 | Switch to Previous Space, Switch to Next Space |

Order-named tiles (`First`/`Center`/`Last` thirds, two thirds, three fourths, Center Half, Center Two Thirds) stack vertically on portrait displays. **Restore Window** keeps a single-level pre-action frame per window, and resets if you move or resize the window manually. Space switching synthesizes a fast Dock swipe gesture rather than waiting on the full system slide animation.

### Options & Defaults

Open **Settings > Window Management > Options & Presets**:

- **Cycling:** Defaults to **Off** (repeat presses stay idempotent). Set to **Sizes** to cycle Halves and Center Half through `1/2 -> 1/3 -> 2/3`, or **Displays** to walk each connected display's half-slots in one continuous strip.
- **Gap between windows:** `0` to `64` pt (default `0` pt, step 2). Outer edges receive the full gap; adjacent interior edges split it so every gutter equals the configured value.
- **Wrap around displays:** On by default. Moving past the first or last display loops around.
- **Keep aspect ratio:** On by default. Scales windows proportionally when moved between different-sized displays; turn off to preserve point size.

### Shortcut Presets

Fresh installs seed four Hyper bindings (Hyper defaults to Caps Lock as `⌃⌥⇧⌘`, displayed as `✦`):

- `✦J` Left Half
- `✦L` Right Half
- `✦I` Maximize
- `✦K` Reasonable Size

To import familiar muscle memory, use **Settings > Window Management > Options & Presets > Shortcut preset** and click **Apply**:

- **Rectangle / Magnet:** Maps `⌃⌥←/→/↑/↓` to halves, `⌃⌥U/I/J/K` to quarters, `⌃⌥D/F/G/E/R/T` to thirds, `⌃⌥↵` to Maximize, `⌃⌥⇧↑` to Maximize Height, `⌃⌥C` to Center, `⌃⌥=`/`-` to Make Larger/Smaller, `⌃⌥⌫` to Restore, and `⌃⌥⌘←/→` to Previous/Next Display.
- **Spectacle:** Maps `⌥⌘←/→/↑/↓` to halves, `⌃⌘←/→` and `⌃⇧⌘←/→` to quarters, `⌥⌘F` to Maximize, `⌥⌘C` to Center, `⌃⌥⇧←/→` to Make Smaller/Larger, `⌥⌘Z` to Restore, and `⌃⌥⌘←/→` to Previous/Next Display.

Applying a preset asks before replacing existing window shortcuts and never steals a key already bound outside Window Management.

### Window Layouts

A **Window Layout** saves a multi-display arrangement of apps, fractional sizes, 3×3 anchors, and point offsets under **Settings > Window Management > Layouts & Rooms**. Running a layout launches any app that is not running (waiting up to 10 seconds for its window), places existing windows in one pass, and optionally focuses one chosen entry last.

- Displays match by hardware UUID (`CGDisplayCreateUUIDFromDisplayID`). If a monitor is unplugged, its entries are skipped instead of piling onto your laptop screen.
- Run **Create Layout from Current Windows** to snapshot your open windows into the editor and trim or rename before saving.
- Running a layout does not overwrite your single-level **Restore Window** frame.

### Rooms

A **Room** is a named set of project windows that tiles onto the display you are currently on while hiding unrelated apps and parking extra windows of the room's apps off-screen (nothing is closed).

- Open **Switch Room** from the launcher or a shortcut. The selected room previews live over a blurred desktop.
- Press `Tab` / `⇧Tab` to cycle layouts that fit the open windows: **Auto**, **Focus**, **Stack**, **Columns**, **Grid**, **Custom**, and **As Arranged**. Press `↵` to enter the room.
- Parked windows are recorded to disk in `room-parking.json` before moving, and automatically returned on quit, if you turn off Window Management, or at next launch after a crash.
- Use **Switch to Previous Room** to toggle between your last two rooms, and **Tidy Current Room** to re-tile the active room.

### Custom Sizes

Create reusable window sizes in **Settings > Window Management > Shortcuts & Sizes** with width and height in points or percentages, a 3×3 grid anchor (`top-left` through `bottom-right`), and an optional X/Y offset in points. Custom sizes always act on the window's current display and work with **Restore Window**.

You can also invoke a one-off size via the `szcast://window-size` [deep link](/reference/deep-links/#one-off-window-size-szcastwindow-size).
