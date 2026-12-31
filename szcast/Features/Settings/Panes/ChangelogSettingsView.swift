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
    var bannerImageName: String?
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
            id: "2.0.5",
            version: "2.0.5",
            date: "December 31, 2026",
            isLatest: true,
            bannerImageName: nil,
            summary:
                "Branching workflows, scheduled encrypted backups, Browser Link 1.5.2 and native autofill, "
                + "rules-first dictation cleanup, expanded vocabulary packs, and settings polish.",
            categories: [
                ChangelogCategory(
                    name: "New Features",
                    icon: "sparkles",
                    items: [
                        "Added branching multi-step Workflows in Commands (text, command, app, web, shortcut, "
                            + "delay, and nested If/Otherwise/End If) with Apple Shortcuts Run Workflow support.",
                        "Scheduled encrypted backups (daily or weekly, 1-30 retained) protect your config "
                            + "and snippets with HPKE encryption.",
                        "Added Browser Link 1.5.2 and native macOS Autofill (Command+Shift+L) for Bitwarden "
                            + "and KeeSZ, plus literal Snippet Auto-Type and Eye Breaks.",
                        "szcast Wrapped 2026 summarizes your year on this Mac and exports "
                            + "2880x1800 Dark or Light wallpapers you can set directly on your desktop.",
                        "Import macOS Text Replacements and Alfred snippets straight into Snippets, "
                            + "skipping duplicates before you confirm.",
                        "Suggested Hotkeys in Settings highlights your most-used unbound apps "
                            + "and commands based on real local usage.",
                        "Cmd+click a parent task in Notes to toggle all nested subtasks in one undoable step."
                    ]
                ),
                ChangelogCategory(
                    name: "Dictation, Cleanup & Vocabulary",
                    icon: "waveform.and.mic",
                    items: [
                        "Replaced Accuracy/Instant toggles with rules-first Cleanup mode (Fast (Rules Only), "
                            + "Smart, and Polish Every Time), instant self-repair across sentence boundaries, "
                            + "and lower peak RAM with faster S1-mini warm passes.",
                        "Expanded bundled Vocabulary Packs to 10 packs and 1,810 curated terms, including "
                            + "default-on Everyday English (505 fixes) plus new Work & Productivity and "
                            + "Science & Academic packs.",
                        "Added optional read-only Obsidian vault indexing in Word Atlas and renamed "
                            + "Add to Dictionary with a new default Hyper+X hotkey.",
                        "Kept mid-sentence pauses unsplit, rescued cancelled dictations into History, "
                            + "and sped up paste delivery into focused apps.",
                        "Removed SraVaani 1.0, Hinglish Apex, Banglish Apex, and Indic Romanization; "
                            + "8 GB Macs default to Parakeet Redux while keeping existing selections."
                    ]
                ),
                ChangelogCategory(
                    name: "Design, Settings & Privacy",
                    icon: "slider.horizontal.3",
                    items: [
                        "Added an opt-out toggle for Share daily usage count in Settings > General.",
                        "Step through Settings sidebar sections with Cmd+1 and Cmd+2, route Configure Command "
                            + "straight to the matching row, and restore foreground activation when opening Settings.",
                        "Added a full Light theme for the fun us preset, refreshed Model Library, "
                            + "trimmed redundant helper text, and expanded VoiceOver labels.",
                        "Push-to-talk on Fn starts immediately on press, and Escape clears search before "
                            + "returning cleanly to the blank Command+Space bar."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.4",
            version: "2.0.4",
            date: "December 23, 2026",
            isLatest: false,
            bannerImageName: nil,
            summary:
                "Faster palette and emoji switching, safer note and clipboard handling, "
                + "steadier shortcuts and dictation, and sharper accessibility across macOS.",
            categories: [
                ChangelogCategory(
                    name: "Speed & Everyday Polish",
                    icon: "bolt.fill",
                    items: [
                        "Opening the launcher again and switching to Emoji search now feel noticeably snappier, "
                            + "with smoother typing when expanded.",
                        "Expanded and collapsed launcher sizing stays steady on shorter screens and adapts cleanly "
                            + "when displays change.",
                        "Rebalanced heading fold arrows in Notes so they sit cleanly beside titles.",
                        "Refined keyboard focus, tooltips, text wrapping for Hindi and Bengali dictation previews, "
                            + "and VoiceOver labels and actions across launcher lists, Emoji, and extensions."
                    ]
                ),
                ChangelogCategory(
                    name: "Notes, Clipboard & Snippets",
                    icon: "doc.text",
                    items: [
                        "Protected unsaved note drafts during saves, disk conflicts, deleting notes, "
                            + "creating daily notes, and renaming folders.",
                        "Preserved clipboard history if clearing fails, and kept newer copies safe when "
                            + "pasting snippets or recovering after cancellations.",
                        "Tightened shutdown handling so pending text pastes finish cleanly without losing your place."
                    ]
                ),
                ChangelogCategory(
                    name: "Dictation, Shortcuts & Settings",
                    icon: "waveform.and.mic",
                    items: [
                        "Fixed saved number preferences that could be ignored when stored as text, "
                            + "including the dictation idle-release timer.",
                        "Switched app-launch tracking to safer macOS notifications to avoid crashes when apps "
                            + "open or quit on macOS 27.",
                        "Hardened dictation cleanup during Mac sleep so the active model is only released "
                            + "when expected.",
                        "Made streaming voice dictation fall back more reliably to a full audio retry "
                            + "whenever sending fails or ends early.",
                        "Clearer shortcut conflict warnings, safer handling in password fields, "
                            + "and improved custom emoji keyword matching.",
                        "Kept selection steady while live search results update, and improved extension "
                            + "error details and reload controls."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.3",
            version: "2.0.3",
            date: "December 19, 2026",
            isLatest: false,
            bannerImageName: "Changelog203",
            summary:
                "Home screen widgets, built-in Bitwarden and Vaultwarden support, Accurate and Instant "
                + "voice modes, faster search sorting, and quieter idle battery use.",
            categories: [
                ChangelogCategory(
                    name: "Widgets, Vault & Launcher",
                    icon: "square.grid.2x2",
                    items: [
                        "Added customizable Home Widgets (Now Playing, Notes, Quicklinks, Weather, Flights, "
                            + "and extension widgets) with a Manage Widgets picker and Compact Bar option.",
                        "Added macOS Focus Filters and unified everyday currency and crypto conversion "
                            + "inside the launcher calculator.",
                        "Added native Bitwarden and Vaultwarden vault support to unlock, browse, edit entries, "
                            + "and copy passwords or two-factor codes directly inside szcast.",
                        "Faster search sorting, fresher System Settings pane scans, and steady list selection "
                            + "while search results update."
                    ]
                ),
                ChangelogCategory(
                    name: "Voice Dictation, Notes & Clipboard",
                    icon: "waveform.and.mic",
                    items: [
                        "Added Accurate and Instant dictation modes, private local spelling controls, and fixes "
                            + "that keep multilingual phrases, repeated numbers, negation words, and self-corrections intact.",
                        "Fixed the “2.” numbered-list prefix bug and prevented duplicate words when continuing "
                            + "dictation across pauses.",
                        "Refined Obsidian-style Live Preview Notes formatting, clipboard pinned-entry copying, "
                            + "and safer paste recovery."
                    ]
                ),
                ChangelogCategory(
                    name: "Battery Life & Extension Reliability",
                    icon: "battery.100percent",
                    items: [
                        "Stopped unnecessary background polling when System Stats, Now Playing, or Home Widgets "
                            + "are hidden, and released idle voice workers automatically on sleep or memory pressure.",
                        "Improved Raycast extensions so Forms remember focus when stepping back, search dropdowns "
                            + "keep your selection across refreshes, background permissions stay verified, "
                            + "and closed commands shut down cleanly."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.2",
            version: "2.0.2",
            date: "December 10, 2026",
            isLatest: false,
            bannerImageName: "Changelog202",
            summary:
                "Word Atlas vocabulary learning, personal Voice Profile insights, faster voice cleanup, "
                + "Obsidian-style Live Preview notes, adaptive local search, and cleaner model settings.",
            categories: [
                ChangelogCategory(
                    name: "Voice Dictation & Word Atlas",
                    icon: "waveform.and.mic",
                    items: [
                        "Added a Word Atlas tab that learns custom terms from your edits, screen context, "
                            + "Mac apps and files, priority folders, and optional Markdown or Obsidian notes.",
                        "Added a personal Voice Profile banner and shareable summary card in Dictation Insights "
                            + "after 500 spoken words.",
                        "Faster dictation startup and text cleanup, plus silent learning from your edits "
                            + "to improve future spelling and formatting.",
                        "Long hold-to-dictate recordings keep all audio safely, terminal windows guard against "
                            + "unwanted rewrite mode, and pasting into remote desktops and modern editors is more reliable.",
                        "Added a second raw dictation shortcut that skips AI cleanup, "
                            + "plus CSV import, export, and undo for Blocked Words."
                    ]
                ),
                ChangelogCategory(
                    name: "Models, AI & Adaptive Search",
                    icon: "sparkles",
                    items: [
                        "Combined voice engines and S1-mini text cleanup into one Models tab alongside BYOK & Routing, "
                            + "and tucked advanced dictation options into collapsible sections.",
                        "Added adaptive local search across apps, files, clipboard, snippets, quicklinks, notes, "
                            + "emojis, and windows — stored only on your Mac, never tracking passwords or 2FA codes.",
                        "Opening the launcher or AI Chat no longer plays an alert beep over terminal windows "
                            + "or empty text selections."
                    ]
                ),
                ChangelogCategory(
                    name: "Notes, Systems Reader & Fixes",
                    icon: "note.text",
                    items: [
                        "Upgraded Notes with always-on Live Preview, callout boxes, highlighted text, interactive tables, "
                            + "code copy buttons, slash and page-link menus, math formatting, and zoom shortcuts.",
                        "Added Systems Reader in Extended Features to save browser tabs, copied links, "
                            + "and selections with automatic YouTube transcript capture.",
                        "Restored the dark app icon, made Plus Jakarta Sans the default font, and fixed 2FA Escape "
                            + "closing, DuckDuckGo Email tokens, and extension scripts and Finder actions."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.1",
            version: "2.0.1",
            date: "December 3, 2026",
            isLatest: false,
            summary:
                "Your opening sentences stay safe when you pause while speaking, "
                + "self-corrections keep your sentence intact, and vault and 2FA previews are clearer.",
            categories: [
                ChangelogCategory(
                    name: "Voice Dictation",
                    icon: "waveform.and.mic",
                    items: [
                        "Pausing between sentences no longer cuts off your opening words with any voice or cleanup model.",
                        "Spoken corrections like “no wait” or “actually make that” update the right part instead of "
                            + "wiping earlier words.",
                        "Added a toggle to control automatic word corrections when AI Polish is turned off."
                    ]
                ),
                ChangelogCategory(
                    name: "Vaults, 2FA & Search",
                    icon: "sparkles",
                    items: [
                        "Cleaner home search with extra category tabs removed from the top bar.",
                        "Password vaults now work natively inside szcast with no extra tools needed, alongside an "
                            + "upgraded 2FA code manager."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "2.0.0",
            version: "2.0.0",
            date: "December 2, 2026",
            isLatest: false,
            summary:
                "A fresh redesign across Settings, 6 color themes that match Light or Dark mode, "
                + "AI emoji search, built-in meeting notes, and Touch ID vaults.",
            categories: [
                ChangelogCategory(
                    name: "Look & Settings",
                    icon: "paintbrush.pointed",
                    items: [
                        "Every Settings page and popup now uses clean rounded cards and follows all 6 color themes, "
                            + "including Light Mode.",
                        "Added a dedicated Appearance page for themes and font sizes, and simplified General and Commands.",
                        "Plus Jakarta Sans now gives the app its out-of-box look, and you can still switch to your "
                            + "Mac’s own font."
                    ]
                ),
                ChangelogCategory(
                    name: "AI, Emoji & Model Library",
                    icon: "sparkles",
                    items: [
                        "Search emojis by describing what you mean — press Tab for instant AI suggestions.",
                        "Reorganized Model Library into Voice, Text Models, and API Keys with simpler Groq and Deepgram setup.",
                        "Selected text pulls straight into Quick AI and AI Chat, alongside built-in Agent Mode and Web Search."
                    ]
                ),
                ChangelogCategory(
                    name: "Meeting Notes & Voice",
                    icon: "waveform.and.mic",
                    items: [
                        "Added Meeting Notetaker to record your mic and call audio, summarize what you missed live, "
                            + "and jump to timestamps.",
                        "Added regional Indian voice models and smoother performance for 8 GB Macs."
                    ]
                ),
                ChangelogCategory(
                    name: "Passwords & Mac Controls",
                    icon: "lock.shield",
                    items: [
                        "Unlock your KeeSZ password vault with Touch ID without repeated keychain popups after updates.",
                        "Added Open With search (⌘K / ⌘O) for files and clearer upload and download speeds in the menu bar."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.6",
            version: "1.1.6",
            date: "November 23, 2026",
            isLatest: false,
            summary:
                "Cleaner spacing across every window, a wider live dictation pill for long rewrites, "
                + "and Settings text size sliders.",
            categories: [
                ChangelogCategory(
                    name: "Clean Layout & Look",
                    icon: "ruler",
                    items: [
                        "Evened out margins, dividers, and button spacing across Settings cards and chat sidebars.",
                        "Fixed cut-off checkboxes in AI provider settings."
                    ]
                ),
                ChangelogCategory(
                    name: "Dictation & Text Size",
                    icon: "textformat.size",
                    items: [
                        "The floating dictation pill now widens automatically during rewrite commands so long "
                            + "previews aren’t cut off.",
                        "Added controls in Settings → Appearance to resize Settings titles and subtitles."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.5",
            version: "1.1.5",
            date: "November 21, 2026",
            isLatest: false,
            summary:
                "Menu bar system monitors, an emoji picker with colon shortcuts, side-by-side text compare, "
                + "and deeper snippet search.",
            categories: [
                ChangelogCategory(
                    name: "Menu Bar System Stats",
                    icon: "cpu",
                    items: [
                        "Monitor CPU, memory, disk space, battery health, and internet speeds from your menu bar and Stats view."
                    ]
                ),
                ChangelogCategory(
                    name: "Emoji Picker",
                    icon: "face.smiling",
                    items: [
                        "Search over 1,800 emojis by meaning, type : inside any app for inline suggestions, pick skin "
                            + "tones, and zoom the grid."
                    ]
                ),
                ChangelogCategory(
                    name: "Text Tools & Snippets",
                    icon: "wrench.and.screwdriver",
                    items: [
                        "Convert text across 15+ formats, compare changes side by side (⌘D), preview colors, and "
                            + "highlight code snippets.",
                        "Search inside full snippet text and run or paste AI code replies directly from the action panel (⌘K)."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.4",
            version: "1.1.4",
            date: "November 19, 2026",
            isLatest: false,
            summary:
                "Copied passwords and 2FA codes stay hidden from clipboard history, cleaner Settings groups, "
                + "and smoother Push-to-Talk shortcuts.",
            categories: [
                ChangelogCategory(
                    name: "Privacy & Protection",
                    icon: "lock.shield",
                    items: [
                        "Passwords and 2FA codes stay private when copied and never appear in clipboard history.",
                        "Checks web links before opening and verifies downloaded AI files before installing."
                    ]
                ),
                ChangelogCategory(
                    name: "Simpler Settings & Stability",
                    icon: "slider.horizontal.3",
                    items: [
                        "Grouped Settings into General, Core Features, Extended Features, and About.",
                        "Quick accidental key taps no longer trigger errors in Push-to-Talk mode, and Clean Keyboard "
                            + "unlocks reliably."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.3",
            version: "1.1.3",
            date: "November 17, 2026",
            isLatest: false,
            summary:
                "Speak naturally in Hindi, Bengali, or 65 Indian languages and get instant Romanized text.",
            categories: [
                ChangelogCategory(
                    name: "Indian Languages & Hinglish",
                    icon: "waveform.badge.mic",
                    items: [
                        "Added voice models that turn spoken Hindi directly into Hinglish and Bengali into Banglish.",
                        "Added SraVaani (65 Indian languages), faster live previews, and Bengali language support."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.2",
            version: "1.1.2",
            date: "November 16, 2026",
            isLatest: false,
            summary:
                "More forgiving Fn/Globe key taps, faster Hold-to-Talk start so first syllables aren’t clipped, "
                + "and automatic display profile restore.",
            categories: [
                ChangelogCategory(
                    name: "Faster Shortcuts & Dictation",
                    icon: "keyboard",
                    items: [
                        "Fn/Globe taps work reliably without missing quick presses, and Hold-to-Talk starts sooner so "
                            + "your first word stays intact.",
                        "Pressing ⌘Space now closes szcast from any view, and offline AI cleanup skips waiting if disabled."
                    ]
                ),
                ChangelogCategory(
                    name: "Display Wake Recovery",
                    icon: "sun.max",
                    items: [
                        "Custom screen brightness and warmth profiles automatically re-apply when waking from sleep "
                            + "or plugging in a monitor."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.1",
            version: "1.1.1",
            date: "November 16, 2026",
            isLatest: false,
            summary:
                "Simpler Display Tweaks with Black, Midtone, and White sliders, clearer Settings titles, "
                + "and updated AI app icons.",
            categories: [
                ChangelogCategory(
                    name: "Settings & Display Tweaks",
                    icon: "sun.max",
                    items: [
                        "Restored clear page titles beside the Back and Forward buttons across every Settings screen.",
                        "Added Black, Midtone, and White color sliders, .gammaset profile import, and test strips to "
                            + "Display Tweaks.",
                        "Updated OpenAI and ChatGPT icons with clean dark styling."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.1.0",
            version: "1.1.0",
            date: "November 16, 2026",
            isLatest: false,
            summary:
                "Added the Dictation Insights dashboard with WPM speed and streaks, smoother Display Tweaks dimming, "
                + "and instant-ready voice models.",
            categories: [
                ChangelogCategory(
                    name: "Dictation Insights & Speed",
                    icon: "chart.bar.xaxis",
                    items: [
                        "See your speaking speed (WPM), words dictated, 16-week streaks, and where you dictate most "
                            + "(apps, email, chat).",
                        "Voice models can stay ready in memory so dictating starts without waiting."
                    ]
                ),
                ChangelogCategory(
                    name: "Display & Window Comfort",
                    icon: "macwindow",
                    items: [
                        "Smoothed Blacks and Whites sliders in Display Tweaks to reduce glare without harsh banding.",
                        "Set a comfortable minimum Settings window size and solid headers so text stays crisp."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.9-hotfix",
            version: "1.0.9-hotfix",
            date: "November 15, 2026",
            isLatest: false,
            summary:
                "Fixed see-through Settings titlebars, doubled title shadows, and freezes in vault and Finder actions.",
            categories: [
                ChangelogCategory(
                    name: "Visual & Stability Fixes",
                    icon: "macwindow",
                    items: [
                        "Made Settings headers solid so scrolled content stays cleanly behind them, and removed "
                            + "doubled title text.",
                        "Organized TOTP, password vaults, Finder actions, Display Tweaks, and Clean Keyboard into cleaner cards."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.8",
            version: "1.0.8",
            date: "November 15, 2026",
            isLatest: false,
            summary:
                "Strip tracking tags from links, grab text or QR codes anywhere on screen, "
                + "and see upcoming meetings in your menu bar.",
            categories: [
                ChangelogCategory(
                    name: "Privacy Links & Screen Grab",
                    icon: "text.viewfinder",
                    items: [
                        "Automatically removes tracking codes from copied links, or clean any URL straight from search.",
                        "Select any part of your screen (⌥⇧2) to copy text or scan a QR code straight to your clipboard."
                    ]
                ),
                ChangelogCategory(
                    name: "Menu Bar Meetings & Quick Cards",
                    icon: "wrench.and.screwdriver",
                    items: [
                        "Shows your next Zoom, Google Meet, Teams, or Telemost meeting in the menu bar with one-click join.",
                        "Added live weather, travel times, flight tracking, and text encoding tools right inside search."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.7",
            version: "1.0.7",
            date: "November 13, 2026",
            isLatest: false,
            summary:
                "Smoother dictation: see your words inside the floating pill while talking, "
                + "then paste cleanly once you finish.",
            categories: [
                ChangelogCategory(
                    name: "Cleaner Dictation",
                    icon: "waveform",
                    items: [
                        "Live speech preview stays inside the floating pill instead of shifting text around in your "
                            + "app while you speak.",
                        "Finished text is cleaned up and pasted in a single smooth step."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.6",
            version: "1.0.6",
            date: "November 12, 2026",
            isLatest: false,
            summary:
                "Added built-in two-factor codes, a password vault, quick Finder file moves, "
                + "private email aliases, and Clean Keyboard mode.",
            categories: [
                ChangelogCategory(
                    name: "Built-In Everyday Tools",
                    icon: "lock.shield",
                    items: [
                        "Offline two-factor codes (Hyper + T) with live countdown timers and backup import.",
                        "Password vault with quick copy shortcuts and Finder Move/Copy actions (Hyper + M).",
                        "Create private @duck.com email aliases (Hyper + D) and lock your keyboard briefly while cleaning it."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.5",
            version: "1.0.5",
            date: "November 12, 2026",
            isLatest: false,
            summary:
                "Adjustable text size, inline images in Notes, instant command aliases, and snippet folders.",
            categories: [
                ChangelogCategory(
                    name: "Notes, Snippets & Text Size",
                    icon: "textformat",
                    items: [
                        "Adjust text size (12pt–22pt) across search results, details, and AI chat.",
                        "Type any command alias plus Space to open it right away, group snippets in folders, and view "
                            + "images inside Notes."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.4",
            version: "1.0.4",
            date: "November 11, 2026",
            isLatest: false,
            summary:
                "Turn audio or video files into text from the menu bar, and get Banglish or Hinglish output.",
            categories: [
                ChangelogCategory(
                    name: "File Transcription & Languages",
                    icon: "mic.fill",
                    items: [
                        "Pick any audio or video file from the menu bar to turn it into text and copy it cleanly.",
                        "Turn spoken Bengali and Hindi into easy-to-read Banglish and Hinglish."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.3",
            version: "1.0.3",
            date: "November 10, 2026",
            isLatest: false,
            summary:
                "Translucent Liquid Glass look with a transparency slider and one-click display mirroring.",
            categories: [
                ChangelogCategory(
                    name: "Liquid Glass Look",
                    icon: "sparkles",
                    items: [
                        "Adjust window glass transparency smoothly from 0% to 100%.",
                        "Toggle display mirroring with a single command."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.2",
            version: "1.0.2",
            date: "November 10, 2026",
            isLatest: false,
            summary:
                "Added offline AI voice cleanup, domain word packs for better spelling, "
                + "and automatic music dimming while dictating.",
            categories: [
                ChangelogCategory(
                    name: "Voice Cleanup & Music Dimming",
                    icon: "waveform.badge.plus",
                    items: [
                        "Clean up spoken grammar and punctuation completely offline.",
                        "Added 5 word packs (Tech, Medical, Legal, Brands, Names) plus automatic Apple Music and "
                            + "Spotify dimming while speaking."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.1",
            version: "1.0.1",
            date: "November 9, 2026",
            isLatest: false,
            summary:
                "Live web search inside AI Chat, a menu bar Pomodoro focus timer, and sharper Quicklink icons.",
            categories: [
                ChangelogCategory(
                    name: "Web Search & Focus Timer",
                    icon: "globe",
                    items: [
                        "Search the live web right inside AI Chat with clickable source links.",
                        "Added Focus Timer in the menu bar with gentle sound cues and confetti when finished, plus "
                            + "sharper Quicklink icons."
                    ]
                )
            ]
        ),
        ChangelogRelease(
            id: "1.0.0",
            version: "1.0.0",
            date: "November 8, 2026",
            isLatest: false,
            summary:
                "First release of szcast: a fast, native Mac launcher for apps, files, clipboard, notes, and extensions.",
            categories: [
                ChangelogCategory(
                    name: "Core Launcher",
                    icon: "terminal",
                    items: [
                        "Search apps, files, System Settings, and custom commands from your keyboard.",
                        "Searchable clipboard history (text and images), Quick Look previews (⌘Y), window snapping, "
                            + "and community extensions."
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

    private func filterTitle(_ option: String) -> String {
        option == "All" ? String(localized: "All") : option
    }

    private var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ChangelogData.releases.first?.version ?? "—"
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
                if cat.items.contains(where: { $0.lowercased().contains(q) }) { return true }
            }
            return false
        }
    }

    var body: some View {
        _ = themePreset
        return ScrollView(.vertical, showsIndicators: true) {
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
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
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
                    .accessibilityLabel("Clear search")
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

            Picker("Filter by version", selection: $selectedFilter) {
                ForEach(filterOptions, id: \.self) { opt in
                    Text(filterTitle(opt)).tag(opt)
                }
            }
            .pickerStyle(.segmented)
            .frame(minWidth: 220)
            .labelsHidden()
            .accessibilityLabel("Filter by version")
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

            if let bannerImageName = release.bannerImageName {
                Image(bannerImageName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                    )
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
