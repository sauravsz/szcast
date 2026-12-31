# Maintenance

Recurring upkeep for szcast so architecture drift, oversized files, upstream dictation fixes, and
unverified runtime assumptions stay visible instead of piling up silently. Related references:
[architecture.md](architecture.md), [standards.md](standards.md), [testing.md](testing.md),
[release.md](release.md), and [ui.md](ui.md).

## Periodic architecture and tech-debt review cadence

| Cadence | Scope | Command / Reference |
| --- | --- | --- |
| Every PR | Static checks, SwiftLint zero-warning/error ratchet, file-size and resource budgets, core Swift harnesses, unsigned Debug build | `.github/workflows/ci.yml`, `./Scripts/lint.sh`, `./Scripts/check-quality-budgets.sh` |
| Weekly | Upstream dictation radar (`EnviousWispr` and `MacParakeet`), triage new commits into app/tests/docs/noise | `./Scripts/upstream-radar.sh` |
| Monthly | Architecture & boundary review: verify `Model/` purity, `AppCore` single-owner wiring, dead migrations (`./Scripts/check-migrations.sh`), and `docs/` drift against live code | [architecture.md](architecture.md), [migrations.md](migrations.md) |
| Quarterly | Oversized-file split pass, Swift package boundary reassessment, recurring performance baselines, and skill/tooling updates | Sections below |

When a review uncovers a stale doc or threshold, update the doc in the same PR (or immediately on
`main`) and tighten ratchets in `Scripts/check-quality-budgets.sh` rather than leaving old ceilings
behind.

## Oversized-file and modularization tracker

Baseline captured on disk in December 2026 across **1,184 non-redacted Swift files (279,928 lines)**:

- **13** non-generated, non-redacted files exceed **1,500 lines** (hard CI ratchet: `MAX_FILES_OVER_1500=13`, `MAX_SINGLE_FILE_LINES=2450`).
- **35** non-generated, non-redacted files exceed **1,000 lines** (informational output in `Scripts/check-quality-budgets.sh`).
- Excluded from counting and ratchets: `*.generated.swift` (for example `EmojiData.generated.swift`, 2,142 lines) and redacted vault paths.

`szcast/Palette/RootPaletteView.swift` was split from 2,575 lines down to 422 lines into focused `+*.swift` extensions. Largest remaining non-generated, non-redacted Swift files to prioritize for incremental splitting:

| Lines | File | Split direction |
| --- | --- | --- |
| 2,425 | `szcast/Features/Dictation/Service/DictationDictionaryStore.swift` | Split storage/IO, vocabulary matching, and CSV/pack import helpers |
| 1,846 | `szcast/Features/Settings/AppSettings.swift` | Stored properties and `init()` remain after extracting `+Helpers`, `+Loading`, and `+Types`; split into scoped setting groups if refactored |
| 1,884 | `szcast/Features/Bitwarden/Service/BitwardenService.swift` | Separate transport/session state, vault sync, and autofill lookup |
| 1,812 | `szcast/Features/Settings/Panes/ModelLibrarySettingsView.swift` | Extract model rows, download controls, and status cards |
| 1,804 | `szcast/Features/Dictation/Model/DictationTextFormatter.swift` | Separate rule stages (punctuation, casing, dictionary replacement, filler removal) |
| 1,732 | `szcast/Features/Extensions/Service/ExtensionManager.swift` | Split lifecycle/install, runtime bridge dispatch, and refresh scheduling |
| 1,721 | `szcast/Features/AI/UI/AIChatCoordinator.swift` | Split streaming lifecycle, attachment handling, and conversation actions |
| 1,716 | `szcast/Features/Dictation/Service/DictationSourceScanner.swift` | Separate source discovery from parsing/redaction filtering |
| 1,704 | `szcast/Features/Dictation/Service/DictationWordRepository.swift` | Split persistence from ranking/extraction |
| 1,674 | `szcast/Features/Bitwarden/UI/BitwardenScreen.swift` | Extract list rows, detail inspector, and action menus |
| 1,647 | `szcast/Features/Completion/Service/CompletionCoordinator.swift` | Split trigger tracking, candidate ranking, and insertion |
| 1,547 | `szcast/Features/TextInjection/Service/TextInjector.swift` | Separate AX insertion, synthetic event typing, and pasteboard fallback |
| 1,501 | `szcast/Features/Clipboard/Model/ClipboardStore.swift` | Separate SQLite schema/migrations, queries, and pruning |

### Swift package modularization tracker

There is **no `Package.swift`** in the repository yet; standalone `swiftc` harnesses in
`Scripts/run-tests.sh` currently enforce module purity. Before introducing local Swift packages,
confirm build-time and XcodeGen complexity wins justify the migration. Best first candidates are
already Foundation-only `Model/` folders:

- `szcast/Features/Calculator/Model/` — pure evaluator, currencies, date/time grammar
- `szcast/Features/BrowserLink/Model/` — protocol wire types and site matcher
- `szcast/Features/WindowManagement/Model/` — layout/room geometry and placement engines
- `szcast/Features/Quicklinks/Model/` and `szcast/Features/Uninstall/Model/` — pure policies and stores

