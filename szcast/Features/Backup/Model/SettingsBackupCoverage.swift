import Foundation

/// What portable `.szcast` backups carry in `SettingsBackup.SettingsData`, written out so a new setting has to be considered.
/// Note: `deliberatelyExcluded` governs portable `.szcast` archives only — 23 `bind(settings)` + 12 `bind(ai/quickActions)` = 35
/// machine-local/excluded keys remain bound in `SettingsFileSchema` (`settings.json`).
/// All 79 `mirrored` keys are now bound there.
enum SettingsBackupCoverage {
    static let mirrored: [String: AppSettingsKey] = [
        "clipboardEnabled": .clipboardEnabled,
        "clipboardFetchLinkPreviews": .clipboardFetchLinkPreviews,
        "clipboardRetentionDays": .clipboardRetention,
        "clipboardDefaultAction": .clipboardDefaultAction,
        "clipboardDisabledApps": .clipboardDisabledApps,
        "hyperKey": .hyperKey,
        "hyperKeyIncludesShift": .hyperKeyIncludesShift,
        "hyperKeyQuickPress": .hyperKeyQuickPress,
        "hyperKeySecureInputCompatibility": .hyperKeySecureInputCompatibility,
        "showInMenuBar": .showInMenuBar,
        "automaticallyCheckForUpdates": .automaticallyCheckForUpdates,
        "emojiSkinTone": .emojiSkinTone,
        "emojiGridColumns": .emojiGridColumns,
        "emojiPrimaryAction": .emojiPrimaryAction,
        "emojiSaveAIKeywords": .emojiSaveAIKeywords,
        "popToRootSeconds": .popToRootTimeout,
        "escapeKeyBehavior": .escapeKeyBehavior,
        "appearance": .appearance,
        "language": .language,
        "calcNumberStyle": .calcNumberStyle,
        "interfaceSize": .interfaceSize,
        "compactMode": .compactMode,
        "showWidgetsInCompactMode": .showWidgetsInCompactMode,
        "compactBarCommands": .compactBarCommands,
        "searchScopes": .searchScopes,
        "launcherShowsSuggestions": .launcherShowsSuggestions,
        "rootSearchSensitivity": .rootSearchSensitivity,
        "openOnCursorScreen": .openOnCursorScreen,
        "paletteDraggable": .paletteDraggable,
        "animationsEnabled": .animationsEnabled,
        "iconStyle": .iconStyle,
        "fileSearchEnabled": .fileSearchEnabled,
        "fileSearchScopes": .fileSearchScopes,
        "fileSearchIgnorePatterns": .fileSearchIgnorePatterns,
        "fileSearchRemovedDefaultPatterns": .fileSearchRemovedDefaultPatterns,
        "fileSearchShowInLauncher": .fileSearchShowInLauncher,
        "fileSearchIncludesHiddenFiles": .fileSearchIncludesHiddenFiles,
        "notesEnabled": .notesEnabled,
        "notesRendersMarkdown": .notesRendersMarkdown,
        "notesShowsFormattingBar": .notesShowsFormattingBar,
        "notesShowsInMenuBar": .notesShowsInMenuBar,
        "customCommandsEnabled": .customCommandsEnabled,
        "customCommandsShowInLauncher": .customCommandsShowInLauncher,
        "snippetsShowInLauncher": .snippetsShowInLauncher,
        "snippetsDefaultAction": .snippetsDefaultAction,
        "navigationEnabled": .navigationEnabled,
        "menuSearchDisabledApps": .menuSearchDisabledApps,
        "menuSearchShowsAppleMenu": .menuSearchShowsAppleMenu,
        "windowManagementEnabled": .windowManagementEnabled,
        "windowManagementShowInLauncher": .windowManagementShowInLauncher,
        "windowGap": .windowGap,
        "windowCycle": .windowCycle,
        "windowWrapsDisplays": .windowWrapsDisplays,
        "windowKeepsProportions": .windowKeepsProportions,
        "windowLayoutsShowInLauncher": .windowLayoutsShowInLauncher,
        "windowRoomsShowInLauncher": .windowRoomsShowInLauncher,
        "quicklinksEnabled": .quicklinksEnabled,
        "quicklinksShowInLauncher": .quicklinksShowInLauncher,
        "quicklinkOpensNewWindow": .quicklinkOpensNewWindow,
        "quicklinkPassesSelectedText": .quicklinkPassesSelectedText,
        "quicklinkConfirmsBeforeDelete": .quicklinkConfirmsBeforeDelete,
        "quicklinkAutoFetchFavicons": .quicklinkAutoFetchFavicons,
        "appleShortcutsEnabled": .appleShortcutsEnabled,
        "extensionsShowInLauncher": .extensionsShowInLauncher,
        "calendarShowInLauncher": .calendarShowInLauncher,
        "calendarLauncherLimit": .calendarLauncherLimit,
        "calendarSpan": .calendarSpan,
        "joinWindowMinutes": .joinWindowMinutes,
        "autoJoinConfirms": .autoJoinConfirms,
        "autoJoinNamedProvidersOnly": .autoJoinNamedProvidersOnly,
        "menuBarEvents": .menuBarEvents,
        "calendarMenuBarDisplay": .calendarMenuBarDisplay,
        "menuBarLinkedEventsOnly": .menuBarLinkedEventsOnly,
        "calendarMenuBarHidesWhenEmpty": .calendarMenuBarHidesWhenEmpty,
        "hideCurrentEvent": .hideCurrentEvent,
        "widgetsEnabled": .widgetsEnabled,
        "flightTrackerEnabled": .flightTrackerEnabled,
        "weatherUseFahrenheit": .weatherUseFahrenheit,
        "weatherDefaultCity": .weatherDefaultCity
    ]

