import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum DictationSettingsSection: String, CaseIterable, Identifiable {
    case insights = "Insights"
    case general = "General"
    case formatting = "Format & AI"
    case dictionary = "Dictionary"
    case snippets = "Snippets"
    case history = "History"

    var id: Self { self }

    var title: String { rawValue }
}

struct DictationSettingsView: View {
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings
    @Environment(HotKeyManager.self) private var hotKeys
    @Environment(SettingsNavigationState.self) private var navigation
    @State private var selectedSection: DictationSettingsSection = .insights
    @State private var microphones: [AVCaptureDevice] = []
    @State private var microphoneAccess = Permissions.microphoneAccess()
    @State private var supportSizes: [DictationSupportModel: Int64] = [:]
    @State private var supportErrorMessage: String?

    // Dictionary sheet states
    @State private var showingAddWordSheet = false
    @State private var showingImportSheet = false
    @State private var showingBlockedWordsSheet = false
    @State private var newWordCanonical = ""
    @State private var newWordAliases = ""
    @State private var newWordCategory = "general"
    @State private var importPasteText = ""
    @State private var blockedSearchQuery = ""
    @State private var unblockUndoToken: UnblockWordToken?
    @State private var confirmClearBlockedWords = false

    // Snippets state
    @State private var showingAddSnippetSheet = false
    @State private var newSnippetKeyword = ""
    @State private var newSnippetExpansion = ""

    private var snippets: [DictationSnippet] {
        coordinator.dictionaryStore.snippets
    }

    // History & word repository search
    @State private var historySearchQuery = ""
    @State private var repoSearchQuery = ""
    @State private var hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()

    private var dictationPresetBinding: Binding<DictationHotkeyPreset> {
        Binding(
            get: {
                DictationHotkeyPreset.preset(for: hotKeys.binding(for: .dictation))
            },
            set: { newPreset in
                if let binding = newPreset.binding {
                    hotKeys.setBinding(binding, for: .dictation)
                } else {
                    hotKeys.recordingAction = .dictation
                }
            }
        )
    }

