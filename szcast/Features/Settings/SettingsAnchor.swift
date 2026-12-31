import Foundation

/// One `Section` inside a pane, named once so the catalog and the pane cannot disagree: the search
/// result carries the anchor, the pane's `.settingsAnchor(_:)` marks the section it scrolls to.
struct SettingsAnchor: Hashable, Sendable {
    let tab: SettingsTab
    /// The `Section`'s own header text, which is also what a result's breadcrumb reads.
    let title: String

    init(tab: SettingsTab, title: LocalizedStringResource) {
        self.tab = tab
        self.title = title.resolved()
    }
}

// Named `<pane><Section>` throughout, so the constant for a section is always guessable from it.
extension SettingsAnchor {
    static let generalSearch = Self(tab: .general, title: "Search")
    static let generalHyperKey = Self(tab: .general, title: "Hyper Key")
    static let generalCalculator = Self(tab: .general, title: "Calculator")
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
    static let generalDeepLinks = Self(tab: .general, title: "Deeplinks")

    static let appearanceAppearance = Self(tab: .appearance, title: "Appearance")
    static let appearanceCompactShortcuts = Self(tab: .appearance, title: "Compact Shortcuts")

    static let applicationsSearchScopes = Self(tab: .applications, title: "Search Scopes")
    static let applicationsApplications = Self(tab: .applications, title: "Applications")

    static let systemSettingsSystemSettings = Self(tab: .systemSettings, title: "System Settings")

    static let systemActionsSystemActions = Self(tab: .systemActions, title: "System Actions")

    static let commandsLaunchShortcut = Self(tab: .commands, title: "Launch szcast")
    static let commandsSuggestedShortcuts = Self(tab: .commands, title: "Suggested Shortcuts")
    static let commandsCommands = Self(tab: .commands, title: "Commands")
    static let commandsCustomCommands = Self(tab: .commands, title: "Custom Commands")

    static let quicklinksQuicklinks = Self(tab: .quicklinks, title: "Quicklinks")
    static let quicklinksCommands = Self(tab: .quicklinks, title: "Commands")
    static let quicklinksBehaviour = Self(tab: .quicklinks, title: "Behaviour")
    static let quicklinksImportExport = Self(tab: .quicklinks, title: "Import & Export")

    static let appleShortcutsAppleShortcuts = Self(tab: .appleShortcuts, title: "Apple Shortcuts")
    static let appleShortcutsShortcuts = Self(
        tab: .appleShortcuts,
        title: LocalizedStringResource("apple-shortcuts-section", defaultValue: "Shortcuts"))

    static let aiAI = Self(tab: .ai, title: "AI")
    static let aiChat = Self(tab: .ai, title: "Chat")
    static let aiConversations = Self(tab: .ai, title: "Conversations")
    static let aiSystemPrompt = Self(tab: .ai, title: "System prompt")
    static let aiChatPresets = Self(tab: .ai, title: "Chat Presets")
    static let aiChatPrompts = Self(tab: .ai, title: "Prompts")
    static let aiMCPServers = Self(tab: .ai, title: "MCP Servers")
    static let aiCommands = Self(tab: .ai, title: "Commands")

    static let quickActionsQuickActions = Self(tab: .quickActions, title: "Quick Actions")
    static let quickActionsActions = Self(tab: .quickActions, title: "Actions")
    static let quickActionsTranslate = Self(tab: .quickActions, title: "Translate")

    static let dictationDictation = Self(tab: .dictation, title: "Dictation")
    static let dictationCommands = Self(tab: .dictation, title: "Commands")
    static let dictationOutput = Self(tab: .dictation, title: "Output")

    static let modelLibrarySpeech = Self(tab: .modelLibrary, title: "Voice Models")
    static let modelLibraryTextModels = Self(tab: .modelLibrary, title: "Text Models")
    static let modelLibraryAIModels = Self(tab: .modelLibrary, title: "BYOK & Routing")

    static let notetakerNotetaker = Self(tab: .dictation, title: "Notetaker")
    static let notetakerDetection = Self(tab: .dictation, title: "Meeting Detection")
    static let notetakerRecording = Self(tab: .dictation, title: "Recording & Audio")
    static let notetakerAI = Self(tab: .dictation, title: "AI & Templates")
    static let notetakerImport = Self(tab: .dictation, title: "Import & CLI")
    static let notetakerCommands = Self(tab: .dictation, title: "Commands")

    static let fileSearchFileSearch = Self(tab: .fileSearch, title: "File Search")
    static let fileSearchFullDiskAccess = Self(tab: .fileSearch, title: "Full Disk Access")
    static let fileSearchIndex = Self(tab: .fileSearch, title: "Index")
    static let fileSearchCommands = Self(tab: .fileSearch, title: "Commands")
    static let fileSearchSearchScopes = Self(tab: .fileSearch, title: "Search Scopes")
    static let fileSearchIgnorePatterns = Self(tab: .fileSearch, title: "Ignore Patterns")

    static let notesNotes = Self(tab: .notes, title: "Notes")
    static let notesOptions = Self(tab: .notes, title: "Options")
    static let notesCommands = Self(tab: .notes, title: "Commands")

    static let snippetsSnippets = Self(tab: .snippets, title: "Snippets")
    static let snippetsCommands = Self(tab: .snippets, title: "Commands")
    static let snippetsLibrary = Self(tab: .snippets, title: "Library")

    static let completionCompletion = Self(tab: .completion, title: "Completion")
    static let completionTrigger = Self(tab: .completion, title: "Trigger & Placement")
    static let completionAppearance = Self(tab: .completion, title: "Appearance")
    static let completionCategories = Self(tab: .completion, title: "Categories")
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

    static let widgetsWidgets = Self(tab: .widgets, title: "Widgets")
    static let widgetsCommands = Self(tab: .widgets, title: "Commands")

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
    static let extendedEyeBreaks = Self(tab: .extendedFeatures, title: "Eye Breaks")

    static let changelogReleases = Self(tab: .changelog, title: "Releases")

    static let aboutAbout = Self(tab: .about, title: "About")
    static let aboutLinks = Self(tab: .about, title: "Links")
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
