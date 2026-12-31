import Foundation

struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    let tab: SettingsTab
    /// Where picking this result lands; nil for the pane itself, which is its own result.
    let target: SettingsTarget?
    let title: String
    let keywords: [String]

    /// Taking the pane from the target is what makes a row filed under the wrong pane unwritable.
    private init(_ target: SettingsTarget, _ title: String, _ keywords: [String]) {
        self.tab = target.tab
        self.target = target
        self.title = title
        self.keywords = keywords
    }

    /// One setting, which its pane marks with a matching `SettingsRowTitle`.
    init(_ anchor: SettingsAnchor, _ title: LocalizedStringResource, keywords: [String] = []) {
        let localized = title.resolved()
        self.init(.row(anchor, localized), localized, keywords + [title.key])
    }

    /// A whole group, for a result no single row answers — a list, or a section's master switch.
    init(group anchor: SettingsAnchor, _ title: LocalizedStringResource, keywords: [String] = []) {
        self.init(.section(anchor), title.resolved(), keywords + [title.key])
    }

    init(pane: SettingsTab, keywords: [String] = []) {
        self.tab = pane
        self.target = nil
        self.title = pane.title
        self.keywords = keywords
    }

    var anchor: SettingsAnchor? { target?.anchor }

    var id: String { "\(tab.title)/\(anchor?.title ?? "")/\(title)" }

    var breadcrumb: String {
        guard let anchor, anchor.title != tab.title else { return tab.title }
        return "\(tab.title) › \(anchor.title)"
    }
}

/// What Settings offers to search. Hand-written: a `Form` can't be asked what rows it holds, so a
/// new row is searchable only once it is listed here.
enum SettingsSearchCatalog {
    struct Query: Sendable {
        let terms: [FuzzyMatch.Query]

        init(_ raw: String) {
            terms = raw.split(whereSeparator: \Character.isWhitespace).map {
                FuzzyMatch.Query(String($0))
            }
        }

        var isEmpty: Bool { terms.isEmpty }
    }

    /// Bare "shortcut"/"shortcuts" should land on the Dictation shortcut row rather than the Apple Shortcuts pane.
    private static let chosenFirst: [String: (anchor: SettingsAnchor, title: String)] = [
        "shortcut": (.dictationCommands, "Shortcut"),
        "shortcuts": (.dictationCommands, "Shortcut")
    ]

    static func results(for raw: String, limit: Int = 50) -> [SettingsSearchEntry] {
        let query = Query(raw)
        guard !query.isEmpty else { return [] }
        // Catalog order is the tie-break, so results don't reshuffle between equal-scoring rows.
        let ranked =
            entries
            .enumerated()
            .compactMap { item -> (entry: SettingsSearchEntry, score: Int, rank: Int)? in
                guard let score = score(query, item.element) else { return nil }
                return (item.element, score, item.offset)
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.rank < $1.rank }
            .map(\.entry)
        return Array(withChosenFirst(ranked, for: raw).prefix(limit))
    }

    private static func withChosenFirst(
        _ results: [SettingsSearchEntry], for rawQuery: String
    ) -> [SettingsSearchEntry] {
        let folded = rawQuery
            .split(whereSeparator: \Character.isWhitespace)
            .map { FuzzyMatch.normalized(String($0)) }
            .joined(separator: " ")
        guard let target = chosenFirst[folded],
              let chosen = entries.first(where: { $0.anchor == target.anchor && $0.title == target.title })
        else { return results }
        return [chosen] + results.filter { $0.id != chosen.id }
    }

    /// Every term must land somewhere; a term matched in the title outranks one found off it.
    private static func score(_ query: Query, _ entry: SettingsSearchEntry) -> Int? {
        var titleScore = 0
        var titleMatches = 0
        for term in query.terms {
            if let match = FuzzyMatch.match(term, candidate: entry.title) {
                titleMatches += 1
                titleScore += match.score
                continue
            }
            guard
                entry.keywords.contains(where: { FuzzyMatch.match(term, candidate: $0) != nil })
                    || FuzzyMatch.match(term, candidate: entry.breadcrumb) != nil
            else { return nil }
        }

        let band: Int
        if titleMatches == query.terms.count {
            band = 2_000_000
        } else if titleMatches > 0 {
            band = 1_000_000
        } else {
            band = 0
        }
        // A pane outranks its own rows, so a bare "clipboard" lands on the pane rather than a row.
        return band + titleScore + (entry.anchor == nil ? 500_000 : 0)
    }

    // MARK: - The index
    // Pane order, then section order within a pane, so this reads as a table of contents.

    static func prewarm() {
        _ = entries
    }

    static let entries: [SettingsSearchEntry] =
        general + appearance + applications + systemSettings + systemActions + commands + quicklinks
        + appleShortcuts + clipboard + snippets + completion + fileSearch + widgets + windowManagement
        + cleanKeyboard + notes + calendar + emoji + ai + quickActions + dictation + notetaker
        + modelLibrary + extensions + backup + displayTweaks + totp + duckDuckGoEmail
        + systemsReader + autofill + keesz + bitwarden + stats + extendedFeatures + changelog + about

