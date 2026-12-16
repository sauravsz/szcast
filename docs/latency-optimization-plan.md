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

Verification: both focused dictation tests, all 144 eligible harnesses, lint, clean unsigned Debug build and diff checks passed. No live recording, provider calls, signed installation or release. Next: measure correction and delivery separately. Launcher changes are still planned.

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
