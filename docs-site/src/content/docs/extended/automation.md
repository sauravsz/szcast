---
title: Workflows, Commands & Shortcuts
description: Automate macOS tasks with Custom Commands, Raycast script imports, multi-step Workflows, and Apple Shortcuts AppIntents.
---

szcast provides three composable automation layers: shell-backed **Custom Commands**, multi-step **Workflows** with branching and variables, and two-way **Apple Shortcuts** integration. Custom Commands (`customCommandsEnabled`) and Apple Shortcuts discovery (`appleShortcutsEnabled`) both ship enabled by default.

For URL-driven automation and Karabiner-Elements examples, see [Deep Links](/reference/deep-links/).

## Custom Commands

Create a command from root search with **Create Custom Command** or under **Settings > Commands** (`szcast://settings/commands`). Browse enabled commands, including ones hidden from root search, with **Search Custom Commands** (`⌘E` to edit, `⌘N` to create, `⌃X` to delete).

### Execution Behavior

- **Shell:** Runs `/bin/zsh -lc <command>` with stdin connected to `/dev/null` and `SZCAST=1` set in the environment. Enable **Load shell environment** per command to switch to `-ilc` and source `~/.zshrc` (use `[[ -n $SZCAST ]] && return` in your rc file to skip heavy prompt setup or auto-updaters).
- **Custom interpreters:** Start the command text with a `#!` line (for example `#!/usr/bin/env python3` or `#!/opt/homebrew/bin/bash -l`) to run through that interpreter instead of zsh.
- **Positional arguments:** Declare up to **3 arguments** (required or optional). Values are passed as `$1`, `$2`, and `$3` rather than spliced into command text, so shell metacharacters stay literal data. Triggering a command with missing required arguments via shortcut opens root search focused directly on that command's inline fields.
- **Output modes:** With **Show output** off, exit `0` is silent (or shows the last output line in a confirmation pill when **Show confirmation** is enabled) and non-zero exits show up to 8 KiB of stderr in a dialog. With **Show output** on, a pseudo-terminal streams live ANSI-colored output into the output window (256 KiB scrollback cap) with a **Stop** button that terminates the whole process session.
- **Working directory & gates:** Set **Run In** (stored with `~` abbreviation; missing paths fail loudly rather than falling back to home), **Needs confirmation**, and an SF Symbol icon.
- **Ad-hoc shell:** The launcher's **Run Shell Command** fallback opens the same output window for one-off commands without saving a library entry.

Only the command name is matched by fuzzy search; script contents are never indexed for search.

### Importing Raycast Script Commands

Open **Settings > Commands > Import Raycast Scripts** to perform a one-shot, non-recursive scan of a scripts directory. A file imports when it contains both a shebang and `@raycast.title`.

| Directive | Mapped field |
| --- | --- |
| `@raycast.title` | Command name |
| `@raycast.mode` | `compact` / `fullOutput` enable **Show output**; `silent` / `inline` leave it off |
| `@raycast.needsConfirmation` | **Needs confirmation** |
| `@raycast.argument1` to `argument3` | Positional arguments (named by `placeholder`) |
| `@raycast.currentDirectoryPath` | **Run In** (defaults to the script's folder) |

`@raycast.icon` is skipped because custom commands use SF Symbols. Imported scripts forward positional arguments quoted (`"$@"`) and duplicate names are skipped on re-import.

## Workflows

Workflows chain launcher actions into a single named item with optional global hotkey and Apple Shortcuts exposure. Manage them in **Settings > Commands** alongside Custom Commands.

A workflow accepts **1 to 64 steps**, requires at least one action step, and enforces balanced conditional blocks.

### Step Types

| Step | Behavior | Produces output |
| --- | --- | --- |
| **Set Text** | Evaluates a text template into a variable | Yes |
| **Run Command** | Runs a saved Custom Command with up to 3 arguments | Yes |
| **Open App** | Launches or activates an application | No |
| **Open Website** | Opens an `http://` or `https://` URL | No |
| **Run Apple Shortcut** | Invokes a Shortcut by UUID | Yes |
| **Wait** | Delays execution for 1 to 3,600 seconds | No |
| **If** | Starts a branch (`equals`, `differs`, `contains`, or `empty`) | No |
| **Otherwise** | Switches to the fallback branch of the open **If** | No |
| **End If** | Closes the open **If** block | No |

### Variables & Error Handling

- **Templates:** Reference values with `{{name}}` (ASCII letters, digits, underscores, up to 48 characters, starting with a letter). Substitution is single-pass so output cannot introduce new references or shell code.
- **Built-in variables:** `{{last}}` holds the previous producing step's text output (max 16 KB, no null bytes). `{{status}}` is `ok` or `error`.
- **URL safety:** In **Open Website** steps, variables are permitted only after the host (`https://example.com/search?q={{last}}`) and are percent-encoded automatically.
- **Error handling:** Toggle **Continue after an error** on any step to record `{{status}} = error` and clear `{{last}}` instead of aborting the workflow.

## Apple Shortcuts & AppIntents

Integration works in both directions:

- **Run Apple Shortcuts from szcast:** Enable under **Settings > Apple Shortcuts** (`szcast://settings/apple-shortcuts`). szcast discovers your library via `/usr/bin/shortcuts list --show-identifiers` (no extra TCC prompt required) and runs items headless via `shortcuts run <uuid>`. Because identity is tied to the Shortcut's UUID, aliases, favorites, and global hotkeys survive renames. An empty read never wipes stored shortcuts.
- **Run szcast Workflows from Apple Shortcuts:** szcast exposes the **Run szcast Workflow** action (`RunSzcastWorkflowIntent` via AppIntents). In Apple's Shortcuts app, add **Run szcast Workflow** and select any enabled, valid workflow. Execution uses `.requiresLocalDeviceAuthentication` so locked devices cannot run automated actions unattended.