    var body: some View {
        @Bindable var settings = settings

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                DashboardPageHeader(
                    "Dictation",
                    subtitle: "On-device voice transcription, live preview, AI polish, dictionary & history."
                )

                HStack(spacing: 20) {
                    ForEach(DictationSettingsSection.allCases) { section in
                        DashboardUnderlineTab(
                            title: section.title,
                            isSelected: selectedSection == section
                        ) {
                            withAnimation(DashboardCardMotion.gentle) {
                                selectedSection = section
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .bottom) {
                    DashboardDivider()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardPalette.canvas)

            if selectedSection == .insights {
                DictationInsightsDashboardView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                DashboardSettingsPage(tab: .dictation) {
                    switch selectedSection {
                    case .insights:
                        EmptyView()
                    case .general:
                        generalSection(settings: settings)
                    case .formatting:
                        formattingSection(settings: settings)
                    case .dictionary:
                        dictionarySection(settings: settings)
                    case .snippets:
                        snippetsSection(settings: settings)
                    case .history:
                        historySection(settings: settings)
                    }
                }
            }
        }
        .background(DashboardPalette.canvas)
        .onAppear {
            syncSectionForScrollRequest(navigation.scrollRequest)
            microphoneAccess = Permissions.microphoneAccess()
            hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
            if settings.dictationEnabled { microphones = DictationCapture.microphones }
        }
        .onChange(of: navigation.scrollRequest) { _, request in
            syncSectionForScrollRequest(request)
        }
        .onChange(of: coordinator.insightsRevealToken) { _, _ in
            selectedSection = .insights
        }
        .onChange(of: settings.dictationEnabled) { _, enabled in
            if enabled { microphones = DictationCapture.microphones }
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationWarmPreRoll) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationMicrophone) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationVoiceProcessing) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationAudioRetentionDays) { _, _ in
            coordinator.applyAudioRetentionPolicy()
        }
        .onChange(of: historySearchQuery) { _, query in
            coordinator.historyStore.refreshItems(query: query)
        }
        .task {
            await refreshSupportSizes()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification)
            {
                microphoneAccess = Permissions.microphoneAccess()
                hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
                if settings.dictationEnabled { microphones = DictationCapture.microphones }
            }
        }
        .sheet(isPresented: $showingAddWordSheet) {
            addWordSheet
        }
        .sheet(isPresented: $showingImportSheet) {
            importWordsSheet
        }
        .sheet(isPresented: $showingAddSnippetSheet) {
            addSnippetSheet
        }
        .sheet(isPresented: $showingBlockedWordsSheet) {
            blockedWordsSheet
        }
    }

    private func syncSectionForScrollRequest(_ request: SettingsScrollRequest?) {
        guard let anchor = request?.target.anchor else { return }
        switch anchor {
        case .dictationDictation, .dictationCommands, .dictationAudioTools:
            selectedSection = .general
        case .dictationOutput:
            if case .row(_, let title) = request?.target {
                switch title {
                case "Input device", "Whisper mode", "Instant mic pre-roll (350ms)",
                    "Voice isolation & echo cancellation", "Pause media automatically",
                    "Floating pill placement", "Compact orb pill", "Media during dictation",
                    "When finished", "Pasting method", "Auto-copy to clipboard",
                    "Voice activity detection (VAD)", "Speaker diarization",
                    "Capture system audio in meetings", "Start meetings muted",
                    "Auto-stop on prolonged silence", "Remote desktop paste":
                    selectedSection = .general
                case "Self-Learning Dictionary", "Screen context awareness",
                    "Screen OCR fallback", "Mac word repository", "Blocked words",
                    "Automatic Mac scan", "Priority folders", "Learn from Markdown files":
                    selectedSection = .dictionary
                case "Audio archive retention":
                    selectedSection = .history
                default:
                    selectedSection = .formatting
                }
            } else {
                selectedSection = .formatting
            }
        default:
            break
        }
    }

    // MARK: - General Section

    @ViewBuilder
    private func generalSection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardFeatureSwitchCard(
            anchor: .dictationDictation,
            enableTitle: "Enable Dictation",
            enableSubtitle: "Transcribe speech on your Mac with a local model.",
            isEnabled: enabledBinding
        )

        if microphoneAccess != .authorized {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DashboardPalette.errorText)
                    .frame(width: SettingsListMetrics.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Microphone access required")
                        .dashboardFont(size: 13, weight: .semibold)
                        .foregroundStyle(DashboardPalette.errorText)
                    Text("Needed to record your dictation.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer(minLength: 12)
                Button(microphoneAccess == .notDetermined ? "Grant Access…" : "Open System Settings") {
                    if microphoneAccess == .notDetermined {
                        Task {
                            _ = await Permissions.requestMicrophoneAccess()
                            microphoneAccess = Permissions.microphoneAccess()
                        }
                    } else {
                        Permissions.openMicrophoneSettings()
                    }
                }
                .buttonStyle(.brandPrimary(compact: true))
            }
            .dashboardSurfaceCard(
                padding: 14,
                background: DashboardPalette.surfaceSoft,
                stroke: DashboardPalette.errorText.opacity(0.35)
            )
        }

        if settings.dictationEnabled {
            dictationHealthInspectorSection(settings: settings)

            DashboardSettingsCard(anchor: .dictationCommands) {
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Input device")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Choose the microphone used for recording.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: microphoneBinding) {
                        Text(microphones.isEmpty ? "No microphone available" : "System default").tag("")
                        if !microphones.isEmpty { Divider() }
                        ForEach(microphones, id: \.uniqueID) { microphone in
                            Text(microphone.localizedName).tag(microphone.uniqueID)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Recording mode")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Hold to talk, or press once to start and again to stop.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationMode) {
                        ForEach(DictationMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Double-tap to lock hands-free")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Rapidly double-tap the shortcut to record continuously without holding the key.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationDoubleTapToLock)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .disabled(settings.dictationMode == .toggle)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Whisper mode")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Boosts microphone sensitivity for soft, sub-vocal whispered speech in quiet rooms.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationWhisperMode)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Instant mic pre-roll (350ms)")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        """
                        Keeps a lightweight ring buffer armed so the first syllable never clips. \
                        (Shows mic indicator when enabled.)
                        """
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationWarmPreRoll)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Voice isolation & echo cancellation")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Uses Apple Voice Processing DSP on built-in and USB mics to reject speakers and fan noise.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationVoiceProcessing)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Pause media automatically")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Pauses Apple Music, Spotify, and browser/video Now-Playing audio while dictating, then resumes.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationPauseMedia)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Shortcut")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(dictationPresetBinding.wrappedValue.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: dictationPresetBinding) {
                        ForEach(DictationHotkeyPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                DashboardDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Theme.Spacing.xs) {
                            SettingsRowTitle(
                                .dictationCommands,
                                dictationPresetBinding.wrappedValue == .custom ? "Custom Hotkey" : "Assigned Key"
                            )
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                            if coordinator.holdShortcutIssue != nil {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DashboardPalette.errorText)
                                    .font(.caption)
                            }
                        }
                        if let issue = coordinator.holdShortcutIssue {
                            Text(issue)
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.errorText)
                        } else {
                            Text("Click to record any custom hotkey or modifier.")
                                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                    Spacer()
                    ShortcutRecorder(action: .dictation)
                }

                HStack(spacing: 6) {
                    Text("Presets:")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)

                    hotkeyPresetChip("Fn key", isActive: dictationPresetBinding.wrappedValue == .fn) {
                        hotKeys.setBinding(DictationHotkeyPreset.fn.binding, for: .dictation)
                    }
                    hotkeyPresetChip("⌥Space", isActive: dictationPresetBinding.wrappedValue == .optionSpace) {
                        hotKeys.setBinding(DictationHotkeyPreset.optionSpace.binding, for: .dictation)
                    }
                    hotkeyPresetChip("⌃Space", isActive: dictationPresetBinding.wrappedValue == .controlSpace) {
                        hotKeys.setBinding(DictationHotkeyPreset.controlSpace.binding, for: .dictation)
                    }
                    hotkeyPresetChip("Record custom…", isActive: dictationPresetBinding.wrappedValue == .custom) {
                        hotKeys.recordingAction = .dictation
                    }
                }

                Text("Press Escape anytime to cancel an active recording.")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Play sounds")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Play a sound when recording starts and stops.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationPlaysSounds)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Floating pill placement")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Choose where the live listening capsule appears on your screen.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationPillPosition) {
                        ForEach(DictationPillPosition.allCases) { pos in
                            Text(pos.title).tag(pos)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .accessibilityLabel("Floating pill placement")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Compact orb pill")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Shows a minimal floating waveform orb instead of a wide live-preview bar.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationCompactPill)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .accessibilityLabel("Compact orb pill")
            }

            DashboardSettingsCard(anchor: .dictationOutput) {
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Media during dictation")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.dictationOtherAudioMode.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationOtherAudioMode) {
                        ForEach(DictationOtherAudioMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "When finished")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $bSettings.dictationDestination) {
                        ForEach(DictationDestination.allCases) { destination in
                            Text(destination.title).tag(destination)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Pasting method")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.dictationPasteMode.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationPasteMode) {
                        ForEach(DictationPasteMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Auto-copy to clipboard")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Copies dictation when automatic pasting is skipped or unavailable.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationAutoCopyToClipboard)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Remote desktop paste")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.remoteDesktopPasteMode.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.remoteDesktopPasteMode) {
                        ForEach(RemoteDesktopPasteMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
            }

            DashboardSettingsCard(title: "Dictation Shortcuts") {
                DashboardLabeledRow {
                    Text("Add selected word to Dictionary")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Select a misheard word in any app, then press these keys.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    ShortcutRecorder(action: .dictationAddWord)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Paste last dictation")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Pastes your most recent transcription.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    ShortcutRecorder(action: .dictationPasteLast)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Copy last dictation")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Copies your most recent transcription to clipboard.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    ShortcutRecorder(action: .dictationCopyLast)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Secondary dictation (Raw mode)")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Records literal verbatim text bypassing AI polish.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    ShortcutRecorder(action: .dictationSecondary)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Switch transcription model")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Opens a quick picker for downloaded local and configured cloud models.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    ShortcutRecorder(action: .command(.switchTranscriptionModel))
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.dictationCommands, "Retain cancelled dictations")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Transcribes and saves cancelled (Esc) recordings to history instead of discarding.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationRetainCancelled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }

            livePreviewSection(settings: settings)
            audioIntelligenceAndCLISection(settings: settings)
            audioIntelligenceModelsSection
        }
    }

    @ViewBuilder
    private func hotkeyPresetChip(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .dashboardFont(size: 11.5, weight: isActive ? .semibold : .medium)
            .foregroundStyle(isActive ? DashboardPalette.selectedSegmentInk : DashboardPalette.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(isActive ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft)
            )
            .overlay(
                Capsule().strokeBorder(
                    isActive ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                    lineWidth: 1
                )
            )
    }

    @ViewBuilder
    private func audioIntelligenceAndCLISection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings
        DashboardSettingsCard(title: "Long Audio, Diarization & CLI") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Voice activity detection (VAD)")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Skips long silence via CoreML Silero VAD before ASR decoding.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationVADEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Speaker diarization")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Segments multi-speaker files and remote meeting participants offline.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $bSettings.dictationSpeakerCount) {
                    Text("Auto detect speakers").tag(0)
                    ForEach(1...12, id: \.self) { count in
                        Text("\(count) Speaker\(count == 1 ? "" : "s")").tag(count)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Capture system audio in meetings")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Uses macOS Process Tap (no Screen Recording permission) for remote \"Others\" track.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationMeetingCapturesSystemAudio)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Start meetings muted")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Starts Meeting Notetaker with microphone muted so only system audio records until unmuted.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationMeetingStartMuted)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Auto-stop on prolonged silence")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Automatically ends forgotten recordings after continuous silence.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $bSettings.dictationAutoStopSilenceSeconds) {
                    Text("Off").tag(0.0)
                    Text("30 seconds").tag(30.0)
                    Text("60 seconds").tag(60.0)
                    Text("2 minutes").tag(120.0)
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Notetaker & CLI")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    CLIToolInstaller.installedURL.map { "szcast-cli installed at \($0.path)" }
                        ?? "Open Notetaker for meetings & transcripts, or install szcast-cli into PATH."
                )
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: 8) {
                    Button("Open Notetaker…") {
                        navigation.select(.notetaker)
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    if CLIToolInstaller.installedURL == nil {
                        Button("Install CLI") {
                            _ = try? CLIToolInstaller.install()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    } else {
                        Button("Uninstall CLI") {
                            CLIToolInstaller.uninstall()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var audioIntelligenceModelsSection: some View {
        DashboardSettingsCard(anchor: .dictationAudioTools) {
            if let supportErrorMessage {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DashboardPalette.errorText)
                    Text(supportErrorMessage)
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Button("Dismiss") { self.supportErrorMessage = nil }
                        .buttonStyle(.brandTertiaryLink)
                }
                DashboardDivider()
            }

            ForEach(Array(DictationSupportModel.allCases.enumerated()), id: \.element) { index, support in
                if index > 0 {
                    DashboardDivider()
                }
                supportModelRow(support)
            }
        }
    }

    @ViewBuilder
    private func supportModelRow(_ support: DictationSupportModel) -> some View {
        let isInstalled = coordinator.models.isSupportInstalled(support)
        let isDownloading = coordinator.models.downloadingSupport == support
        let isRemoving = coordinator.models.removingSupport == support
        let sizeText = supportSizes[support].map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "~\(support.approximateInstalledMegabytes) MB"
        let roleText = support == .sileroVAD
            ? String(localized: "Silence & chunking")
            : String(localized: "Speaker labeling")

        HStack(spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                if support == .sileroVAD {
                    SettingsRowTitle(.dictationAudioTools, "Silero VAD v6")
                } else {
                    SettingsRowTitle(.dictationAudioTools, "Speaker Diarization")
                }
                Text("\(sizeText) · \(roleText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: Theme.Spacing.md)

            if isDownloading, let progress = coordinator.models.supportDownloadProgress {
                HStack(spacing: Theme.Spacing.sm) {
                    if progress.total > 0 {
                        ProgressView(value: Double(progress.received), total: Double(progress.total))
                            .frame(width: 110)
                        Text(
                            Double(progress.received) / Double(progress.total),
                            format: .percent.precision(.fractionLength(0))
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button("Cancel") {
                        coordinator.models.cancelSupportDownload()
                    }
                    .controlSize(.small)
                }
            } else if isInstalled {
                Text("Ready offline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Remove", role: .destructive) {
                    removeSupportModel(support)
                }
                .controlSize(.small)
                .disabled(
                    coordinator.models.transcribing || isRemoving
                        || coordinator.models.removingSupport != nil)
            } else {
                Button {
                    downloadSupportModel(support)
                } label: {
                    Image(systemName: "icloud.and.arrow.down")
                        .dashboardFont(size: 13, weight: .medium)
                }
                .buttonStyle(.borderless)
                .help("Download \(support.title)")
                .accessibilityLabel("Download \(support.title)")
                .disabled(coordinator.models.downloadingSupport != nil || isRemoving)
            }
        }
    }

    // MARK: - Live Preview Section

    @ViewBuilder
    private func livePreviewSection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(
            title: "Live Preview",
            trailingText: "Runs on this Mac. Nothing you say is sent anywhere."
        ) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                Image(systemName: "text.viewfinder")
                    .dashboardFont(size: 20)
                    .foregroundStyle(DashboardPalette.rausch)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Show words while you speak")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)

                        Image(systemName: "questionmark.circle")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .help("Displays real-time partial transcription inside the floating recording pill.")

                        DashboardStatusBadge(text: String(localized: "Ready"), style: .greenSoft)
                    }

                    Text("See words before you finish your dictation.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer(minLength: Theme.Spacing.md)

                Toggle("", isOn: $bSettings.dictationLivePreviewEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                Image(systemName: "globe")
                    .dashboardFont(size: 20)
                    .foregroundStyle(DashboardPalette.ink)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Universal Engine")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)

                    Text("Uses on-device Apple Speech framework for live words.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer(minLength: Theme.Spacing.md)

                DashboardStatusBadge(text: String(localized: "Ready"), style: .greenSoft)
            }
        }
    }

    @ViewBuilder
    private func dictationHealthInspectorSection(settings: AppSettings) -> some View {
        let axTrusted = Permissions.isAccessibilityTrusted()
        let activeModelInstalled = settings.dictationTranscriptionProvider == .cloud
            || coordinator.models.isInstalled(settings.dictationModel)

        DashboardSettingsCard(title: "Dictation Health Inspector") {
            healthStatusRow(
                title: "Microphone permission",
                detail: microphoneAccess == .authorized
                    ? (settings.dictationMicrophone ?? "System default ready")
                    : "Allow microphone access for voice capture",
                isHealthy: microphoneAccess == .authorized,
                actionTitle: microphoneAccess == .authorized ? nil : "Grant…"
            ) {
                if microphoneAccess == .notDetermined {
                    Task {
                        _ = await Permissions.requestMicrophoneAccess()
                        microphoneAccess = Permissions.microphoneAccess()
                    }
                } else {
                    Permissions.openMicrophoneSettings()
                }
            }

            DashboardDivider()

            let stuckIssue = coordinator.accessibilityStuckIssue
            healthStatusRow(
                title: "Accessibility & direct paste",
                detail: !axTrusted
                    ? "Needed for auto-paste (otherwise copied cleanly)"
                    : (stuckIssue ?? "Direct AX insertion & auto-paste enabled"),
                isHealthy: axTrusted && stuckIssue == nil,
                actionTitle: !axTrusted
                    ? "Open Settings"
                    : (stuckIssue != nil ? "Repair Access…" : nil)
            ) {
                if !axTrusted {
                    Permissions.openAccessibilitySettings()
                } else if !hotKeys.repairStuckHotKeyListener() {
                    Permissions.repairStuckAccessibility(force: true)
                }
            }

            DashboardDivider()

            healthStatusRow(
                title: "Hotkey & Fn/Globe readiness",
                detail: coordinator.holdShortcutIssue ?? dictationPresetBinding.wrappedValue.summary,
                isHealthy: coordinator.holdShortcutIssue == nil,
                actionTitle: nil
            ) {}

            DashboardDivider()

            healthStatusRow(
                title: "Speech & AI readiness",
                detail: activeModelInstalled
                    ? "\(settings.dictationModel.title) ready"
                    : "Download selected speech model in Model Library",
                isHealthy: activeModelInstalled,
                actionTitle: "Model Library"
            ) {
                navigation.select(.modelLibrary, revealing: .section(.modelLibrarySpeech))
            }

            DashboardDivider()

            DisclosureGroup("Last Take Telemetry & Diagnostics") {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    if let telemetry = coordinator.lastStageTelemetry {
                        Text(telemetry.summaryLine)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DashboardPalette.muted)
                    } else {
                        Text("Complete one dictation take to record stage latencies.")
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    HStack {
                        Button("Copy Redacted Diagnostics") {
                            Paster.copyPlainText(coordinator.redactedDiagnosticBundleJSON(), plainTextOnly: true)
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .accessibilityLabel("Copy redacted dictation diagnostics JSON")
                        Spacer()
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func healthStatusRow(
        title: String,
        detail: String,
        isHealthy: Bool,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isHealthy ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                .dashboardFont(size: 13)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(detail)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.Spacing.md)

            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.brandSecondary(compact: true))
                    .accessibilityLabel("\(title): \(actionTitle)")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }

    // MARK: - Formatting & AI Polish Section

    @ViewBuilder
    private func formattingSection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(title: "Formatting & Rules") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Convert spoken emoji")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Say a phrase followed by emoji to get its symbol (e.g. \"thumbs up emoji\" → 👍).")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationConvertSpokenEmoji)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Spoken punctuation")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Say comma, period, or new paragraph to insert it.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationSpokenPunctuation)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Remove filler words")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Strips common filler words (um, uh, hmm, mhm...) from transcriptions.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationRemoveFillerWords)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Smart insertion")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Fits text to the spacing and capitals around your cursor.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationAdaptsCapitalization)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Context-aware app styles")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Adapts tone to active app (casual in Slack/Messages, formal in Mail, syntax-aware in code editors).")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationAutoAppRouting)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Command mode (Voice edit)")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Highlight text in any app and speak an instruction to rewrite, translate, or summarize in place.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationCommandModeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Auto-learn corrections")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Automatically learns spelling corrections and vocabulary from your post-dictation edits.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationAutoLearnDictionary)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
            .onChange(of: settings.dictationAutoLearnDictionary) { _, enabled in
                coordinator.dictionaryStore.selfLearningEnabled = enabled
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Voice submit (“Press enter”)")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Automatically presses Return after pasting when you end a dictation with “press enter” or “send message”.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationVoiceSubmit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Code casing & Markdown syntax")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    """
                    Formats spoken camelCase, snake_case, flags, arrows, headings, tasks, \
                    and [[wikilinks]] in code and notes apps.
                    """
                )
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationCodeAndMarkdownSyntax)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Voice control & Ask AI commands")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Supports standalone commands (“undo that”, “select all”, “copy that”, “new tab”) and “ask AI …” queries.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationVoiceCommandsEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
        }

        DashboardSettingsCard(title: "Transforms (Custom Prompts)") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Auto-apply transform")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Applies your selected AI transform prompt to speech before insertion.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationAutoApplyTransform)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationAutoApplyTransform {
                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Active transform")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Choose structured AI prompt applied to your dictation.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker(
                        "",
                        selection: Binding(
                            get: { settings.dictationActiveTransformID ?? DictationTransform.bulletPoints.id.uuidString },
                            set: { settings.dictationActiveTransformID = $0 }
                        )
                    ) {
                        ForEach(coordinator.transformStore.allTransforms) { transform in
                            Text(transform.name).tag(transform.id.uuidString)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }
        }

        DashboardSettingsCard(title: "AI Polish (S1-mini)") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Enable AI Polish (S1-mini)")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Clean up and format transcriptions with on-device S1-mini AI normalization.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationS1Enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationS1Enabled {
                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Tone")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Choose how formal your text sounds.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationS1Tone) {
                        ForEach(S1Tone.allCases) { tone in
                            Text(tone.title).tag(tone)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Structure")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Keep sentences or turn spoken items into prose or lists.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationS1Structure) {
                        ForEach(S1Structure.allCases) { structure in
                            Text(structure.title).tag(structure)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Context")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Format dictated greetings and sign-offs as email or general prose.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationS1Context) {
                        ForEach(S1Context.allCases) { ctx in
                            Text(ctx.title).tag(ctx)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Bengali Romanization (Banglish)")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.dictationBengaliMode.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationBengaliMode) {
                        ForEach(DictationBengaliMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .onChange(of: settings.dictationBengaliMode) { _, newValue in
                    if newValue == .indicFlex { coordinator.activateLocalModel(.indicFlex) }
                }

                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Hindi Romanization (Hinglish)")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.dictationHindiMode.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.dictationHindiMode) {
                        ForEach(DictationHindiMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .onChange(of: settings.dictationHindiMode) { _, newValue in
                    if newValue == .whisperApex { coordinator.activateLocalModel(.whisperApex) }
                }

                DashboardDivider()
                DictationCleanupModelRows(
                    usesSplitRows: true,
                    modelLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup model")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Choose the text model used to clean up transcriptions.")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                    },
                    effortLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup reasoning effort")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                HStack {
                    Spacer()
                    Button("Manage in Model Library…") {
                        navigation.select(.modelLibrary, revealing: .section(.modelLibraryAIModels))
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            } else {
                DashboardDivider()
                DashboardLabeledRow {
                    Text("Resolve self-corrections")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Clean spoken restarts (“actually make that”, “no wait”, “scratch that”) deterministically when AI Polish is off.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationDeterministicBacktracks)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }
        }
    }

    // MARK: - Dictionary & Vocabulary Packs Section

    @ViewBuilder
    private func dictionarySection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings
        DashboardSettingsCard(
            title: "Your Words",
            trailingText: "\(coordinator.dictionaryStore.words.count)"
        ) {
            HStack(spacing: 8) {
                Button {
                    newWordCanonical = ""
                    newWordAliases = ""
                    newWordCategory = "general"
                    showingAddWordSheet = true
                } label: {
                    Label("Add word", systemImage: "plus")
                }
                .buttonStyle(.brandPrimary(compact: true))

                Button {
                    importPasteText = ""
                    showingImportSheet = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWords()
                } label: {
                    Label("Export JSON", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWordsPlainText()
                } label: {
                    Label("Export .txt", systemImage: "doc.plaintext")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWordsCSV()
                } label: {
                    Label("Export .csv", systemImage: "tablecells")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Spacer()
            }
        }

        DashboardSettingsCard(title: "Learn From…") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Self-Learning Dictionary")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Automatically detects when you correct a dictation and adds the corrected word.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator.dictionaryStore.selfLearningEnabled },
                        set: { coordinator.dictionaryStore.selfLearningEnabled = $0 }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Screen context awareness")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    """
                    Reads active window titles, editor context around the cursor, and visible UI labels \
                    to spell names and terms accurately. Skips KeeSZ, password fields, and 2FA managers.
                    """
                )
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationScreenContextEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationScreenContextEnabled {
                DashboardDivider()

                DashboardLabeledRow {
                    HStack(spacing: 6) {
                        SettingsRowTitle(.dictationOutput, "Screen OCR fallback")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        if settings.dictationScreenOCREnabled {
                            DashboardStatusBadge(
                                text: hasScreenRecordingAccess ? "Ready" : "Permission needed",
                                style: hasScreenRecordingAccess ? .neutral : .rauschSoft
                            )
                        }
                    }
                    Text(
                        """
                        Reads visible text on screen when an app exposes sparse Accessibility labels \
                        and Screen Recording is allowed.
                        """
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    HStack(spacing: 8) {
                        if settings.dictationScreenOCREnabled && !hasScreenRecordingAccess {
                            Button("Allow Access") {
                                if !Permissions.requestScreenRecordingAccess() {
                                    Permissions.openScreenRecordingSettings()
                                }
                                hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                        Toggle("", isOn: $bSettings.dictationScreenOCREnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(DashboardPalette.switchTint)
                    }
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Mac word repository")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    """
                    Continuously indexes distinctive words from installed apps, file and folder names, \
                    Notes, Snippets, Dictation history, and AI chats without scanning file contents.
                    """
                )
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationMacWordRepoEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
            .onChange(of: settings.dictationMacWordRepoEnabled) { _, enabled in
                coordinator.wordRepository.isEnabled = enabled
                if enabled, let provider = coordinator.macVocabularySourceProvider {
                    coordinator.wordRepository.refreshIfNeeded(minimumInterval: 0, sourceProvider: provider)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Blocked words")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Prevents specific auto-learned word pairs from being added back.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: 8) {
                    if !coordinator.dictionaryStore.blockedWords.isEmpty {
                        Text("\(coordinator.dictionaryStore.blockedWords.count)")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                            .monospacedDigit()
                    }
                    Button("Manage…") {
                        blockedSearchQuery = ""
                        unblockUndoToken = nil
                        showingBlockedWordsSheet = true
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }

        DashboardSettingsCard(
            title: "Vocabulary Packs",
            footer: "Ready-made word lists for a field. Turn one on and szcast starts fixing words it gets wrong."
        ) {
            ForEach(Array(VocabularyPackType.allCases.enumerated()), id: \.element) { index, pack in
                if index > 0 {
                    DashboardDivider()
                }
                let isEnabled = coordinator.dictionaryStore.enabledPacks.contains(pack)
                DashboardLabeledRow {
                    HStack(spacing: 6) {
                        Text(pack.displayName)
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("· \(pack.fixesCount) fixes")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    Text(pack.blurb + " e.g. " + pack.examples)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { isEnabled },
                            set: { enabled in
                                if enabled {
                                    coordinator.dictionaryStore.enabledPacks.insert(pack)
                                } else {
                                    coordinator.dictionaryStore.enabledPacks.remove(pack)
                                }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                }
            }
        }

        if !coordinator.dictionaryStore.words.isEmpty {
            DashboardSettingsCard(
                title: "Custom Terms",
                trailingText: "\(coordinator.dictionaryStore.words.count)"
            ) {
                ForEach(Array(coordinator.dictionaryStore.words.enumerated()), id: \.element.id) { index, word in
                    if index > 0 {
                        DashboardDivider()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Theme.Spacing.xs) {
                                Text(word.canonical)
                                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                                if word.isAutoLearned {
                                    Image(systemName: "sparkles")
                                        .font(.caption2)
                                        .foregroundStyle(DashboardPalette.rausch)
                                }
                                DashboardStatusBadge(text: word.category, style: .neutral)
                            }
                            if !word.aliases.isEmpty {
                                Text("Aliases: " + word.aliases.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            if word.isAutoLearned {
                                Button {
                                    coordinator.dictionaryStore.blockWord(
                                        heard: word.aliases.first ?? "",
                                        canonical: word.canonical
                                    )
                                } label: {
                                    Image(systemName: "hand.raised")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Block auto-learned correction")
                                .accessibilityLabel("Block auto-learned word “\(word.canonical)”")
                            }
                            Button(role: .destructive) {
                                coordinator.dictionaryStore.removeWord(id: word.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(DashboardPalette.errorText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }

        WordRepositoryFoldersCard(settings: settings, coordinator: coordinator)

        wordRepositoryCard(settings: settings)
    }

    @ViewBuilder
    private func wordRepositoryCard(settings: AppSettings) -> some View {
        let query = repoSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredEntries: [DictationWordEntry] = {
            let source = coordinator.wordRepository.entries
            guard !query.isEmpty else { return Array(source.prefix(60)) }
            return Array(source.filter {
                $0.id.contains(query) || $0.aliases.contains(where: { $0.lowercased().contains(query) })
            }.prefix(60))
        }()

        DashboardSettingsCard(
            title: "Word Repository",
            trailingText: "\(coordinator.wordRepository.entries.count)",
            footer: """
                Discovered from your Mac metadata, screen context, and continuous dictation feedback. \
                Stored separately from Custom Terms.
                """
        ) {
            HStack(spacing: 8) {
                Button {
                    if let provider = coordinator.macVocabularySourceProvider {
                        coordinator.wordRepository.refreshNow(sourceProvider: provider)
                    }
                } label: {
                    Label(
                        coordinator.wordRepository.isRefreshing ? "Refreshing…" : "Refresh Index",
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.brandSecondary(compact: true))
                .disabled(coordinator.wordRepository.isRefreshing || !settings.dictationMacWordRepoEnabled)

                if !coordinator.wordRepository.entries.isEmpty {
                    Button(role: .destructive) {
                        coordinator.wordRepository.clear()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }

                Spacer()

                if let updatedAt = coordinator.wordRepository.lastRefreshedAt {
                    Text(updatedAt, style: .relative)
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }

            if !coordinator.wordRepository.entries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if coordinator.wordRepository.focusedCount > 0 {
                            DashboardStatusBadge(
                                text: String(localized: "Focused \(coordinator.wordRepository.focusedCount)"),
                                style: .rauschSoft
                            )
                        }
                        ForEach(DictationWordSource.allCases, id: \.self) { src in
                            let count = coordinator.wordRepository.count(for: src)
                            if count > 0 {
                                DashboardStatusBadge(text: "\(src.displayTitle) \(count)", style: .neutral)
                            }
                        }
                    }
                }

                TextField("Filter discovered words…", text: $repoSearchQuery)
                    .dashboardTextInput()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 {
                                DashboardDivider()
                            }
                            WordRepositoryRowView(
                                entry: entry,
                                titleFontSize: settings.settingsRowTitleFontSize,
                                onPromote: {
                                    coordinator.wordRepository.promoteEntry(entry, to: coordinator.dictionaryStore)
                                },
                                onDelete: {
                                    coordinator.wordRepository.removeEntry(id: entry.id)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 240)
            } else {
                Text("No repository words captured yet.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }

    // MARK: - Snippets Section

    @ViewBuilder
    private func snippetsSection(settings: AppSettings) -> some View {
        DashboardSettingsCard(
            title: "Dictation Snippets",
            footer: "Say a snippet's trigger keyword during dictation to expand it automatically."
        ) {
            HStack {
                Button {
                    newSnippetKeyword = ""
                    newSnippetExpansion = ""
                    showingAddSnippetSheet = true
                } label: {
                    Label("Add Snippet", systemImage: "plus")
                }
                .buttonStyle(.brandPrimary(compact: true))
                Spacer()
            }
        }

        if !snippets.isEmpty {
            DashboardSettingsCard(
                title: "Saved Snippets",
                trailingText: "\(snippets.count)"
            ) {
                ForEach(Array(snippets.enumerated()), id: \.element.id) { index, snippet in
                    if index > 0 {
                        DashboardDivider()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.keyword)
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(snippet.expansion)
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.muted)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deleteSnippet(snippet.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DashboardPalette.errorText)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - History Section

    @ViewBuilder
    private func historySection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard {
            DashboardSearchPill(
                "Search history…",
                text: $historySearchQuery,
                clearAccessibilityLabel: String(localized: "Clear history search")
            )

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Audio archive retention")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Controls how long compressed .m4a recordings remain stored for replay and re-transcription.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $bSettings.dictationAudioRetentionDays) {
                    Text("Text only (delete audio immediately)").tag(0)
                    Text("Keep audio for 7 days").tag(7)
                    Text("Keep audio for 14 days").tag(14)
                    Text("Keep audio for 30 days").tag(30)
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
        }

        let filteredItems = coordinator.historyStore.items

        if !filteredItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("History (\(filteredItems.count))")
                        .dashboardFont(size: 16, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer()
                    Button("Clear All", role: .destructive) {
                        coordinator.historyStore.clearAll()
                    }
                    .buttonStyle(.brandTertiaryLink)
                    .foregroundStyle(DashboardPalette.errorText)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            DashboardDivider()
                        }
                        let isRecovery = item.text.hasPrefix("[Dictation Recovery")
                        let hasAudio = coordinator.historyStore.audioURL(for: item) != nil
                        let isPlaying = coordinator.historyStore.playingItemID == item.id

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if isRecovery {
                                    DashboardStatusBadge(text: String(localized: "Recovery"), style: .amberSoft)
                                }
                                Text(item.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                                Text("· \(item.wordCount) words")
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                                Spacer()

                                if hasAudio {
                                    Button {
                                        coordinator.historyStore.toggleAudioPlayback(for: item)
                                    } label: {
                                        Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle")
                                            .foregroundStyle(isPlaying ? DashboardPalette.rausch : DashboardPalette.muted)
                                    }
                                    .buttonStyle(.plain)
                                    .help(isPlaying ? "Stop audio" : "Play recording")

                                    if isRecovery {
                                        Button("Retry") {
                                            coordinator.retranscribeHistoryItem(item)
                                        }
                                        .buttonStyle(.brandPrimary(compact: true))
                                    } else {
                                        Menu {
                                            ForEach(DictationModel.allCases.filter { coordinator.models.isInstalled($0) }) { m in
                                                Button(m.title) {
                                                    coordinator.retranscribeHistoryItem(item, using: m)
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .foregroundStyle(DashboardPalette.muted)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                        .help("Re-transcribe with another model")
                                    }
                                }

                                Button {
                                    Paster.copyPlainText(item.text)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Copy to clipboard")

                                Button {
                                    coordinator.pasteHistoryItem(item.text)
                                } label: {
                                    Image(systemName: "arrow.right.doc.on.clipboard")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Paste into frontmost app")

                                Button(role: .destructive) {
                                    coordinator.historyStore.delete(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(DashboardPalette.errorText)
                                }
                                .buttonStyle(.plain)
                            }
                            Text(item.text)
                                .dashboardFont(size: 13)
                                .foregroundStyle(DashboardPalette.ink)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                    if coordinator.historyStore.hasMoreItems {
                        DashboardDivider()
                        HStack {
                            Spacer()
                            Button("Load Older Dictations") {
                                coordinator.historyStore.loadMore()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            Spacer()
                        }
                    }
                }
                .dashboardSurfaceCard(padding: 16, alignment: .leading)
            }
        } else {
            DashboardSettingsCard {
                Text("No dictations recorded yet.")
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }

    // MARK: - Sheets

    private var addWordSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Word to Dictionary")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Canonical Word (e.g. AngularJS)", text: $newWordCanonical)
                .dashboardTextInput()

            TextField("Aliases comma-separated (e.g. angularge, ingiolarge)", text: $newWordAliases)
                .dashboardTextInput()

            Picker("Category", selection: $newWordCategory) {
                Text("General").tag("general")
                Text("Tech").tag("tech")
                Text("Brand").tag("brand")
                Text("Name").tag("name")
            }

            HStack {
                Spacer()
                Button("Cancel") { showingAddWordSheet = false }
                    .buttonStyle(.brandSecondary)
                Button("Save") {
                    let aliases = newWordAliases
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    coordinator.dictionaryStore.addWord(
                        canonical: newWordCanonical, aliases: aliases, category: newWordCategory)
                    showingAddWordSheet = false
                }
                .buttonStyle(.brandPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(newWordCanonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }

    private var importWordsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Words")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Text("Bring your words in from anywhere. Nothing is added until you review it.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)

            TextEditor(text: $importPasteText)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 140)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            HStack {
                Button("Open a File…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json, .plainText, .commaSeparatedText]
                    panel.allowsMultipleSelection = false
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        Task { @MainActor in
                            _ = try? coordinator.dictionaryStore.importFromFile(at: url)
                            showingImportSheet = false
                        }
                    }
                }
                .buttonStyle(.brandSecondary)
                Spacer()
                Button("Cancel") { showingImportSheet = false }
                    .buttonStyle(.brandSecondary)
                Button("Import") {
                    _ = coordinator.dictionaryStore.importFromText(importPasteText)
                    showingImportSheet = false
                }
                .buttonStyle(.brandPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(importPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 460)
    }

    private var addSnippetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Dictation Snippet")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Spoken Keyword (e.g. my email)", text: $newSnippetKeyword)
                .dashboardTextInput()

            TextEditor(text: $newSnippetExpansion)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 100)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Cancel") { showingAddSnippetSheet = false }
                    .buttonStyle(.brandSecondary)
                Button("Save") {
                    addSnippet(keyword: newSnippetKeyword, expansion: newSnippetExpansion)
                    showingAddSnippetSheet = false
                }
                .buttonStyle(.brandPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(newSnippetKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }

    private var blockedWordsSheet: some View {
        let query = blockedSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = coordinator.dictionaryStore.blockedWords.filter { entry in
            guard !query.isEmpty else { return true }
            return entry.canonical.lowercased().contains(query)
                || entry.heard.lowercased().contains(query)
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text("Blocked Words")
                    .dashboardFont(size: 18, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer()
                if !coordinator.dictionaryStore.blockedWords.isEmpty {
                    Button("Forget All") {
                        confirmClearBlockedWords = true
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }

            Text("Pairs blocked here won't be auto-learned again from corrections.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)

            if let undo = unblockUndoToken {
                HStack(spacing: 8) {
                    Text("Unblocked “\(undo.entry.canonical)”")
                        .dashboardFont(size: 12, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    Spacer()
                    Button("Undo") {
                        _ = coordinator.dictionaryStore.restoreUnblockedWord(undo)
                        unblockUndoToken = nil
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            }

            TextField("Search blocked words…", text: $blockedSearchQuery)
                .dashboardTextInput()

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Text(coordinator.dictionaryStore.blockedWords.isEmpty
                        ? "No blocked words yet."
                        : "No matching blocked words.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filtered) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.canonical)
                                        .dashboardFont(size: 13, weight: .medium)
                                        .foregroundStyle(DashboardPalette.ink)
                                    if !entry.heard.isEmpty {
                                        Text("When heard as: “\(entry.heard)”")
                                            .font(.caption)
                                            .foregroundStyle(DashboardPalette.muted)
                                    }
                                }
                                Spacer()
                                Button("Remove") {
                                    unblockUndoToken = coordinator.dictionaryStore.unblockWord(id: entry.id)
                                }
                                .buttonStyle(.brandSecondary(compact: true))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(DashboardPalette.surfaceSoft)
                            .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                        }
                    }
                }
                .frame(height: 220)
            }

            HStack {
                Spacer()
                Button("Done") { showingBlockedWordsSheet = false }
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 460)
        .confirmationDialog(
            "Forget all blocked words?",
            isPresented: $confirmClearBlockedWords,
            titleVisibility: .visible
        ) {
            Button("Forget All", role: .destructive) {
                coordinator.dictionaryStore.clearBlockedWords()
                unblockUndoToken = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Previously blocked corrections may be learned again if you edit them.")
        }
    }

    private func exportWords() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "szcast Words.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToJSON(to: url)
            }
        }
    }

    private func exportWordsPlainText() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "szcast Hotwords.txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToPlainText(to: url)
            }
        }
    }

    private func exportWordsCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "szcast Words.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToCSV(to: url)
            }
        }
    }

    // MARK: - Snippet operations

    private func addSnippet(keyword: String, expansion: String) {
        coordinator.dictionaryStore.addSnippet(keyword: keyword, expansion: expansion)
    }

    private func deleteSnippet(_ id: UUID) {
        coordinator.dictionaryStore.deleteSnippet(id)
    }

    // MARK: - Audio Intelligence Models

    private func refreshSupportSizes() async {
        coordinator.models.refreshInstalledModels()
        for support in DictationSupportModel.allCases where coordinator.models.isSupportInstalled(support) {
            if let size = await coordinator.models.installedSupportSize(support) {
                supportSizes[support] = size
            }
        }
    }

    private func downloadSupportModel(_ support: DictationSupportModel) {
        supportErrorMessage = nil
        Task {
            do {
                _ = try await coordinator.models.downloadSupportModel(support)
                coordinator.models.refreshInstalledModels()
                if let size = await coordinator.models.installedSupportSize(support) {
                    supportSizes[support] = size
                }
            } catch is CancellationError {
                // User cancelled download.
            } catch {
                supportErrorMessage = String(
                    localized: "Failed to download \(support.title): \(error.localizedDescription)")
            }
        }
    }

    private func removeSupportModel(_ support: DictationSupportModel) {
        supportErrorMessage = nil
        Task {
            do {
                try await coordinator.models.deleteSupportModel(support)
                coordinator.models.refreshInstalledModels()
                supportSizes[support] = nil
            } catch {
                supportErrorMessage = String(
                    localized: "Failed to remove \(support.title): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Bindings & Helpers

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.dictationEnabled },
            set: { coordinator.setEnabled($0) })
    }

    private var microphoneBinding: Binding<String> {
        Binding(
            get: { settings.dictationMicrophone ?? "" },
            set: { settings.dictationMicrophone = $0.isEmpty ? nil : $0 })
    }
}

private struct WordRepositoryRowView: View {
    let entry: DictationWordEntry
    let titleFontSize: CGFloat
    let onPromote: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(entry.canonical)
                        .dashboardFont(size: titleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    if entry.isFocused {
                        DashboardStatusBadge(text: String(localized: "Focused"), style: .rauschSoft)
                    }
                    ForEach(entry.sources.sorted { $0.rawValue < $1.rawValue }.prefix(2), id: \.self) { src in
                        DashboardStatusBadge(text: src.displayTitle, style: .neutral)
                    }
                    if entry.confirmationCount > 0 || entry.editLearnCount > 0 {
                        Text("· \(entry.confirmationCount + entry.editLearnCount)×")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .monospacedDigit()
                    }
                }
                if !entry.aliases.isEmpty {
                    Text("Fixes: " + entry.aliases.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            DashboardCircleIconButton(
                systemImage: "plus",
                helpText: "Promote “\(entry.canonical)” to Custom Terms",
                action: onPromote
            )
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(DashboardPalette.errorText)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

private struct WordRepositoryFoldersCard: View {
    let settings: AppSettings
    let coordinator: DictationCoordinator

    @State private var missingPaths: Set<String> = []
    @State private var missingMarkdownPaths: Set<String> = []
    @State private var detectedObsidianVaultCount: Int = 0
    @State private var refreshDebounceTask: Task<Void, Never>?

    private var focusedCount: Int {
        settings.dictationWordRepoFolders.count { $0.mode == .focus }
    }

    var body: some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(
            title: "Folder Focus",
            trailingText: settings.dictationWordRepoFolders.isEmpty
                ? nil : "\(settings.dictationWordRepoFolders.count)",
            footer: """
                Focus Most folders are indexed first with highest prompt priority for their folder \
                and file names. Include folders guarantee paths are scanned alongside or instead of \
                the automatic Mac scan.
                """
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Automatic Mac scan")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Keep automatic whole-Mac folder and file name discovery running.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationWordRepoAutoScan)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Priority folders")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Choose folders to include or focus on most (applied to folder and file names inside).")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                if focusedCount > 0 {
                    DashboardStatusBadge(
                        text: String(localized: "Focused \(focusedCount)"),
                        style: .rauschSoft
                    )
                }
            }

            if !settings.dictationWordRepoFolders.isEmpty {
                ForEach(settings.dictationWordRepoFolders) { scope in
                    DashboardDivider()
                    WordRepositoryFolderRowView(
                        scope: scope,
                        expandedPath: DictationWordRepoFolderScope.expand(scope.path).path,
                        isMissing: missingPaths.contains(scope.path),
                        titleFontSize: settings.settingsRowTitleFontSize,
                        onModeChange: { newMode in
                            updateMode(for: scope.path, mode: newMode)
                        },
                        onRemove: {
                            settings.dictationWordRepoFolders.removeAll { $0.path == scope.path }
                        }
                    )
                }
            } else {
                Text(
                    settings.dictationWordRepoAutoScan
                        ? "No specific folders selected. Automatic scan covers your whole Mac."
                        : "Automatic scan is off. Add folders below to index their folder and file names."
                )
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            }

            DashboardDivider()

            HStack(spacing: 10) {
                Button("Add Folder…", action: addFolders)
                    .buttonStyle(.brandSecondary(compact: true))
                    .help("Choose folders to include or focus on most in the Mac word repository.")

                if !settings.dictationWordRepoFolders.isEmpty {
                    Button("Clear Folders") {
                        settings.dictationWordRepoFolders = []
                    }
                    .buttonStyle(.brandTertiaryLink)
                }

                Spacer()
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Learn from Markdown files")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Extract terms, headings, and [[wikilinks]] from .md notes in Obsidian vaults or chosen folders.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $bSettings.dictationWordRepoMarkdownEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationWordRepoMarkdownEnabled {
                DashboardDivider()

                DashboardLabeledRow {
                    Text("Include Obsidian vaults")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        detectedObsidianVaultCount > 0
                            ? "Automatically reads .md files from your \(detectedObsidianVaultCount) Obsidian vault(s)."
                            : "Automatically scans vaults configured in Obsidian when present."
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationWordRepoIncludeObsidianVaults)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                if !settings.dictationWordRepoMarkdownFolders.isEmpty {
                    ForEach(settings.dictationWordRepoMarkdownFolders, id: \.self) { mdPath in
                        DashboardDivider()
                        SettingsScopeRow(
                            scope: mdPath,
                            path: DictationWordRepoFolderScope.expand(mdPath).path,
                            isMissing: missingMarkdownPaths.contains(mdPath)
                        ) {
                            settings.dictationWordRepoMarkdownFolders.removeAll { $0 == mdPath }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("Add Markdown Folder…", action: addMarkdownFolders)
                        .buttonStyle(.brandSecondary(compact: true))
                        .help("Choose an Obsidian vault or Markdown notes folder.")

                    if !settings.dictationWordRepoMarkdownFolders.isEmpty {
                        Button("Clear") {
                            settings.dictationWordRepoMarkdownFolders = []
                        }
                        .buttonStyle(.brandTertiaryLink)
                    }

                    Spacer()
                }
            }
        }
        .disabled(!settings.dictationMacWordRepoEnabled)
        .opacity(settings.dictationMacWordRepoEnabled ? 1 : 0.6)
        .onAppear {
            refreshMissing()
            refreshObsidianVaultCount()
        }
        .onDisappear {
            refreshDebounceTask?.cancel()
            refreshDebounceTask = nil
        }
        .onChange(of: settings.dictationWordRepoFolders) { _, _ in
            refreshMissing()
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoAutoScan) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoMarkdownEnabled) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoIncludeObsidianVaults) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoMarkdownFolders) { _, _ in
            refreshMissing()
            scheduleRepositoryRefresh()
        }
    }

    private func refreshObsidianVaultCount() {
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = json["vaults"] as? [String: Any]
        else {
            detectedObsidianVaultCount = 0
            return
        }
        detectedObsidianVaultCount = vaults.count
    }

    private func refreshMissing() {
        let fm = FileManager.default
        missingPaths = Set(
            settings.dictationWordRepoFolders
                .map(\.path)
                .filter { !fm.fileExists(atPath: DictationWordRepoFolderScope.expand($0).path) }
        )
        missingMarkdownPaths = Set(
            settings.dictationWordRepoMarkdownFolders
                .filter { !fm.fileExists(atPath: DictationWordRepoFolderScope.expand($0).path) }
        )
    }

    private func addMarkdownFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose an Obsidian vault or folder containing Markdown (.md) notes.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let paths = panel.urls.map(\.path)
            Task { @MainActor in
                settings.dictationWordRepoMarkdownFolders = DictationWordRepoFolderScope.normalizePaths(
                    settings.dictationWordRepoMarkdownFolders + paths
                )
            }
        }
    }

    private func updateMode(for path: String, mode: DictationWordFolderFocus) {
        var updated = settings.dictationWordRepoFolders
        guard let idx = updated.firstIndex(where: { $0.path == path }) else { return }
        updated[idx].mode = mode
        settings.dictationWordRepoFolders = updated
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose folders to include or focus on most in your Word Repository.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                let defaultMode: DictationWordFolderFocus = settings.dictationWordRepoAutoScan ? .focus : .include
                let additions = urls.map {
                    DictationWordRepoFolderScope(
                        path: DictationWordRepoFolderScope.abbreviate($0.path),
                        mode: defaultMode
                    )
                }
                settings.dictationWordRepoFolders = DictationWordRepoFolderScope.normalized(
                    settings.dictationWordRepoFolders + additions
                )
            }
        }
    }

    private func scheduleRepositoryRefresh() {
        guard settings.dictationMacWordRepoEnabled,
              let provider = coordinator.macVocabularySourceProvider else { return }
        refreshDebounceTask?.cancel()
        refreshDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            coordinator.wordRepository.refreshNow(sourceProvider: provider)
        }
    }
}

private struct WordRepositoryFolderRowView: View {
    let scope: DictationWordRepoFolderScope
    let expandedPath: String
    let isMissing: Bool
    let titleFontSize: CGFloat
    let onModeChange: (DictationWordFolderFocus) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(forFile: expandedPath))
                .resizable()
                .renderingMode(.original)
                .interpolation(.high)
                .id(IconCache.style.generation)
                .frame(width: SettingsListMetrics.iconSize - 2, height: SettingsListMetrics.iconSize - 1)
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                .accessibilityHidden(true)

            Text(scope.path)
                .dashboardFont(size: titleFontSize, weight: .medium)
                .foregroundStyle(isMissing ? DashboardPalette.muted : DashboardPalette.ink)
                .lineLimit(1)
                .truncationMode(.middle)

            if isMissing {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("This folder no longer exists.")
            }

            Spacer(minLength: 8)

            Picker(
                "",
                selection: Binding(
                    get: { scope.mode },
                    set: { onModeChange($0) }
                )
            ) {
                Text("Include").tag(DictationWordFolderFocus.include)
                Text("Focus Most").tag(DictationWordFolderFocus.focus)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 176)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(scope.path)")
        }
        .padding(.vertical, 2)
    }
}
