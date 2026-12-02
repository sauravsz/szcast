<h1 align="center">
  <a href="https://szcast.vercel.app"><img src="docs/images/icon.png" alt="szcast app icon" width="128" height="128"></a><br>
  szcast 2.0
</h1>

<p align="center">
  A native macOS command launcher, offline Core ML dictation engine, Flow meeting notetaker, local AI workspace, hardware display calibrator, and system utility suite built in Swift 6.
</p>

<p align="center">
  <a href="https://szcast.vercel.app"><strong>Website</strong></a> ·
  <a href="https://github.com/sauravsz/szcast/releases"><strong>Releases</strong></a> ·
  <a href="docs/"><strong>Docs</strong></a> ·
  <a href="https://github.com/sauravsz/szcast/issues"><strong>Issues</strong></a>
</p>

<p align="center">
  <a href="https://github.com/sauravsz/szcast/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/release/sauravsz/szcast.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;label=RELEASE&amp;logo=lu:Tag&amp;valueColor=60A5FA" /><img alt="Latest release" src="https://shieldcn.dev/github/release/sauravsz/szcast.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;label=RELEASE&amp;logo=lu:Tag&amp;valueColor=2563EB" /></picture></a>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=apple" /><img alt="macOS 26 or later" src="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=apple" /></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=swift&amp;valueColor=FB923C" /><img alt="Swift 6" src="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=swift&amp;valueColor=EA580C" /></picture>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=lu:Scale" /><img alt="License: AGPL-3.0" src="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=lu:Scale" /></picture></a>
</p>

<p align="center">
  <img src="docs/screenshot.png" alt="szcast command palette launcher" width="840">
</p>

## Overview

**szcast 2.0** combines a keyboard-first macOS launcher and Raycast extension host with an entire suite of built-in native subsystems engineered specifically for szcast: an Apple Silicon offline dictation stack with WPM analytics and Indic models, an isolated Flow meeting notetaker, a 3-tab Model Library, an Agent-capable AI Chat workspace with automatic selection capture, real-time Mach/IOKit hardware stats, CoreGraphics gamma LUT calibration, Touch ID KeePassXC access, offline 2FA, and an editorial Settings system.

All storage stays local (SQLite FTS5 databases, encrypted device-bound secrets, and plain Markdown/JSON) with zero telemetry and zero Electron.

## Quick Install