    private static let general: [SettingsSearchEntry] = [
        .init(pane: .general, keywords: ["preferences", "settings", "fallbacks", "navigation", "permissions"]),
        .init(
            .generalGeneral, "Language",
            keywords: ["localization", "translation", "locale", "region"]),
        .init(
            .generalGeneral, "Launch at login",
            keywords: ["startup", "login item", "start", "boot"]),
        .init(
            .generalGeneral, "Show in menu bar",
            keywords: ["menubar", "status item", "icon", "hide"]),
        .init(
            .generalGeneral, "Share daily usage count",
            keywords: ["privacy", "analytics", "telemetry", "daily", "installation", "opt out"]),
        .init(
            .generalGeneral, "Automatically check for updates",
            keywords: ["software", "update", "automatic", "disable", "popup"]),
        .init(
            .generalGeneral, "Pop to Root Search",
            keywords: ["reset", "timeout", "back"]),
        .init(
            .generalGeneral, "Escape Key Behavior",
            keywords: ["escape", "esc", "back", "close", "navigate"]),
        .init(
            .generalGeneral, "Auto-switch input source",
            keywords: ["keyboard", "layout", "language", "abc"]),
        .init(
            .generalHyperKey, "Hyper Key",
            keywords: ["modifier", "remap", "caps lock", "capslock"]),
        .init(
            .generalHyperKey, "Quick Press",
            keywords: ["tap", "escape", "single press"]),
        .init(
            .generalHyperKey, "Include Shift (⇧)",
            keywords: ["modifier", "chord"]),
        .init(
            .generalHyperKey, "Secure Input Compatibility",
            keywords: ["password", "secure input", "right control"]),
        .init(
            .generalCalculator, "Number format",
            keywords: ["decimal", "comma", "separator", "locale", "region", "thousands"]),
        .init(
            .generalCalculator, "Enable Flight Tracker",
            keywords: ["flight", "tracker", "airline", "gate", "status", "widget"]),
        .init(
            .generalWeather, "Temperature unit",
            keywords: ["weather", "celsius", "fahrenheit", "region", "degrees"]),
        .init(
            .generalWeather, "Default weather city",
            keywords: ["weather", "location", "city", "widget"]),
        .init(
            .generalSearch, "Show suggestions",
            keywords: ["frequent", "recent", "recommended", "empty", "root search"]),
        .init(
            .generalSearch, "Search sensitivity",
            keywords: ["fuzzy", "strict", "loose", "matching", "typo", "root search"]),
        .init(
            .generalSearch, "Adaptive search learning",
            keywords: ["learn", "history", "ranking", "file search", "local", "adapt"]),
        .init(
            .generalSearch, "Context-aware ranking",
            keywords: ["context", "app", "schedule", "time", "learning"]),
        .init(
            .generalSearch, "Learned ranking",
            keywords: ["reset", "history", "order", "privacy"]),
        .init(
            group: .generalFallbacks, "Fallbacks",
            keywords: ["no results", "empty", "search web", "order"]),
        .init(
            group: .generalNavigation, "Navigation",
            keywords: ["window", "switch", "menu bar", "focus", "raise"]),
        .init(
            .generalNavigation, "Enable navigation",
            keywords: ["window switcher", "menu bar", "accessibility"]),
        .init(
            group: .generalNavigationCommands, "Navigation commands",
            keywords: ["shortcut", "hotkey", "alias", "launcher"]),
        .init(
            .generalMenuSearch, "Show Apple menu items",
            keywords: ["apple menu", "about this mac", "recent items", "sleep", "logo"]),
        .init(
            .generalMenuSearch, "Excluded Applications",
            keywords: ["exclude", "password manager", "ignore", "privacy", "menu bar"]),
        .init(
            group: .generalPermissions, "Permissions",
            keywords: ["privacy", "tcc", "access", "grant"]),
        .init(
            .generalPermissionsAccessibility, "Accessibility",
            keywords: ["paste", "keystrokes", "privacy", "grant"]),
        .init(
            .generalPermissionsFullDiskAccess, "Full Disk Access",
            keywords: ["files", "folders", "uninstall", "leftovers", "privacy", "grant", "fda"]),
        .init(
            .generalPermissionsCalendars, "Calendars",
            keywords: ["events", "privacy", "grant", "eventkit"]),
        .init(
            .generalPermissionsMicrophone, "Microphone",
            keywords: ["dictation", "recording", "privacy", "grant"]),
        .init(
            group: .generalDeepLinks, "Deeplinks",
            keywords: ["link", "url", "szcast://", "allow", "karabiner", "shortcuts", "automation"])
    ]

    private static let appearance: [SettingsSearchEntry] = [
        .init(
            pane: .appearance,
            keywords: [
                "theme", "dark", "light", "font", "typography", "window mode",
                "size", "fun us", "studio dark", "plus jakarta sans"
            ]),
        .init(
            .appearanceAppearance, "Appearance",
            keywords: ["dark", "light", "mode", "theme", "fun us", "studio dark"]),
        .init(
            .appearanceAppearance, "Icon style",
            keywords: ["icon", "theme", "dark", "tinted", "clear"]),
        .init(
            .appearanceAppearance, "Theme preset",
            keywords: ["theme", "palette", "fun us", "studio dark", "oled", "nordic", "espresso"]),
        .init(
            .appearanceAppearance, "Show animations",
            keywords: ["motion", "transitions", "reduce motion", "effects", "instant"]),
        .init(
            .appearanceAppearance, "Interface size",
            keywords: ["text size", "font size", "scale", "zoom", "bigger", "larger", "legible"]),
        .init(
            .appearanceAppearance, "Result title font size",
            keywords: ["font", "size", "text", "launcher", "result", "title", "typography"]),
        .init(
            .appearanceAppearance, "Subtitle font size",
            keywords: ["font", "size", "text", "launcher", "subtitle", "typography"]),
        .init(
            .appearanceAppearance, "Custom font",
            keywords: ["font", "family", "launcher", "typeface", "typography"]),
        .init(
            .appearanceAppearance, "Settings font",
            keywords: ["font", "family", "settings", "plus jakarta sans", "typeface", "typography"]),
        .init(
            .appearanceAppearance, "Settings title font size",
            keywords: ["font", "size", "text", "settings", "title", "larger", "bigger", "typography"]),
        .init(
            .appearanceAppearance, "Settings subtitle font size",
            keywords: ["font", "size", "text", "settings", "subtitle", "description", "caption", "typography"]),
        .init(
            .appearanceAppearance, "Window mode",
            keywords: ["compact", "expanded", "slim", "search bar", "small"]),
        .init(
            group: .appearanceCompactShortcuts, "Compact Shortcuts",
            keywords: ["slots", "buttons", "reorder", "clipboard", "emoji", "notes", "schedule", "quick ai"]),
        .init(
            .appearanceAppearance, "Follow the cursor across displays",
            keywords: ["monitor", "screen", "pointer", "multi display"]),
        .init(
            .appearanceAppearance, "Drag to move the launcher",
            keywords: ["move", "position", "window"])
    ]

