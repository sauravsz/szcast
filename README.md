<h1 align="center">
  <a href="https://szcast.vercel.app"><img src="docs/images/icon.png" alt="szcast app icon" width="128" height="128"></a><br>
  szcast 2.0.1
</h1>

<p align="center">
  Native macOS command launcher, offline Core ML dictation engine, Flow meeting notetaker, local AI workspace, hardware display calibrator, and system telemetry suite in Swift 6.
</p>

<p align="center">
  <a href="https://szcast.vercel.app"><strong>Website</strong></a> ·
  <a href="https://github.com/sauravsz/szcast/releases/tag/v2.0.1"><strong>Releases</strong></a> ·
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

Pure AppKit + SwiftUI with local SQLite FTS5 storage, device-bound sealed secrets, zero Electron, and zero telemetry.

## Highlights

| Area | Capabilities |
|---|---|
| **Dictation & Analytics** | Offline Core ML ASR (`Parakeet`, `Qwen`, `SraVaani 1.0`, `Hinglish Apex`, `Banglish Apex`, modal Groq/Deepgram), `Silero VAD v6` + diarization, pause-safe capture & clause-aware self-corrections across pauses and cleanup models, command mode, and WPM **Dictation Insights** |
| **Flow Notetaker & CLI** | Live call detection, dual-track mic + system audio, `My Thoughts` scratchpad, structured templates, `[MM:SS]` seek links, FTS5 **Ask All**, 8 export formats, and `szcast-cli` |
| **Model Library & AI** | 3-tab library (**Voice**, **Text Models** with local `.gguf` + editable BYOK names, **BYOK & Routing** for OpenAI, Gemini, Groq, Ollama, Custom URL), auto **Selected Text** capture, **Agent Mode**, `WKWebView` Artifacts, 6 web search providers, Quick Actions, and AI **Emoji Search** (`Tab` / `AI ⇥`) |
| **Appearance & Settings** | 6 full-Settings theme presets (`szcast Dark`, `OLED Black`, `Nordic Slate`, `Warm Espresso`, `Studio Dark`, `fun us`) with Light Appearance adaptation, optional **Plus Jakarta Sans** font, consolidated **General**, and **Launch szcast** in **Commands** |
| **Hardware & Telemetry** | **Display Tweaks** (per-display CoreGraphics RGB LUT curves & `.gammaset` import) and **System Stats** (Mach/IOKit CPU, RAM, disk, battery, Upload-over-Download menu bar monitor) |
| **KeeSZ Password Vault** | Native Swift KeePass (`.kdbx` / `.kdb`) vault manager with Touch ID unlock, folders, inline editor & password generator, built-in 2FA fields, history restore, and Recycle Bin exclusion |
| **TOTP & Utilities** | Standalone offline **TOTP** authenticator (TOTP, HOTP & Steam 2FA, QR scan from file/clipboard/screen, universal encrypted & plaintext backup imports), **DuckDuckGo Email** aliases, **Clean Keyboard Mode**, Vision OCR, Focus Timer, Flights, and Travel |
| **Launcher & Extensions** | Clean root search (`⌘Space`), `getattrlistbulk` + FSEvents file search (`⌘Y` Quick Look, `⌘K`/`⌘O` Open With), FTS5 clipboard + OCR, 3-level snippet folders, Markdown notes, window layouts & **Rooms**, and embedded JSC `@raycast/api` runtime |

<p align="center">
  <img src="docs/images/appearance.png" alt="Appearance settings and full-Settings presets" width="415">
  <img src="docs/images/dictation-insights.png" alt="Dictation Intelligence dashboard" width="415">
</p>

## Install & Build

Download **`szcast-2.0.1.dmg`** from [v2.0.1 Releases](https://github.com/sauravsz/szcast/releases/tag/v2.0.1), move **szcast.app** to `/Applications`, and clear quarantine once (self-signed, non-notarized):

```bash
xattr -cr /Applications/szcast.app
open /Applications/szcast.app
```

To build or test from source (**macOS 26+**, **Xcode 27+**):

```bash
git clone https://github.com/sauravsz/szcast.git && cd szcast
xcodebuild -project Szcast.xcodeproj -scheme Szcast -configuration Debug build
./Scripts/run-tests.sh     # runs all 141 harnesses
./Scripts/build-dmg.sh     # builds signed Release .app, .dmg, and .zip
```

## Acknowledgements & License

Built on [Tinycast](https://github.com/abue-ammar/tinycast) (`AGPL-3.0`) with inspirations and components from [EnviousWispr](https://github.com/saurabhav88/EnviousWispr), [MacParakeet](https://github.com/moona3k/macparakeet), [Rooms](https://github.com/saragordic/rooms), [fsearch](https://github.com/noahdunnagan/fsearch), [Stats](https://github.com/exelban/stats), [FreeDisplay](https://github.com/huberdf/FreeDisplay), [gamma-control](https://github.com/Qiueyed/gamma-control), [Raycast Extensions](https://github.com/raycast/extensions), [Avro Keyboard](https://github.com/omicronlab/avro-pad), [llama.cpp](https://github.com/ggml-org/llama.cpp), and [Plus Jakarta Sans](https://github.com/tokotype/PlusJakartaSans).

Full attributions and license texts live in [NOTICE.md](NOTICE.md). Licensed under [GNU AGPL v3](LICENSE).