Download **`szcast-2.0.0.dmg`** from [Releases](https://github.com/sauravsz/szcast/releases/tag/v2.0.0) (or build `2.0.0` directly from source below), mount it, and move **szcast** to `/Applications`.

```bash
xattr -cr /Applications/szcast.app
open /Applications/szcast.app
```

---

## What Is Exclusive to szcast 2.0

| Area | Exclusive szcast Capabilities |
|---|---|
| **Settings & Design System** | Adaptive Settings and modal redesign (`DashboardPalette`), dedicated **Appearance** tab under Core Features where all 6 presets (`szcast Dark`, `OLED Black`, `Nordic Slate`, `Warm Espresso`, `Studio Dark`, `fun us` — *"the always inspired theme"*) dynamically theme both the launcher and every Settings pane/modal (with automatic Light Appearance switching for the 4 adaptive presets and high-contrast OLED controls), optional bundled **Plus Jakarta Sans** font (`Settings font`, `Custom font`, `Chat font`), **Launch szcast** hotkey at top of **Commands**, consolidated **General** (`Fallbacks`, `Navigation`, `Permissions`), and Extended Features toggle hub |
| **Dictation & Speech Analytics** | `Dictation Intelligence` analytics dashboard (WPM pace, time saved, fillers purged, neural polish counts, 14-day cadence, per-app breakdown, CSV/Markdown report), `Dictation Health Inspector`, **8 GB M1 tuning** (`20 ms` vDSP silence trimming, deferred `llama-server` launch, 5-min idle release, bounded KV cache), deterministic self-repairs, **Audio Intelligence** (`Silero VAD v6` + Speaker Diarization), Indic Core ML (`SraVaani 1.0`, `Hinglish Apex`, `Banglish Apex`), and Avro phonetic Romanization |
| **Meeting Notetaker & CLI** | Isolated Flow-style workspace (`Past notes`, `Media & URLs`, `Templates`, `Ask All`), CoreAudio live call detection (`Zoom`, `Meet`, `Teams`, `FaceTime`, browsers), dual-track mic + system audio capture, `My Thoughts` scratchpad blending (`Strict`, `Balanced`, `Comprehensive`), clickable `[MM:SS]` audio seek links, 8-format export (`.txt`, `.md`, `.srt`, `.vtt`, `.json`, `.dapt`, `.pdf`, `.docx`), and companion `szcast-cli` |
| **Model Library & Routing** | Unified 3-tab library: **Voice** (7 Core ML engines + compact **Groq · Whisper Large v3** & **Deepgram · nova-3** cards with modal API key setup + `Hyper+P` switcher), **Text Models** (6 local GGUF models with mirror fallback + clean mirrored BYOK cards with editable display names), and **BYOK & Routing** (OpenAI, Gemini, Groq, local Ollama discovery & `/api/pull`, Custom OpenAI-Compatible) with independent routing dropdowns for **Default AI**, **Quick Actions**, and **Dictation Cleanup** |
| **AI Chat, Agents & Emoji AI** | Automatic external `Selected Text` capture across Launcher, Quick AI, and AI Chat; Native **Agent Mode** (`Read`, `Write`, `Edit`, `Bash`, `ListFiles`, `AskUserQuestion`, `spawn_subagent`); **AI-backed Emoji Search** (`Tab` / `AI ⇥` anytime or automatic fallback using your selected AI model); interactive `WKWebView` **Artifact Previews** (`html`, `svg`, `mermaid`) & `:::collapsible` blocks; 6 **Web Search** providers (`DuckDuckGo` default, `Brave`, `Tavily`, `Exa`, `Jina`, `Ollama`); `@{{variable}}` prompts, 9 presets, `szcast://chat` links, and FTS5 search (`⌘⇧F`) |
| **Extended Power Utilities** | **Display Tweaks** (hardware gamma LUT calibration, optical test strips, `.gammaset` import), **System Stats** (Mach/IOKit CPU/RAM/Disk/Battery/Network telemetry & menu bar monitors), **KeeSZ** (KeePassXC vault with Touch ID unlock & Recycle Bin exclusion), **Ente Auth** (RFC 6238/4226 TOTP 2FA), **DuckDuckGo Email** (`@duck.com` aliases), **Clean Keyboard Mode**, **Focus Timer**, **Screen OCR & QR Scanner**, **Flights**, **Travel**, **Weather**, and **Hardware Controls** |
| **Security & Launcher Polish** | Device-bound **SealedSecretVault** (`CryptoKit.AES.GCM` + `HKDF<SHA256>`) for zero-prompt Keychain behavior on self-signed builds, **3-level Snippet Folders** (`.szcast-folder.json`) + full-body search, and **In-Palette Searchable Open With** (`⌘K` / `⌘O`) |

---

## Design System, Settings & Typography

Every Settings pane, editor modal, and dashboard card in **szcast 2.0** uses calibrated `DashboardPalette` surfaces, hairline dividers, an A–Z 4-section sidebar (`AI`, `Core Features`, `Extended Features`, `Systems & About`), and full preset-driven theming across dark and light modes.

- **Dedicated Appearance & Full-Settings Theme Presets**: Switch seamlessly between `szcast Dark`, `OLED Black`, `Nordic Slate`, `Warm Espresso`, `Studio Dark`, and `fun us` (*"the always inspired theme"* — `#141416` warm charcoal chrome, `#FF385C` highlights, and dark search orb) from **Appearance** under **Core Features**. Each preset styles both the launcher and the entire Settings window (with automatic Light Appearance switching and dark-contrasted accents on `szcast Dark`, `OLED Black`, `Nordic Slate`, and `Warm Espresso`, while `Studio Dark` and `fun us` stay dark-calibrated).
- **Consolidated General & Commands**: **Fallbacks**, **Navigation**, and **Permissions** live together inside **General**, while the **Launch szcast** global hotkey sits right at the top of **Commands**.
- **Optional Bundled Plus Jakarta Sans**: **System Default (SF Pro)** remains the default typography; optionally switch **Settings font**, **Custom font**, or **AI Chat font** to the bundled variable **Plus Jakarta Sans** typeface with live preview.
- **Zero-Prompt Sealed Secret Vault**: On self-signed builds without an Apple Team ID, API tokens and credentials are stored in a device-bound `CryptoKit.AES.GCM` sealed vault (`0600` POSIX permissions, backup-excluded) instead of triggering repeated macOS Keychain prompts after rebuilds.
- **Extended Features Hub**: Enable or keep dormant built-in modules (`Apple Shortcuts`, `Calendar`, `Clean Keyboard`, `Display Tweaks`, `DuckDuckGo Email`, `Ente Auth`, `KeeSZ`, `System Stats`) from one card grid.

<p align="center">
  <img src="docs/images/appearance.png" alt="Appearance settings with 6 full-Settings palette presets including fun us and Studio Dark, typography controls, and live preview" width="415">
  <img src="docs/images/general.png" alt="Consolidated General settings combining Startup, Hyper Key, Fallbacks, Navigation, and Permissions" width="415">
</p>

<p align="center">
  <img src="docs/images/commands.png" alt="Commands settings with Launch szcast global shortcut at the top above Enable Commands" width="415">
  <img src="docs/images/extended-features.png" alt="Extended Features toggle grid for Clean Keyboard, Display Tweaks, DuckDuckGo Email, Ente Auth, KeeSZ, and System Stats" width="415">
</p>

<p align="center">
  <img src="docs/images/changelog.png" alt="In-app Changelog v2.0.0 view" width="840">
</p>

---

## Dictation & Speech Intelligence

### Dictation Intelligence Dashboard

Track speaking speed (`WPM` vs 45 WPM baseline), time saved, fillers purged, punctuation corrections, neural polish counts, 14-day cadence bars, per-app word distribution, and recent normalizations directly in **Dictation → Insights**.

<p align="center">
  <img src="docs/images/dictation-insights.png" alt="Dictation Intelligence dashboard showing WPM, neural edits, cadence chart, and app breakdown" width="840">
</p>

### M1-Tuned Offline Pipeline, Health Inspector & Audio Intelligence

- **Health Inspector & Input Controls**: Live readiness checks for Microphone permission, Accessibility direct paste, hotkeys (`Fn`/Globe or custom chords), active speech & AI engines, and `"Last Take Telemetry & Diagnostics"` RTF inspection, plus **Hold-to-talk / double-tap hands-free**, **Whisper mode**, **350 ms instant mic pre-roll**, **Voice isolation & echo cancellation**, and automatic pause in password / Secure Input fields.
- **Apple Silicon Efficiency**: `20 ms` vDSP silence trimming skips empty recordings before inference; deferred `llama-server` startup, configurable idle unload (5-minute default), bounded Metal KV cache, and zero SwiftPM runtime overhead keep RAM lean even on 8 GB M1 Macs.
- **Deterministic & Neural Formatting**: Automatic spoken emoji & punctuation conversion, filler-word purge, stutter collapse and mid-sentence self-repair (`"scratch that"`, `"no wait"`), cursor-aware smart insertion, per-app writing tone, inline **Command mode** voice edits on highlighted text, auto-learned spelling corrections, code casing & `[[wikilinks]]` syntax, `5` bundled domain vocabulary packs (`brands`, `legal`, `medical`, `names`, `tech`), and **Audio Intelligence** (**Silero VAD v6** and **Speaker Diarization**).

<p align="center">
  <img src="docs/images/dictation-general.png" alt="Dictation General settings and Health Inspector" width="415">
  <img src="docs/images/dictation-formatting.png" alt="Dictation Format and AI rules" width="415">
</p>

---

## Meeting Notetaker & Companion CLI

- **Isolated Flow Workspace**: Separate tabs for **Past notes**, **Media & URLs**, **Templates**, and **Ask All** keep multi-speaker meeting records cleanly isolated from short voice dictations.
- **Dual-Track Capture & Live Call Detection**: Automatically detects active calls (`Zoom`, `Google Meet`, `Microsoft Teams`, `FaceTime`, browsers), records microphone + system audio simultaneously via CoreAudio process capture, and clusters speakers locally.
- **My Thoughts & Structured Summaries**: Pair live personal notes (`My Thoughts`) with transcript blending (`Strict`, `Balanced`, or `Comprehensive` AI autonomy), built-in templates (**Executive Brief**, **1-on-1 Check-in**, **Daily Standup**, **Sales & Discovery**, **Engineering & Design Review**, plus custom templates), clickable `[MM:SS]` audio seek links, cross-meeting FTS5 **Ask All**, and 8 export formats (`.txt`, `.md`, `.srt`, `.vtt`, `.json`, `.dapt`, `.pdf`, `.docx`).
- **`szcast-cli`**: Embedded CLI (`szcast.app/Contents/Helpers/szcast-cli`) for terminal file/URL transcription, podcast search, model downloads, history queries, and exports.

<p align="center">
  <img src="docs/images/notetaker-templates.png" alt="Meeting Notetaker Flow interface showing Upcoming capture, Templates, and AI Autonomy" width="840">
</p>

---

## Model Library & Provider Routing

A three-tab library centralizes local Core ML voice models, local `.gguf` text models, local Ollama discovery, and BYOK cloud providers:

- **Voice (7 Local Core ML + 2 Cloud)**: Switch cleanly between `Parakeet · Ultra` (632 MB), `Parakeet · Redux` (220 MB), `Parakeet · CTC 110M (Tiny)` (102 MB), `Qwen · 0.6B` (30 languages + 22 dialects), `SraVaani · 1.0 (Indic TDT)` (893 MB), `Hinglish Apex` (Whisper Large-v3-Turbo phonetic Hinglish), and `Banglish Apex` (Canary-1B phonetic Banglish via Avro rules) — or route via compact **Groq · Whisper Large v3** / **Deepgram · nova-3** cards with modal API key setup on click. Press `Hyper+P` anywhere to switch active models via floating HUD.
- **Text Models (BYOK + Local GGUF)**: Any configured BYOK text model is automatically mirrored cleanly alongside `6` downloadable/importable local `.gguf` models (`S1-mini 1.0`, `SmolLM2 360M Instruct`, `Qwen 2.5 0.5B Instruct`, `Qwen 3 0.6B`, `Llama 3.2 1B Instruct`, `Gemma 3 1B IT`) with HuggingFace commit-pinned mirrors and editable custom BYOK display names that keep API model IDs intact.
- **BYOK & Routing**: Built-in presets for **OpenAI**, **Gemini**, **Groq**, **Ollama** (`localhost:11434` model discovery & `/api/pull`), and **Custom OpenAI-Compatible** endpoints, with independent model & reasoning-effort dropdowns for **Default AI**, **Quick Actions**, and **Dictation Cleanup**.

<p align="center">
  <img src="docs/images/model-library-voice.png" alt="Model Library Voice tab with local Core ML and cloud speech engines" width="840">
</p>

<p align="center">
  <img src="docs/images/model-library-text.png" alt="Model Library Text Models tab with mirrored BYOK models and local GGUF cards" width="415">
  <img src="docs/images/model-library-byok.png" alt="Model Library BYOK and Routing tab with provider presets and independent model dropdowns" width="415">
</p>

---

## AI Workspace, Agent Mode & Quick Actions

### AI Chat, Selection Capture, Artifacts & Agents

- **Automatic Selected Text Capture**: Highlights in your active external app are captured automatically right before **Quick AI**, **Launcher**, or **AI Chat** (`⌘J` handoff included) takes focus via non-activating Accessibility reads and safe pasteboard fallback, staging as a removable context pill without modifying your chat title.
- **Native Agent Mode & MCP**: Per-chat **Agent Mode** exposes sandboxed `Read`, `Write`, `Edit`, `Bash`, `ListFiles`, `AskUserQuestion`, and `spawn_subagent` tools scoped to a chosen Work Folder (with KeePassXC/Ente Auth path guards, `.agents/skills` / `~/.claude/skills` preloading, `@file` mentions, and opt-in `MEMORY.md` loading), plus **MCP** servers (`stdio`/HTTP) and local CLI routes (**Codex**, **Claude**, **Grok**, **OpenCode**, **Cursor**).
- **Web Grounding & Artifact Previews**: Search the web using **DuckDuckGo** (zero-key default), **Brave Search**, **Tavily**, **Exa**, **Jina**, or **Ollama Web Search** with inline `excluding` and `max N results` constraints; render interactive `html`, `svg`, and `mermaid` code blocks in a sandboxed `WKWebView` **Artifact Preview** (`⌘⇧F` full-text SQLite FTS5 search across conversations, `:::collapsible` blocks, and on-device **Apple Intelligence** support).
- **Presets & `@{{variable}}` Prompts**: 9 built-in assistant presets plus custom `@` prompts with `@{{TODAY}}`, `@{{var|default}}`, URL auto-fetch, `Reset to Assistant`, and parameterized `szcast://chat` deep links.

<p align="center">
  <img src="docs/images/ai-settings.png" alt="AI Settings with model selection, commands, and web search" width="415">
  <img src="docs/images/ai-presets.png" alt="AI Presets and Prompts management cards" width="415">
</p>

### Standalone AI Chat & Quick Actions

- **Quick Actions**: Select text in any app to run 19 built-in or custom AI transforms (**Fix Grammar**, **Improve Writing**, **Make Shorter/Longer**, **Simplify**, **Change Tone**, **Translate**, **Summarize**, **Explain**, **Find Action Items**) in **Preview** or direct **Replace** mode.

<p align="center">
  <img src="docs/images/ai-chat.png" alt="Standalone AI Chat window with presets, prompts, and model controls" width="415">
  <img src="docs/images/quick-actions.png" alt="Quick Actions list with hotkeys and Preview/Replace modes" width="415">
</p>

---

## Hardware, Telemetry & Security Utilities (Exclusive Modules)

- **Display Tweaks**: Per-display CoreGraphics hardware LUT gamma calibration (`Black`, `Middle`, `White` luminance and independent RGB curves), live optical contrast bars, interactive transfer curve graph, built-in contrast presets, and `.gammaset` import.
- **System Stats**: Pure Mach and IOKit hardware telemetry tracking CPU per-core load, memory pressure (`active`, `wired`, `compressed`, `swap`), disk capacity, battery health, and network throughput (stacked Upload above Download) with modular menu bar monitors.
- **KeeSZ (KeePassXC Vault)**: Fast password, username, URL, and TOTP lookup with **Touch ID unlock** (`LocalAuthentication`), `⌘C` / `⌘B` / `⌘U` / `⌘T` shortcuts, automatic window focus resumption, and Recycle Bin exclusion.
- **Ente Auth & DuckDuckGo Email**: Offline/synced RFC 6238/4226 TOTP codes (`Hyper + T`) with expiration countdowns, plus instant `@duck.com` private forwarding aliases (`Hyper + D`).
- **Clean Keyboard, Screen OCR & Focus**: Low-level `CGEventTap` keyboard lock HUD for cleaning (`Clean Keyboard`), crosshair Vision text OCR & QR code scanner to clipboard (`Screen Capture`), **Focus Timer** Pomodoro cycles with non-blocking menu bar countdown & sensory audio cues, **Flights** tracker, **Travel** time conversions, **Weather**, and **Audio / Display Brightness** hardware controls.

<p align="center">
  <img src="docs/images/display-tweaks.png" alt="Display Tweaks hardware gamma LUT calibration and optical reference stage" width="415">
  <img src="docs/images/stats.png" alt="System Stats telemetry modules and menu bar toggles" width="415">
</p>

---

## Launcher, Clipboard, Snippets, Extensions & Window Rooms

- **Command Palette & File Search**: Out-of-process `getattrlistbulk` + FSEvents disk index (`FileIndexHelper`), live **Quick Look** (`⌘Y`), and an **in-palette searchable Open With picker** (`⌘K` / `⌘O`) showing LaunchServices recommended & default apps.
- **Window Management & Project Rooms**: Keyboard halves, thirds (vertical stacking on portrait displays), quarters, custom sizes, multi-display **Window Layouts**, and switchable project **Rooms** (`WindowManagement`).
- **Clipboard & Snippets**: SQLite FTS5 clipboard history (text, images, links, files, syntax highlighting, color swatches, OCR search, sequential paste) and **3-level Snippet Folders** (`.szcast-folder.json`) with folder keyword prefixes and dynamic placeholders.
- **Raycast Extension Compatibility**: Embedded JavaScriptCore runtime (`@raycast/api`) running on a dedicated 8 MB stack execution queue with bundle/manifest caching, **Store browser**, **GitHub URL builder**, and `.rayconfig` AES-256-GCM import.
- **AI Emoji Search, Notes & Calculators**: Emoji/symbol picker enhanced with **AI-backed search** via your configured `AI → Model` (`Tab` / `AI ⇥` on demand or automatic fallback when local hits are sparse, blended cleanly into the unified Results grid), `⌘E` custom keywords, inline `:` autocomplete, and zoomable grids; plain `.md` TextKit 2 Notes; inline calculator, unit/date/timezone math, and live fiat + crypto currency conversions.

<p align="center">
  <img src="docs/images/window-management.png" alt="Window Management settings with layouts, rooms, and tiling options" width="415">
  <img src="docs/images/extensions.png" alt="Extensions Settings showing Store, GitHub URL builder, Raycast .rayconfig Import, and installed extensions" width="415">
</p>

<p align="center">
  <img src="docs/images/emoji-picker.png" alt="Searchable Emoji and Symbols picker with AI search toggle (AI ⇥) and blended Results grid" width="600">
</p>

---

## Architecture & Building from Source

- **Language**: Swift 6 (Strict Concurrency)
- **UI**: Native AppKit + SwiftUI (`DashboardPalette` & `Theme`)
- **Storage**: Local SQLite + FTS5 indexes, device-bound sealed secrets / Keychain, Markdown Notes, and JSON backup (`szcast://` deep links)

Requires **macOS 26+** and **Xcode 27+**:

```bash
git clone https://github.com/sauravsz/szcast.git
cd szcast
xcodebuild -project szcast.xcodeproj -scheme Szcast -configuration Debug build
./Scripts/run-tests.sh
```

To build a locally signed Release `.app` and `.dmg` (`Szcast Self-Signed`):

```bash
./Scripts/build-dmg.sh
```

---

## Acknowledgements

szcast builds on and draws inspiration from several open-source projects:

- **[Tinycast](https://github.com/abue-ammar/tinycast)** (`AGPL-3.0`): Foundational native Swift/AppKit command launcher and Raycast extension runtime architecture.
- **[EnviousWispr](https://github.com/saurabhav88/EnviousWispr)**: Offline dictation pipeline design, local S1 normalization architecture, domain vocabulary packs, and audio ducking patterns.
- **[MacParakeet](https://github.com/moona3k/macparakeet)**: Dual-track meeting audio capture, SQLite + FTS5 transcript storage, Silero VAD, speaker diarization, and Indic Core ML integration patterns.
- **[Rooms](https://github.com/saragordic/rooms)** (`MIT`): Window room models, layout grid engines, parking ledger, and animated room preview.
- **[fsearch](https://github.com/noahdunnagan/fsearch)** (`MIT`): `getattrlistbulk` crawl, FSEvents incremental index overlay, and out-of-process file indexer architecture.
- **[Stats](https://github.com/exelban/stats)**: Native Mach/IOKit hardware telemetry monitor design for CPU, memory, disk, battery, and network metrics.
- **[FreeDisplay](https://github.com/huberdf/FreeDisplay)** & **[gamma-control](https://github.com/Qiueyed/gamma-control)**: CoreGraphics display management and hardware LUT transfer curve calibration.
- **[Raycast](https://raycast.com) & [Raycast Extensions](https://github.com/raycast/extensions)**: Extension runtime model (`@raycast/api`) and community workflows inspiring built-in **Ente Auth**, **DuckDuckGo Email**, **Clean Keyboard**, and **KeePassXC** modules.
- **[Avro Keyboard](https://github.com/omicronlab/avro-pad)**: Phonetic Bengali (Banglish) transliteration rules.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** & **[Plus Jakarta Sans](https://github.com/tokotype/PlusJakartaSans)**: Bundled local GGUF inference server (`llama-server`) and optional OFL 1.1 variable UI typeface.

Detailed third-party notices, model download attributions (Parakeet, FluidInference, Qwen3-ASR, SraVaani, Hinglish/Banglish), icon credits (Simple Icons, Lobe Icons, OpenCode), and complete MIT, Apache 2.0, and SIL OFL 1.1 license texts live in [NOTICE.md](NOTICE.md).

## License

**szcast** is licensed under the [GNU AGPL v3](LICENSE). Third-party licenses and notices are documented in [NOTICE.md](NOTICE.md).
