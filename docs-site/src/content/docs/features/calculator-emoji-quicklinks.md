---
title: Calculator, Emoji, Quicklinks & File Search
description: Inline math and conversions, multilingual emoji picker, dynamic quicklinks, FSEvents file search, and app launcher basics.
---

These five tools sit directly inside root search so you rarely need to leave the keyboard to convert values, grab a symbol, open a saved link, or locate a file.

## Inline Calculator & Conversions

Type an expression into root search to see an instant result card at the top of the list. The calculator runs offline using a pure Foundation engine with zero network reads per keystroke (currency exchange rates are fetched separately).

### What It Supports

- **Arithmetic & spoken math:** Standard operators, powers, roots, percentages, trig/log functions, `tau`/`phi`, plus phrases like `5 choose 3`, `is 97 prime`, `6 is to 600 as 8 is to what`, and `2 * 500 usd in eur`.
- **Units & typed quantities:** Length, mass, volume, area, speed, pace, fuel economy, energy, power, electrical (`12V * 2A`, `500mA * 3h 30min`), data sizes/rates, and pixels (`3000 px to inches at 300 ppi`, `24px` to `1.5 rem` using a 16 px root base). Combine units directly (`10kg + 500g to lb`, `100km / 2h to km/h`, `1.75 m to feet and inches`).
- **Currency & crypto:** Live rates fetched from the public CC0 `exchange-api` CDN (`latest.currency-api.pages.dev` with `cdn.jsdelivr.net` fallback). Supports symbols, ISO codes, spoken names (`1 euro to dollars`, `€20 to GBP`, `1 btc to eur`), and scale words (`$1.5bn`, `13 million idr to usd`).
- **Dates, times & holidays:** `days till 9april`, `today + 3 weeks`, `5 weekdays from now`, `may 1 to may 31 in workdays`, `week number`, `days left in 2026`, `age 1990-05-03`, and movable holidays (Easter, Chinese New Year, Ramadan, Eids marked `(±1 day)`, Hanukkah).
- **Time zones:** `time in Tokyo`, `5pm ldn in sf`, `October 28th at 1PM ET`, `9am-5pm et in cet`, `1pm et in london, tokyo, sydney`, `diff london tokyo`, country names, and major IATA airport codes.
- **Number bases & forms:** `256 to hex`, `to binary`, `to base 7`, `to sci`, `to dms`, `to hms`, `to fraction`, `1/3 to 2 dp`.
- **Finance, stats & everyday tables:** Compound growth (`$1,000 after 3 years at 7%`), list statistics (`median of 3, 1, 2`), download/rate math (`download 20 GB at 10 MB/s`), USDA ingredient weight/volume conversions (`1 cup of flour in grams`), and musical pitch (`440 hz to pitch`).
- **CSS Color Converter:** Paste hex, `rgb()`, `hsl()`, or `oklch()` values (including alpha forms) to preview a swatch card and copy equivalent notations (`hex`, `rgba()`, `hsl()`, `oklch()`).

### Calculator Shortcuts & Settings

| Shortcut | Action |
| --- | --- |
| `↵` | Copy answer |
| `⌘↵` | Put answer back into the search bar to chain calculations (or copy expression in Calculator History) |
| `⇧⌘↵` | Copy full calculation expression |
| `⌃X` / `⌃⇧X` (in history) | Delete entry / delete all history |

Adjust decimal and thousands formatting in **Settings > General > Number format**. Open past results anytime via the **Calculator History** command.

## Emoji & Symbols

Search around 2,000+ CLDR emoji and symbols with the **Search Emoji & Symbols** command (or add it to a Compact Mode slot, enabled by default).

