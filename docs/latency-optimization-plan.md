---
llm-generated: true
---

# Word Atlas and launcher latency plan

Start from the [R13 component measurements](reliability-baseline.md), not a comparison between a Debug app and a signed Release app. The numbers below are synthetic component targets, not measured input-to-display times.

| Workstream | Baseline p95 | Target p95 at 5,000 entries | Correctness gate |
| --- | ---: | ---: | --- |
| Phase 2 · Accurate candidate ranking | 90.740 ms | under 30 ms warm | Same ordered spellings and aliases for the same evidence and clock |
| Phase 4 · Launcher ranking | 24.220 ms | under 16 ms | Same ordered entry IDs and selection, including ties |

## Phase 2 — verified component results, 2026-12-16

Apple M1, 8 GB, macOS 27.3, AC power. Optimized Swift 6, 10 warmups and 100 samples per stage per run. Order: `phase1`, `current`, `current`, `phase1`. Each cell is median / p95 / maximum in milliseconds. The reference uses `140df8c5` with the same harness.

| Component | Phase 1, A | Prepared, A | Phase 1, B | Prepared, B |
| --- | ---: | ---: | ---: | ---: |
| Accurate, 1,000 | 18.055 / 19.505 / 19.914 | 0.733 / 0.750 / 0.922 | 17.860 / 18.666 / 22.048 | 0.737 / 0.761 / 0.796 |
| Accurate, 5,000 | 88.540 / 96.420 / 166.620 | 2.857 / 2.922 / 3.054 | 88.249 / 91.603 / 93.815 | 2.893 / 3.245 / 4.075 |
| Transcript hints, 5,000 | 8.732 / 9.081 / 9.831 | 5.081 / 5.223 / 5.432 | 9.342 / 11.042 / 14.337 | 5.104 / 5.221 / 5.455 |
| Instant, three screen terms | 0.209 / 0.226 / 0.251 | 0.036 / 0.043 / 0.058 | 0.206 / 0.213 / 0.231 | 0.037 / 0.042 / 0.047 |

Warm Accurate ranking beat the 30 ms target in both runs. No shortlist or change to the 400-result limit was needed. Both vocabulary sizes produced identical SHA-256 digests across all four runs for ordered candidates and prompt hints. All 18 stage/size hit totals matched. The generated terms have no aliases; separate regression cases exercise learned aliases, edits and blocks.

**First lookup still costs about 89 ms.** With 5,000 loaded entries and no prewarm, first ranking took 89.109 / 89.224 ms versus 88.245 / 88.086 ms before. At 1,000 it took 19.127 / 18.452 ms versus 20.204 / 19.029 ms. Preparation normally starts during recording. The benchmark process's physical footprint grew by 384 / 400 KiB across first ranking at 5,000 (reference: 0 / 0 KiB). Allocator reuse makes this a noisy process delta, not the index's retained size. The cache covers up to 12,000 entries; overflow uses uncached matching. Do not extrapolate these numbers to larger vocabularies or end-to-end dictation latency.

Verification: both focused dictation tests, all 144 eligible harnesses, lint, clean unsigned Debug build and diff checks passed. No live recording, provider calls, signed installation or release.

## Phase 2, Batch 2 — correction and formatting, 2026-12-16

Run `bash Scripts/benchmark-correction.sh batch1` and `bash Scripts/benchmark-correction.sh current` serially, then repeat in reverse order. The `batch1` reference uses `3999d501` and reproduces its coordinator's block filtering. Both sides use optimized Swift 6, generated candidates and isolated storage. Each workload checks the output on every iteration, including 10 warmups before 100 samples. Times below are median / p95 / maximum in milliseconds.

| Component | Batch 1, A | Batch 2, A | Batch 1, B | Batch 2, B |
| --- | ---: | ---: | ---: | ---: |
| Stable order, 28 | 0.216 / 0.225 / 0.228 | 0.105 / 0.108 / 0.113 | 0.223 / 0.226 / 0.230 | 0.105 / 0.108 / 0.111 |
| Reordered, 28 | 0.752 / 0.789 / 0.841 | 0.180 / 0.192 / 0.200 | 0.737 / 0.744 / 0.784 | 0.188 / 0.193 / 0.206 |
| Reordered, 28 + 32 blocks | 2.364 / 2.585 / 2.750 | 0.291 / 0.298 / 0.321 | 2.330 / 2.363 / 2.429 | 0.290 / 0.294 / 0.312 |
| Stable order, 400 | 1.120 / 1.181 / 1.341 | 0.105 / 0.109 / 0.111 | 1.116 / 1.131 / 1.181 | 0.106 / 0.110 / 0.112 |
| Reordered, 400 | 8.829 / 9.365 / 9.556 | 1.089 / 1.109 / 1.142 | 8.777 / 8.953 / 9.333 | 1.084 / 1.108 / 1.144 |
| Reordered, 400 + 32 blocks | 30.481 / 31.703 / 33.155 | 2.774 / 2.850 / 2.960 | 30.438 / 31.202 / 32.884 | 2.771 / 2.852 / 2.997 |
| Format two sentences | 0.007 / 0.007 / 0.007 | 0.006 / 0.006 / 0.006 | 0.007 / 0.007 / 0.009 | 0.006 / 0.006 / 0.006 |
| Format 24 repetitions | 0.138 / 0.140 / 0.187 | 0.147 / 0.152 / 0.180 | 0.138 / 0.142 / 0.153 | 0.149 / 0.152 / 0.156 |

