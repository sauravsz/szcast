# szcast documentation

**New to szcast?** Start with the [Quick Install & Feature Overview](../README.md#what-you-get), try the [interactive website previews](https://szcast.vercel.app), or browse the [simplified release notes](https://github.com/sauravsz/szcast/releases).

Everything below this line is the engineering and contributor reference. Start with [`AGENTS.md`](../AGENTS.md) at the repo root — it is the short version, and it links here for anything that needs more than a line.

Each document below has one job and one trigger: the change that obliges you to edit it. A document that
contradicts the code is a defect, so fix it in the commit that made it wrong.

| Document                           | Covers                                                                                                  | Edit it when                                    |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| [architecture.md](architecture.md) | How the app is wired: the layers, who owns what, the windows, the Observation model, the folder tree    | a layer boundary, an owner, or the tree changes |
| [standards.md](standards.md)       | How code here is written: posture, naming, style, concurrency, performance budgets, comments            | a convention changes, or a check is added       |
| [testing.md](testing.md)           | How to verify a change: the definition of done, the harnesses, purity checks, budgets, the manual sweep | a harness moves, or a budget changes            |
| [development.md](development.md)   | The local loop: setup, build, dev channel, editor, format/lint, generated data                          | the local toolchain changes                     |
| [release.md](release.md)           | How a build reaches a user: local arm64 packaging, self-signed beta notes, readiness checklist, releases | the pipeline or checklist changes               |
| [maintenance.md](maintenance.md)   | Ongoing upkeep: review cadence, oversized-file tracker, upstream radar, perf checks, open live checks    | a cadence, ratchet, or hypothesis changes       |
| [signing.md](signing.md)           | The local self-signed identity, the release Developer ID and notary secrets                             | the signing setup changes                       |
| [ui.md](ui.md)                     | The design system: tokens, panel chrome, row grammar, glass, dialogs and HUDs                           | a token or a presentation rule changes          |
| [launch/demo-clips.md](launch/demo-clips.md) | Shot lists and scripts for the 3 isolated-profile launch proof clips                         | a recorded demo flow or shortcut changes        |

## Features

One document per feature, covering its invariants and internals. A few span more than one source
folder — `palette.md` covers `szcast/Palette/`, `backup.md` covers two. Every one of them **must**
open with an `## Invariants` section; read it before changing anything in that area.

[palette](features/palette.md) ·
[launcher](features/launcher.md) ·
[AI providers and chat](features/ai.md) ·
[quick actions](features/quick-actions.md) ·
[clipboard](features/clipboard.md) ·
[calculator](features/calculator.md) ·
[calendar](features/calendar.md) ·
[camera](features/camera.md) ·
[emoji](features/emoji.md) ·
[dictionary](features/dictionary.md) ·
[file search](features/file-search.md) ·
[menu search](features/menu-search.md) ·
[notes](features/notes.md) ·
[snippets](features/snippets.md) ·
[quicklinks](features/quicklinks.md) ·
[Apple Shortcuts](features/apple-shortcuts.md) ·
[hotkeys](features/hotkeys.md) ·
[deeplinks](features/deeplinks.md) ·
[navigation](features/navigation.md) ·
[window management](features/window-management.md) ·
[window layouts](features/window-layouts.md) ·
[rooms](features/window-rooms.md) ·
[custom commands](features/custom-commands.md) ·
[dictation](features/dictation.md) ·
[MCP servers](features/mcp.md) ·
[uninstall](features/uninstall.md) ·
[backup](features/backup.md) ·
[settings file](features/settings-file.md) ·
[Raycast import](features/raycast-import.md) ·
[Raycast extensions](features/extensions.md) ·
[updates](features/updates.md)

## Contributing

[`CONTRIBUTING.md`](../CONTRIBUTING.md) covers the workflow — what to open, what to test, what a PR needs.
[`SECURITY.md`](../SECURITY.md) covers vulnerability reports.