    private static let applications: [SettingsSearchEntry] = [
        .init(pane: .applications, keywords: ["apps", "index", "launcher"]),
        .init(
            .applicationsApplications, "Enable Applications",
            keywords: ["hide apps", "visibility"]),
        .init(
            group: .applicationsSearchScopes, "Search Scopes",
            keywords: ["folders", "indexed", "locations", "add folder"]),
        .init(
            group: .applicationsApplications, "Aliases and shortcuts",
            keywords: ["alias", "hotkey", "per app", "hide"])
    ]

    private static let systemSettings: [SettingsSearchEntry] = [
        .init(
            pane: .systemSettings,
            keywords: ["panes", "preferences", "macos"]),
        .init(
            .systemSettingsSystemSettings, "Enable System Settings",
            keywords: ["hide panes", "visibility"])
    ]

    private static let systemActions: [SettingsSearchEntry] = [
        .init(
            pane: .systemActions,
            keywords: ["sleep", "lock", "restart", "shut down", "empty trash"]),
        .init(
            .systemActionsSystemActions, "Enable System Actions",
            keywords: ["hide", "visibility"])
    ]

    private static let commands: [SettingsSearchEntry] = [
        .init(
            pane: .commands,
            keywords: ["custom", "script", "shell", "terminal", "hotkey", "launch"]),
        .init(
            .commandsLaunchShortcut, "Launch szcast",
            keywords: ["show launcher", "global shortcut", "hotkey", "shortcut", "summon", "palette"]),
        .init(
            group: .commandsSuggestedShortcuts, "Suggested Shortcuts",
            keywords: ["suggested", "recommended", "frequent", "hotkey", "shortcut"]),
        .init(
            .commandsCommands, "Enable Commands",
            keywords: ["hide", "visibility"]),
        .init(
            .commandsCustomCommands, "Enable custom commands",
            keywords: ["script", "shell"]),
        .init(
            .commandsCustomCommands, "Add Custom Command",
            keywords: ["new", "script", "shell", "shortcut"]),
        .init(
            .commandsCustomCommands, "Import Raycast Scripts",
            keywords: ["raycast", "script", "folder", "directory", "migrate"])
    ]

    private static let quicklinks: [SettingsSearchEntry] = [
        .init(pane: .quicklinks, keywords: ["url", "bookmark", "link"]),
        .init(
            .quicklinksQuicklinks, "Enable quicklinks",
            keywords: ["url", "bookmark"]),
        .init(
            .quicklinksQuicklinks, "Add Quicklink",
            keywords: ["new", "url", "bookmark", "alias"]),
        .init(
            group: .quicklinksCommands, "Quicklink commands",
            keywords: ["shortcut", "launcher", "search", "import", "export"]),
        .init(
            .quicklinksBehaviour, "Open in a new window",
            keywords: ["browser", "tab"]),
        .init(
            .quicklinksBehaviour, "Pass selected text as argument",
            keywords: ["selection", "hotkey", "shortcut", "argument"]),
        .init(
            .quicklinksBehaviour, "Confirm before deleting",
            keywords: ["ask", "delete", "prompt"]),
        .init(
            .quicklinksImportExport, "Import quicklinks",
            keywords: ["json", "restore"]),
        .init(
            .quicklinksImportExport, "Export quicklinks",
            keywords: ["json", "backup"])
    ]

    private static let appleShortcuts: [SettingsSearchEntry] = [
        .init(pane: .appleShortcuts, keywords: ["shortcuts app", "automation", "workflow"]),
        .init(
            .appleShortcutsAppleShortcuts, "Enable Apple Shortcuts",
            keywords: ["shortcuts app", "automation", "workflow"]),
        .init(
            group: .appleShortcutsShortcuts, "Aliases and shortcuts",
            keywords: ["alias", "hotkey", "hide"])
    ]

    private static let ai: [SettingsSearchEntry] = [
        .init(
            pane: .ai, keywords: ["chat", "quick ai", "llm", "mcp", "presets"]),
        .init(.aiAI, "Enable AI", keywords: ["chat", "llm"]),
        .init(.aiAI, "Model", keywords: ["default model", "llm", "provider", "ai", "select"]),
        .init(.aiAI, "Reasoning effort", keywords: ["thinking", "effort", "reasoning"]),
        .init(
            .aiAI, "Providers",
            keywords: [
                "api key", "byok", "openai", "gemini", "groq", "ollama",
                "manage providers"
            ]),
        .init(.aiChat, "Web search", keywords: ["browse", "internet"]),
        .init(.aiChat, "Suggested replies", keywords: ["choices", "chips", "follow-up", "buttons"]),
        .init(.aiChat, "Expand thinking", keywords: ["reasoning", "thoughts", "collapse", "fold", "unfold"]),
        .init(
            .aiChat, "Response length",
            keywords: [
                "concise", "balanced", "detailed", "brevity", "short", "verbose", "length",
                "quick ai"
            ]),
        .init(.aiChat, "Tool call rounds", keywords: ["mcp", "tools", "limit", "loop", "agent", "unlimited"]),
        .init(.aiChat, "Agent memory", keywords: ["agent", "memory", "workdir", "markdown", "MEMORY.md"]),
        .init(
            .aiConversations, "Opens to",
            keywords: ["new chat", "last", "summon", "resume", "window", "quick ai"]),
        .init(
            .aiConversations, "Start a new conversation after",
            keywords: ["idle", "timeout", "fresh"]),
        .init(
            .aiConversations, "Keep conversations",
            keywords: ["retention", "delete", "history", "privacy"]),
        .init(
            .aiSystemPrompt, "Send a system prompt",
            keywords: ["instructions", "persona"]),
        .init(
            group: .aiChatPresets, "Chat Presets",
            keywords: ["persona", "assistant", "instructions", "system prompt"]),
        .init(
            .aiChatPresets, "Add Chat Preset",
            keywords: ["new", "assistant", "persona", "instructions", "system prompt"]),
        .init(
            group: .aiChatPrompts, "Prompts",
            keywords: ["templates", "variables", "slash", "shortcuts"]),
        .init(
            .aiChatPrompts, "Add Prompt",
            keywords: ["new", "template", "variable", "prompt"]),
        .init(
            .aiMCPServers, "Enable MCP servers",
            keywords: ["tools", "model context protocol"]),
        .init(
            .aiMCPServers, "Add MCP Server",
            keywords: ["tools", "model context protocol", "stdio"]),
        .init(
            group: .aiCommands, "AI commands",
            keywords: ["shortcut", "launcher", "chat"])
    ]

