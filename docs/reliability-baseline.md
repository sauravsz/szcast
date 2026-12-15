---
llm-generated: true
---

# Reliability and latency baseline

Status: **synthetic component timings recorded; live app measurements pending**. Compare `f4b9e0eb` with the candidate using the same machine, power mode, OS, build configuration, generated fixtures and settings. Do not compare a Debug build with an installed Release build. Leave the installed app untouched. Use the separate development identity and disposable test data. Do not enable a real microphone, send audio to a service or scan personal folders for this pass.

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

## R13 synthetic baseline · 2026-12-15

From the repository root, run these **serially**, with no other builds in progress:

```sh
bash Scripts/benchmark-latency.sh baseline
bash Scripts/benchmark-latency.sh current
```

The script compiles a standalone optimized Swift 6 executable. Baseline substitutes the changed source files from local commit `f4b9e0eb` without modifying the checkout. The current measurement below used `140df8c5`. Both use the same fixed queries, synthetic file snapshot and invented Word Atlas terms. No app, microphone, cloud service or personal folder is needed. Each row uses 10 warmups followed by 100 samples. Times in milliseconds, p95 by nearest rank. Apple M1, 8 GB RAM, macOS 27.3, Xcode 27.3, AC power.

| Stage | Input | Old p95 | Current median | Current p95 | Current max |
| --- | ---: | ---: | ---: | ---: | ---: |
| Launcher ranking, mixed queries | 1,000 | 4.857 | 1.490 | 3.889 | 5.459 |
| Launcher ranking, mixed queries | 5,000 | 30.829 | 6.929 | 24.220 | 26.445 |
| File search request to ready | 100,000 | 2.043 | 1.657 | 2.021 | 2.155 |
| Vocabulary hints without transcript | 5,000 | 6.108 | 3.862 | 3.959 | 4.131 |
| Vocabulary hints with transcript | 5,000 | 9.347 | 8.851 | 9.301 | 10.379 |
| Default recovery candidate ranking | 1,000 | 13.216 | 17.867 | 18.044 | 18.615 |
| Default recovery candidate ranking | 5,000 | 66.957 | 88.799 | 90.740 | 107.097 |
| Instant recovery, screen terms only | 3 | — | 0.206 | 0.224 | 0.239 |

**Interpretation and next experiments**

- Launcher ranking alone exceeds the proposed 16 ms search budget at 5,000 items. The `ce` query took 24.232 ms median versus 3.934 ms for `cedar` (10 samples each). Profiles and usage signals were prepared in advance. The ranker did not change between revisions: do not attribute the difference between runs to a speedup. Compare a bounded top-200 selection with the current full sort, checking exact result order including ties.
- File search retained earlier results synchronously after 109/109 query changes on the baseline and 0/109 on the candidate, including warmups. This checks published state, not pixels. The synthetic index is flat and has no learning history.
- The old default ran synchronously without transcript matching; Accurate uses the transcript off the main actor. On the same current build and executor, 5,000-word recovery took 56.426 ms median without the transcript and 88.616 ms with it. The asynchronous version took 88.799 ms. First test caching per-entry tokens and phonetic keys, then shortlist before sorting. Keep blocked terms, alias handling and ordering covered. All fixture terms are distinctive Markdown candidates; this is a stress case, not a sample of personal vocabulary.
- These are separate component times. Do not add them to predict insertion, count them as accuracy measurements or treat them as input-to-display timings. No launcher, audio provider, model inference, cursor delivery, idle CPU or footprint was measured here.

## R13 live measurement procedure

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
