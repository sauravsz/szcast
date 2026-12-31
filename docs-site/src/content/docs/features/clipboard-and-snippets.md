---
title: Clipboard History & Snippets
description: Local clipboard history with pins, OCR search, and file references, paired with Markdown snippets, template placeholders, folders, and importers.
---

Clipboard History and Snippets share one template and delivery pipeline so copied content and reusable text live in one place, stored strictly on your Mac.

## Clipboard History

Clipboard History is enabled by default and stores entries in SQLite with a trigram FTS5 index at `~/Library/Application Support/com.sauravsz.szcast/clipboard.sqlite3`. Image blobs are saved as PNG files beside it, while Finder file copies are stored only as path references (never duplicated on disk).

### Capture & Privacy Defaults

- **Excluded apps:** `Keychain Access` (`com.apple.keychainaccess`) and `Passwords` (`com.apple.Passwords`) are excluded by default. Add more apps in **Settings > Clipboard > Excluded Applications**.
- **Retention:** Defaults to **3 months**. Choose Day, Week, Month, 3 Months, 6 Months, Year, or Forever.
- **Pins survive pruning:** Pinned entries (`⇧⌘P`) appear in their own top section in pin order, stay exempt from retention pruning, and survive **Clear History** in Settings. Unpinning moves an item back to the top of recency.
- **Link previews:** Optional toggle (**Fetch website previews for links**, on by default) shows page metadata for copied URLs.
- **Self-write protection:** Every copy or paste szcast performs is stamped with an internal pasteboard marker so it does not re-capture its own actions.

### Search, Filters & Actions

Trigram search activates at 3 or more characters and reaches past the 1,000-entry resident memory window. Shorter queries filter the recent window and pins immediately.

Press <kbd>⌘P</kbd> (or click the filter button in the search bar) to narrow by **All**, **Text**, **Images**, **Links**, **Emails**, **Colors**, or **Files**.

| Shortcut | Action |
| --- | --- |
| `↵` | Default action (**Paste** by default; configurable to **Copy to Clipboard** or **Paste as Plain Text** in Settings) |
| `⌘↵` | Secondary action (Copy to Clipboard when Paste is default) |
| `⌃⌘↵` | Paste as Plain Text (or Paste when plain text is default) |
| `⌥↵` | Paste and keep the clipboard window open without reordering rows |
| `⌘1`–`⌘9`, `⌘0` | Trigger the first ten visible pinned entries |
| `⌘E` | Edit a text entry in place (`⌘↵` saves, `Esc` cancels) |
| `⌘S` | Save the selected text entry as a new snippet |
| `⇧⌘C` | Copy clean URL (strips tracking parameters) when the entry contains a URL |
| `⇧⌘P` | Pin or unpin the selected entry |
| `⇧⌘T` | Copy Text from an image entry using local Vision OCR |
| `⌘F` | Show in Finder (image and file entries) |
| `⌘Y` | Quick Look preview (supported media/files) |
| `⌃X` | Delete selected entry |
| `⌃⇧X` | Delete all entries (asks for confirmation, including pinned items) |

You can also drag any row straight out of Clipboard History into another app. Drags always use copy semantics so szcast never moves your original files or stored image blobs.

### OCR Search in Images & PDFs

When **Search text in images and PDFs** is enabled (on by default in **Settings > Clipboard**), a bundled `ClipboardTextHelper` process runs Apple Vision OCR and PDFKit text extraction while your Mac is idle. Extracted text is stored in a separate search-only index (`item_text`) and never replaces what gets pasted. Because recognition runs out of process, Vision and PDFKit memory leaves when the helper exits. Files are capped at 32 MB, 64 PDF pages, and 32 KB of extracted text per item.

**Copy Text** (`⇧⌘T`) on an image runs the helper on demand, even if background OCR search is turned off.

### Paste Sequentially

Bind the **Paste Sequentially** command in **Settings > Clipboard** to walk backward through history one press at a time without activating or reordering entries. The walk resets if you copy something new or pause for 60 seconds.

## Snippets & Text Expansion

Snippets are plain Markdown files stored at `~/Library/Application Support/com.sauravsz.szcast/Snippets/` (or any custom folder you pick in **Settings > Snippets > Snippets Folder**). Because each snippet is a real `.md` file, you can edit them in szcast, in any text editor, or sync them through your own dotfiles repository.

Automatic keyword expansion uses a listen-only event tap authorized by **Accessibility** (no separate Input Monitoring grant is used). Disabling **Settings > Snippets > Enable snippets** stops the tap and removes snippet commands from the launcher while keeping your files intact.

### Folders & Prefixes

Organize snippets into real subdirectories up to **three levels** deep (`Snippets/Work/Support/greeting.md`). Each folder can hold an optional `.szcast-folder.json` configuration file managed from **Configure Folder** in Settings:

- **Enabled:** Disabling a folder disables all subfolders and snippets inside it.
- **Keyword prefix:** Ancestor prefixes stack top-down in front of each snippet's keyword (for example, folder prefix `;` plus snippet keyword `sig` expands on `;sig`).
- **Icon:** Optional icon shown in Settings and the Snippets browser.