The reordered fixture alternates a list and its reverse. The 32 unrelated blocks stress repeated lookups. Neither test measures an entirely new vocabulary. Both versions made all six intended corrections. Batch 1 altered 9 of the 11 deliberately difficult negative examples; Batch 2 altered none. This is a regression set, not a speech recognition accuracy estimate. The extra 0.010–0.012 ms p95 for longer formatting is accepted to preserve internal capitals such as `iOS` and `GitHub`.

Ranking was rechecked separately with `bash Scripts/benchmark-latency.sh current`: 0.790 / 2.914 ms warm p95 at 1,000 / 5,000 terms, with both ordered candidate and hint digests unchanged. All 144 eligible harnesses passed in 284 s, as did lint and clean unsigned Debug. The field harness covers insertion decisions with simulated readbacks. A confirmed write is not repeated; an ambiguous result offers manual Copy. `DictationLatency` debug events time ranking, correction, final formatting, bookkeeping and delivery separately. A paste callback does not measure visible insertion. Live measurements still require separate approval.

## Phase 2 — implementation and reproduction

1. Prepare stable vocabulary features during recording on a background worker. Store only bounded, in-memory derivatives of existing terms. Reuse exact spelling and alias matches. Never cache user transcripts, current screen text, rankings, blocks or app-specific scores in this index. Fall back to normal matching for oversized or unprepared entries. Instant skips the repository and must not wait for preparation.
2. Check cancellation, enable/disable, edit, deletion, clearing, alias-specific blocks, capitalization, phrases, multilingual text and score ties. Compare the optimized path with the uncached path at a fixed time; check actual ordered output, not just result count. Compare prompt hints as well as recovery. Keep screen capture, cloud consent and personal indexing scopes unchanged.
3. Once approved, run `dictation-test`, `dictation-field-test`, lint, the eligible suite and clean unsigned Debug build. Run `bash Scripts/benchmark-latency.sh phase1` and `bash Scripts/benchmark-latency.sh current` serially on AC, reversing the order in a second pair. `phase1` uses `140df8c5`; `baseline` predates transcript-aware recovery and is **not** the speed comparison. Separate cold preparation plus first lookup from warm ranking. Check both 1,000 and 5,000 words and report any memory or cold-start penalty. Do not accept a warm speedup that silently reduces the vocabulary.
4. If ranking still misses budget, profile scoring versus sorting. Try a bounded best-400 selection using the same score and spelling tie-breaker. Never discard unmatched words solely because their transcript prefix is absent: screen and learned matches can outrank them. Keep the full-sort reference for parity checks.
5. Measure correction and delivery separately before changing recognition behavior. With explicitly approved recordings, compare word errors, names, technical vocabulary, false corrections and insertion latency by language and mode. No microphone, personal-index scans or external transcription for synthetic timing.

## Phase 4 — launcher

1. Split `LauncherOrder.ranked` timing into match evaluation, score/boost preparation and ordering. Replay the same mixed queries plus `ce` and `cedar` separately. In the stress fixture their medians were 24.232 ms and 3.934 ms; that difference does not identify which stage dominates.
2. If ordering dominates, compute the boosted floor across **all** matches first. Select only the best `limit` candidates, then order the winners with the existing comparator and original position. Benchmark against the full sort, including small lists where the existing sort may win. If matching dominates, profile repeated folding, keyword and alias matches instead. Do not add a typing debounce to hide slow work.
3. Compare complete ordered IDs against the full sort for limits 0, 1, 10, 200 and above list size. Include exact aliases, learned boosts, demotions, equal scores, non-finite inputs, non-Latin queries and backspacing. Test rapid arrows and Return against changing results; reject lost inputs or wrong activations.
4. Repeat the 100-query mixed workload at both fixture sizes. Validate warm opening, visible query latency, idle CPU and footprint separately in an isolated development session following R13. Keep the installed app and public release unchanged unless separately approved.