    private static let quickActions: [SettingsSearchEntry] = [
        .init(
            pane: .quickActions,
            keywords: ["selected text", "rewrite", "translate", "summarize"]),
        .init(
            .quickActionsQuickActions, "Enable Quick Actions",
            keywords: ["selected text", "accessibility"]),
        .init(
            group: .quickActionsActions, "Actions",
            keywords: ["shortcut", "replace", "preview", "customize"]),
        .init(
            .quickActionsActions, "Add Quick Action",
            keywords: ["new", "custom", "prompt", "instructions", "alias"]),
        .init(
            .quickActionsTranslate, "Translate to",
            keywords: ["language", "locale"])
    ]

    private static let dictation: [SettingsSearchEntry] = [
        .init(
            pane: .dictation,
            keywords: [
                "speech", "voice", "transcription", "microphone",
                "models", "model library", "download", "parakeet",
                "s1-mini", "groq", "providers", "llm",
                "vocabulary", "word atlas", "dictionary", "snippets", "auto-learned", "learned words"
            ]),
        .init(.dictationDictation, "Enable Dictation"),
        .init(.dictationCommands, "Recording mode"),
        .init(.dictationCommands, "Shortcut"),
        .init(.dictationCommands, "Add to Dictionary", keywords: [
            "dictionary", "word", "vocabulary", "hotkey", "shortcut", "add"
        ]),
        .init(.dictationCommands, "Play sounds", keywords: ["sound", "chime", "beep", "audio", "feedback"]),
        .init(.dictationOutput, "Input device", keywords: ["microphone", "audio", "input"]),
        .init(.dictationOutput, "Media during dictation", keywords: ["audio", "pause", "mute", "duck", "music"]),
        .init(.dictationOutput, "Self-Learning Dictionary", keywords: ["word atlas", "auto-learn", "learned", "corrections"]),
        .init(.dictationOutput, "Blocked words", keywords: [
            "blocked", "ignore", "never learn", "csv", "spreadsheet", "words", "word atlas"
        ]),
        .init(.dictationOutput, "Cleanup mode", keywords: ["s1", "polish", "clean", "normalize", "fast", "smart", "rules"]),
        .init(.dictationOutput, "Cleanup model", keywords: ["cleanup", "polish", "s1-mini", "groq", "byok", "local"]),
        .init(.dictationOutput, "Screen context awareness", keywords: [
            "context", "window", "screen", "accessibility", "vocabulary", "word atlas"
        ]),
        .init(.dictationOutput, "Screen OCR fallback", keywords: ["ocr", "vision", "screen recording", "context", "word atlas"]),
        .init(.dictationOutput, "Mac word repository", keywords: [
            "repository", "learn", "apps", "files", "notes", "history", "word atlas"
        ]),
        .init(.dictationOutput, "Automatic Mac scan", keywords: [
            "automatic", "folders", "files", "mac", "word repository", "word atlas"
        ]),
        .init(.dictationOutput, "Priority folders", keywords: [
            "focus", "folders", "include", "word repository", "vocabulary", "word atlas"
        ]),
        .init(.dictationOutput, "Learn from Markdown files", keywords: [
            "markdown", "md", "obsidian", "vault", "notes", "word repository", "word atlas"
        ]),
        .init(.dictationOutput, "Direct Obsidian vault (read-only)", keywords: [
            "obsidian", "vault", "markdown", "read-only"
        ]),
        .init(.dictationOutput, "Share spelling hints", keywords: ["vocabulary", "privacy", "cloud", "hints"]),
        .init(.dictationOutput, "Audio archive retention", keywords: ["history", "recordings", "m4a", "retention", "days"])
    ]

