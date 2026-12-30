# Dictation

Dictation is off by default. A user-selected global shortcut records from the chosen microphone,
transcribes locally (or via optional Groq / Deepgram cloud APIs), runs post-processing cleanup, and
sends the result through `TextInjector`. Local models in `DictationModel` include Parakeet (`Redux`,
`Ultra`, `CTC 110M`) and `Qwen 0.6B`, with automatic memory recommendation in
`DictationModel.recommended(forLanguage:physicalMemoryBytes:)` (`Redux` on `< 16 GB` Macs, `Ultra` on `16 GB+`). No model is bundled; Settings downloads
a pinned Core ML conversion on request.

Recognition uses Apple's Core ML and Accelerate, with no external ASR library. Each local model family
has its own adapter inside the bundled `szcast Dictation` helper, feeding the same audio-to-text pipeline
into `DictationCoordinator`. Parakeet variants declare their joint model, blank token and encoder
placement in `DictationModel`, alongside pinned download metadata. `Redux` defaults its encoder to
CPU/GPU to avoid multi-minute Neural Engine compilation of 2-bit weights, while `Ultra` uses CPU/Neural Engine.

## Invariants

- `AppCore` owns the model store and coordinator. The microphone session, panel and focused target
  belong only to `DictationCoordinator`; no recording starts merely by launching szcast or opening
  Settings.
- The enable switch is consent. It explains microphone and Accessibility access before enabling.
  Dictation preferences are excluded from full backup archives in `SettingsBackupCoverage` so
  importing a backup cannot arm a global recording shortcut (a subset of safe `dictation.*` keys
  is mirrored in `settings.json` via `SettingsFileKey`).
- Word Atlas → Context Intelligence defaults to Accurate. The context deadline starts at stop and
  overlaps recognition (300 ms, or 500 ms with OCR). Instant skips the wait, repository recovery
  and automatic AI polish. Explicit voice commands and transforms can still take time.
- Share spelling hints is off by default. Selecting a cloud speech provider does not turn it on.
  The setting applies to live speech, file transcription, meetings, media and external cleanup.
  It does not control sending audio, transcripts or text explicitly selected for a command.
  A rejected Accessibility snapshot cannot trigger OCR. Markdown content comes from eligible AIOS
  folders, the optional sanitized Obsidian mirror, or an explicitly selected read-only direct
  Obsidian vault (never auto-discovered; opened with read-only `O_NOFOLLOW` descriptor traversal and
  strict exclusions for `.obsidian/`, dotfiles, symlinks, credentials, excluded AIOS areas,
  dataless files, and files over 256 KiB or containing invalid UTF-8/NUL bytes).
- Microphone status appears in Permissions and the Dictation pane. Neither pane prompts on display;
  only a user action requests access, while revoked access is refreshed from macOS.
- `HotKeyAction.dictation` uses the shared recorder and conflict handling. Toggle mode accepts any
  binding; hold-to-talk accepts a Carbon chord or a single physical modifier, including Globe.
  Modifier holds begin after 250 ms alone and reserve their key across single and double taps.
  Another modifier, key or click cancels the hold without inserting text. Double taps require toggle.
- Carbon or the shared modifier monitor reports release to stop a held recording. Return finishes,
  Escape cancels. Opening a shortcut recorder cancels a held recording before pausing its shortcuts.
  A session token
  prevents a cancelled or superseded transcription from inserting text later.
- AI Chat's composer mic is always click-to-toggle into that field: `toggle(into:)` targets its
  `ComposerTextView` in process whatever has focus, `field` tells only that button it is running, and
  its transcript is inserted whatever the destination setting, never copied.
  Switching chats or closing the composer cancels only the session targeting that editor, including
  one started by a shortcut. The session token is checked again when queued insertion runs.
- The nonactivating panel preserves the target app. Text insertion reuses `TextInjector`, including
  its temporary clipboard ownership, focus, secure-input and protected-target checks. Copy-only
  writes the plain transcript without reading the caret; paste-and-copy writes the persistent copy
  after delivery or a failed insertion.
