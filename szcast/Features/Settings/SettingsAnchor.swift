import Foundation

/// One `Section` inside a pane, named once so the catalog and the pane cannot disagree: the search
/// result carries the anchor, the pane's `.settingsAnchor(_:)` marks the section it scrolls to.
struct SettingsAnchor: Hashable, Sendable {
    let tab: SettingsTab
    /// The `Section`'s own header text, which is also what a result's breadcrumb reads.
    let title: String
    /// Disambiguates sub-tab sections inside `Dictation & AI` that share a visible title (e.g. "Commands").
    let dictationSection: DictationSettingsSection?

    init(
        tab: SettingsTab,
        title: LocalizedStringResource,
        dictationSection: DictationSettingsSection? = nil
    ) {
        self.tab = tab
        self.title = title.resolved()
        self.dictationSection = dictationSection
    }
}

// Named `<pane><Section>` throughout, so the constant for a section is always guessable from it.
extension SettingsAnchor {
    static let generalSearch = Self(tab: .general, title: "Search")
    static let generalHyperKey = Self(tab: .general, title: "Hyper Key")
    static let generalWeather = Self(tab: .general, title: "Weather")
    static let generalGeneral = Self(tab: .general, title: "General")
    static let generalFallbacks = Self(tab: .general, title: "Fallbacks")
    static let generalNavigation = Self(tab: .general, title: "Navigation")
    static let generalNavigationCommands = Self(tab: .general, title: "Navigation Commands")
    static let generalMenuSearch = Self(tab: .general, title: "Search Menu Bar Items")
    static let generalPermissions = Self(tab: .general, title: "Permissions")
    static let generalPermissionsAccessibility = Self(tab: .general, title: "Accessibility")
    static let generalPermissionsFullDiskAccess = Self(tab: .general, title: "Full Disk Access")
    static let generalPermissionsCalendars = Self(tab: .general, title: "Calendars")
    static let generalPermissionsMicrophone = Self(tab: .general, title: "Microphone")

    static let appearanceAppearance = Self(tab: .appearance, title: "Appearance")
    static let appearanceCompactShortcuts = Self(tab: .appearance, title: "Compact Shortcuts")

    static let applicationsSearchScopes = Self(tab: .applications, title: "Search Scopes")
    static let applicationsApplications = Self(tab: .applications, title: "Applications")

    static let systemSettingsSystemSettings = Self(tab: .commands, title: "System Settings")
    static let systemActionsSystemActions = Self(tab: .commands, title: "System Actions")
    static let commandsCommands = Self(tab: .commands, title: "szcast Commands")
    static let commandsCustomCommands = Self(tab: .commands, title: "Custom Commands")

    static let quicklinksQuicklinks = Self(tab: .quicklinks, title: "Quicklinks")
    static let quicklinksCommands = Self(tab: .quicklinks, title: "Commands")
    static let quicklinksBehaviour = Self(tab: .quicklinks, title: "Behaviour")
    static let quicklinksImportExport = Self(tab: .quicklinks, title: "Import & Export")

    static let appleShortcutsAppleShortcuts = Self(tab: .commands, title: "Apple Shortcuts")
    static let appleShortcutsShortcuts = Self(
        tab: .commands,
        title: LocalizedStringResource("apple-shortcuts-section", defaultValue: "Shortcuts"))

    static let aiAI = Self(tab: .dictationAndAI, title: "Quick AI", dictationSection: .quickAI)
    static let aiCommands = Self(tab: .dictationAndAI, title: "Commands", dictationSection: .quickAI)

    static let quickActionsQuickActions = Self(
        tab: .dictationAndAI, title: "Quick Actions", dictationSection: .quickActions)
    static let quickActionsActions = Self(
        tab: .dictationAndAI, title: "Actions", dictationSection: .quickActions)
    static let quickActionsTranslate = Self(
        tab: .dictationAndAI, title: "Translate", dictationSection: .quickActions)

    static let dictationCommands = Self(
        tab: .dictationAndAI, title: "Commands", dictationSection: .general)
    static let dictationOutput = Self(tab: .dictationAndAI, title: "Output")

    static let modelLibrarySpeech = Self(
        tab: .dictationAndAI, title: "Voice Models", dictationSection: .modelLibrary)
    static let modelLibraryTextModels = Self(
        tab: .dictationAndAI, title: "Text Models", dictationSection: .modelLibrary)