    private static let modelLibrary: [SettingsSearchEntry] = [
        .init(
            pane: .modelLibrary,
            keywords: [
                "models", "model library", "superwhisper", "download", "parakeet",
                "s1-mini", "gguf", "text models",
                "deepgram", "groq", "byok", "api key", "cloud", "offline"
            ]),
        .init(group: .modelLibrarySpeech, "Groq API key", keywords: ["cloud", "groq", "whisper", "byok", "api", "stt"]),
        .init(group: .modelLibrarySpeech, "Deepgram model", keywords: ["deepgram", "nova-3", "nova-2", "cloud", "stt"]),
        .init(group: .modelLibrarySpeech, "Deepgram API key", keywords: ["deepgram", "cloud", "byok", "api", "stt"]),
        .init(
            group: .modelLibraryTextModels, "Local Text Models",
            keywords: ["text models", "s1-mini", "gguf", "download", "import", "offline", "cleanup"]),
        .init(
            .modelLibraryAIModels, "Bring Your Own Key (BYOK)",
            keywords: [
                "byok", "openai", "gemini", "groq", "custom",
                "api key", "connection", "base url", "endpoint"
            ]),
        .init(
            .modelLibraryAIModels, "Providers",
            keywords: [
                "sign in", "connect", "codex", "claude", "grok", "xai", "opencode", "cursor",
                "api key", "connection", "base url", "openai", "gemini", "groq",
                "ollama", "ram"
            ]),
        .init(.modelLibraryAIModels, "Default model", keywords: ["llm", "gpt", "claude", "grok", "ollama", "ai"]),
        .init(.modelLibraryAIModels, "Reasoning effort", keywords: ["thinking", "effort", "deepseek"]),
        .init(.modelLibraryAIModels, "Quick Actions model", keywords: ["quick actions", "llm", "override"]),
        .init(.modelLibraryAIModels, "Dictation cleanup model", keywords: [
            "dictation", "cleanup", "polish", "s1-mini", "groq", "byok"
        ])
    ]

    private static let notetaker: [SettingsSearchEntry] = [
        .init(
            pane: .notetaker,
            keywords: [
                "meeting", "meetings", "notes", "notetaker", "transcript", "transcript studio",
                "summary", "action items", "decisions", "my thoughts", "ask ai", "otter", "granola",
                "zoom", "meet", "teams", "call detection", "wispr"
            ]),
        .init(.notetakerNotetaker, "Enable Notetaker", keywords: ["meeting", "notes", "recording"]),
        .init(.notetakerDetection, "Automatically detect calls", keywords: ["zoom", "meet", "teams", "slack", "facetime"]),
        .init(.notetakerDetection, "Start Notetaker automatically", keywords: ["auto start", "call"]),
        .init(.notetakerDetection, "Stop Notetaker when call ends", keywords: ["auto stop", "call"]),
        .init(.notetakerDetection, "Maximum recording length", keywords: ["timeout", "cap", "duration", "hours"]),
        .init(.notetakerRecording, "Capture system audio", keywords: ["process tap", "others", "dual track"]),
        .init(.notetakerRecording, "Start meetings muted", keywords: ["mute", "mic"]),
        .init(.notetakerAI, "Use fallback AI providers", keywords: ["groq", "openai", "anthropic", "gemini", "fallback"]),
        .init(.notetakerAI, "Default template", keywords: ["1-on-1", "standup", "discovery", "executive", "template"]),
        .init(.notetakerAI, "Summary synthesis style", keywords: ["autonomy", "strict", "balanced", "comprehensive"]),
        .init(.notetakerImport, "Import transcripts & media", keywords: [
            "otter", "granola", "youtube", "podcast", "audio", "cli"
        ]),
        .init(group: .notetakerCommands, "Commands", keywords: ["shortcut", "record", "notetaker"])
    ]

    private static let fileSearch: [SettingsSearchEntry] = [
        .init(
            pane: .fileSearch,
            keywords: ["files", "folders", "find", "disk"]),
        .init(
            .fileSearchFileSearch, "Enable File Search",
            keywords: ["index", "disk", "show in launcher", "root search"]),
        .init(
            group: .fileSearchFullDiskAccess, "Full Disk Access",
            keywords: ["permission", "privacy", "grant", "fda"]),
        .init(
            group: .fileSearchIndex, "File index",
            keywords: ["rebuild", "refresh", "reindex", "indexed files"]),
        .init(
            group: .fileSearchCommands, "File search commands",
            keywords: ["shortcut", "launcher"]),
        .init(
            group: .fileSearchSearchScopes, "Search Scopes",
            keywords: ["folders", "locations", "home", "whole disk", "add folder"]),
        .init(
            .fileSearchSearchScopes, "Include hidden files",
            keywords: ["dotfiles", "dot folders", "invisible"]),
        .init(
            group: .fileSearchIgnorePatterns, "Ignore Patterns",
            keywords: ["exclude", "glob", "node_modules", "skip", "ignore folder"])
    ]

    private static let notes: [SettingsSearchEntry] = [
        .init(pane: .notes, keywords: ["markdown", "scratchpad", "floating"]),
        .init(
            .notesNotes, "Enable Notes",
            keywords: ["markdown", "scratchpad"]),
        .init(
            .notesOptions, "Font Size",
            keywords: ["font", "text", "size", "zoom", "scale", "typography"]),
        .init(
            .notesOptions, "Show Formatting Bar",
            keywords: ["toolbar", "format bar", "buttons", "bold", "heading", "markdown"]),
        .init(
            .notesOptions, "Show in Menu Bar",
            keywords: ["status bar", "menu bar icon", "status item", "toolbar icon"]),
        .init(
            .notesOptions, "Notes Folder",
            keywords: ["location", "path", "dotfiles", "files", "markdown"]),
        .init(
            group: .notesCommands, "Notes commands",
            keywords: ["shortcut", "new note", "search notes"])
    ]

    private static let snippets: [SettingsSearchEntry] = [
        .init(
            pane: .snippets,
            keywords: ["expansion", "keyword", "text replacement", "template"]),
        .init(
            .snippetsSnippets, "Enable snippets",
            keywords: ["expansion", "keystrokes", "accessibility"]),
        .init(
            group: .snippetsCommands, "Snippet commands",
            keywords: ["shortcut", "hotkey", "launcher", "browser"]),
        .init(
            .snippetsLibrary, "New Snippet",
            keywords: ["add", "keyword", "expansion"]),
        .init(
            .snippetsLibrary, "Snippets Folder",
            keywords: ["reveal", "finder", "markdown", "files", "location", "path", "dotfiles"])
    ]