    /// The `SettingsData` fields no `AppSettings` key stands behind, and what they read instead.
    static let externallySourced: [String: String] = [
        "launchAtLogin": "Read from LaunchAtLogin, which owns the login item, not UserDefaults."
    ]

    /// Keys kept out of a backup on purpose, each with the reason it has to stay out.
    static let deliberatelyExcluded: [String: String] = [
        AppSettingsKey.dictationEnabled.rawValue:
            "Microphone capture is an opt-in capability on this Mac; a backup must not enable it.",
        AppSettingsKey.dictationMode.rawValue: "Dictation preferences stay local until backup supports them.",
        AppSettingsKey.dictationModel.rawValue: "Downloaded models are local to this Mac.",
        AppSettingsKey.dictationLanguage.rawValue:
            "Dictation preferences stay local until backup supports them.",
        AppSettingsKey.dictationMicrophone.rawValue: "Names a microphone attached to this Mac.",
        AppSettingsKey.dictationDestination.rawValue:
            "An import must not change where dictated text is sent.",
        AppSettingsKey.remoteDesktopPasteMode.rawValue:
            "Remote desktop and VM paste preferences stay local to this Mac.",
        AppSettingsKey.dictationLivePreviewEnabled.rawValue:
            "Dictation live preview preferences stay local until backup supports them.",
        AppSettingsKey.dictationAdaptsCapitalization.rawValue:
            "Dictation preferences stay local until backup supports them.",
        AppSettingsKey.dictationPlaysSounds.rawValue:
            "Dictation preferences stay local until backup supports them.",
        AppSettingsKey.dictationIdleRelease.rawValue:
            "Dictation memory use stays a device-local preference.",
        AppSettingsKey.dictationOtherAudioMode.rawValue:
            "Audio ducking and media playback behavior stays local to this Mac.",
        AppSettingsKey.dictationConvertSpokenEmoji.rawValue:
            "Dictation text formatting preferences stay local until backup supports them.",
        AppSettingsKey.dictationSpokenPunctuation.rawValue:
            "Dictation text formatting preferences stay local until backup supports them.",
        AppSettingsKey.dictationRemoveFillerWords.rawValue:
            "Dictation text formatting preferences stay local until backup supports them.",
        AppSettingsKey.dictationDeterministicBacktracks.rawValue:
            "Dictation self-correction preferences stay local until backup supports them.",
        AppSettingsKey.dictationAutoCopyToClipboard.rawValue:
            "Clipboard dictation behavior stays local to this Mac.",
        AppSettingsKey.dictationS1Enabled.rawValue:
            "S1 offline AI model polish preference stays local to this Mac.",
        AppSettingsKey.dictationAlwaysPolish.rawValue:
            "Cleanup mode preference stays local to this Mac.",
        AppSettingsKey.dictationS1Tone.rawValue:
            "S1 polish styling preferences stay local until backup supports them.",
        AppSettingsKey.dictationS1Structure.rawValue:
            "S1 polish styling preferences stay local until backup supports them.",
        AppSettingsKey.dictationS1Context.rawValue:
            "S1 polish styling preferences stay local until backup supports them.",
        AppSettingsKey.dictationS1IdleRelease.rawValue:
            "S1 polish idle release preference stays local to this Mac.",
        AppSettingsKey.dictationLocalTextModel.rawValue:
            "Selected local GGUF text model stays local to this Mac.",
        AppSettingsKey.clipboardTextSearchEnabled.rawValue:
            "Background OCR is an opt-in processing choice on this Mac; a backup must not enable it.",
        AppSettingsKey.snippetsEnabled.rawValue:
            "Doubles as keyword-expansion consent; an import must not enable keystroke listening.",
        AppSettingsKey.contextualCompletionEnabled.rawValue:
            "Doubles as global keystroke-listening consent; an import must not enable contextual completion.",
        AppSettingsKey.contextualCompletionTrigger.rawValue:
            "Local contextual completion trigger stays on this Mac alongside its opt-in consent switch.",
        AppSettingsKey.extensionPackageManager.rawValue:
            "Names a tool on this Mac; the machine a backup lands on may not have it.",
        AppSettingsKey.extensionCustomSearchPaths.rawValue:
            "Machine-local toolchain paths; the Mac a backup lands on may not have them, or may have "
            + "something else there.",
        AppSettingsKey.extensionsEnabled.rawValue:
            "Doubles as consent to run third-party JavaScript; an import must not switch it on.",
        AppSettingsKey.allowedDeepLinks.rawValue:
            "Each entry lets a web page or app run a command unasked; an import must not grant that.",
        AppSettingsKey.palettePosition.rawValue:
            "Machine-local geometry: every entry names a display this Mac has, and no other one.",
        AppSettingsKey.paletteExpandedCenterDisplays.rawValue:
            "Machine-local geometry: every entry names a display this Mac has, and no other one.",
        AppSettingsKey.autoSwitchInputSource.rawValue:
            "Names a keyboard input source installed on this Mac; another Mac may not have it.",
        AppSettingsKey.meetingBrowser.rawValue:
            "Names a browser installed on this Mac; another Mac may not have it.",
        AppSettingsKey.calendarEnabled.rawValue:
            "Doubles as consent to read your calendar; an import must not grant calendar access.",
        AppSettingsKey.autoJoinMeetings.rawValue:
            "Arms the app to open meeting links unattended; an import must not switch that on.",
        AppSettingsKey.cameraPreview.rawValue:
            "Turns the camera on before a meeting; an import must not grant that.",
        AppSettingsKey.aiEnabled.rawValue:
            "No other AI setting travels in a backup, so an import would arm a feature it cannot "
            + "configure.",
        AppSettingsKey.aiInstalledProviders.rawValue:
            "Installed commands and their accounts belong to this Mac; an import must not enable "
            + "their discovery on another one.",
        AppSettingsKey.aiConnections.rawValue:
            "AI connection metadata stays on the Mac with the Keychain credentials it describes.",
        AppSettingsKey.aiDefaultModel.rawValue:
            "The default model names an external AI destination; importing must not choose one.",
        AppSettingsKey.aiCleanupModel.rawValue:
            "The dictation cleanup AI model stays local to this Mac; importing must not choose one.",
        AppSettingsKey.aiWebSearch.rawValue:
            "Whether prompts may reach a search engine is a choice each Mac makes for itself.",
        AppSettingsKey.aiChoices.rawValue:
            "Changes the instructions every turn carries, and no other AI setting travels.",
        AppSettingsKey.aiExpandsReasoning.rawValue:
            "How much of a reply a reader sees unasked is this Mac's own choice, and no other AI "
            + "setting travels.",
        AppSettingsKey.aiResponseLength.rawValue:
            "Response length shapes every AI reply on this Mac, and no other AI setting travels "
            + "in a backup.",
        AppSettingsKey.aiSystemPrompt.rawValue:
            "Standing instructions to a model are the one AI setting that changes every answer; an "
            + "import must not carry them onto another Mac unseen.",
        AppSettingsKey.aiSystemPromptEnabled.rawValue:
            "Governs whether a turn carries standing instructions at all, so it changes every answer "
            + "the same way the prompt it gates does.",
        AppSettingsKey.aiRetention.rawValue:
            "How long conversations survive is a decision about the chats on this Mac, and an import "
            + "must never arrive carrying an instruction to delete them.",
        AppSettingsKey.aiOpensTo.rawValue:
            "Whether chat reopens on an existing conversation depends on the history this Mac holds, "
            + "which no other Mac has.",
        AppSettingsKey.aiNewChatAfter.rawValue:
            "Paces the same decision as the setting it accompanies, against conversations that stay "
            + "on the Mac that had them.",
        AppSettingsKey.aiToolRounds.rawValue:
            "Decides how much a tool-driven reply may spend on this Mac's own connections; no other "
            + "AI setting travels, and an import must not raise a spending limit unasked.",
        AppSettingsKey.aiAgentMemory.rawValue:
            "Opt-in toggle allowing Agent Mode to read and write <workdir>/memory/MEMORY.md on this Mac.",
        AppSettingsKey.aiShownModels.rawValue:
            "Names the models of this Mac's own installed tools and connections, which another Mac "
            + "may not have.",
        AppSettingsKey.aiDisabledRoutes.rawValue:
            "Names this Mac's own API connections and on-device model, which travel in no backup.",
        AppSettingsKey.aiInstalledOverrides.rawValue:
            "Names a command to run and the variables to run it with; an import must never decide "
            + "which program this Mac launches.",
        AppSettingsKey.mcpEnabled.rawValue:
            "Doubles as consent to run third-party MCP servers, one of which is a local process; a "
            + "flag that grants a capability is never carried by a backup.",
        AppSettingsKey.mcpServers.rawValue:
            "An MCP server is a source of executable code and a destination for chat context, and "
            + "it is meaningless without the machine-local Keychain secrets it describes.",
        AppSettingsKey.quickActionsEnabled.rawValue:
            "Grants keystroke delivery into other apps through the Accessibility permission, and a "
            + "flag that grants a capability is never carried by a backup.",
        AppSettingsKey.quickActionModel.rawValue:
            "Names an external AI destination for text taken from whatever app is frontmost; an "
            + "import must not choose one.",
        AppSettingsKey.quickActionModelOverrides.rawValue:
            "Sends one action's text to its own AI destination, some keyed by actions that exist only "
            + "on the Mac that made them.",
        AppSettingsKey.quickActionPreviews.rawValue:
            "Says which actions may rewrite a document without showing the result first, which is a "
            + "decision each Mac makes about its own text.",
        AppSettingsKey.quickActionInstructions.rawValue:
            "Custom model instructions change transformed results and must not move unseen.",
        AppSettingsKey.quickActionLanguage.rawValue:
            "Follows the language the person at this Mac reads, not the one who wrote the backup.",
        AppSettingsKey.snippetsFolder.rawValue:
            "Names a folder on this Mac; the one a backup lands on may not have it.",
        AppSettingsKey.notesFolder.rawValue:
            "Names a folder on this Mac; the one a backup lands on may not have it.",
        AppSettingsKey.settingsFileEnabled.rawValue:
            "Lets a file on this Mac change its settings; an import must not hand that to another.",
        AppSettingsKey.soundEffectsEnabled.rawValue:
            "Audio cues are a local preference on this Mac.",
        AppSettingsKey.confettiEnabled.rawValue:
            "Visual celebrations are a local preference on this Mac.",
        AppSettingsKey.usageCountEnabled.rawValue:
            "An import must not re-enable usage reporting.",
        AppSettingsKey.eyeBreaksEnabled.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakInterval.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakDuration.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakStrict.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakSmartPause.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakBlinkMinutes.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.eyeBreakPostureMinutes.rawValue: "Eye break preferences are local to this Mac.",
        AppSettingsKey.focusTimerWorkDuration.rawValue:
            "Focus timer session duration is a local preference on this Mac.",
        AppSettingsKey.focusTimerShortBreak.rawValue:
            "Focus timer short break duration is a local preference on this Mac.",
        AppSettingsKey.focusTimerLongBreak.rawValue:
            "Focus timer long break duration is a local preference on this Mac.",
        AppSettingsKey.focusTimerShowsInMenuBar.rawValue:
            "Focus timer menu bar display is a local preference on this Mac.",
        AppSettingsKey.webSearchProvider.rawValue:
            "Web search engine selection is a local preference on this Mac.",
        AppSettingsKey.launcherRowTitleFontSize.rawValue:
            "Launcher typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.launcherRowSubtitleFontSize.rawValue:
            "Launcher typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.launcherFontFamily.rawValue:
            "Launcher font family depends on fonts installed on this Mac.",
        AppSettingsKey.settingsRowTitleFontSize.rawValue:
            "Settings typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.settingsRowSubtitleFontSize.rawValue:
            "Settings typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.settingsFontFamily.rawValue:
            "Settings font family depends on fonts installed on this Mac.",
        AppSettingsKey.notesFontSize.rawValue:
            "Notes typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.adaptiveLearningEnabled.rawValue:
            "On-device behavioral learning toggle stays local to this Mac.",
        AppSettingsKey.adaptiveLearningUsesContext.rawValue:
            "Context-aware learning toggle stays local to this Mac.",
        AppSettingsKey.adaptiveLearningExcludedApps.rawValue:
            "App exclusions list references applications local to this Mac.",
        AppSettingsKey.adaptiveLearningExcludedPaths.rawValue:
            "Folder exclusions list references filesystem paths local to this Mac.",
        AppSettingsKey.chatFontSize.rawValue:
            "AI Chat typography sizing is a display-local preference on this Mac.",
        AppSettingsKey.chatFontFamily.rawValue:
            "AI Chat font family depends on fonts installed on this Mac.",
        AppSettingsKey.chatCodeFontFamily.rawValue:
            "AI Chat code font family depends on fonts installed on this Mac.",
        AppSettingsKey.dictationTranscriptionProvider.rawValue:
            "Transcription provider preference stays local to this Mac.",
        AppSettingsKey.dictationCloudSpeechProvider.rawValue:
            "Cloud speech provider preference stays local to this Mac.",
        AppSettingsKey.dictationPolishProvider.rawValue:
            "Speech normalization provider preference stays local to this Mac.",
        AppSettingsKey.dictationGroqTranscriptionModel.rawValue:
            "Cloud transcription model selection stays local to this Mac.",
        AppSettingsKey.dictationDeepgramModel.rawValue:
            "Deepgram transcription model selection stays local to this Mac.",
        AppSettingsKey.dictationGroqPolishModel.rawValue:
            "Cloud speech normalization model selection stays local to this Mac.",
        AppSettingsKey.dictationOllamaPolishModel.rawValue:
            "Local Ollama normalization model selection stays local to this Mac.",
        AppSettingsKey.dictationDoubleTapToLock.rawValue:
            "Dictation double tap preference stays local to this Mac.",
        AppSettingsKey.dictationCommandModeEnabled.rawValue:
            "Dictation command mode preference stays local to this Mac.",
        AppSettingsKey.dictationAutoAppRouting.rawValue:
            "Context-aware app style routing preference stays local to this Mac.",
        AppSettingsKey.dictationWhisperMode.rawValue:
            "Whisper mode microphone gain preference stays local to this Mac.",
        AppSettingsKey.dictationAutoLearnDictionary.rawValue:
            "Auto-learning dictionary preference stays local to this Mac.",
        AppSettingsKey.dictationInstantInsertion.rawValue:
            "Dictation timing stays local to this Mac.",
        AppSettingsKey.dictationShareVocabulary.rawValue:
            "Consent to share vocabulary cannot be imported or exported.",
        AppSettingsKey.dictationScreenContextEnabled.rawValue:
            "Screen context dictation preference stays local to this Mac.",
        AppSettingsKey.dictationScreenOCREnabled.rawValue:
            "Screen OCR dictation fallback preference stays local to this Mac.",
        AppSettingsKey.dictationMacWordRepoEnabled.rawValue:
            "Mac word repository indexing preference stays local to this Mac.",
        AppSettingsKey.dictationWordRepoAutoScan.rawValue:
            "Automatic Mac word repository scan preference stays local to this Mac.",
        AppSettingsKey.dictationWordRepoFolders.rawValue:
            "Selected word repository folder paths stay local to this Mac.",
        AppSettingsKey.dictationWordRepoMarkdownEnabled.rawValue:
            "Opt-in Markdown and Obsidian content learning preference stays local to this Mac.",
        AppSettingsKey.dictationWordRepoIncludeObsidianVaults.rawValue:
            "Obsidian vault auto-detection preference stays local to this Mac.",
        AppSettingsKey.dictationWordRepoMarkdownFolders.rawValue:
            "Selected Markdown and Obsidian vault paths stay local to this Mac.",
        AppSettingsKey.dictationWordRepoDirectObsidianVaultPath.rawValue:
            "Direct Obsidian vault path stays local to this Mac and requires explicit consent.",
        AppSettingsKey.dictationVoiceSubmit.rawValue:
            "Voice submit command preference stays local to this Mac.",
        AppSettingsKey.dictationCodeAndMarkdownSyntax.rawValue:
            "Code casing and Markdown syntax command preference stays local to this Mac.",
        AppSettingsKey.dictationVoiceCommandsEnabled.rawValue:
            "Standalone voice command execution preference stays local to this Mac.",
        AppSettingsKey.dictationPillPosition.rawValue:
            "Dictation HUD pill placement stays local to this Mac.",
        AppSettingsKey.dictationCompactPill.rawValue:
            "Dictation compact HUD orb preference stays local to this Mac.",
        AppSettingsKey.dictationAudioRetentionDays.rawValue:
            "Archived dictation audio retention window stays local to this Mac.",
        AppSettingsKey.dictationAutoApplyTransform.rawValue:
            "Auto-apply transform preference stays local to this Mac.",
        AppSettingsKey.dictationActiveTransformID.rawValue:
            "Active transform selection stays local to this Mac.",
        AppSettingsKey.dictationRetainCancelled.rawValue:
            "Cancelled dictation retention stays local to this Mac.",
        AppSettingsKey.dictationSpeakerCount.rawValue:
            "Diarization speaker count stays local to this Mac.",
        AppSettingsKey.dictationVADEnabled.rawValue:
            "Voice activity detection preference stays local to this Mac.",
        AppSettingsKey.dictationWarmPreRoll.rawValue:
            "Instant microphone pre-roll preference stays local to this Mac.",
        AppSettingsKey.dictationVoiceProcessing.rawValue:
            "Hardware voice isolation preference stays local to this Mac.",
        AppSettingsKey.dictationPauseMedia.rawValue:
            "Auto-pause active media preference stays local to this Mac.",
        AppSettingsKey.dictationMeetingCapturesSystemAudio.rawValue:
            "System audio capture toggle stays local to this Mac.",
        AppSettingsKey.dictationMeetingStartMuted.rawValue:
            "Start-muted meeting preference stays local to this Mac.",
        AppSettingsKey.dictationAutoStopSilenceSeconds.rawValue:
            "Silence auto-stop preference stays local to this Mac.",
        AppSettingsKey.calendarSuggestsMeetingRecording.rawValue:
            "Meeting recording reminders depend on local Calendar access.",
        AppSettingsKey.notetakerEnabled.rawValue:
            "Notetaker capability toggle stays local to this Mac.",
        AppSettingsKey.notetakerDetectCalls.rawValue:
            "Active call detection preference stays local to this Mac.",
        AppSettingsKey.notetakerAutoStartOnCall.rawValue:
            "Automatic call recording requires explicit consent on this Mac.",
        AppSettingsKey.notetakerStopWhenCallEnds.rawValue:
            "Call-end auto-stop preference stays local to this Mac.",
        AppSettingsKey.notetakerMaxDurationMinutes.rawValue:
            "Maximum recording length cap stays local to this Mac.",
        AppSettingsKey.notetakerDefaultTemplateID.rawValue:
            "Default meeting note template references local templates on this Mac.",
        AppSettingsKey.notetakerAutonomy.rawValue:
            "Meeting summary synthesis autonomy stays local to this Mac.",
        AppSettingsKey.notetakerUseFallbackProviders.rawValue:
            "Notetaker AI fallback provider routing stays local to this Mac.",
        AppSettingsKey.displayTweaksEnabled.rawValue:
            "Display LUT calibration is local to this Mac's attached screens.",
        AppSettingsKey.displayTweaksDisplayID.rawValue:
            "Display ID is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksRed.rawValue:
            "Display RGB calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksGreen.rawValue:
            "Display RGB calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksBlue.rawValue:
            "Display RGB calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksBlacks.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksShadows.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksHighlights.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksWhites.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksContrast.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksBrightness.rawValue:
            "Display tonal calibration is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksPreset.rawValue:
            "Display calibration preset is hardware-specific to this Mac.",
        AppSettingsKey.displayTweaksGammaSetData.rawValue:
            "Display LUT calibration data is hardware-specific to this Mac.",
        AppSettingsKey.totpEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.keeszEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.bitwardenEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.autofillProvider.rawValue:
            "Autofill provider is a local preference tied to which vault is set up on this Mac.",
        AppSettingsKey.duckDuckGoEmailEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.systemsReaderEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.systemsReaderBaseURL.rawValue:
            "Self-hosted Systems Reader instance origin tied to owner credentials.",
        AppSettingsKey.systemsReaderDefaultLocation.rawValue:
            "Systems Reader extended feature save queue preference.",
        AppSettingsKey.cleanKeyboardEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.cleanKeyboardDefaultDuration.rawValue:
            "Clean Keyboard default lock duration is a local preference on this Mac.",
        AppSettingsKey.statsEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsCPUEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsRAMEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsDiskEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsBatteryEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsNetworkEnabled.rawValue:
            "Extended feature toggle state.",
        AppSettingsKey.statsCPUMenuBar.rawValue:
            "Menu bar item display state local to this Mac.",
        AppSettingsKey.statsRAMMenuBar.rawValue:
            "Menu bar item display state local to this Mac.",
        AppSettingsKey.statsDiskMenuBar.rawValue:
            "Menu bar item display state local to this Mac.",
        AppSettingsKey.statsBatteryMenuBar.rawValue:
            "Menu bar item display state local to this Mac.",
        AppSettingsKey.statsNetworkMenuBar.rawValue:
            "Menu bar item display state local to this Mac.",
        AppSettingsKey.statsMenuBarSpacing.rawValue:
            "Menu bar spacing tuning local to this Mac's display.",
        AppSettingsKey.statsRefreshInterval.rawValue:
            "System telemetry polling cadence local to this Mac.",
        AppSettingsKey.appThemePreset.rawValue:
            "Active visual theme preset for launcher and windows.",
        AppSettingsKey.extendedFeaturesV1Migrated.rawValue:
            "One-time migration marker for extended feature defaults.",
        AppSettingsKey.rootWidgetSlotsJSON.rawValue:
            "Widget layout may reference installed extensions local to this Mac.",
        AppSettingsKey.notesPinnedIDs.rawValue:
            "Pinned note identifiers reference local note files in this Mac's Notes folder.",
        AppSettingsKey.displayTweaksV1Migrated.rawValue:
            "One-time migration marker for Display Tweaks 0–100 slider scale."
    ]
}