    static let notetakerNotetaker = Self(
        tab: .dictationAndAI, title: "Notetaker", dictationSection: .notetaker)
    static let notetakerDetection = Self(
        tab: .dictationAndAI, title: "Meeting Detection", dictationSection: .notetaker)
    static let notetakerRecording = Self(
        tab: .dictationAndAI, title: "Recording & Audio", dictationSection: .notetaker)
    static let notetakerAI = Self(
        tab: .dictationAndAI, title: "AI", dictationSection: .notetaker)
    static let notetakerImport = Self(
        tab: .dictationAndAI, title: "Import & CLI", dictationSection: .notetaker)
    static let notetakerCommands = Self(
        tab: .dictationAndAI, title: "Commands", dictationSection: .notetaker)

    static let fileSearchCommands = Self(tab: .fileSearch, title: "Commands")
    static let fileSearchIgnorePatterns = Self(tab: .fileSearch, title: "Ignore Patterns")

    static let notesNotes = Self(tab: .notes, title: "Notes")
    static let notesOptions = Self(tab: .notes, title: "Options")
    static let notesCommands = Self(tab: .notes, title: "Commands")

    static let snippetsSnippets = Self(tab: .snippets, title: "Snippets")
    static let snippetsCommands = Self(tab: .snippets, title: "Commands")
    static let snippetsLibrary = Self(tab: .snippets, title: "Library")

    static let completionCompletion = Self(tab: .completion, title: "Completion")
    static let completionTrigger = Self(tab: .completion, title: "Trigger & Search")
    static let completionCategories = Self(tab: .completion, title: "Providers")
    static let completionAppearance = Self(tab: .completion, title: "Appearance")
    static let completionPreview = Self(tab: .completion, title: "Preview")
    static let completionConfig = Self(tab: .completion, title: "Configuration File")
    static let completionDiagnostics = Self(tab: .completion, title: "Diagnostics")

    static let windowManagementWindowManagement = Self(
        tab: .windowManagement, title: "Window Management")
    static let windowManagementLayouts = Self(tab: .windowManagement, title: "Window Layouts")
    static let windowManagementRooms = Self(tab: .windowManagement, title: "Rooms")
    static let windowManagementLayoutCommands = Self(
        tab: .windowManagement, title: "Layout and Room Commands")
    static let windowManagementOptions = Self(tab: .windowManagement, title: "Options")
    static let windowManagementCustomSizes = Self(tab: .windowManagement, title: "Custom Sizes")
    static let windowManagementCommands = Self(tab: .windowManagement, title: "Commands")

    static let clipboardClipboard = Self(tab: .clipboard, title: "Clipboard")
    static let clipboardCommands = Self(tab: .clipboard, title: "Commands")
    static let clipboardHistory = Self(tab: .clipboard, title: "History")
    static let clipboardDisabledApplications = Self(
        tab: .clipboard, title: "Excluded Applications")

    static let emojiCommands = Self(tab: .emoji, title: "Commands")
    static let emojiAppearance = Self(tab: .emoji, title: "Appearance")

    static let calendarCalendar = Self(tab: .calendar, title: "Calendar")
    static let calendarCommands = Self(tab: .calendar, title: "Commands")
    static let calendarJoining = Self(tab: .calendar, title: "Joining")
    static let calendarMenuBar = Self(tab: .calendar, title: "Menu Bar")
    static let calendarCalendars = Self(tab: .calendar, title: "Calendars")

    static let extensionsExtensions = Self(tab: .extensions, title: "Extensions")
    static let extensionsCompatibility = Self(tab: .extensions, title: "Compatibility")
    static let extensionsInstalled = Self(
        tab: .extensions,
        title: LocalizedStringResource("extensions-installed-section", defaultValue: "Installed"))
    static let extensionsInstall = Self(
        tab: .extensions,
        title: LocalizedStringResource("extensions-install-section", defaultValue: "Install"))
    static let extensionsStorage = Self(tab: .extensions, title: "Storage")

    static let backupExport = Self(tab: .backup, title: "Export")
    static let backupImport = Self(tab: .backup, title: "Import")
    static let backupImportFromRaycast = Self(tab: .backup, title: "Import from Raycast")
    static let backupSettingsFile = Self(tab: .backup, title: "Settings File")

    static let displayTweaksSelection = Self(tab: .displayTweaks, title: "Display Selection")
    static let displayTweaksGamma = Self(tab: .displayTweaks, title: "Hardware Gamma")
    static let displayTweaksCurve = Self(tab: .displayTweaks, title: "Transfer Curve & Presets")

