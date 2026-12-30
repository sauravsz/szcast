---
title: Cleanup Modes & Dictionary
description: Rules-first instant cleanup, Fast/Smart/Polish modes, Everyday English fixes, and Word Atlas.
---

After speech recognition finishes, szcast cleans the transcript in two stages: fast deterministic rules first (under a millisecond), followed optionally by a language model when needed.

## Cleanup Modes

Choose your mode in **Settings > Dictation > Cleanup mode**:

| Mode | Speed & Memory | How it works |
| --- | --- | --- |
| **Fast (Rules Only)** | Instant, 0 MB LLM RAM | Runs deterministic rules and vocabulary packs only. Default on Macs with 9 GB RAM or less when S1-mini is not downloaded. |
| **Smart** | Instant on clean speech | Runs deterministic rules first, then invokes the cleanup model only on unresolved disfluencies, explicit restart cues, or list formatting (`>= 8` words). |
| **Polish Every Time** | Runs cleanup model every time | Passes every dictation under 150 words through your selected cleanup model. |

## Explicit S1-mini Downloads & Timeout Protection

- szcast **never silently downloads** the ~462 MB S1-mini model on launch or hotkey press. If you select **Smart** or **Polish Every Time** with local S1-mini before it is installed, Settings shows an explicit **Download** button with progress and cancel controls, and dictation stays on **Fast** rules until installed.
- Local S1-mini runs with `--spec-type ngram-mod`, keeps the static prompt prefix and transcript ahead of dynamic `[Vocabulary]` hints for KV cache reuse, caps output tokens tightly, strips leaked `<|...|>` control tokens, skips transcripts over 150 words, and enforces a **3.5-second hard timeout** with zero server restarts. If S1 truncates, hangs, or fails, szcast falls straight back to your rules-cleaned text without stalling on a 10-second Apple AI retry.

## Rules-First Self-Repairs

Regardless of Cleanup mode, szcast applies deterministic rules before any LLM check:

- **Self-corrections:** Handles inline and cross-sentence restarts such as `"Meet me at Tuesday. Sorry, I mean Wednesday before 5 p.m. today."` and `"Let us ship Monday. Actually, make that Thursday."`, including close weekday typos such as `"Twesday"`.
- **Protected spans:** Quoted/backticked spans, meta-mentions (`mention`, `literal`, `phrase`, `words`, `quoted`, `typed`), `as literal` / `in quotes`, and grammar doubles (`had had`, `that that`) are left untouched.
- **Abbreviations & casing:** Recognizes `a.m.`, `p.m.`, `e.g.`, `i.e.`, `vs.`, `etc.`, `dr.`, `mr.`, `mrs.`, `ms.`, `prof.`, `st.`, `jr.`, and `sr.` so `"before 5 p.m. today."` stays lowercase.

## Everyday English Dictionary & Vocabulary Packs

Manage built-in word packs in **Settings > Dictation > Vocabulary**:

- **Everyday English** (on by default, 154 fixes): unambiguous everyday ASR misspellings, weekday and month typos (`Twesday` -> `Tuesday`, `Wensday` -> `Wednesday`, `Febuary` -> `February`), and safe contractions (`dont` -> `don't`, `recieve` -> `receive`, `definatly` -> `definitely`, `shedule` -> `schedule`). Ambiguous words that collide with real English words are excluded.
- **Tech** (on by default, 76 fixes) and **Brands** (on by default, 106 fixes).
- **Optional packs:** **AI & ML**, **MBA & Finance**, **Medical**, **Legal**, and **Names**.

If you disable **Everyday English**, szcast respects your choice and does not re-enable it on later launches. You can also add custom words, aliases, CSV imports, and blocked words in the same pane.
