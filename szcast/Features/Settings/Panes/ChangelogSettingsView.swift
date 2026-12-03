import AppKit
import SwiftUI

// MARK: - Data Models

struct ChangelogCategory: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let icon: String
    let items: [String]
}

struct ChangelogRelease: Identifiable, Sendable {
    let id: String
    let version: String
    let date: String
    let isLatest: Bool
    let summary: String
    let categories: [ChangelogCategory]

    var gitHubURL: URL? {
        URL(string: "https://github.com/sauravsz/szcast/releases/tag/v\(version)")
    }

    var formattedMarkdown: String {
        var text = "## szcast \(version) (\(date))\n\n\(summary)\n\n"
        for category in categories {
            text += "### \(category.name)\n"
            for item in category.items {
                text += "• \(item)\n"
            }
            text += "\n"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Changelog Catalog

enum ChangelogData {
    static let releases: [ChangelogRelease] = [
        ChangelogRelease(
            id: "2.0.1",
            version: "2.0.1",
            date: "December 3, 2026",
            isLatest: true,
            summary: "Dictation pause protection, clause-aware self-corrections that keep opening sentences and lead-ins intact across all audio and cleanup models, conditional deterministic restart toggle when AI Polish is off, cleaner launcher root search without top category pills, and native vault/2FA manager upgrades.",
            categories: [
                ChangelogCategory(
                    name: "Dictation Pause Protection & Cleanup",
                    icon: "waveform.and.mic",
                    items: [
                        "Replaced destructive mid-recording pause slicing with non-advancing pause boundaries (after 10s speech + 1.5s quiet) and contiguous chunk validation, while disabling mid-clip pause splits during hold-to-talk.",
                        "Protected soft opening phrases across audio conditioning noise gates, lowered energy VAD fallback thresholds to retain soft starts before pauses, and added pre-connect WebSocket PCM buffering for Deepgram streaming.",
                        "Rewrote deterministic backtrack resolution to splice replacements onto local clauses and matching entity/time slots cleanly instead of wiping sentence prefixes, and removed \"or rather\" from aggressive restarts.",
                        "When AI Polish is on (default), full text goes to AI cleanup first with deterministic fallback on unresolved cues and stronger opening-sentence guards; added a conditional Resolve self-corrections toggle shown when AI Polish is off."
                    ]
                ),
                ChangelogCategory(
                    name: "Launcher, Vault & 2FA Improvements",
                    icon: "sparkles",
                    items: [
                        "Removed the horizontal category filter pill bar from root launcher search for a cleaner search header.",
                        "Replaced external vault dependencies with a native pure-Swift vault manager and rebuilt the 2FA authenticator with RFC 6238/4226/Steam support, universal encrypted/plaintext imports, QR scanning, and memory scrubbing."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.0",
            version: "2.0.0",
            date: "December 2, 2026",
            isLatest: false,
            summary: "Major 2.0 release: redesigned Settings & modals with full-window theming across all 6 presets (fun us, OLED Black, Nordic Slate, Warm Espresso, Studio Dark, szcast Dark) and Light Appearance adaptation, dedicated Appearance pane & consolidated General settings, optional Plus Jakarta Sans typography, 3-tab Model Library, AI Emoji Search, Flow Meeting Notetaker, Native AI Agent Mode, Indic Core ML ASR, M1-tuned dictation, and zero-prompt Sealed Secret Vault.",
            categories: [
                ChangelogCategory(
                    name: "Design System & Settings Overhaul",
                    icon: "paintbrush.pointed",
                    items: [
                        "Redesigned every Settings pane and editor modal around modern card surfaces, subtle hairlines, and dynamic preset accent colors (DashboardPalette).",
                        "Applied all 6 Theme presets (szcast Dark, OLED Black, Nordic Slate, Warm Espresso, Studio Dark, and fun us — \"the always inspired theme\") across the entire Settings UI with automatic Light Appearance switching and calibrated high-contrast OLED controls.",
                        "Added a dedicated Appearance section under Core Features, consolidated Fallbacks, Navigation, and Permissions into General, and moved Launch szcast to the top of Commands.",
                        "Bundled Plus Jakarta Sans (OFL 1.1) as an optional font across Settings, Custom Typography, and AI Chat while keeping System Default as default."
                    ]
                ),
                ChangelogCategory(
                    name: "AI Workspace, Emoji Search & Model Library",
                    icon: "sparkles",
                    items: [
                        "Added AI-backed Emoji Search powered by the selected AI model, blending instant AI results on Tab or automatically when local matches are sparse.",
                        "Reorganized Model Library into Voice, Text Models (local GGUF + mirrored BYOK), and BYOK & Routing with dedicated Default AI, Quick Actions, and Dictation Cleanup routing.",
                        "Simplified Groq and Deepgram Voice cards with modal API key setup, streamlined Hinglish Apex & Banglish Apex cards, and added editable display names for BYOK text models.",
                        "Automatic Selected Text capture into Quick AI, Launcher, and AI Chat plus Native Agent Mode with sandboxed tools, @{{variable}} prompts, WKWebView Artifact previews, Ollama auto-discovery, and live Web Search."
                    ]
                ),
                ChangelogCategory(
                    name: "Meeting Notetaker & Offline Speech",
                    icon: "waveform.and.mic",
                    items: [
                        "Embedded Flow-style Meeting Notetaker (Past notes, Media & URLs, Templates, Ask All) with CoreAudio call detection, dual-track recording, and clickable [MM:SS] seeks.",
                        "Added SraVaani 1.0 (65+ Indian languages), Hinglish Apex, Banglish Apex, and 8 GB M1 tuning (20 ms vDSP silence trimming, deferred llama-server wake, deterministic self-repairs)."
                    ]
                ),
                ChangelogCategory(
                    name: "Security, KeeSZ Vault & Launcher Polish",
                    icon: "lock.shield",
                    items: [
                        "Added device-bound SealedSecretVault (AES-GCM + HKDF) eliminating legacy Keychain ACL prompts across rebuilds on self-signed installations.",
                        "Updated KeeSZ with Touch ID unlock and automatic Recycle Bin exclusion, plus in-palette searchable Open With (⌘K / ⌘O).",
                        "Reversed System Stats menu bar network throughput to show upload above download and streamlined transcript/file menu bar labels."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.6",
            version: "1.1.6",
            date: "November 23, 2026",
            isLatest: false,
            summary: "Exhaustive 4-phase design system audit and layout padding remediation across 491 presentation files, dynamic dictation pill frame expansion, and unified Retina hairline dividers.",
            categories: [
                ChangelogCategory(
                    name: "Layout & Padding Remediation",
                    icon: "ruler",
                    items: [
                        "Exhaustive 4-phase design system audit standardizing layout margins and insets to Theme.Spacing tokens across 491 UI files.",
                        "Resolved AI model checklist bounds overhang and clipped bottom checkboxes in provider settings.",
                        "Added horizontal safe-inset padding to AI chat sidebar rows, eliminating window boundary title collisions.",
                        "Harmonized settings card rows and form sections in Quicklinks, KeeSZ, Clean Keyboard, and TOTP."
                    ]
                ),
                ChangelogCategory(
                    name: "Dictation & Command Mode",
                    icon: "waveform",
                    items: [
                        "Dynamic horizontal frame expansion (up to 360pt) for dictation HUD during command and rewrite modes, eliminating preview truncation.",
                        "Standardized Dictation Insights telemetry cards, velocity streaks, and transformation inspector to design tokens."
                    ]
                ),
                ChangelogCategory(
                    name: "Retina Hairline Hygiene",
                    icon: "square.split.2x1",
                    items: [
                        "Normalized split dividers, card borders, and rules to Theme.Size.hairline across Calendar, Extensions, Clipboard, Dictionary, and Onboarding."
                    ]
                ),
                ChangelogCategory(
                    name: "Settings Typography Controls",
                    icon: "textformat.size",
                    items: [
                        "Configurable title and subtitle font sizes for Settings panes in General -> Appearance with dynamic live preview and search catalog indexing."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.5",
            version: "1.1.5",
            date: "November 21, 2026",
            isLatest: false,
            summary: "Comprehensive UI/UX modernization suite: Stats system hardware monitors, Raycast-parity Emoji & Symbols, Side-by-Side Diff Inspector, Developer Previews, Category Scoping, and Deep Snippet Body Search.",
            categories: [
                ChangelogCategory(
                    name: "Hardware Telemetry & Menu Bar Monitors",
                    icon: "cpu",
                    items: [
                        "Integrated native Stats engine monitoring CPU usage, RAM allocation, Disk capacity, Battery health, and Network throughput.",
                        "Interactive 30-sample quadratic Bezier sparkline graphs in the Stats Dashboard with real-time hardware telemetry.",
                        "Individual togglable menu bar status items for CPU, RAM, Disk, and Network with configurable update intervals."
                    ]
                ),
                ChangelogCategory(
                    name: "Raycast-Parity Emoji & Symbols",
                    icon: "face.smiling",
                    items: [
                        "Replaced legacy emoji picker with full Raycast feature parity: semantic search across 1,800+ Unicode glyphs.",
                        "Custom search keywords persisted in user storage via ⌘E.",
                        "Inline colon autocomplete (:) directly inside text fields, tone modifiers (⌥⌘C / ⌥⌘V), and grid zooming (⌘- / ⌘+ / ⌘0)."
                    ]
                ),
                ChangelogCategory(
                    name: "Productivity & Developer Previews",
                    icon: "wrench.and.screwdriver",
                    items: [
                        "Interactive Text Transformer with 15+ conversion formats, live character/word/byte metrics, and Side-by-Side Diff Inspector (⌘D).",
                        "Rich developer previews with syntax highlighting and line number gutters for clipboard code snippets.",
                        "Interactive Color Swatch preview card with one-click Hex, RGBA, HSL, and NSColor copy pills."
                    ]
                ),
                ChangelogCategory(
                    name: "Deep Snippet Body Search & Excerpt Previews",
                    icon: "text.magnifyingglass",
                    items: [
                        "Deep multi-term search across snippet body text, keywords, and folders with word-boundary weighting (without loose fuzzy matches).",
                        "Direct phrase, keyword, and Unicode symbol matching across multi-line code blocks and templates.",
                        "Clean whitespace-normalized single-line body excerpt previews inside the Snippets library list."
                    ]
                ),
                ChangelogCategory(
                    name: "Ergonomics & Tactile Feedback",
                    icon: "hand.tap",
                    items: [
                        "Launcher category scope filter chips: All, Apps, Commands, Quicklinks, Snippets, Files, Actions.",
                        "Structured split Action Panel (⌘K) with direct AI code block injection ('Insert at Cursor' and 'Run in Terminal').",
                        "Tactile haptic feedback and animated checkmark completion pulse on speech dictation finish."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.4",
            version: "1.1.4",
            date: "November 19, 2026",
            isLatest: false,
            summary: "Codebase resilience and hardening overhaul: sensitive credential concealment across KeeSZ and TOTP, zero-error Push-to-Talk cancellation, Settings taxonomy reorganization, and RunLoop timer protection.",
            categories: [
                ChangelogCategory(
                    name: "Privacy & Sensitive Pasteboard Concealment",
                    icon: "lock.shield",
                    items: [
                        "Added pasteboard concealment markers (org.nspasteboard.ConcealedType, TransientType) for KeeSZ and TOTP passwords and verification codes to prevent leakage into unencrypted SQLite clipboard history.",
                        "URLSanitizer redirect target scheme validation enforcing http:// and https:// prefix checks to prevent malicious redirects.",
                        "S1-mini download integrity verification checking HTTP 200 response codes and minimum file sizes (>10MB) before installation."
                    ]
                ),
                ChangelogCategory(
                    name: "Settings Taxonomy & Organization",
                    icon: "slider.horizontal.3",
                    items: [
                        "Restructured Settings into 4 clean sections: General, Core Features, Extended Features Hub, and System & About.",
                        "Core Features sorted alphabetically: AI, Applications, Clipboard, Commands, Dictation, Emoji & Symbols, Fallbacks, File Search, Notes, Quick Actions, Quicklinks, Snippets, Window Management.",
                        "Moved Apple Shortcuts to Extended Features and System Settings & Actions to General.",
                        "Persistent migration logic for modular Extended Features gating with dynamic sidebar filtering."
                    ]
                ),
                ChangelogCategory(
                    name: "Stability & Concurrency Hardening",
                    icon: "checkmark.shield",
                    items: [
                        "Suppressed false-alarm error alerts on rapid modifier tap cancellations under 100ms in Push-to-Talk dictation mode.",
                        "Scheduled Clean Keyboard countdown and unlock timers in RunLoop.main .common modes so mouse tracking does not stall unlock sequences.",
                        "Eliminated force unwraps across Calendar meeting URLs, TOTP import paths, and Dictation Insights application breakdown."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.3",
            version: "1.1.3",
            date: "November 17, 2026",
            isLatest: false,
            summary: "Indic Speech Recognition Suite featuring Whisper-Hindi2Hinglish-Apex, Indic-Transcribe-Flex, SraVaani-1.0 (65 languages), SraVaani-0.5-live, and native Bengali language support with zero impact on S1-mini cleanup latency.",
            categories: [
                ChangelogCategory(
                    name: "Indic Speech Recognition Suite",
                    icon: "waveform.badge.mic",
                    items: [
                        "Added Whisper-Hindi2Hinglish-Apex direct acoustic model emitting natural conversational Hinglish from Hindi speech.",
                        "Added Indic-Transcribe-Flex Canary model emitting Romanized Banglish directly from Bengali speech.",
                        "Integrated ARTPARK-IISc SraVaani-1.0 flagship FastConformer-TDT covering 65 Indian languages and regional dialects.",
                        "Integrated ARTPARK-IISc SraVaani-0.5-live streaming cache-aware CTC model for low-latency live speech preview."
                    ]
                ),
                ChangelogCategory(
                    name: "Performance & Latency Invariants",
                    icon: "bolt.fill",
                    items: [
                        "Direct acoustic Romanization feeds native Latin text straight to S1-mini, bypassing LLM transliteration overhead and preserving ~150ms speech cleanup speed.",
                        "Supported authenticated Hugging Face user tokens in Keychain for on-demand streaming of gated Indic checkpoints.",
                        "Added native Bengali (bn) language option to the Dictation language catalog."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.2",
            version: "1.1.2",
            date: "November 16, 2026",
            isLatest: false,
            summary: "Responsive modifier key toggle detection (eliminated Fn key drop and Push-to-Talk speech onset clipping), universal Launcher shortcut dismissal across all active modes, full Ollama removal in favor of direct local llama-server, and DisplayTweaks sleep resilience.",
            categories: [
                ChangelogCategory(
                    name: "HotKey & Dictation Responsiveness",
                    icon: "keyboard",
                    items: [
                        "Expanded modifier single-tap threshold from 250ms to 650ms so deliberate human Fn/Globe taps are never dropped as abandoned holds.",
                        "Reduced Push-to-Talk activation delay from 250ms to 40ms for uncontended hold keys, preventing speech onset clipping and audio dropouts.",
                        "Resolved Launcher toggle shortcut (Command + Space) to dismiss szcast immediately when visible from any screen (Clipboard, AI, Calculator, etc.)."
                    ]
                ),
                ChangelogCategory(
                    name: "Dictation Offline Architecture",
                    icon: "mic.fill",
                    items: [
                        "Completely decoupled transcription polish from Ollama (localhost:11434), running directly through dedicated local llama-server on port 51143.",
                        "Pointed primary S1-mini GGUF download directly to GitHub Release assets with direct Hugging Face fallback.",
                        "Polishing returns raw transcripts in 0ms if the local inference daemon is stopped, eliminating network hang and timeout freezes."
                    ]
                ),
                ChangelogCategory(
                    name: "Hardware Display Tweaks & System Health",
                    icon: "sun.max",
                    items: [
                        "Added automatic wake and display reconfiguration observers to re-apply custom gamma curves on screen resume or monitor reconnect.",
                        "Eliminated hardcoded local path references in favor of clean internal Gamma Control profile defaults.",
                        "Resolved Swift concurrency data race warnings in KeeSZ vault operations and cleaned Mach port invalidation in Clean Keyboard."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.1",
            version: "1.1.1",
            date: "November 16, 2026",
            isLatest: false,
            summary: "Native Gamma Control 3-point inspector with exact Black/Middle/White calibration, restored Settings window navigation title, unified 20pt form margin alignment, and official dark vector brand icons.",
            categories: [
                ChangelogCategory(
                    name: "Settings Navigation & Titlebar",
                    icon: "macwindow",
                    items: [
                        "Restored visible pane titles (AI, Display Tweaks, Clean Keyboard, Notes) beside the < | > navigation buttons across all settings tabs.",
                        "Eliminated manual platter offset overrides in favor of native AppKit and SwiftUI toolbar title layout with solid dark chrome.",
                        "Aligned content margins across Dictation Insights, Changelog, and settings pickers to 20pt native form insets."
                    ]
                ),
                ChangelogCategory(
                    name: "Hardware Display Tweaks & Gamma Control",
                    icon: "sun.max",
                    items: [
                        "Rebuilt Display Tweaks with a native 3-point inspector matching Gamma Control profiles: [ Black | Middle | White ].",
                        "Exact luminance and per-channel RGB controls: 0.05 Black Point, 1.00 Gray Balance, and 0.89 White Point Luminance.",
                        "Direct import and bidirectional hardware LUT synchronization with Gamma Control .gammaset files.",
                        "Added 5-box checkerboard calibration targets, 256-step grayscale ramp, and RGB spectrum gradient strips."
                    ]
                ),
                ChangelogCategory(
                    name: "Brand & Visual Polish",
                    icon: "sparkles",
                    items: [
                        "Integrated official dark vector squircle OpenAI and ChatGPT icon artwork.",
                        "Replaced white-background screenshots with transparent alpha assets across documentation and web surfaces."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.0",
            version: "1.1.0",
            date: "November 16, 2026",
            isLatest: false,
            summary: "Wispr Flow-style Dictation Insights Dashboard, 21.5pt toolbar navigation gap, Display Tweaks Gamma Control reference preset, zero-lag persistent local S1-mini & Parakeet models, and 840x600 window constraints.",
            categories: [
                ChangelogCategory(
                    name: "Dictation Insights Dashboard",
                    icon: "chart.bar.xaxis",
                    items: [
                        "Real-time speech analytics dashboard driven 100% by local dictation metrics (DictationHistoryStore).",
                        "Words Per Minute (WPM) circular arc gauge with percentile ranking (Top 0.1% tier).",
                        "AI normalization metrics: fixes made by S1-mini, words corrected, and domain dictionary overrides.",
                        "Cumulative words dictated counter with complete book equivalents (100k words per book) and desktop usage indicator.",
                        "Desktop application breakdown with untruncated app names (AI Prompts, Work Messages, Personal Messages, Documents, Emails, Other Tasks).",
                        "Interactive 16-week speech cadence streak calendar with historical month navigation and current streak counter."
                    ]
                ),
                ChangelogCategory(
                    name: "Settings Navigation & Layout",
                    icon: "macwindow",
                    items: [
                        "Enforced exact 21.5pt spacing between sidebar divider and < | > navigation buttons via AppKit NSToolbarPlatterView frame tracking.",
                        "Enforced 840x600 minimum window layout constraints preventing narrow sliver clipping on resize.",
                        "Opaque settings titlebar and navigation headers eliminating background transparency bleed-through."
                    ]
                ),
                ChangelogCategory(
                    name: "Hardware Display Tweaks",
                    icon: "sun.max",
                    items: [
                        "Integrated Gamma Control reference hardware profile (0.05 Black Point Luminance, 0.89 White Point Luminance).",
                        "Direct hardware LUT transfer curve scaling via CGSetDisplayTransferByTable, ensuring Blacks and Whites sliders directly control deep shadow floors and peak glare without banding."
                    ]
                ),
                ChangelogCategory(
                    name: "Zero-Latency Dictation Daemons",
                    icon: "bolt.fill",
                    items: [
                        "Local S1-mini normalization engine stays hot in Metal GPU memory (~460 MB RAM) across app launches.",
                        "Pre-warmed offline Parakeet v3 ASR engine eliminating first-dictation cold start delays entirely."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.9-hotfix",
            version: "1.0.9-hotfix",
            date: "November 15, 2026",
            isLatest: false,
            summary: "Dedicated hotfix eliminating titlebar transparency bleed-through, duplicate embossed ghost shadows, and process execution pipe deadlocks.",
            categories: [
                ChangelogCategory(
                    name: "Window UI & Chrome Polish",
                    icon: "macwindow",
                    items: [
                        "Solid native macOS window background opacity applied to titlebar and detail headers.",
                        "AppKit title visibility hidden to eliminate duplicate embossed ghost text behind SwiftUI navigation title.",
                        "Automatic split view persistence preventing accidental sidebar collapse."
                    ]
                ),
                ChangelogCategory(
                    name: "Productivity Suites & Icon Standardization",
                    icon: "square.grid.2x2",
                    items: [
                        "Standardized TOTP, KeeSZ, DuckDuckGo Email, Finder Actions, Display Tweaks, and Clean Keyboard into native grouped cards.",
                        "Vibrant Raycast-style squircle icons and custom snippet favicons.",
                        "Concurrent operation safety for KeeSZ and Finder actions to prevent stalls."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.8",
            version: "1.0.8",
            date: "November 15, 2026",
            isLatest: false,
            summary: "URL tracking stripper, screen OCR & QR code scanner, developer transformers, meeting countdown HUD, and live intelligence cards.",
            categories: [
                ChangelogCategory(
                    name: "URL Sanitizer & Privacy",
                    icon: "link.badge.plus",
                    items: [
                        "Pure offline tracking parameter stripper (utm_*, fbclid, gclid, si, twclid, msclkid, tag, ref).",
                        "Recursive redirect unwrap across Google (/url?q=), Slack, and Microsoft SafeLinks.",
                        "Root search evaluation (clean <url>, sanitize <url>) and ⇧⌘C context menu action."
                    ]
                ),
                ChangelogCategory(
                    name: "Screen OCR & Vision Scanner",
                    icon: "text.viewfinder",
                    items: [
                        "Direct-to-memory screen marquee capture (⌥⇧2 global shortcut) via Apple Vision framework.",
                        "Instant text extraction and QR code detection straight to clipboard with non-blocking HUD."
                    ]
                ),
                ChangelogCategory(
                    name: "Developer Tools & Live Intelligence",
                    icon: "wrench.and.screwdriver",
                    items: [
                        "Cryptographic hashing (sha256, sha512, md5), string encoders (base64, urlencode), and JWT inspector.",
                        "Menu bar meeting countdown HUD with 1-click join for Zoom, Google Meet, Teams, and Telemost.",
                        "Keyless Open-Meteo weather card, MapKit transit route estimator, and FlightRadar24 flight status."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.7",
            version: "1.0.7",
            date: "November 13, 2026",
            isLatest: false,
            summary: "Atomic single-shot paste pipeline after S1-mini cleanup, quiet floating glass pill, and streamlined document safety.",
            categories: [
                ChangelogCategory(
                    name: "Dictation Architecture",
                    icon: "waveform",
                    items: [
                        "Inhibited document chunk injection during recording; live speech preview is displayed strictly within the floating pill HUD.",
                        "Single-shot atomic paste via ⌘V after local S1-mini normalization and post-polish canonicalization finish.",
                        "Deprecated legacy typewriter and streaming modes to prevent document tampering."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.6",
            version: "1.0.6",
            date: "November 12, 2026",
            isLatest: false,
            summary: "Built-in security and everyday productivity tools: TOTP 2FA, KeeSZ, Finder Actions, DuckDuckGo Email, and Clean Keyboard.",
            categories: [
                ChangelogCategory(
                    name: "Built-In Productivity Suites",
                    icon: "lock.shield",
                    items: [
                        "TOTP 2FA (Hyper + T): instant TOTP codes with live countdown and backup import.",
                        "KeeSZ Password Vault: instant credential lookups with window resumption and dedicated shortcuts (⌘C, ⌘T, ⌘B, ⌘U).",
                        "Finder File Actions (Hyper + M): move or copy selected Finder files to pinned or recent destinations.",
                        "DuckDuckGo Email (Hyper + D): generate private @duck.com forwarding addresses on demand.",
                        "Clean Keyboard Mode: low-level keystroke blocking via CGEventTap with floating countdown HUD."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.5",
            version: "1.0.5",
            date: "November 12, 2026",
            isLatest: false,
            summary: "Dynamic font scaling, rich inline Markdown images in Notes, instant alias space triggers, and snippet tags/folders.",
            categories: [
                ChangelogCategory(
                    name: "Typography & Snippets",
                    icon: "textformat",
                    items: [
                        "Global dynamic font scaling (12pt-22pt) across launcher rows, details, and AI chat.",
                        "Instant alias execution: typing an alias followed by Space immediately expands and selects the command.",
                        "Inline rendering for Markdown images in Notes via TextKit 2 NSTextAttachment with caret reveal.",
                        "Snippet default action configuration (Paste, Copy, Copy & Paste), duplication (⌘D), and YAML folder grouping."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.4",
            version: "1.0.4",
            date: "November 11, 2026",
            isLatest: false,
            summary: "Audio and video file transcription directly from the menu bar, plus Bengali and Hindi phonetic romanization.",
            categories: [
                ChangelogCategory(
                    name: "Speech & Romanization",
                    icon: "mic.fill",
                    items: [
                        "Media file transcription via local Neural Engine or cloud Groq models with instant clipboard copy.",
                        "Phonetic Bengali & Hindi romanization (Banglish & Hinglish) via local S1-mini LLM and 0ms Avro rules."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.3",
            version: "1.0.3",
            date: "November 10, 2026",
            isLatest: false,
            summary: "Liquid Glass macOS UI with continuous transparency slider and one-key display mirroring.",
            categories: [
                ChangelogCategory(
                    name: "Liquid Glass Design",
                    icon: "sparkles",
                    items: [
                        "Translucent vibrancy and refraction across launcher and settings with 0-100% transparency slider.",
                        "One-key hardware display mirroring toggle."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.2",
            version: "1.0.2",
            date: "November 10, 2026",
            isLatest: false,
            summary: "EnviousWispr advanced dictation suite integration with embedded llama-server and domain vocabulary packs.",
            categories: [
                ChangelogCategory(
                    name: "Advanced Dictation",
                    icon: "waveform.badge.plus",
                    items: [
                        "Offline S1-mini speech normalization via embedded llama-server with 280ms inference.",
                        "5 domain vocabulary packs: Tech, Medical, Legal, Brands, Names (1,537 phonetic aliases).",
                        "Automatic audio ducking for Apple Music and Spotify while recording."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.1",
            version: "1.0.1",
            date: "November 9, 2026",
            isLatest: false,
            summary: "Live web search with inline citations in AI chat, Pomodoro focus timer with sensory audio cues, and quicklink favicons.",
            categories: [
                ChangelogCategory(
                    name: "AI Search & Focus",
                    icon: "globe",
                    items: [
                        "Multi-provider web search (Tavily, Exa, Jina) with numbered citations in AI chat.",
                        "Focus timer with menu bar countdown item, sound cues, and full-screen confetti celebration.",
                        "High-resolution quicklink favicon fetching and disk caching."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.0",
            version: "1.0.0",
            date: "November 8, 2026",
            isLatest: false,
            summary: "Initial standalone release of szcast: keyboard-first native macOS productivity launcher.",
            categories: [
                ChangelogCategory(
                    name: "Core Foundation",
                    icon: "terminal",
                    items: [
                        "Keyboard-driven search across applications, system settings, files, and custom shell commands.",
                        "Embedded JavaScriptCore runtime for native Raycast extension compatibility.",
                        "Local SQLite FTS5 clipboard history with text/image filtering and quick paste.",
                        "Quick Look previews (⌘Y) and multi-display window grid snapping."
                    ]
                )
            ]
        )
    ]
}

// MARK: - View

struct ChangelogSettingsView: View {
    @Environment(\.paletteThemePreset) private var themePreset
    @State private var searchQuery = ""
    @State private var selectedFilter = "All"
    @State private var copiedNotice: String?

    private let filterOptions = ["All", "v2.0", "v1.1", "v1.0"]

    private var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ChangelogData.releases.first?.version ?? "2.0.1"
    }

    private var filteredReleases: [ChangelogRelease] {
        ChangelogData.releases.filter { release in
            // Filter by prefix
            if selectedFilter == "v2.0" && !release.version.hasPrefix("2.0") {
                return false
            }
            if selectedFilter == "v1.1" && !release.version.hasPrefix("1.1") {
                return false
            }
            if selectedFilter == "v1.0" && !release.version.hasPrefix("1.0") {
                return false
            }

            // Search query filter
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return true }

            if release.version.lowercased().contains(q) { return true }
            if release.summary.lowercased().contains(q) { return true }
            for cat in release.categories {
                if cat.name.lowercased().contains(q) { return true }
                for item in cat.items {
                    if item.lowercased().contains(q) { return true }
                }
            }
            return false
        }
    }

    var body: some View {
        let _ = themePreset
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                headerView
                searchAndFilterBar
                    .settingsAnchor(.changelogReleases)

                if filteredReleases.isEmpty {
                    emptyStateView
                } else {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        ForEach(filteredReleases) { release in
                            releaseCard(for: release)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.vertical, Theme.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.changelog)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DashboardPalette.rauschSoft)
                    .frame(width: 44, height: 44)
                Image(systemName: "clock.arrow.circlepath")
                    .dashboardFont(size: 20, weight: .semibold)
                    .foregroundStyle(DashboardPalette.rausch)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("Changelog")
                        .dashboardFont(size: 22, weight: .medium)
                        .tracking(-0.44)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("v\(currentAppVersion)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(DashboardPalette.surfaceSoft))
                        .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
                }
                Text("Release notes, new features, and complete version history.")
                    .font(.callout)
                    .foregroundStyle(DashboardPalette.muted)
            }

            Spacer()

            if let notice = copiedNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(DashboardPalette.liveGreen)
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DashboardPalette.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(DashboardPalette.surfaceCard))
                .overlay(Capsule().strokeBorder(DashboardPalette.liveGreen.opacity(0.35), lineWidth: 1))
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
    }

    // MARK: - Search & Filter

    private var searchAndFilterBar: some View {
        HStack(spacing: Theme.Spacing.md) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.muted)
                TextField("Search release notes and features…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(DashboardPalette.ink)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .dashboardFont(size: 13)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )

            Picker("", selection: $selectedFilter) {
                ForEach(filterOptions, id: \.self) { opt in
                    Text(opt).tag(opt)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            .labelsHidden()
        }
    }

    // MARK: - Release Card

    private func releaseCard(for release: ChangelogRelease) -> some View {
        let isCurrent = release.version == currentAppVersion || (release.isLatest && currentAppVersion.isEmpty)
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            // Card Top Row
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                HStack(spacing: 8) {
                    Text("v\(release.version)")
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DashboardPalette.ink)
                    if isCurrent {
                        Text("CURRENT")
                            .dashboardFont(size: 10, weight: .bold)
                            .foregroundStyle(DashboardPalette.liveGreen)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(DashboardPalette.liveGreen.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(DashboardPalette.liveGreen.opacity(0.32), lineWidth: 1))
                    }
                    Text(release.date)
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        copyReleaseNotes(release)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                                .dashboardFont(size: 11)
                            Text("Copy Notes")
                                .font(.caption.weight(.medium))
                        }
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    .controlSize(.small)
                    .foregroundStyle(DashboardPalette.ink)

                    if let url = release.gitHubURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 4) {
                                Text("GitHub")
                                    .font(.caption.weight(.medium))
                                Image(systemName: "arrow.up.right")
                                    .dashboardFont(size: 9, weight: .semibold)
                            }
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .controlSize(.small)
                        .foregroundStyle(DashboardPalette.ink)
                    }
                }
            }

            // Summary Callout
            Text(release.summary)
                .font(.callout)
                .foregroundStyle(DashboardPalette.body)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            // Categories
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                ForEach(release.categories) { category in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: category.icon)
                                .dashboardFont(size: 13, weight: .semibold)
                                .foregroundStyle(DashboardPalette.rausch)
                            Text(category.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DashboardPalette.ink)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(category.items, id: \.self) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("•")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(DashboardPalette.muted)
                                    Text(item)
                                        .font(.callout)
                                        .foregroundStyle(DashboardPalette.body)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.leading, Theme.Spacing.sm)
                    }
                }
            }
        }
        .dashboardSurfaceCard(
            cornerRadius: DashboardPalette.cardCornerRadius,
            padding: Theme.Spacing.xl,
            alignment: .topLeading
        )
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: Theme.Spacing.md) {
            Image(systemName: "text.magnifyingglass")
                .dashboardFont(size: 36)
                .foregroundStyle(DashboardPalette.muted)
            Text("No release notes found")
                .font(.headline)
                .foregroundStyle(DashboardPalette.ink)
            Text("No releases matching \"\(searchQuery)\". Try searching for features like dictation, gamma, OCR, or URL.")
                .font(.callout)
                .foregroundStyle(DashboardPalette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - Actions

    private func copyReleaseNotes(_ release: ChangelogRelease) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(release.formattedMarkdown, forType: .string)
        withAnimation {
            copiedNotice = "Copied v\(release.version) notes"
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation {
                copiedNotice = nil
            }
        }
    }
}