    private static let widgets: [SettingsSearchEntry] = [
        .init(
            pane: .widgets,
            keywords: ["widgets", "root search", "cards", "weather", "schedule", "now playing", "notes", "focus", "flight"]),
        .init(
            .widgetsWidgets, "Show widgets",
            keywords: ["hide", "show", "toggle", "root search", "row"]),
        .init(
            .widgetsWidgets, "Show Widgets in Compact Mode",
            keywords: ["compact mode", "widgets", "shortcuts", "bar"]),
        .init(
            .widgetsWidgets, "Manage Widgets",
            keywords: ["add", "remove", "resize", "reorder", "configure"]),
        .init(
            group: .widgetsCommands, "Commands",
            keywords: ["manage widgets", "toggle widget visibility", "shortcut", "alias", "hotkey"])
    ]

    private static let windowManagement: [SettingsSearchEntry] = [
        .init(
            pane: .windowManagement,
            keywords: ["tile", "halves", "thirds", "maximize", "snap", "layouts", "arrangement"]),
        .init(
            .windowManagementWindowManagement, "Enable window management",
            keywords: ["tile", "accessibility"]),
        .init(
            .windowManagementOptions, "Cycling",
            keywords: ["repeat", "thirds", "halves", "displays", "monitor", "screens"]),
        .init(
            .windowManagementOptions, "Gap between windows",
            keywords: ["padding", "spacing", "margin", "points"]),
        .init(
            .windowManagementOptions, "Wrap around displays",
            keywords: ["next display", "previous display", "monitor", "screens", "loop"]),
        .init(
            .windowManagementOptions, "Keep aspect ratio",
            keywords: ["next display", "previous display", "monitor", "scale", "resize"]),
        .init(
            .windowManagementOptions, "Shortcut preset",
            keywords: ["rectangle", "magnet", "spectacle", "defaults", "import", "shortcuts"]),
        .init(
            group: .windowManagementOptions, "Window commands",
            keywords: ["shortcut", "alias", "left half", "maximize", "center"]),
        .init(
            group: .windowManagementLayoutCommands, "Layout and room commands",
            keywords: [
                "shortcut", "launcher", "create layout", "capture", "switch room", "create room"
            ]),
        .init(
            group: .windowManagementLayouts, "Window Layouts",
            keywords: [
                "layout", "arrangement", "workspace", "preset", "restore windows",
                "multi display", "monitor", "alias"
            ]),
        .init(
            .windowManagementLayouts, "Show layouts in launcher",
            keywords: ["hide", "visibility", "search"]),
        .init(
            .windowManagementLayouts, "New Layout",
            keywords: ["add", "create", "arrangement", "preset"]),
        .init(
            .windowManagementLayouts, "Create Layout from Current Windows",
            keywords: ["capture", "snapshot", "current", "save arrangement"]),
        .init(
            group: .windowManagementRooms, "Rooms",
            keywords: [
                "room", "project", "workspace", "tile", "focus", "columns", "grid", "stack",
                "hide other apps", "switch project", "alias"
            ]),
        .init(
            .windowManagementRooms, "Show rooms in launcher",
            keywords: ["hide", "visibility", "search"]),
        .init(
            .windowManagementRooms, "New Room",
            keywords: ["add", "create", "project", "windows"]),
        .init(
            group: .windowManagementCustomSizes, "Custom Sizes",
            keywords: ["custom", "size", "resize", "dimensions", "pixels", "points", "percent", "alias"]),
        .init(
            .windowManagementCustomSizes, "New Custom Size",
            keywords: ["add", "create", "resize", "window size"])
    ]

    private static let clipboard: [SettingsSearchEntry] = [
        .init(
            pane: .clipboard,
            keywords: ["paste", "history", "copy", "pasteboard"]),
        .init(
            .clipboardClipboard, "Enable Clipboard History",
            keywords: ["disable", "turn off", "monitor", "record", "privacy"]),
        .init(
            group: .clipboardCommands, "Clipboard commands",
            keywords: ["shortcut", "hotkey", "launcher", "paste", "browser"]),
        .init(
            .clipboardHistory, "Keep history for",
            keywords: ["retention", "delete", "privacy", "expire"]),
        .init(
            .clipboardHistory, "Search text in images and PDFs",
            keywords: ["OCR", "recognize", "scan", "screenshot", "background", "idle"]),
        .init(
            .clipboardHistory, "Fetch website previews for links",
            keywords: ["URL", "link", "preview", "website", "title", "image", "metadata"]),
        .init(
            .clipboardHistory, "Default action",
            keywords: ["enter", "return", "paste", "copy", "primary"]),
        .init(
            group: .clipboardDisabledApplications, "Excluded Applications",
            keywords: ["exclude", "password manager", "ignore", "privacy"]),
        .init(
            .clipboardHistory, "Clear history",
            keywords: ["delete", "erase", "wipe"])
    ]

    private static let emoji: [SettingsSearchEntry] = [
        .init(
            pane: .emoji,
            keywords: ["picker", "character", "unicode", "smiley"]),
        .init(
            group: .emojiCommands, "Emoji commands",
            keywords: ["shortcut", "hotkey", "launcher", "picker"]),
        .init(
            .emojiAppearance, "Emoji Skin Tone",
            keywords: ["colour", "color", "fitzpatrick", "default"]),
        .init(
            .emojiAppearance, "Column Count",
            keywords: ["columns", "density", "zoom", "six", "eight", "ten"])
    ]