### Markdown Format

Frontmatter is optional. Without an opening `---` line, the entire file is treated as the snippet body and its filename becomes its display name.

```text
---
name: "Meeting Notes"
keyword: "!notes"
enabled: true
show_confirmation: false
---

# Notes for {date format="yyyy-MM-dd"}

{cursor}
```

Keys are `name`, `keyword`, `enabled` (default `true`), `show_confirmation` (default `false`), and `pinned` (written only when `true`). String values use double quotes.

### Template Placeholders

The same template engine powers both Snippets and [Quicklinks](/features/calculator-emoji-quicklinks/#quicklinks). Use the editor's **Insert…** menu or type tokens directly:

| Token | Output |
| --- | --- |
| `{clipboard}` | Current plain-text clipboard value |
| `{clipboard offset=1}` | Older clipboard text (`offset=1` is the item before current) |
| `{selection}` | Selected text from the target app via Accessibility (also accepts Raycast's `{selectedText}`) |
| `{date}` · `{time}` · `{datetime}` | Current date, time, or both in your locale |
| `{day}` | Current weekday name |
| `{uuid}` | Fresh UUID generated for each occurrence |
| `{date format="yyyy-MM-dd"}` | Custom `DateFormatter` pattern |
| `{date locale="fr-FR"}` | Date rendered in another locale (cannot combine with `format`) |
| `{time offset="+3h +30m"}` | Signed relative offset (`m` minutes, `h` hours, `d` days, `M` months, `y` years) |
| `{argument}` | Prompts for an argument before expanding (also accepts Raycast's `{query}`) |
| `{argument name="Recipient"}` | Named argument prompt |
| `{argument default="Hi"}` | Optional argument with default fallback |
| `{argument options="a, b, c"}` | Picker menu instead of a text field |
| `{snippet:Name}` · `{snippet name="Name"}` | Embeds another enabled snippet by name or keyword (up to 5 levels deep, cycle-safe) |
| `{cursor}` | Final caret position after expansion |

Value-producing tokens accept left-to-right modifier pipelines separated by `|`:

- `uppercase`, `lowercase`, `trim`
- `percent-encode` (escapes outside RFC 3986 unreserved characters)
- `json-stringify` (escapes for insertion inside a JSON string without outer quotes)
- `raw` (no-op in snippets; disables automatic URL percent-encoding in Quicklinks)

Example: `{clipboard | trim | uppercase}`. Unrecognized or malformed tokens remain visible as literal text so nothing gets silently stripped.

### Search Snippets Browser & Editor

Open **Search Snippets** (default `✦S`, or search it from the launcher). When the query is empty, folders appear first followed by unfiled snippets; press `↵` or `→` to enter a folder and `Esc`, `←`, or bare backspace to step back up. Typing at the root searches across every enabled snippet in all folders.

The preview pane displays the raw template rather than expanding it, so browsing never triggers `{argument}` prompts or reads your clipboard.

**Default action** in **Settings > Snippets** controls what `↵` does: **Paste to Active App** (default), **Copy to Clipboard**, or **Copy and Paste**. In the snippet editor, plain `↵` adds a newline, `⌘↵` saves, `Tab`/`⇧Tab` move between fields, `⌥Tab` inserts a literal tab, and `Esc` cancels.

### Importing Snippets

szcast supports three built-in import paths without overwriting existing files:

1. **macOS Text Replacements:** Open **Settings > Snippets > Import… > macOS Text Replacements…** to read enabled entries from `NSUserDictionaryReplacementItems` into a `Text Replacements` folder.
2. **Alfred Snippets:** Open **Settings > Snippets > Import… > Alfred Snippets…** and select an `.alfredsnippets` archive, `.zip` file, loose `.json` file, or folder. Category/folder structure is preserved up to three levels, and snippets marked `dontautoexpand` keep their text without assigning an auto-expanding keyword.
3. **Raycast Snippets:** Export a `.rayconfig` from Raycast v2.x and import via **Settings > Backup > Raycast Export** (see [Migrate from Raycast](/guides/migrate-from-raycast/)). Titles, text, keywords, groups/folders, and icons are preserved.

You can also add snippets programmatically via the `szcast://command/create-snippet` [deep link](/reference/deep-links/) using `context`. Duplicate entries matching both name and text are skipped automatically, and imports ask for confirmation before writing.

### Text Delivery Notes

Inside szcast's own Notes editor and AI Chat composer, snippets insert directly in process with full undo support. In external apps, szcast writes through Accessibility where reliable (skipping Chromium/Monaco marker-based surfaces where AX values lag), falls back to chunked 4-UTF-16-unit Unicode keystrokes for short single-line text, or uses a temporary clipboard lease for longer/multiline text that restores your previous clipboard if nothing else wrote to it. If you keep typing before an automatic keyword finishes expanding, szcast cancels the expansion so it does not land mid-word.
