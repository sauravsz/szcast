---
title: Contextual Completion
description: Opt-in universal trigger popup (;;) for snippets, project files, Git refs, scripts, skills, paths, custom providers, and SSH/Rex sessions.
---

Contextual Completion opens a quick popup anywhere on your Mac when you type a short trigger (default `;;`). Use it to insert snippets, search project files and Git branches, browse AI skills, complete filesystem paths, or run custom shell providers without leaving your editor or terminal.

Open **Settings > Completion** (`szcast://settings/completion`) to turn it on.

## Privacy & Defaults

- **Off by default:** Contextual Completion stays disabled until you flip **Enable contextual completion** on. Neither the toggle nor your trigger is included in backups or `settings.json` sync.
- **No background keystroke logging:** Outside the active trigger, szcast never records what you type.
- **Secure Input pause:** Typing inside password fields or apps with macOS Secure Input pauses completion automatically and displays **Completions paused by Secure Input**.
- **Accessibility required:** Needed to detect the trigger and insert what you select. See [Permissions Explained](/getting-started/permissions/).

If you want to try it first, onboarding includes a local `;;` try-it box that works inside the window without listening to other apps.

## Everyday Trigger & Modes

Type `;;` in any regular text field or terminal:

- **Empty query (`;;`):** Opens a two-pane browser with categories on the left (**Recent**, **Files**, **App**, **Manual**, **Skills**, **Git**, **Docs**, **Scripts**) and items on the right.
- **Fuzzy search (`;;foo`):** Searches every enabled source, ranked by match relevance and how often you pick each item.
- **Scoped search (`@`):**
  - `;;@` opens the full scope picker.
  - `;;@partial` filters available scopes.
  - `;;@scope query` or `;;@scope/query` searches a single source (`@file`, `@git`, `@branch`, `@tag`, `@remote`, `@npm`, `@make`, `@skill`, `@doc`, `@user`, `@app`, `@url`, plus custom scopes).
  - `;;@@text` searches for a literal `@text` without scope parsing.
- **Cheat sheet (`;;?`):** Lists every scope alias and shortcut.
- **Smart path completion:** Start with `~/`, `/`, `./`, or `../` for shell-style path completion. Supports abbreviated segments (`~/.co/nv/l/p`), trailing slashes on folders, and repo-deep last-segment matching. szcast never reads file contents and never records paths in usage history.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>Tab</kbd> / <kbd>↵</kbd> | Insert the selected completion |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Move selection (or scroll the preview pane when focused) |
| <kbd>←</kbd> / <kbd>→</kbd> | Switch between sidebar categories and item list (empty query) |
| <kbd>Space</kbd> / <kbd>⌃Space</kbd> | Focus or leave the preview pane (`⌃Space` works inside paths) |
| <kbd>Esc</kbd> | Leave the preview pane or close the popup |
| <kbd>⌘C</kbd> | Copy the raw, unexpanded template |
| <kbd>⌘S</kbd> | Save the selected row as a snippet |
| <kbd>⌘O</kbd> | Open a URL completion (including custom app schemes) |
| <kbd>⌘R</kbd> | Rescan the active project and reload config |

## Snippets & Templates

All snippets from [Clipboard History & Snippets](/features/clipboard-and-snippets/) appear automatically under `@user`, alongside built-ins (`date`, `now`, `uuid`, `paste`, `shrug`) and any snippets defined in your completion config.

Supported placeholders include `{{date}}`, `{{date:FORMAT}}`, `{{time}}`, `{{time:FORMAT}}`, `{{clipboard}}`, `{{uuid}}`, recursive `{{key}}` references (up to depth 10), and `$0` for final caret placement.

## Layered Configuration (JSON & TOML)

szcast hot-reloads completion config files automatically on save:

1. Global: `~/.config/szcast/completion.{toml,json}` (also reads `~/.config/tabtype/config.{toml,json}` for drop-in compatibility)
2. Global local override: `completion.local.{toml,json}` (or `config.local.{toml,json}`)
3. Project config: `<root>/.szcast-completion.{toml,json}` (or `.tabtype.{toml,json}`)
4. Linked git worktree main-checkout `.local`
5. Project local override: `<root>/.szcast-completion.local.{toml,json}` (or `.tabtype.local.{toml,json}`)

- **TOML takes precedence:** If both TOML and JSON exist in the same layer, TOML wins with a warning. When your global config is TOML, the controls in **Settings > Completion** turn read-only so szcast never overwrites your file.
- **Settings edits write JSON:** Changes made in Settings update `~/.config/szcast/completion.json` while preserving `snippets`, `custom_providers`, and `rex_hosts`.
- **Personal settings stay global:** Only global and global-local files can set `trigger`, `app_snippets`, or `rex_hosts`. Project files, including worktree and `.local` overrides, cannot change your trigger, replace app snippets, or redirect a Rex connection. Ignored keys appear in Diagnostics.
- **Category ordering & toggles:** Moving a category up/down or turning it off in Settings updates `providers`, stops scanning disabled sources, and preserves custom providers.
- **Diagnostics:** **Settings > Completion** displays live status for Secure Input, Accessibility, custom providers, active remote SSH/Rex sessions, and any config warnings.

## Custom Shell Providers

Define `custom_providers` in JSON or TOML to feed project-specific completions from `/bin/sh`:

- **`scan` mode (default):** Runs on project open or <kbd>⌘R</kbd>, caches results for `ttl` seconds (default `30`), times out after 10 seconds, and caps concurrent scans at 2.
- **`live` mode:** Runs only inside its own `;;@scope` query, debounced (default `150` ms), with no cache and a 3-second timeout.
- **Output formats:** Auto-detects 1–4 column TSV or JSON (`[...]` or `{ "items": [...] }`).

## Remote SSH & Rex Sessions

In your global completion JSON, map a Rex server name to a direct SSH destination:

```json
{ "rex_hosts": [{ "server": "Studio", "ssh": "studio.local" }] }
```

A later mapping replaces an earlier one with the same server name, ignoring case. Other names stay available. Set `rex_hosts` to `[]` to clear inherited mappings. Invalid entries are skipped with a warning. Changing mappings closes an open Rex completion popup; reopen it to use the new destination.

In a focused Rex prompt, short text snippets use simulated typing and preserve the `$0` cursor marker. Provider output, clipboard expansions, and text over 1,024 UTF-16 units use the regular insertion path. No Return key is sent.

Inside a supported terminal running direct, passwordless `ssh` to another Mac (or a Rex pane mapped via `rex_hosts`), szcast splits locality cleanly:

- **From your Mac:** Personal snippets, app snippets, appearance, trigger, and provider definitions.
- **From the remote Mac:** Files, paths, Git refs, scripts, skills, docs, and custom provider execution.

If the remote Mac is unreachable, szcast shows only your local snippets and an explicit unavailable status — it never falls back to files on your laptop.

See the [Settings Map](/reference/settings-map/) for the direct `szcast://settings/completion` link.