- The Liquid Glass capsule computes 21 fixed logarithmic frequency bands (32–5000 Hz) via a reused
  512-point Accelerate transform at up to 20 updates per second on the capture queue and renders 6
  bars inside `DictationPanelView`. Transcription replaces them with `DictationProcessingWave`
  (accent-tinted wave at up to 30 fps) paused whenever Reduce Motion is enabled or `Motion.isEnabled`
  is false. `DictationPillLayout` provides single-source widths (`84/116 pt` compact, `192/224/248 pt`
  standard, up to `360 pt` for previews/command mode) with `10 pt` symmetric horizontal padding and
  immediate `resizeForCurrentState` updates on hands-free lock/unlock (double-tap modifier), hover,
  silence/clamshell warnings, command-mode selection, and phase changes. Closing the panel releases
  its hosting view so no animation continues while hidden.
- Dictation fades the default output's software volume down by about 90% from shortcut press, or from
  the start cue when Play sounds is on, then restores
  it on completion, cancellation and normal quit. An unsupported output is left untouched, as is a
  volume the user changes during capture. Before each fade step, a bundle-ID Application Support
  file records the device UID, original volume and the values before and after that step.
  Relaunch restores the original device only if its volume still matches that record, including
  when Dictation is disabled. An unavailable device keeps its record for a later attempt; new ducking
  waits for that recovery. File writes run off-main and finish before the hardware changes.
- Play sounds is on by default. When on, macOS's `dt-begin.caf` plays on the microphone's first samples
  and `dt-confirm.caf` when recording stops (release, toggle, Return or the length limit); cancelling
  stays silent. These are internal resources in `AssistantServices.framework`, not bundled audio;
  their location is undocumented, and a missing sound is silently skipped without blocking dictation.
  A Bluetooth headset drops output while it switches to its microphone, sometimes after the first
  samples arrive, so with a Bluetooth microphone the start cue waits half a second more. With sounds
  on, for any microphone, ducking starts with the start cue instead of at the press, and never for a
  session cancelled meanwhile. On stop the volume is restored at once instead of faded, so the cue
  plays at full volume before the microphone closes and a headset switches back. Ducking is device-wide, so
  media at full volume can mask the start cue. Through speakers a cue can reach the recording; it is
  not removed.
- The microphone, waveform, permissions and insertion stay in szcast. Model loading, audio
  features and decoding run in `szcast Dictation` (`szcast Dev Dictation` in Debug), started
  only for transcription. Main-app state never retains Core ML models or imports the adapters.
  The helper is an embedded accessory app with no bundled icon, Dock item or windows.
- Core ML models live under this build's bundle-ID cache. Idle release defaults to 5 minutes on
  `<= 9 GB` Macs and 15 minutes on higher-memory Macs; persisted `.never` (`0`) is preserved across
  launches for both `dictationIdleRelease` and `dictationS1IdleRelease` (no Settings UI picker
  currently exposes idle release). Prewarming also loads optional `SileroVADProcessor` weights inside
  the helper when installed (`useVAD`/`vadDirectory` on `prewarmOnly` requests). Switching models
  reaps the old helper before loading the next; removing a loaded model stops its helper before
  deleting the directory and blocks new requests for that model meanwhile. Cancelling an active
  transcription, failed inference and normal quit stop the helper; late results cannot paste.