- **Multilingual keywords:** English always stays active. On non-English macOS configurations, szcast automatically loads bundled CLDR keyword packs for German, Spanish, French, Japanese, Korean, Portuguese, Russian, and Simplified Chinese.
- **Colon queries:** Typing `:+1:` unwraps colons and matches CLDR's `+1` keyword directly.
- **Pins & recents:** Pinned glyphs appear first in your chosen order (`emoji-pinned.json`), followed by **Frequently Used** (up to two rows) and standard categories.
- **Grid density:** Choose 6, 7, 8 (default), 9, or 10 columns in **Settings > Emoji & Symbols**. Zoom temporarily inside the picker with `⌘+`, `⌘-`, and `⌘0` without changing your saved default.
- **Skin tones & custom keywords:** Set a default skin tone in Settings, paste or copy a specific tone from the picker's Actions menu, or assign custom search keywords (`⌘E`). When **Save AI-generated custom keywords** is enabled (on by default), AI search results save their matched terms to emoji you copy or paste.

| Shortcut | Action |
| --- | --- |
| `↵` | Primary action (**Paste to Active App** default, or **Copy to Clipboard** in Settings) |
| `⌘↵` | Alternate action (Copy or Paste) |
| `⇧⌘↵` (or `⌥↵`) | Paste and keep the picker open |
| `⌥⌘V` / `⌥⌘C` | Paste / Copy with skin tone (opens tone list in Actions) |
| `⌥⇧⌘C` | Copy Unicode scalar codes (`U+...`) |
| `⌘E` | Assign custom keywords |
| `⇧⌘P` | Pin or unpin emoji |
| `⌥⌘↑` / `⌥⌘↓` | Reorder pinned emoji |
| `⌘+` / `⌘-` / `⌘0` | Temporary zoom in, out, or actual size |
| `Tab` | Toggle AI emoji results when not browsing a category |

## Quicklinks

Quicklinks turn URLs, searches, local files/folders, network shares (`smb://`, `sftp://`, etc.), and app deeplinks into launcher rows with optional global shortcuts and aliases. Enabled by default and stored in `quicklinks.sqlite3` under Application Support (authored data: szcast never deletes or resets a corrupt quicklink database).

### Placeholders & Inline Arguments