    private static let calendar: [SettingsSearchEntry] = [
        .init(
            pane: .calendar,
            keywords: ["meetings", "events", "zoom", "join", "schedule"]),
        .init(
            .calendarCalendar, "Join meetings from szcast",
            keywords: ["zoom", "meet", "teams", "permission"]),
        .init(
            .calendarCalendar, "Upcoming meetings in launcher",
            keywords: ["count", "limit", "events"]),
        .init(
            .calendarJoining, "Show the meeting card",
            keywords: ["hud", "timing", "early", "reminder"]),
        .init(
            .calendarJoining, "Auto Join Meetings",
            keywords: ["automatic", "start"]),
        .init(
            .calendarJoining, "Only join known meeting services",
            keywords: ["zoom", "meet", "teams", "links", "placeholder", "skip"]),
        .init(
            .calendarJoining, "Confirm before joining",
            keywords: ["ask", "prompt"]),
        .init(
            .calendarJoining, "Camera Preview",
            keywords: ["webcam", "mirror", "video", "check"]),
        .init(
            .calendarJoining, "Suggest meeting recording",
            keywords: ["record", "notetaker", "transcript", "prompt"]),
        .init(
            .calendarJoining, "Open Meeting Links In",
            keywords: ["browser", "chrome", "safari", "firefox", "meet", "web"]),
        .init(
            .calendarMenuBar, "Calendar in Menu Bar",
            keywords: ["status item", "menubar", "date"]),
        .init(
            .calendarMenuBar, "Days to Show",
            keywords: ["tomorrow", "week", "next 7 days", "range", "agenda", "schedule"]),
        .init(
            .calendarMenuBar, "Show Upcoming Events",
            keywords: ["menubar", "next event", "title"]),
        .init(
            .calendarMenuBar, "Only show events with meetings",
            keywords: ["links", "filter", "menubar"]),
        .init(
            .calendarMenuBar, "Hide when there are no upcoming events",
            keywords: ["empty", "idle", "menubar", "space"]),
        .init(
            .calendarMenuBar, "Hide Current Event",
            keywords: ["started", "time left", "menubar"]),
        .init(
            group: .calendarCommands, "Calendar commands",
            keywords: ["shortcut", "launcher", "join", "schedule", "create event"]),
        .init(
            group: .calendarCalendars, "Calendars",
            keywords: ["accounts", "sources", "choose", "icloud", "google"])
    ]

    private static let extensions: [SettingsSearchEntry] = [
        .init(
            pane: .extensions,
            keywords: ["raycast", "plugins", "store", "javascript"]),
        .init(
            .extensionsExtensions, "Enable extensions",
            keywords: ["raycast", "third party", "javascript"]),
        .init(
            .extensionsInstall, "Search extensions",
            keywords: ["store", "browse", "install"]),
        .init(
            .extensionsInstall, "Install from GitHub",
            keywords: ["source", "build", "repository", "package manager", "pnpm", "npm", "yarn", "bun"]),
        .init(
            .extensionsInstall, "Import from Raycast",
            keywords: ["migrate", "existing"]),
        .init(
            .extensionsInstall, "Add from folder",
            keywords: ["local", "develop", "sideload"]),
        .init(
            group: .extensionsInstalled, "Installed extensions",
            keywords: [
                "library", "uninstall", "update", "preferences", "appearance", "alias", "shortcut"
            ]),
        .init(
            group: .extensionsCompatibility, "Compatibility",
            keywords: ["supported", "unsupported", "raycast api"]),
        .init(
            .extensionsStorage, "Leftover files",
            keywords: ["clean up", "disk", "reclaim", "cache"])
    ]

    private static let backup: [SettingsSearchEntry] = [
        .init(
            pane: .backup,
            keywords: ["export", "import", "restore", "migrate", "raycast"]),
        .init(
            .backupExport, "Export Backup",
            keywords: ["save", "szcast file", "archive"]),
        .init(
            .backupImport, "Backup File",
            keywords: ["restore", "choose", "szcast file"]),
        .init(
            .backupImportFromRaycast, "Raycast Export",
            keywords: ["migrate", "rayconfig", "passphrase"]),
        .init(
            .backupSettingsFile, "Sync settings file",
            keywords: ["settings.json", "config", "json", "dotfiles", ".config", "edit"])
    ]

    private static let displayTweaks: [SettingsSearchEntry] = [
        .init(
            pane: .displayTweaks,
            keywords: [
                "gamma", "display", "monitor", "rgb", "shadows", "highlights", "blacks", "whites", "contrast", "brightness", "lut"
            ]),
        .init(
            group: .displayTweaksGamma, "Hardware Gamma",
            keywords: ["gamma", "lut", "hardware", "curve", "calibration"])
    ]

    private static let cleanKeyboard: [SettingsSearchEntry] = [
        .init(
            pane: .cleanKeyboard,
            keywords: ["clean", "keyboard", "lock", "keys", "cleaning", "wipe"])
    ]

    private static let totp: [SettingsSearchEntry] = [
        .init(
            pane: .totp,
            keywords: ["2fa", "totp", "hotp", "steam", "authenticator", "code", "token", "otpauth", "qr"])
    ]

    private static let duckDuckGoEmail: [SettingsSearchEntry] = [
        .init(
            pane: .duckDuckGoEmail,
            keywords: ["duck", "email", "alias", "duckduckgo", "private email", "protection", "relay"])
    ]

    private static let systemsReader: [SettingsSearchEntry] = [
        .init(
            pane: .systemsReader,
            keywords: ["systems reader", "read later", "api key", "bookmark", "browser", "clipboard", "save"]),
        .init(
            .systemsReaderAccount, "Systems Reader",
            keywords: ["sr_live", "api key", "bearer", "instance url", "inbox", "later"])
    ]

    private static let autofill: [SettingsSearchEntry] = [
        .init(
            pane: .autofill,
            keywords: ["autofill", "login", "password", "provider", "bitwarden", "keesz", "browser", "shortcut"]),
        .init(
            .autofillProvider, "Autofill Provider",
            keywords: ["autofill", "provider", "default", "bitwarden", "keesz", "login", "cmd shift l"])
    ]

    private static let keesz: [SettingsSearchEntry] = [
        .init(
            pane: .keesz,
            keywords: ["keesz", "password", "kdbx", "kdb", "vault", "credentials", "manager"])
    ]