- Audio stays in memory: local dictation remains in a single contiguous buffer up to 120s
  (`DictationAudioChunks.contiguousLocalLimitSamples`), `DictationCoordinator.handlePauseBoundary`
  is a no-op so pauses never split sentences or duplicate overlap words, `DictationWire.maximumSamples`
  bounds helper calls to 20 minutes (while `allowLongCapture` permits up to 6 hours in capture), and
  `ParakeetRecognizer` carries `DecoderState` across its internal 15s windows. On `> 1.5s` clips,
  `DictationInferenceRunner` runs `DictationVADChunker.outerTrimSpan` to trim leading/trailing
  silence only (rescuing soft leading and trailing energy; never splitting mid-sentence on pauses).
  While pre-warming, `AudioCollector` keeps a `5_600`-sample (350 ms) `preRollRing` so opening
  syllables at shortcut press are retained unless `startMuted` is true.
  `DictationAudioChunks.conditionForTranscription(_:whisperMode:)` applies DC removal, an 80 Hz
  2nd-order high-pass biquad, optional +4.5 dB whisper shelf, 40 ms edge de-clicking and 5 ms cosine
  fades, stationary noise gating with preserved opening-frame masks (`preGateRMS`), active-speech
  65th-percentile RMS normalization (excluding silent frames so pauses do not skew leveling), soft
  peak limiting, and `trimSilence` (`320`-sample windows with `2_400`-sample leading/trailing padding).
  Pipes carry bounded JSON control messages and binary audio; dictation recordings are never sent to
  cloud servers unless a cloud transcription provider is selected. Cancelling while `capture.stop()`
  is awaiting rescues returned samples directly into History without pasting.
- Cleanup mode (`DictationCleanupMode`: **Fast (Rules Only)**, **Smart**, **Polish Every Time**)
  maps onto `dictationS1Enabled` and `dictationAlwaysPolish` in **Settings > Dictation**. On
  `<= 9 GB` Macs without an installed S1-mini GGUF, first launch defaults to **Fast (Rules Only)**
  (`dictationS1Enabled = false`); `DictationLlamaServerManager.startDaemon` never silently downloads
  the ~462 MB GGUF on launch or hotkey-down, surfacing an explicit download CTA with progress in
  Settings and Model Library instead. Local S1-mini launches with `--spec-type ngram-mod`, keeps the
  static system + control line + transcript prefix ahead of dynamic `[Vocabulary]` hints for KV
  cache reuse, strips `<|...|>` control tokens from both inputs and outputs, skips transcripts over
  150 words, uses `stop` tokens and tight `max_tokens` (`max(24, min(1024, Int(wc * 2.4) + 16))`),
  enforces a `3.5s` hard wall timeout with zero `forceRestart` retries, and falls straight back to
  rules-cleaned text (no 10s Apple AI cascade). `TranscriptAIService.polishLongTranscript` gates
  every edited chunk through `DictationS1Settings.isSafePolishEdit`, rejecting chatty refusals,
  truncations (<45%), non-Latin script switches, content dropping below 65% without explicit
  backtrack cues, and dropped opening sentences across pauses.
- Rules-first cleanup always runs `stripHallucinations` -> guarded `resolveBacktracks` (when
  `dictationDeterministicBacktracks` is enabled, default `true`, regardless of AI Polish) ->
  `collapseRepetitions` -> spoken emoji/punctuation -> `removeFillerWords` *before* LLM gating.
  `DictationTextFormatter` protects quoted/backticked spans, meta-mentions, `as literal`/`in quotes`,
  and grammar doubles (`had had`, `that that`), and `normalizeSentenceCapitalization` preserves
  `a.m.`, `p.m.`, and common title abbreviations. `needsLLMCleanup` in Smart mode triggers only on
  unresolved strong disfluency/repair cues or explicit list formatting (`>= 8` words).
- Deprecated `dictationLiveInsertion` and `dictationPasteMode` have been removed (no live
  pause-splitting loop runs during dictation, and paste delivery always posts all at once).
- An **Everyday English** (`common.json`) vocabulary pack ships enabled by default alongside `Tech`
  and `Brands` (seeded once for existing users without overwriting later opt-outs), fixing common
  everyday ASR misspellings, weekday/month typos (such as `Twesday` -> `Tuesday`), and safe
  unambiguous contractions. `DictationTextFormatter.resolveBacktracks` also merges sentences that
  start with an explicit unquoted restart cue (e.g. `Meet me at Tuesday. Sorry, I mean Wednesday.`)
  and matches close weekday misspellings.