Quicklinks use the same template engine as [Snippets](/features/clipboard-and-snippets/#template-placeholders):

```text
https://google.com/search?q={argument}
https://github.com/search?q={argument name="Repository"}
https://translate.google.com/?text={selection}
https://chat.openai.com/?q={clipboard}
~/Notes/{date format="yyyy-MM-dd"}.md
```

- Values inserted into URLs or deeplinks are automatically percent-encoded (use `| raw` to opt out). Local file paths are never percent-encoded.
- Raycast's `{query}` and `{selectedText}` spellings work as aliases on input.
- Quicklinks declaring `{argument}` collect values as inline chips right in the search header and automatically appear as **Fallback** rows in root search (`Use "…" with…`).
- **Pass selected text as argument** (off by default in **Settings > Quicklinks**) fills the first typed argument from your active app's selection when launched via the quicklink's own global shortcut.
- **Open in a new window** (off by default) passes `--new-window` to apps that support it (Chromium browsers and Firefox; Safari ignores it).
- **Own-scheme links:** A quicklink pointing to `szcast://...` executes in process without prompting for consent and cannot recursively open another quicklink.
- **Favicons:** Automatic favicon fetching is on by default for web quicklinks, cached locally in `QuicklinkIcons/`.

### Search Quicklinks Shortcuts

| Shortcut | Action |
| --- | --- |
| `↵` | Open quicklink (or focus first missing argument chip) |
| `⌘↵` | Open with default app (when a custom Open With app is set) |
| `⌃⌘C` | Copy raw saved destination (placeholders unexpanded) |
| `⌘E` / `⌘N` / `⌘D` | Edit, create, or duplicate quicklink |
| `⇧⌘P` | Pin or unpin quicklink |
| `⌘F` | Show in Finder (local paths only) |
| `⌃X` | Delete quicklink |

Import or export JSON quicklink archives from the launcher (**Import Quicklinks** / **Export Quicklinks**) or import directly from a Raycast `.rayconfig` backup.

## File Search

File Search maintains its own filename index built by an out-of-process `FileIndexHelper` crawler and updated incrementally via FSEvents (Spotlight is not used). Enabled by default, it requires **Full Disk Access** to crawl protected folders and index your home directory (`~`). Disabling File Search deletes `FileIndex/`.

- **Quick search from root:** Press a leading **Space** in root search (for example, ` report`) to jump directly into File Search even if **Show in launcher** is turned off.
- **Top hits in root search:** With **Show in launcher** on (default), queries of 3+ characters show up to five matching files in root search.
- **Path lookup:** Type `/`, `~/`, or a local `file://` URL to inspect a path directly on disk.
- **Scopes & ignores:** Edit crawl roots in **Settings > File Search > Search Scopes**. Default ignore patterns skip noisy build and cache directories (`node_modules`, `.git`, `DerivedData`, `.venv`, Photos library, Trash, and selected `~/Library` caches). **Include hidden files** starts off.
- **Built-in previews:** Renders files using QuickLook, in-process PDFKit for PDFs, plain-text previews for code extensions like `.jsx`/`.ts`, and non-autoplaying audio/video players.
- **Type filter:** Press `⌘P` to filter by Folders, Documents, Images, Audio, Videos, or Archives.
- **Drag out:** Always copies rather than moving your original file.

| Shortcut | Action |
| --- | --- |
| `↵` | Open file or folder |
| `⌘O` | Open With… |
| `⌘↵` | Show in Finder |
| `⌘I` | Show Info in Finder |
| `⌘Y` | Quick Look preview |
| `⌘C` | Copy file |
| `⇧⌘V` | Paste file into active app |
| `⌥⌘C` | Copy filename |
| `⇧⌘C` | Copy full path |
| `⇧⌘F` | Add or remove from launcher Favorites |
| `⌃X` | Move to Trash |

## App Launcher Basics

- **Compact Mode (default):** Opens as a sleek search capsule with up to four quick-action circles. Default slots are Clipboard History, Emoji & Symbols, Search Files, and Search Quicklinks (swap or reorder in **Settings > Appearance > Compact Shortcuts**, with Search Snippets, Show Notes, My Schedule, and Quick AI also available). Use `←`/`→` to move between search and slots, or just start typing to expand.
- **Search scopes & sensitivity:** Default scopes cover `/Applications`, `/System/Applications`, Utilities, CoreServices applications, Safari's cryptex location, `~/Applications`, and Finder. Adjust fuzzy strictness in **Settings > General > Search sensitivity** (**Low**, **Medium** default, or **High**).
- **Favorites & ⌘-digit slots:** Favorite any app, command, quicklink, file, or folder with `⇧⌘F`. On an empty launcher, `⌘1`–`⌘9` and `⌘0` launch favorites directly; reorder with `⌥⌘↑` / `⌥⌘↓`.
- **Aliases & category search:** Assign short aliases in Settings (or with `⇧⌘A` on a launcher row) for exact-match rule-1 ranking. Type a category name (such as `win` or `snippets`) to list the whole section.
- **Adaptive ranking & suggestions:** Ranking adapts locally in `learning.sqlite` (`0600` permissions) with optional frontmost-app/time-of-day context. **Show suggestions** is on by default and can be toggled or reset in **Settings > General**.
- **Contextual URLs & Fallbacks:** Typing a web address or hostname puts **Open in Browser** at the top. Beneath results, **Fallbacks** (`Use "…" with…`) offer Quick AI, Search Files, Run Shell Command, Define Word, and any quicklink declaring a placeholder.
- **Tab ring:** Pressing `Tab` cycles `Launcher -> Quick AI -> Clipboard History -> Launcher` (skipping AI when disabled). Press `Esc` to step back out, or `⌘Esc` to jump straight to root search.