    static let cleanKeyboardCleanKeyboard = Self(tab: .cleanKeyboard, title: "Clean Keyboard")
    static let cleanKeyboardCommands = Self(tab: .cleanKeyboard, title: "Commands")
    static let cleanKeyboardSafety = Self(tab: .cleanKeyboard, title: "Safety Unlock")

    static let totpTOTP = Self(tab: .totp, title: "TOTP")
    static let totpCommands = Self(tab: .totp, title: "Commands")
    static let totpAccounts = Self(tab: .totp, title: "Accounts")

    static let duckDuckGoEmailCommands = Self(tab: .duckDuckGoEmail, title: "Commands")
    static let duckDuckGoEmailAccount = Self(tab: .duckDuckGoEmail, title: "Account & Token")

    static let systemsReaderAccount = Self(tab: .systemsReader, title: "Account & API Key")
    static let systemsReaderCommands = Self(tab: .systemsReader, title: "Commands")

    static let autofillProvider = Self(tab: .autofill, title: "Autofill")
    static let autofillCommands = Self(tab: .autofill, title: "Commands")
    static let keeszVault = Self(tab: .keesz, title: "KeeSZ")
    static let keeszCommands = Self(tab: .keesz, title: "Commands")
    static let keeszDatabase = Self(tab: .keesz, title: "Database & Master Password")
    static let bitwardenVault = Self(tab: .bitwarden, title: "Bitwarden")
    static let bitwardenCommands = Self(tab: .bitwarden, title: "Commands")
    static let bitwardenAccount = Self(tab: .bitwarden, title: "Account & Sync")

    static let stats = Self(tab: .stats, title: "System Stats")
    static let statsModules = Self(tab: .stats, title: "Modules")
    static let statsMenuBar = Self(tab: .stats, title: "Menu Bar Items")
    static let statsPerformance = Self(tab: .stats, title: "Performance")

    static let extendedFeatures = Self(tab: .extendedFeatures, title: "Extended Features")

    static let changelogReleases = Self(tab: .changelog, title: "Releases")

    static let aboutAbout = Self(tab: .about, title: "About")
    static let aboutLinks = Self(tab: .about, title: "Links")
}

struct SettingsRoute: Equatable, Sendable {
    let tab: SettingsTab
    var target: SettingsTarget?
    var dictationSection: DictationSettingsSection?
}

extension SettingsTab {
    /// Keep existing settings URLs working without exposing duplicate sidebar destinations.
    var commandSection: SettingsAnchor? {
        switch self {
        case .appleShortcuts: .appleShortcutsAppleShortcuts
        case .systemActions: .systemActionsSystemActions
        case .systemSettings: .systemSettingsSystemSettings
        default: nil
        }
    }

    /// Resolves `szcast://settings/<slug>` including legacy aliases that target sub-tabs or sections.
    static func route(forSlug slug: String) -> SettingsRoute? {
        guard let tab = SettingsTab(slug: slug) else { return nil }
        switch slug {
        case "fallbacks":
            return SettingsRoute(tab: tab, target: .section(.generalFallbacks))
        case "navigation":
            return SettingsRoute(tab: tab, target: .section(.generalNavigation))
        case "permissions":
            return SettingsRoute(tab: tab, target: .section(.generalPermissions))
        case "ai":
            return SettingsRoute(tab: tab, dictationSection: .quickAI)
        case "dictation":
            return SettingsRoute(tab: tab, dictationSection: .general)
        case "model-library":
            return SettingsRoute(tab: tab, dictationSection: .modelLibrary)
        case "quick-actions":
            return SettingsRoute(tab: tab, dictationSection: .quickActions)
        case "notetaker":
            return SettingsRoute(tab: tab, dictationSection: .notetaker)
        default:
            return SettingsRoute(tab: tab, target: tab.commandSection.map(SettingsTarget.section))
        }
    }
}

enum SettingsTarget: Hashable, Sendable {
    case section(SettingsAnchor)
    /// The row's visible title, which is also the catalog entry's — they are the same string.
    case row(SettingsAnchor, String)

    var anchor: SettingsAnchor {
        switch self {
        case .section(let anchor), .row(let anchor, _): return anchor
        }
    }

    var tab: SettingsTab { anchor.tab }
}

/// One jump asked for by a search result. The token is what makes picking the same result twice
/// scroll and pulse again, rather than comparing equal and doing nothing.
struct SettingsScrollRequest: Equatable, Sendable {
    let target: SettingsTarget
    let token: Int
}
