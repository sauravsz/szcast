---
llm-generated: true
---

# Reliability and latency baseline

Status: **not measured**. Compare `f4b9e0eb` with the candidate using the same machine, power mode, OS, build configuration, generated fixtures and settings. Do not compare a Debug build with an installed Release build. Leave the installed app untouched. Use the separate development identity and disposable test data. Do not enable a real microphone, send audio to a service or scan personal folders for this pass.

## Gates before timing

Use the standalone harnesses in `docs/testing.md`, starting with `file-search-session-test`, `notes-test`, `hotkey-dispatch-test`, `calc-test`, `weather-test`, `travel-test`, `flight-test`, `pasteboard-test`, `dictation-capture-test`, `dictation-test` and `dictation-field-test`. Run the remaining eligible suite, model purity checks, lint and a clean unsigned Debug build. Record skipped tests separately. Preserve the system clipboard when running pasteboard tests.

| Case | Procedure and required outcome |
| --- | --- |
| R01 | With a disposable note, make its save fail, then quit. The app must stay open with the draft visible. Restore write access and retry. An edit made during shutdown must also survive relaunch. |
| R02–03 | Change the query and filter while file search is blocked, then press Return, close and reopen. Only current rows can be activated. No second worker; preserve the chosen filter. |
| R04, R09 | Complete mocked weather, flight and travel requests in reverse order. Check query and widget separately. Re-evaluate a date query across a second and time-zone change, then verify a non-date calculation. |
| R05 | Reserve a disposable shortcut in a second test app. Check the actual failed chord appears; release it and re-register. |
| R06 | Dismiss during extension boot, code loading and startup. Start a foreground command during each background stage, including completion before the waiter is installed. Verify the new command survives and no old UI or callback reappears. |
| R07–08 | Change focus or copy a new marker during the delayed paste. No paste or Return may reach a different app. Verify ordinary paste, remote paste and Return order with synthetic text. |
| R10–11 | Cancel while a test transform, polish, recovery or queued paste is pending. No late insertion. Simulate a newer clipboard write with auto-copy on; the newer marker must survive. |
| R12 | Replay synthetic PCM including pre-roll. Simulate failed send, missing frames, timeout, early close and final segment without summary. Each incomplete stream must retry the full recording exactly once. A complete stream must not retry. |
| Context | Use a fake provider and distinct invented markers for screen, dictionary, snippet, document and audio. With sharing off, no hint fields or expanded snippets may reach external requests. Check live, meeting, file and media paths. Reject protected input, denied AX context, symlinks, hidden folders and a disabled mirror. Check both insertion modes with fast, slow and absent context. |

## R13 measurement procedure

1. Record the build, hardware, power state and fixture size. Warm the app 10 times. Use Instruments with subsystem `com.sauravsz.szcast.perf`; collect 100 warm opens, 100 query changes, 100 navigation events and 100 local command activations. Compare identical sequences and report median, p95 (95th ordered sample of 100), maximum and missed events. Measure input to visible result separately from internal intervals such as `AppIndex.rank` or `PaletteWindowController.show`.
2. With AI models unloaded, settle for two minutes, then sample idle CPU and physical footprint once per second for five minutes. Repeat after 100 open/dismiss cycles. Record memory growth separately from peak footprint.
3. For dictation, record stop-to-visible-text, not just recognition time. Separate context wait, ranking, formatting, provider time and delivery. Compare Accurate and Instant with identical synthetic input. Accurate's context deadline starts at stop and overlaps recognition; it is not a guarantee on overall insertion time. Instant skips waiting and automatic polish, not explicitly requested actions.
4. Proposed targets, not results: warm open p95 below 50 ms, search/navigation below 16 ms, local commands below 50 ms, idle CPU below 0.5%, idle memory below 100 MB excluding models, zero lost keystrokes. Any data loss, stale activation, unintended network disclosure or wrong-target paste blocks promotion regardless of timing.

| Metric | Baseline | Candidate | Sample count | Notes |
| --- | --- | --- | --- | --- |
| Warm open / search / navigation / local command p95 | — | — | 0 | |
| Idle CPU / footprint / growth | — | — | 0 | |
| Lost keystrokes / incorrect activations | — | — | 0 | |
| Stop-to-insertion p50 / p95 by mode | — | — | 0 | |