Track any approved extraction here with its package boundary and harness impact.

## Upstream radar cadence (`EnviousWispr` / `MacParakeet`)

Run `./Scripts/upstream-radar.sh` weekly (or via the `szcast-upstream-radar` skill) to audit new
commits across both upstream dictation references:

| Upstream repo | Baseline marker file | Last reviewed commit |
| --- | --- | --- |
| `saurabhav88/EnviousWispr` | `.enviouswispr-synced` | `64031fc9a76ed1fb9e34876e0e9df74758c9b7b8` |
| `moona3k/macparakeet` | `.macparakeet-synced` | `0c63fca5b74225b9022a3f1ee9c88222578e8da4` |

Rules when auditing:

- Inspect `[APP CODE - REVIEW]` commits first; batch-skim `[TESTS ONLY]` and `[DOCS ONLY]`; skip `[NOISE - SKIP]`.
- Adopt selectively — preserve szcast's helper isolation, redaction invariants, branding, and Swift 6 strict-concurrency posture.
- Mark reviewed only after triage completes: `./Scripts/upstream-radar.sh --mark-reviewed <all|enviouswispr|macparakeet>`.

## Recurring performance checks

Run on an idle Apple silicon Mac, keeping build configuration and fixtures identical across comparisons:

- **Dictation pipeline (synthetic or real audio):** `./Scripts/benchmark-dictation.sh --synthetic` (no model downloads) or `./Scripts/benchmark-dictation.sh /path/to/sample.wav` (installed local models; tracks load time, transcription time, and sampled helper `phys_footprint`).
- **Launcher latency, dictation correction, and context retrieval:** `Scripts/benchmark-latency.sh`, `Scripts/benchmark-correction.sh`, and `Scripts/benchmark-context.sh` (source lists registered via `run index` in `Scripts/run-tests.sh`; details in [testing.md](testing.md#performance-measurement)).
- **Signposts:** Profile `com.sauravsz.szcast.perf` in Instruments (`AppCore.start`, `AppIndex.scan`, `AppIndex.rank`, `PaletteWindowController.show`, `UninstallScanner.discover`, `UninstallScanner.measure`, `Notes.search`, `FileIndexer.update`).
- **Resource bloat:** Review `Scripts/check-quality-budgets.sh` output whenever adding fonts, keyword packs, generated runtimes, binaries, or localization strings (`szcast/Resources/` baseline: 23.87 MiB, ceiling: 32 MiB; `Localizable.xcstrings` baseline: 7.04 MB, ceiling: 8 MiB).
- **Resident memory ceiling:** Keep idle/active memory under **100 MB** and confirm return to baseline after dismissing the palette.

## Skill and tooling improvements

Maintain repo automation alongside the code so checks stay trustworthy:

- Keep `.github/workflows/ci.yml` aligned with `Scripts/run-tests.sh` when adding fast, headless, non-redacted harnesses (always validate YAML syntax before pushing).
- Keep `Scripts/check-quality-budgets.sh` ratchets accurate — lower `MAX_FILES_OVER_1500` and `MAX_SINGLE_FILE_LINES` each time a split removes a file from the >1,500-line list.
- Update `Scripts/check-settings-search.js` and `Scripts/check-localizations.js` whenever new Settings card helpers or string catalog shapes appear.
- Feed recurring review mistakes into the `szcast-upstream-radar` skill instructions or repo docs (`docs/standards.md`, `docs/ui.md`, `docs/testing.md`) rather than repeating them in chat.

## Unverified live runtime hypotheses

These items pass static/headless review or compile cleanly, but still require explicit live runtime
verification before being treated as proven:

- [ ] **Silero VAD weights in helper prewarm:** Confirm optional `SileroVADProcessor` weights (`szcast/Features/Dictation/Helper/SileroVADProcessor.swift`) load cleanly on prewarm (`useVAD`/`vadDirectory`) without adding unacceptable startup latency or helper footprint.
- [ ] **Groq latency benchmark:** Measure real-world end-to-end transcription and Notetaker summary latency with a live Groq API key against local Parakeet/Whisper and S1-mini baselines.
- [ ] **`ggml_metal` idle wakeup & power impact:** Check `powermetrics` / Activity Monitor wakeups and GPU residency while the local S1-mini `llama-server` daemon sits idle, confirming idle release tears it down as expected (and preserves persisted `.never` when chosen).
- [ ] **Zen Browser native messaging host:** Verify live native messaging handshake and framing between Zen Browser and `BrowserLink/Host/BrowserLinkHost.swift` (and `szcast/Features/BrowserLink/Service/BrowserLinkBridge.swift`).
- [ ] **Bitwarden live autofill:** Test live unlock, site matching, and field autofill against real browser/app login forms (beyond headless `bitwarden-test` / `bitwarden-auth-test`).
- [ ] **Post-rebuild Pop to Root Search check:** After the next approved app rebuild, verify Pop to Root Search across immediate vs. delayed close/re-summon, compact mode, `Close window and pop to root` Escape behavior, and leaving an extension sign-in command (see [testing.md](testing.md#manual-regression-sweep)).
