---
title: Keyboard Shortcuts
description: Complete cheat sheet of default, preset, and in-window keyboard shortcuts across szcast.
---

You can rebind any global shortcut in **Settings > General**, **Settings > Commands**, its feature pane, or directly on a launcher row with **Record Shortcut** (`⌥⌘K`). Right-click any shortcut field in Settings to copy its `szcast://` deep link.

## Hyper Key Notation

szcast includes a built-in **Hyper Key** in **Settings > General** that defaults to **Caps Lock** with **Include Shift** enabled (`⌃⌥⇧⌘`). Combos that include the full Hyper chord render with the `✦` symbol (for example, `✦J` means holding Caps Lock and pressing `J`, or pressing `⌃⌥⇧⌘J`). If you turn off **Include Shift**, Hyper becomes `⌃⌥⌘` and stored Hyper shortcuts update automatically.

## Seeded Global Defaults

Fresh installs seed these bindings once (clearing one keeps it cleared):

| Action | Default shortcut | Where to change |
| --- | --- | --- |
| Search Snippets | `✦S` | Settings > Snippets |
| Window: Left Half | `✦J` | Settings > Window Management |
| Window: Right Half | `✦L` | Settings > Window Management |
| Window: Maximize | `✦I` | Settings > Window Management |
| Window: Reasonable Size | `✦K` | Settings > Window Management |
| Add Word to Dictionary | `✦X` | Settings > Dictation |
| Switch Transcription Model | `✦P` | Settings > Dictation |
| Capture Screen Text (OCR) | `⌥⇧2` | Settings > Commands |
| Generate DuckDuckGo Email | `✦D` | Settings > DuckDuckGo Email |
| Autofill Login | `⌘⇧L` | Settings > Commands / Autofill |

## User-Assigned Global Shortcuts

These core actions are configured during onboarding or inside Settings rather than hardcoded at install:

| Action | Common setup / presets | Where to set |
| --- | --- | --- |
| Open Launcher | Set during onboarding (for example `⌘Space` or `⌥Space`) | Settings > Commands > Launch szcast |
| Dictation | Presets: `Fn` (Globe), `⌥Space`, `⌃Space`, or custom | Settings > Dictation |
| Secondary Dictation (no AI cleanup) | Unbound until recorded | Settings > Dictation |
| Paste / Copy Last Dictation | Unbound until recorded | Settings > Dictation |
| Clipboard History | Unbound until recorded (commonly `⌘⇧V`) | Settings > Clipboard |
| Quick AI | Unbound until recorded (or press `Tab` from root search) | Settings > AI |

## Launcher & Palette

| Action | Shortcut |
| --- | --- |
| Open action panel | `⌘K` |
| Cycle root surfaces (`Launcher -> Quick AI -> Clipboard`) | `Tab` / `⇧Tab` |
| Walk inline argument chips | `Tab` / `⇧Tab` |
| Jump straight to root search from any screen | `⌘Esc` |
| Clear query, step back, or close | `Esc` |
| File Search quick jump (in empty root search) | Leading `Space` |
| Launch Favorite slot 1–10 (blank launcher) | `⌘1`–`⌘9`, `⌘0` |
| Reorder selected Favorite | `⌥⌘↑` / `⌥⌘↓` |
| Add / remove Favorite | `⇧⌘F` |
| Hide entry from search | `⇧⌘H` |
| Set alias | `⇧⌘A` |
| Record global hotkey | `⌥⌘K` |
| Configure command / setting | `⇧⌘,` |
| Open current screen's Settings pane | `⌥⌘,` |
| Open With / Show Info / Quick Look | `⌘O` / `⌘I` / `⌘Y` |
| Copy Path / Copy Deeplink (depending on row) | `⇧⌘C` |
| Restart app (on running app rows) | `⌘R` |
| Quit / Force Quit running app | `⌃⇧Q` / `⌃⌥⇧Q` |
| Minimize window / Hide app | `⌃⇧M` / `⌃⇧H` |
| Stop Quick AI response | `⌘.` |
| Continue Quick AI in AI Chat window | `⌘J` |

## Dictation

| Action | Shortcut |
| --- | --- |
| Push-to-talk (hold mode) | Hold configured modifier (e.g. `Fn`) and release |
| Hands-free lock | Double-tap configured modifier (enabled by default) |
| Finish hands-free recording | Tap modifier once or press `Return` |
| Cancel recording | `Esc` (recordings >= 2.5s are rescued to Dictation History) |

## Clipboard History

| Action | Shortcut |
| --- | --- |
| Default action (Paste by default) | `↵` |
| Alternate action (Copy by default) | `⌘↵` |
| Paste as Plain Text (or Paste if plain text is default) | `⌃⌘↵` |
| Paste and keep window open | `⌥↵` |
| Filter by type | `⌘P` |
| Pin / unpin entry | `⇧⌘P` |
| Trigger pinned slot 1–10 | `⌘1`–`⌘9`, `⌘0` |
| Edit text entry (`⌘↵` saves, `Esc` cancels) | `⌘E` |
| Save text entry as snippet | `⌘S` |
| Copy clean URL | `⇧⌘C` |
| Copy Text from image (Vision OCR) | `⇧⌘T` |
| Show in Finder (image / file) | `⌘F` |
| Quick Look preview | `⌘Y` |
| Delete entry / Delete all entries | `⌃X` / `⌃⇧X` |

## Snippets Browser & Editor