    private static let bitwarden: [SettingsSearchEntry] = [
        .init(
            pane: .bitwarden,
            keywords: ["bitwarden", "vaultwarden", "bw", "password", "vault", "2fa", "sync", "api key"]),
        .init(
            group: .bitwardenAccount, "Account & Sync",
            keywords: ["bitwarden", "vaultwarden", "server", "api key", "email", "sync"])
    ]

    private static let stats: [SettingsSearchEntry] = [
        .init(
            pane: .stats,
            keywords: ["stats", "telemetry", "hardware", "cpu", "ram", "disk", "battery", "network", "monitor", "resources"]),
        .init(
            .stats, "Enable System Stats",
            keywords: ["telemetry", "hardware", "stats", "monitor"]),
        .init(
            .statsModules, "CPU Monitoring",
            keywords: ["processor", "load", "cores", "usage"]),
        .init(
            .statsModules, "Memory Monitoring",
            keywords: ["ram", "active", "wired", "swap"]),
        .init(
            .statsModules, "Disk Monitoring",
            keywords: ["storage", "volume", "free space"]),
        .init(
            .statsModules, "Battery & Power",
            keywords: ["charge", "ac", "health", "time remaining"]),
        .init(
            .statsModules, "Network Monitoring",
            keywords: ["bandwidth", "download", "upload", "interfaces"]),
        .init(
            .statsMenuBar, "Show CPU in Menu Bar",
            keywords: ["cpu", "status bar", "menu bar"]),
        .init(
            .statsMenuBar, "Show Memory in Menu Bar",
            keywords: ["ram", "memory", "status bar", "menu bar"]),
        .init(
            .statsMenuBar, "Show Disk in Menu Bar",
            keywords: ["disk", "storage", "ssd", "status bar", "menu bar"]),
        .init(
            .statsMenuBar, "Show Battery in Menu Bar",
            keywords: ["battery", "power", "status bar", "menu bar"]),
        .init(
            .statsMenuBar, "Show Network in Menu Bar",
            keywords: ["network", "speed", "bandwidth", "status bar", "menu bar"]),
        .init(
            .statsMenuBar, "Menu bar spacing",
            keywords: ["gap", "padding", "spacing", "points", "pt"]),
        .init(
            .statsPerformance, "Refresh Cadence",
            keywords: ["interval", "frequency", "performance"])
    ]

    private static let extendedFeatures: [SettingsSearchEntry] = [
        .init(
            pane: .eyeBreaks,
            keywords: ["lookaway", "20-20-20", "break reminder", "blink", "posture", "strict", "screen time"]),
        .init(
            pane: .extendedFeatures,
            keywords: ["extended", "features", "plugins", "integrations", "power tools", "optional", "hub"]),
        .init(
            .extendedFeatures, "Extended Features Hub",
            keywords: ["extended", "features", "integrations", "power tools", "enable", "disable"])
    ]

    private static let completion: [SettingsSearchEntry] = [
        .init(
            pane: .completion,
            keywords: ["contextual", "completion", "tabtype", ";;", "trigger", "popup", "rex", "ssh", "providers"]),
        .init(
            .completionCompletion, "Enable contextual completion",
            keywords: ["enable", "keystrokes", "accessibility", "opt-in", "secure input"]),
        .init(
            .completionTrigger, "Trigger prefix",
            keywords: [";;", "prefix", "shortcut", "trigger"]),
        .init(
            .completionTrigger, "Popup position",
            keywords: ["caret", "anchor", "center", "top", "bottom", "placement"]),
        .init(
            .completionAppearance, "Surface style",
            keywords: ["glass", "solid", "transparency", "material"]),
        .init(
            .completionAppearance, "Badge palette",
            keywords: ["minimal", "pastel", "saturated", "colors"]),
        .init(
            .completionAppearance, "Text size",
            keywords: ["font", "size", "pt"]),
        .init(
            .completionAppearance, "Row height",
            keywords: ["rows", "density", "height"]),
        .init(
            .completionAppearance, "Row padding",
            keywords: ["spacing", "padding"]),
        .init(
            .completionAppearance, "Popup width",
            keywords: ["width", "size", "dimensions"]),
        .init(
            .completionAppearance, "Detail pane width",
            keywords: ["preview", "detail", "width"]),
        .init(
            .completionCategories, "Visible categories",
            keywords: ["providers", "order", "sidebar", "recent", "files", "git", "skills", "docs", "scripts"]),
        .init(
            .completionConfig, "Config file",
            keywords: ["json", "toml", "completion.json", "tabtype", "reload", "edit"]),
        .init(
            .completionDiagnostics, "Secure Input",
            keywords: ["password", "paused", "status"]),
        .init(
            .completionDiagnostics, "Accessibility",
            keywords: ["permission", "grant", "status"]),
        .init(
            .completionDiagnostics, "Custom providers",
            keywords: ["shell", "scan", "live", "tsv", "json"]),
        .init(
            .completionDiagnostics, "Remote session",
            keywords: ["ssh", "rex", "remote", "host"]),
        .init(
            .completionDiagnostics, "Config warnings",
            keywords: ["diagnostics", "errors", "warnings"])
    ]

    private static let changelog: [SettingsSearchEntry] = [
        .init(
            pane: .changelog,
            keywords: ["release notes", "what's new", "whats new", "version", "history", "updates", "changes"]),
        .init(
            group: .changelogReleases, "Release Notes",
            keywords: ["versions", "features", "fixes", "improvements"])
    ]

    private static let about: [SettingsSearchEntry] = [
        .init(
            pane: .about,
            keywords: ["version", "licence", "license", "credits"]),
        .init(
            .aboutAbout, "Check for Updates",
            keywords: ["version", "upgrade", "release"]),
        .init(
            group: .aboutLinks, "Links",
            keywords: ["github", "source", "issues", "website"])
    ]
}
