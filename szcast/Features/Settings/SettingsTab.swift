enum DictationSettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case insights = "Insights"
    case general = "General"
    case modelLibrary = "Model Library"
    case quickAI = "Quick AI"
    case quickActions = "Quick Actions"
    case notetaker = "Notetaker"
    case vocabulary = "Vocabulary"
    case history = "History"

    var id: Self { self }

    var title: String { rawValue }
}

enum SettingsTab: CaseIterable, Identifiable {
    case general, coreFeatures, appearance, applications, systemSettings, systemActions, commands, quicklinks,
        appleShortcuts, clipboard, snippets, completion, fileSearch, windowManagement, displayTweaks,
        cleanKeyboard, notes, calendar, emoji,
        dictationAndAI, extensions, backup, changelog, about, totp,
        duckDuckGoEmail, autofill, keesz, bitwarden, stats, systemsReader, extendedFeatures
    /// The case, never an index: a selectable `List` flattens section and row IDs together.
    var id: Self { self }

    init?(slug: String) {
        if let tab = Self.allCases.first(where: { $0.slug == slug }) {
            self = tab
            return
        }
        switch slug {
        case "fallbacks", "navigation", "permissions":
            self = .general
        case "ai", "dictation", "model-library", "quick-actions", "notetaker":
            self = .dictationAndAI
        default:
            return nil
        }
    }

    /// `szcast://settings/<slug>`; spelled out, so renaming a case never breaks a saved link.
    var slug: String {
        switch self {
        case .general: "general"
        case .coreFeatures: "core-features"
        case .appearance: "appearance"
        case .applications: "applications"
        case .systemSettings: "system-settings"
        case .systemActions: "system-actions"
        case .commands: "commands"
        case .quicklinks: "quicklinks"
        case .appleShortcuts: "apple-shortcuts"
        case .clipboard: "clipboard"
        case .snippets: "snippets"
        case .completion: "completion"
        case .fileSearch: "file-search"
        case .windowManagement: "window-management"
        case .displayTweaks: "display-tweaks"
        case .notes: "notes"
        case .calendar: "calendar"
        case .emoji: "emoji"
        case .dictationAndAI: "dictation-ai"
        case .extensions: "extensions"
        case .backup: "backup"
        case .changelog: "changelog"
        case .about: "about"
        case .totp: "totp"
        case .duckDuckGoEmail: "duckduckgo-email"
        case .cleanKeyboard: "clean-keyboard"
        case .autofill: "autofill"
        case .keesz: "keesz"
        case .bitwarden: "bitwarden"
        case .stats: "stats"
        case .systemsReader: "systems-reader"
        case .extendedFeatures: "extended-features"
        }
    }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .coreFeatures: return String(localized: "Core Features")
        case .appearance: return String(localized: "Appearance")
        case .applications: return String(localized: "Applications")
        case .systemSettings: return String(localized: "System Settings")
        case .systemActions: return String(localized: "System Actions")
        case .commands: return String(localized: "Commands")
        case .quicklinks: return String(localized: "Quicklinks")
        case .appleShortcuts: return String(localized: "Apple Shortcuts")
        case .dictationAndAI: return String(localized: "Dictation & AI")
        case .fileSearch: return String(localized: "File Search")
        case .notes: return String(localized: "Notes")
        case .snippets: return String(localized: "Snippets")
        case .completion: return String(localized: "Completion")
        case .windowManagement: return String(localized: "Window Management")
        case .displayTweaks: return String(localized: "Display Tweaks")
        case .cleanKeyboard: return String(localized: "Clean Keyboard")
        case .clipboard: return String(localized: "Clipboard")
        case .emoji: return String(localized: "Emoji & Symbols")
        case .calendar: return String(localized: "Calendar")
        case .extensions: return String(localized: "Extensions")
        case .backup: return String(localized: "Backup")
        case .changelog: return String(localized: "Changelog")
        case .about: return String(localized: "About")
        case .totp: return String(localized: "TOTP")
        case .duckDuckGoEmail: return String(localized: "DuckDuckGo Email")
        case .autofill: return String(localized: "Autofill")
        case .keesz: return String(localized: "KeeSZ")
        case .bitwarden: return String(localized: "Bitwarden")
        case .stats: return String(localized: "System Stats")
        case .systemsReader: return String(localized: "Systems Reader")
        case .extendedFeatures: return String(localized: "Extended Features")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "switch.2"
        case .coreFeatures: return "square.stack.3d.up"
        case .appearance: return "paintbrush"
        case .applications: return "square.grid.2x2"
        case .systemSettings: return "gearshape"
        case .systemActions: return "bolt"
        case .commands: return "terminal"
        case .quicklinks: return "link"
        case .appleShortcuts: return "square.2.layers.3d"
        case .dictationAndAI: return "waveform.badge.magnifyingglass"
        case .fileSearch: return "doc.text.magnifyingglass"
        case .notes: return "text.page"
        case .snippets: return "curlybraces"
        case .completion: return "text.append"
        case .windowManagement: return "macwindow"
        case .displayTweaks: return "sun.max"
        case .cleanKeyboard: return "keyboard"
        case .clipboard: return "doc.on.clipboard"
        case .emoji: return "face.smiling"
        case .calendar: return "calendar"
        case .extensions: return "puzzlepiece.extension"
        case .backup: return "arrow.up.arrow.down.circle"
        case .changelog: return "clock.arrow.circlepath"
        case .about: return "info.circle"
        case .totp: return "key.fill"
        case .duckDuckGoEmail: return "envelope.badge.shield.half.filled"
        case .autofill: return "lock.shield"
        case .keesz: return "lock.fill"
        case .bitwarden: return "shield.lefthalf.filled"
        case .stats: return "gauge.with.needle"
        case .systemsReader: return "bookmark.fill"
        case .extendedFeatures: return "sparkles.rectangle.stack"
        }
    }
    /// Flat top-level sidebar destinations, in display order.
    static let sidebarTabs: [SettingsTab] = [
        .general,
        .appearance,
        .coreFeatures,
        .dictationAndAI,
        .extensions,
        .snippets,
        .extendedFeatures,
        .backup,
        .changelog,
        .about
    ]

    /// Horizontal tabs shown inside Core Features, in display order.
    static let coreFeatureTabs: [SettingsTab] = [
        .applications,
        .clipboard,
        .commands,
        .emoji,
        .fileSearch,
        .notes,
        .quicklinks,
        .windowManagement
    ]

    /// Panes grouped inside Extended Features (`extendedFeatures` is the Overview hub).
    static let extendedFeatureTabs: [SettingsTab] = [
        .extendedFeatures,
        .completion,
        .calendar,
        .cleanKeyboard,
        .displayTweaks,
        .duckDuckGoEmail,
        .totp,
        .autofill,
        .keesz,
        .bitwarden,
        .stats,
        .systemsReader
    ]

    /// The top-level sidebar row that owns this pane.
    var sidebarTab: SettingsTab {
        switch self {
        case .coreFeatures, .appleShortcuts, .systemActions, .systemSettings:
            return .coreFeatures
        default:
            if Self.coreFeatureTabs.contains(self) {
                return .coreFeatures
            }
            if Self.extendedFeatureTabs.contains(self) {
                return .extendedFeatures
            }
            return self
        }
    }
}
