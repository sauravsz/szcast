enum SettingsTab: CaseIterable, Identifiable {
    case general, appearance, applications, systemSettings, systemActions, commands, quicklinks, appleShortcuts,
        clipboard, snippets, completion, fileSearch, widgets, windowManagement, displayTweaks, eyeBreaks, cleanKeyboard,
        notes, calendar, emoji,
        dictation, notetaker, modelLibrary, ai, quickActions, extensions, backup, changelog, about, totp,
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
        default:
            return nil
        }
    }

    /// `szcast://settings/<slug>`; spelled out, so renaming a case never breaks a saved link.
    var slug: String {
        switch self {
        case .general: "general"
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
        case .widgets: "widgets"
        case .windowManagement: "window-management"
        case .displayTweaks: "display-tweaks"
        case .eyeBreaks: "eye-breaks"
        case .notes: "notes"
        case .calendar: "calendar"
        case .emoji: "emoji"
        case .dictation: "dictation"
        case .notetaker: "notetaker"
        case .modelLibrary: "model-library"
        case .ai: "ai"
        case .quickActions: "quick-actions"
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
        case .appearance: return String(localized: "Appearance")
        case .applications: return String(localized: "Applications")
        case .systemSettings: return String(localized: "System Settings")
        case .systemActions: return String(localized: "System Actions")
        case .commands: return String(localized: "Commands")
        case .quicklinks: return String(localized: "Quicklinks")
        case .appleShortcuts: return String(localized: "Apple Shortcuts")
        case .ai: return String(localized: "AI")
        case .quickActions: return String(localized: "Quick Actions")
        case .dictation: return String(localized: "Dictation")
        case .notetaker: return String(localized: "Notetaker")
        case .modelLibrary: return String(localized: "Model Library")
        case .fileSearch: return String(localized: "File Search")
        case .widgets: return String(localized: "Widgets")
        case .notes: return String(localized: "Notes")
        case .snippets: return String(localized: "Snippets")
        case .completion: return String(localized: "Completion")
        case .windowManagement: return String(localized: "Window Management")
        case .displayTweaks: return String(localized: "Display Tweaks")
        case .eyeBreaks: return String(localized: "Eye Breaks")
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
        case .appearance: return "paintbrush"
        case .applications: return "square.grid.2x2"
        case .systemSettings: return "gearshape"
        case .systemActions: return "bolt"
        case .commands: return "terminal"
        case .quicklinks: return "link"
        case .appleShortcuts: return "square.2.layers.3d"
        case .ai: return "sparkles"
        case .quickActions: return "wand.and.sparkles"
        case .dictation: return "waveform"
        case .notetaker: return "captions.bubble"
        case .modelLibrary: return "square.stack.3d.down.right"
        case .fileSearch: return "doc.text.magnifyingglass"
        case .widgets: return "rectangle.3.group"
        case .notes: return "text.page"
        case .snippets: return "curlybraces"
        case .completion: return "text.append"
        case .windowManagement: return "macwindow"
        case .displayTweaks: return "sun.max"
        case .eyeBreaks: return "eye"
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
}

/// Declaration order is display order; not `.Section`, which would shadow SwiftUI's `Section`.
enum SettingsSection: CaseIterable, Identifiable {
    case ai, coreFeatures, extendedFeatures, systemsAndAbout
    /// See `SettingsTab.id`: distinct types keep the two namespaces from colliding.
    var id: Self { self }

    var title: String {
        switch self {
        case .ai: return String(localized: "AI")
        case .coreFeatures: return String(localized: "Core Features")
        case .extendedFeatures: return String(localized: "Extended Features")
        case .systemsAndAbout: return String(localized: "Systems & About")
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .ai:
            return [.ai, .dictation, .modelLibrary, .notetaker, .quickActions]
        case .coreFeatures:
            return [
                .appearance,
                .clipboard,
                .commands,
                .emoji,
                .extensions,
                .fileSearch,
                .general,
                .notes,
                .quicklinks,
                .snippets,
                .completion,
                .widgets,
                .windowManagement
            ]
        case .extendedFeatures:
            return [
                .extendedFeatures,
                .appleShortcuts,
                .calendar,
                .cleanKeyboard,
                .displayTweaks,
                .eyeBreaks,
                .duckDuckGoEmail,
                .totp,
                .autofill,
                .keesz,
                .bitwarden,
                .stats,
                .systemsReader
            ]
        case .systemsAndAbout:
            return [.about, .applications, .backup, .changelog, .systemActions, .systemSettings]
        }
    }
}
