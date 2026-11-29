<h1 align="center">
  <a href="https://szcast.vercel.app"><img src="docs/images/icon.png" alt="szcast app icon" width="128" height="128"></a><br>
  szcast
</h1>

<p align="center">
  A native, keyboard-first macOS productivity launcher, meeting notetaker, local AI hub, and offline dictation engine built in pure Swift.
</p>

<p align="center">
  <a href="https://szcast.vercel.app"><strong>Website (szcast.vercel.app)</strong></a> ·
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
  <img src="docs/screenshot.png" alt="szcast command palette">
</p>

## Overview

szcast is a lightweight, keyboard-driven launcher, offline dictation engine, local AI workspace, and meeting notetaker for macOS. It combines instant search, Core ML speech-to-text, Ollama + local GGUF inference, hardware telemetry, and Raycast extension compatibility into a single pure-Swift binary — zero Electron overhead, zero telemetry.

Live site and showcase: **[szcast.vercel.app](https://szcast.vercel.app)**

## Quick Install

Download the latest `.dmg` from [Releases](https://github.com/sauravsz/szcast/releases/latest), mount it, and move **szcast** to `/Applications`.

```bash
xattr -cr /Applications/szcast.app
open /Applications/szcast.app
```

## Features

### Fast Native Launcher
- **Instant Search**: Search applications, preference panes, files, and custom shell commands with fuzzy ranking.
- **Scope Filters**: Switch contexts instantly with category chips (`All`, `Apps`, `Commands`, `Quicklinks`, `Snippets`, `Files`, `Actions`).
- **File Previews**: Arrow through file search results with instant native Quick Look previews (`⌘Y`).
- **Clipboard History**: SQLite FTS5-indexed history with code syntax highlighting, line numbers, and interactive color swatches.
- **Quicklinks & 3-Level Snippet Folders**: Parameterized URLs with cached favicons, real disk-backed 3-level snippet folders with `.szcast-folder.json` keyword prefixes, full-body search, and instant text expansion.
- **Window Management**: Half, quarter, rooms, and multi-display layout persistence without external window daemons.

### Offline Speech Dictation (Tuned for 8 GB Apple Silicon & M1 Air)
- **Local & Cloud Speech Engines**: Transcribe locally via Core ML Parakeet (`v2`/`v3`/`ctc`), Nemotron `0.6B`, Qwen3-ASR (`0.6B`/`1.7B`), `SraVaani`, or Apple `SpeechAnalyzer`, with optional Deepgram WebSocket and Groq failover.
- **vDSP Silence Trimming & Password Protection**: Pre-ASR 20 ms vDSP RMS silence trimming skips pure-silence takes before inference, while macOS password fields & Secure Input are automatically paused.
- **Deterministic Self-Repairs**: Instant local resolution of spoken backtracks (*"no wait"*, *"scratch that"*, *"let me rephrase"*), onset stutters, phrase repetitions, and filler words before hitting any LLM.
- **Low-Memory Apple Silicon Tuning**: Deferred `llama-server` startup until hotkey press, 5-minute default idle release, bounded KV context (`-c 1024`), half-core Metal threading, and `320`-word chunk limits on `<= 9 GB` Macs.
- **Flexible Cleanup Engines**: Route speech cleanup through bundled local GGUF models (`s1-mini` or Model Library text models), **Ollama**, Apple Intelligence, or Groq, plus 5 domain vocabulary packs.

### Meeting Notetaker
- **Flow-Style Workspace Strictly Separate from Dictation**: Dedicated `Past notes`, `Media & URLs`, `Templates`, and `Ask All` tabs powered by isolated SQLite queries (`allNonDictation`) so short dictations never clutter meeting notes.
- **Dual-Track Capture & Live Call Detection**: Automatic CoreAudio mic-activity detection (`Zoom`, `Meet`, `Teams`, etc.), simultaneous mic + system audio capture, `My Thoughts` scratchpad, structured summaries (`Decisions`, checkable `Action Items`, `Open Questions`, Follow-Up drafts), clickable `[MM:SS]` seek links, and YouTube/podcast URL ingestion.
- **Provider Routing**: Uses Groq as primary and configured szcast AI / Ollama / local GGUF text models as fallbacks (excluding `s1-mini`).

### Local AI, Ollama & Unified Model Library
- **Ollama + MacBook RAM Recommendations**: One-click `http://localhost:11434/v1` setup, `/api/tags` discovery, in-app `/api/pull`, and `OllamaHardwareCatalog` model suggestions ranked to your Mac's installed memory.
- **Unified Model Library**: Dedicated Settings pane right below **Notetaker** managing **Dictation Models** (speech & diarization/VAD support) and shared **Text Models** (GGUF + Ollama + cloud engines for both Dictation cleanup and szcast AI).
- **AI Chat & Quick Actions**: Local SQLite chat history, custom prompts, Tavily/Exa/Jina web search citations, MCP tool integration, and support for OpenAI, Anthropic, Gemini, OpenRouter, Codex, and Claude CLI.

### Settings Architecture & Raycast Runtime
- **4-Section Settings Sidebar**: Organized cleanly under **AI** (`AI`, `Dictation`, `Notetaker`, `Model Library`, `Quick Actions`), **Core Features**, **Extended Features**, and **Systems & About** (A–Z), with consistent Airbnb Rausch accent styling.
- **Native Raycast Extension Runtime**: Run Raycast extensions via embedded JavaScriptCore, import `.rayconfig` exports, and bind custom hotkeys and aliases.

### System Telemetry & Modular Power Tools
- **System Telemetry**: Real-time tracking of CPU load, RAM pressure, Disk space, Battery health, and Network throughput with Bezier sparklines and menu bar monitors.
- **Emoji & Symbols Picker**: Semantic search, custom keywords (`⌘E`), inline `:` autocomplete, and configurable 6–10 column grid zoom.
- **Privacy & Hardware Utilities**: **Ente Auth** 2FA (`Hyper + T`), **KeePassXC** vault lookup with Touch ID unlock (`⌘C`/`⌘T`/`⌘B`), **DuckDuckGo Email** aliases (`Hyper + D`), **Display Tweaks** hardware gamma LUT control, **Clean Keyboard Mode**, and **Focus Timer**.

## Architecture

- **Language**: Swift 6 (Strict Concurrency enabled)
- **UI Framework**: Native AppKit + SwiftUI
- **Local Storage**: SQLite FTS5 for clipboard and file indexing; local JSON configuration
- **Privacy**: No telemetry, no external analytics, no user tracking

## Building from Source

Requires macOS 26+ and Xcode 27+.

```bash
git clone https://github.com/sauravsz/szcast.git
cd szcast
xcodebuild -project Szcast.xcodeproj -scheme Szcast -configuration Debug build
./Scripts/run-tests.sh
```

## Acknowledgements

- **[EnviousWispr](https://github.com/saurabhav88/EnviousWispr)** by saurabhav88: Dictation pipeline architecture, domain vocabulary packs, and audio ducking.
- **[Raycast](https://raycast.com)**: Extension runtime model and API specifications.
- **[Stats](https://github.com/exelban/stats)** by Serhiy Mytrovtsiy (exelban): macOS system monitor telemetry architecture.
- **[FreeDisplay](https://github.com/huberdf/FreeDisplay)** & **[gamma-control](https://github.com/Qiueyed/gamma-control)**: Display management and gamma transfer LUT mathematics.

Third-party licenses are documented in [NOTICE.md](NOTICE.md).

## License

szcast is licensed under the [GNU AGPL v3](LICENSE).