| Context | Shortcut | Action |
| --- | --- | --- |
| Browser | `↵` | Open folder, or run default action (Paste to Active App by default) |
| Browser | `→` / `←` | Enter / leave folder (when query is empty) |
| Browser | `⌘C` / `⌘V` | Copy / Paste alternate action |
| Browser | `⌥↵` | Copy and Paste |
| Browser | `⌘E` / `⌘D` / `⌘N` | Edit, duplicate, or create snippet |
| Browser | `⇧⌘P` | Pin or unpin snippet |
| Browser | `⌘F` | Show in Finder |
| Browser | `⌃X` | Delete snippet or folder |
| Editor | `⌘↵` | Save snippet (plain `↵` inserts newline) |
| Editor | `Tab` / `⇧Tab` | Move between fields |
| Editor | `⌥Tab` | Insert literal tab character |
| Editor | `Esc` | Cancel and return |

## Notes Window & Editor

| Action | Shortcut |
| --- | --- |
| New note | `⌘N` |
| Open or refocus note switcher | `⌘P` |
| Previous / next note | `⌘[` / `⌘]` |
| Open Actions menu | `⌘K` |
| Open Notes folder in Finder | `⌘O` |
| Find inside active note | `⌘F` |
| Expand / collapse formatting bar | `⌥⌘T` |
| Font size up / down / reset | `⌘+` / `⌘-` / `⌘0` |
| Hide Notes and restore focus | `⌘W` |
| Move active note to Trash immediately | `⇧⌥⌘D` |
| Move selected switcher row to Trash | `⌘⌫` |
| Bold / Italic / Inline code | `⌘B` / `⌘I` / `⌘E` |
| Strikethrough / Highlight / Link | `⇧⌘X` / `⇧⌘H` / `⇧⌘K` |
| Fenced code block / Blockquote | `⌥⌘C` / `⇧⌘B` |
| Numbered / Bullet / Task list | `⇧⌘7` / `⇧⌘8` / `⇧⌘9` |
| Heading 1 / 2 / 3 / Plain paragraph | `⌥⌘1` / `⌥⌘2` / `⌥⌘3` / `⌥⌘0` |
| Undo / Redo | `⌘Z` / `⇧⌘Z` |

## Window Management & Rooms

In addition to the seeded Hyper shortcuts (`✦J`, `✦L`, `✦I`, `✦K`), **Settings > Window Management > Options & Presets** includes two one-shot presets:

| Action | Rectangle / Magnet preset | Spectacle preset |
| --- | --- | --- |
| Halves (Left, Right, Top, Bottom) | `⌃⌥←/→/↑/↓` | `⌥⌘←/→/↑/↓` |
| Quarters (Top Left / Right) | `⌃⌥U` / `⌃⌥I` | `⌃⌘←` / `⌃⌘→` |
| Quarters (Bottom Left / Right) | `⌃⌥J` / `⌃⌥K` | `⌃⇧⌘←` / `⌃⇧⌘→` |
| Thirds (First / Center / Last) | `⌃⌥D` / `⌃⌥F` / `⌃⌥G` | — |
| Two Thirds (First / Center / Last) | `⌃⌥E` / `⌃⌥R` / `⌃⌥T` | — |
| Maximize | `⌃⌥↵` | `⌥⌘F` |
| Maximize Height | `⌃⌥⇧↑` | — |
| Center | `⌃⌥C` | `⌥⌘C` |
| Make Larger / Smaller | `⌃⌥=` / `⌃⌥-` | `⌃⌥⇧→` / `⌃⌥⇧←` |
| Restore Window | `⌃⌥⌫` | `⌥⌘Z` |
| Previous / Next Display | `⌃⌥⌘←` / `⌃⌥⌘→` | `⌃⌥⌘←` / `⌃⌥⌘→` |

Inside **Switch Room**, press `Tab` / `⇧Tab` to cycle fitting room layouts, `↵` to enter, `⌘N` to create a room, and `⌃X` to delete.

## Calculator, Emoji, Quicklinks & File Search

- **Calculator:** `↵` copies answer, `⌘↵` chains answer into search bar (or copies expression in history), `⇧⌘↵` copies full calculation, `⌃X`/`⌃⇧X` deletes history.
- **Emoji & Symbols:** `↵` runs primary action (Paste default), `⌘↵` alternate, `⇧⌘↵` (or `⌥↵`) paste and keep open, `⌥⌘V`/`⌥⌘C` skin tone actions, `⌥⇧⌘C` copy Unicode, `⌘E` custom keywords, `⇧⌘P` pin, `⌥⌘↑`/`↓` reorder pin, `⌘+`/`⌘-`/`⌘0` zoom.
- **Quicklinks:** `↵` opens, `⌘↵` opens with default app, `⌃⌘C` copies raw destination, `⌘E`/`⌘N`/`⌘D` edit/create/duplicate, `⇧⌘P` pin, `⌘F` reveal local path, `⌃X` delete.
- **File Search:** `↵` opens, `⌘O` Open With, `⌘↵` reveal in Finder, `⌘I` Get Info, `⌘Y` Quick Look, `⌘C` copy file, `⇧⌘V` paste file, `⌥⌘C` copy name, `⇧⌘C` copy path, `⇧⌘F` favorite, `⌃X` Move to Trash, `⌘P` type filter.

## Settings & Deep Links

- Open Settings anytime with `⌘,` when szcast is focused.
- Step through Settings sections with `⌘1` (previous) and `⌘2` (next).
- Every bindable command, note, chat, and Settings tab also accepts a `szcast://` URL. See the [Deep Links reference](/reference/deep-links/) for every supported route and parameter.