- Model files download through a feature-private ephemeral session without a disk URL cache.
  Repositories and revisions are explicit in `DictationModel`; each download is staged and
  published only when all required files arrive, their sizes agree with the manifest and large-file
  SHA-256 checksums match. Settings shows combined byte counts and a percentage in a full-width
  progress row for the selected model. Download delegate callbacks report actual transferred bytes,
  with intermediate updates limited to one per 100 ms per file; each verified file reports its final
  count immediately. Progress observation stays in the download row. Switching
  selection leaves its download running in the background. Cancellation and
  normal quit remove staging files without publishing a partial model. A new download removes stale
  staging directories left by a crash or forced quit, without touching installed models or other files.
  A nonblocking file lock covers cleanup through publication, rejecting another download sharing
  the same cache root. Its empty lock file stays in place; macOS releases the lock on process exit.
- An installed Qwen model exposes a language hint; Auto leaves language detection to the model. Parakeet
  does not accept a language hint. Neither adapter exposes user vocabulary. Qwen prepares its fixed
  prompts and supported language hints once, then retains only the tokenizer's decoding tables
  and prepared tokens, not the BPE encoding rules.
- Files in `Model/` avoid AppKit and SwiftUI (`DictationAudioChunks` imports `Accelerate` alongside `Foundation`). Context-sensitive spaces and capitalization are a
  pure decision driven by text around the caret. Capitalization adapts by default and can be disabled
  without disabling contextual spaces; if an app does not expose that context through
  Accessibility, the plain transcript is inserted without guessing.

## Validation

`dictation-cue-test` checks system resource paths, playback ordering and missing sounds without audio output.
`dictation-field-test` checks composer switching and teardown, scoped cancellation, delayed insertion and
the order of sound cues against ducking
with synthetic capture and real AppKit editors, without recording audio or touching the shared clipboard.
`dictation-test` checks formatting and model options; `dictation-inference-test` checks score selection,
byte BPE, Fourier/mel features, listening bands and audio partitioning without downloading a model. `dictation-worker-test`
exercises framed IPC, worker reuse/switching, removal, cancellation and broken pipes with a fixture.
An in-process URLProtocol fixture checks byte progress before the first file completes, combined
progress and atomic installation for both families, including cancellation, stale staging cleanup
and competing downloads on shared or independent cache roots, without sockets or timed waits.
`dictation-volume-test` uses private files and injected audio controls to verify crash recovery
before and after fade steps, user volume changes, output switching, failed writes and rapid cancellation,
without changing the system volume or downloading a model.

Also exercise all installed local models, short and long recordings, downloads/removal, initial microphone
grant and denial, hold/toggle shortcuts, Return/Escape, output destinations, surrounding text with
capitalization adaptation on and off,
model switching and idle release/reload (including `.never` persistence). Check both processes in Activity Monitor, and validate
Debug and Release helper names, signatures and architecture slices. Model conversions and their
source licences must be reviewed before distribution; swapping one requires real-audio validation.

For reproducible real-model measurements, build Debug, install the models through Settings, then run:

```sh
./Scripts/benchmark-dictation.sh /path/to/sample.wav
```

The optional tool converts the supplied audio to mono 16 kHz and launches the built helper directly,
without using the microphone, clipboard or settings. It reports load and transcription times, sampled
helper `phys_footprint` in decimal MB and the recognized text, first with a fresh helper and then with
its model already loaded. macOS's file and Core ML caches remain untouched; a fresh helper is not a
cold disk-cache measurement. The 50 ms memory samples are not a guaranteed absolute peak.
Use the same audio, build configuration and otherwise idle machine for comparisons.

Optional arguments select a helper `.app`, model directory and one model's raw identifier instead of
all models. This tool is outside the deterministic suite and app targets; it neither downloads models
nor adds bundled resources.
