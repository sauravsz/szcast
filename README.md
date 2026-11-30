<h1 align="center">
  <a href="https://szcast.vercel.app"><img src="docs/images/icon.png" alt="szcast app icon" width="128" height="128"></a><br>
  szcast
</h1>

<p align="center">
  A native macOS command launcher, offline speech-to-text dictation engine, AI workspace, meeting notetaker, and system utility suite built in Swift.
</p>

<p align="center">
  <a href="https://szcast.vercel.app"><strong>Website</strong></a> ·
  <a href="https://github.com/sauravsz/szcast/releases/latest"><strong>Download</strong></a> ·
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

**szcast** brings application launching, file search, clipboard history, offline Core ML dictation, AI chat and quick actions, meeting transcription, window tiling, hardware display calibration, and resource monitoring together in one native AppKit + SwiftUI app with local storage and zero telemetry.

## Quick Install

Download the latest `.dmg` from [Releases](https://github.com/sauravsz/szcast/releases/latest), mount it, and move **szcast** to `/Applications`.

```bash
xattr -cr /Applications/szcast.app
open /Applications/szcast.app
```

---

## Dictation & Speech Intelligence

### Dictation Intelligence Dashboard

Track speaking speed (`WPM`), time saved compared to typing, filler words removed, punctuation edits, neural polish counts, 14-day speaking cadence, per-app word distribution, and recent transcriptions directly inside **Dictation → Insights**.

<p align="center">
  <img src="docs/images/dictation-insights.png" alt="Dictation Intelligence dashboard showing WPM, neural edits, cadence chart, and app breakdown" width="840">
</p>

### Recording Controls, Formatting & AI Polish

- **Health Inspector & Input Controls**: Built-in readiness checks for Microphone permission, Accessibility direct paste, hotkeys (`Fn`/Globe or custom shortcuts), and active speech engine, plus **Hold-to-talk / double-tap hands-free**, **Whisper mode**, **350 ms instant mic pre-roll**, **Voice isolation & echo cancellation**, **vDSP silence trimming**, and automatic pause in password/Secure Input fields.
- **Formatting & Voice Commands**: Automatic spoken emoji & punctuation conversion, filler-word and stutter self-repair removal, cursor-aware smart insertion, per-app writing tone, inline **Command mode** voice edits on highlighted text, auto-learned vocabulary corrections, code casing & Markdown syntax formatting, and **Audio Intelligence** (**Silero VAD v6** and **Speaker Diarization**).

<p align="center">
  <img src="docs/images/dictation-general.png" alt="Dictation General settings and Health Inspector" width="415">
  <img src="docs/images/dictation-formatting.png" alt="Dictation Formatting, voice rules, and AI Polish settings" width="415">
</p>

---

## Model Library & Provider Routing

A unified three-tab library manages on-device voice engines, downloadable local GGUF text models, local **Ollama** discovery, and cloud API keys.

### Voice Engines

Switch cleanly between 7 local Core ML models (`Parakeet · Ultra`, `Parakeet · Redux`, `Parakeet · CTC 110M (Tiny)`, `Qwen · 0.6B`, `SraVaani · 1.0 (Indic TDT)` for 65+ Indian languages, and `Specialized · Hinglish Apex` / `Banglish Flex` phonetic Romanization models) or cloud speech providers (`Groq · Whisper Large v3` and `Deepgram · nova-3`). Hold-to-switch launcher HUD (`Hyper+P` / `⌘1..0`) switches active engines from anywhere.

<p align="center">
  <img src="docs/images/model-library-voice.png" alt="Model Library Voice tab with local Core ML and cloud voice engines" width="840">
</p>

### Local Text Models & BYOK Routing

- **Text Models (BYOK & Local GGUF)**: Any text model added via BYOK is automatically listed alongside the 6 downloadable/importable local `.gguf` models (`S1-mini 1.0`, `SmolLM2 360M Instruct`, `Qwen 2.5 0.5B Instruct`, `Qwen 3 0.6B`, `Llama 3.2 1B Instruct`, `Gemma 3 1B IT`), with separate routing dropdowns for Default AI, Quick Actions, and Dictation Cleanup.
- **BYOK & Routing**: Built-in provider presets for **OpenAI**, **Gemini**, **Groq**, **Ollama** (local model discovery and pulls), and **Custom OpenAI-Compatible** endpoints, with live model catalogs, default model & reasoning-effort routing, and Quick Actions model overrides.

<p align="center">
  <img src="docs/images/model-library-text.png" alt="Model Library Text Models tab showing local GGUF text models" width="415">
  <img src="docs/images/model-library-byok.png" alt="Model Library BYOK and Routing tab showing provider presets and model routing" width="415">
</p>

---

## AI Workspace, Chat, Presets & Quick Actions

### AI Settings & Presets

- **Centralized Routing & Commands**: Toggle AI on/off, select your default model and reasoning effort, bind global hotkeys to **Quick AI**, **AI Chat**, and **Ask AI About Screen Area**, enable **Web Search** citations (**Tavily**, **Exa**, or **Jina**), or opt into on-device **Apple Intelligence**.
- **Presets & Reusable Prompts**: Configure assistant personas (**Software Engineer**, **Marketing Copywriter**, **UX Copywriter**, **Slack/Email Reply**, custom presets) and reusable `@` prompts with `@{{var}}` placeholders and `szcast://chat` deep links.
- **Agent Mode & MCP**: Connect **MCP** servers (`stdio` / HTTP) and local CLIs (**Codex**, **Claude**, **Grok**, **OpenCode**, **Cursor**) for tool-assisted workflows.

<p align="center">
  <img src="docs/images/ai-settings.png" alt="AI Settings showing model selection, commands, and web search" width="415">
  <img src="docs/images/ai-presets.png" alt="AI Presets and Prompts management cards" width="415">
</p>

### Standalone AI Chat & Quick Actions

- **AI Chat Workspace**: Persistent SQLite chat history, inline model & reasoning switcher, Preset and `@Prompt` menus, file/image drag-and-drop, automatic selected-text attachment, voice input, Find in Chat, and customizable chat & code fonts.
- **Quick Actions**: Select text in any macOS app and trigger built-in or custom transforms (**Fix Grammar**, **Improve Writing**, **Make Shorter/Longer**, **Simplify**, **Change Tone**, **Translate**, **Summarize**, **Explain**, **Find Action Items**) in **Preview** or direct **Replace** mode.

<p align="center">
  <img src="docs/images/ai-chat.png" alt="Standalone AI Chat window with preset, prompt, and model controls" width="415">
  <img src="docs/images/quick-actions.png" alt="Quick Actions list with hotkeys and Preview/Replace modes" width="415">
</p>

---

## Meeting Notetaker

- **Isolated Workspace**: Dedicated tabs for **Past notes**, **Media & URLs**, **Templates**, and **Ask All** separate meeting transcripts from short voice dictations.
- **Dual-Track Capture & Live Call Detection**: Automatically detects active calls (`Zoom`, `Meet`, `Teams`, `FaceTime`, browsers), records microphone + system audio simultaneously, clusters speakers, and pairs a live `My Thoughts` scratchpad with timestamped `[MM:SS]` audio seek links.
- **Structured Summaries & Ingest**: Generates customizable summaries (`Decisions`, checkable `Action Items`, `Open Questions`, follow-up drafts), ingests audio/video files and media URLs, answers questions across your entire library via **Ask All**, and exports to `.md`, `.txt`, `.srt`, `.vtt`, `.json`, and `.pdf`.

---

## Command Launcher, Clipboard & Knowledge Tools

- **Fuzzy Search & Scopes**: Search apps, System Settings panes, commands, quicklinks, snippets, menu bar items, Apple Shortcuts, and indexed files with category chips (`All`, `Apps`, `Commands`, `Quicklinks`, `Snippets`, `Files`, `Actions`).
- **In-Palette File Actions**: Live **Quick Look** previews (`⌘Y`) while arrowing through files, plus an in-palette searchable **Open With** menu (`⌘K` / `⌘O`) highlighting default applications without leaving the launcher.
- **Clipboard History**: SQLite FTS5-indexed history for text, files, links, and images with syntax highlighting, color swatches, and sequential paste.
- **3-Level Snippet Folders & Notes**: Directory-backed nested snippet folders with `.szcast-folder.json` keyword prefixes, dynamic placeholders, auto-expansion, parameterized Quicklinks, and quick scratchpad Notes.
- **Calculator, Units & Web**: Inline math solver, timezone & currency conversions, dictionary lookup, weather, flight tracking, and URL-clean tools.

<p align="center">
  <img src="docs/images/emoji-picker.png" alt="Searchable Emoji and Symbols picker in the command palette" width="600">
</p>

---

## Window Management, Display Calibration & Utilities

- **Window Management**: Keyboard-driven window halves, thirds, quarters, and custom sizes with cycling repeat behavior, configurable edge/window gaps, multi-display aspect preservation, snap-shotted **Window Layouts**, and switchable project **Rooms**.
- **Display Tweaks**: Per-display hardware LUT gamma calibration (`Black`, `Middle`, `White` luminance & RGB sliders), interactive transfer curve graph, built-in presets (`Night Warm`, `Soft Reading`, `High Contrast`, `S-Curve`, `Shadow Lift`, `See Dark`), and `.gammaset` profile import.
- **System Telemetry**: Menu bar and dashboard monitoring for CPU per-core load, memory breakdown, disk usage, battery health, and live network throughput.
- **Security & Focus Utilities**:
  - **KeeSZ**: Encrypted password vault browser unlocked with Touch ID for fast copy (`⌘C`) and auto-type (`⌘T`).
  - **Ente Auth**: Offline and synced 2FA TOTP authenticator lookup.
  - **DuckDuckGo Email**: Instant private forwarding alias generation.
  - **Clean Keyboard Mode**, **Focus Timer**, **Screen Text OCR**, **QR Code Scanner**, **JavaScript Extensions**, JSON config backup, and **`szcast://` deep links**.

<p align="center">
  <img src="docs/images/window-management.png" alt="Window Management settings with layouts, rooms, and tiling options" width="415">
  <img src="docs/images/display-tweaks.png" alt="Display Tweaks hardware gamma LUT sliders and transfer curve presets" width="415">
</p>

---

## Architecture & Building from Source

- **Language**: Swift 6 (Strict Concurrency)
- **UI**: Native AppKit + SwiftUI
- **Storage**: Local SQLite + FTS5 indexes, Keychain secrets, and local JSON configuration

Requires **macOS 26+** and **Xcode 27+**:

```bash
git clone https://github.com/sauravsz/szcast.git
cd szcast
xcodebuild -project Szcast.xcodeproj -scheme Szcast -configuration Debug build
./Scripts/run-tests.sh
```

## License

**szcast** is licensed under the [GNU AGPL v3](LICENSE). Third-party licenses and notices are documented in [NOTICE.md](NOTICE.md).
