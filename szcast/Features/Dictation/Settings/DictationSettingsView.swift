import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum DictationSettingsSection: String, CaseIterable, Identifiable {
    case insights = "Insights"
    case general = "General"
    case vocabulary = "Vocabulary"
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

    // History search & permissions
    @State private var historySearchQuery = ""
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
                DashboardPageHeader("Dictation")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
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
                    case .vocabulary:
                        dictionarySection(settings: settings)
                        snippetsSection(settings: settings)
                        WordAtlasSection(
                            showingBlockedWordsSheet: $showingBlockedWordsSheet,
                            blockedSearchQuery: $blockedSearchQuery,
                            unblockUndoToken: $unblockUndoToken,
                            hasScreenRecordingAccess: $hasScreenRecordingAccess
                        )
                    case .history:
                        historySection(settings: settings)
                    }
                }
            }
        }
        .background(DashboardPalette.canvas)
        .onAppear {
            microphoneAccess = Permissions.microphoneAccess()
            hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
            if settings.dictationEnabled { microphones = DictationCapture.microphones }
        }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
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
        .onChange(of: settings.dictationAutoLearnDictionary) { _, enabled in
            coordinator.dictionaryStore.selfLearningEnabled = enabled
        }
        .onChange(of: historySearchQuery) { _, query in
            coordinator.historyStore.refreshItems(query: query)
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
            AddWordSheet(
                canonical: $newWordCanonical,
                aliases: $newWordAliases,
                category: $newWordCategory,
                onCancel: { showingAddWordSheet = false },
                onSave: {
                    let aliases = newWordAliases
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    coordinator.dictionaryStore.addWord(
                        canonical: newWordCanonical, aliases: aliases, category: newWordCategory)
                    showingAddWordSheet = false
                }
            )
        }
        .sheet(isPresented: $showingImportSheet) {
            importWordsSheet
        }
        .sheet(isPresented: $showingAddSnippetSheet) {
            AddSnippetSheet(
                keyword: $newSnippetKeyword,
                expansion: $newSnippetExpansion,
                onCancel: { showingAddSnippetSheet = false },
                onSave: {
                    addSnippet(keyword: newSnippetKeyword, expansion: newSnippetExpansion)
                    showingAddSnippetSheet = false
                }
            )
        }
        .sheet(isPresented: $showingBlockedWordsSheet) {
            BlockedWordsSheet(
                coordinator: coordinator,
                isPresented: $showingBlockedWordsSheet,
                searchQuery: $blockedSearchQuery,
                unblockUndoToken: $unblockUndoToken,
                confirmClearBlockedWords: $confirmClearBlockedWords
            )
        }
    }

    private func syncSectionForScrollRequest(_ request: SettingsScrollRequest?) {
        guard let anchor = request?.target.anchor, anchor.tab == .dictation else { return }
        switch anchor {
        case .dictationDictation, .dictationCommands:
            selectedSection = .general
        case .dictationOutput:
            if case .row(_, let title) = request?.target {
                switch title {
                case "Input device", "Media during dictation",
                    "Cleanup mode", "Enable AI Polish (S1-mini)", "Cleanup model", "Cleanup reasoning effort":
                    selectedSection = .general
                case "Audio archive retention":
                    selectedSection = .history
                default:
                    selectedSection = .vocabulary
                }
            } else {
                selectedSection = .general
            }
        default:
            break
        }
    }

    // MARK: - General Section

    @ViewBuilder
    private func generalSection(settings: AppSettings) -> some View {
        DashboardFeatureSwitchCard(
            anchor: .dictationDictation,
            enableTitle: "Enable Dictation",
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
            dictationHealthWarningSection(settings: settings)
            generalPrimarySetupCard(settings: settings)
            generalCleanupCard(settings: settings)
        }
    }

    @ViewBuilder
    private func generalPrimarySetupCard(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(anchor: .dictationCommands) {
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

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Add to Dictionary")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Copies the selected word (default Hyper + X) without overwriting the clipboard.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                ShortcutRecorder(action: .dictationAddWord)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Recording mode")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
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
                SettingsRowTitle(.dictationOutput, "Input device")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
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
                SettingsRowTitle(.dictationCommands, "Play sounds")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $bSettings.dictationPlaysSounds)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Media during dictation")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(otherAudioModeBinding.wrappedValue.summary)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: otherAudioModeBinding) {
                    ForEach(DictationOtherAudioMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
        }
    }

    @ViewBuilder
    private func generalCleanupCard(settings: AppSettings) -> some View {
        DashboardSettingsCard(anchor: .dictationOutput, title: "Cleanup & AI Polish") {
            let modeBinding = Binding<DictationCleanupMode>(
                get: { settings.dictationCleanupMode },
                set: { settings.dictationCleanupMode = $0 }
            )
            VStack(alignment: .leading, spacing: 6) {
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Cleanup mode")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: modeBinding) {
                        ForEach(DictationCleanupMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 340)
                }
                Text(settings.dictationCleanupMode.summary)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }

            if settings.dictationS1Enabled {
                DashboardDivider()
                DictationCleanupModelRows(
                    usesSplitRows: true,
                    modelLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup model")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup reasoning effort")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                if settings.dictationPolishProvider == .localS1,
                   !coordinator.s1Downloader.isInstalled(settings.dictationLocalTextModel) {
                    let targetModel = settings.dictationLocalTextModel
                    DashboardDivider()
                    if case .downloading(let progress, let statusText) = coordinator.s1Downloader.status {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                ProgressView(value: progress > 0 ? progress : nil)
                                    .tint(DashboardPalette.rausch)
                                Text(statusText)
                                    .dashboardFont(size: 11.5)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            Button("Cancel") {
                                coordinator.s1Downloader.cancelDownload()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                    } else {
                        let sizeMB = Int((Double(targetModel.expectedBytes) / 1_048_576.0).rounded())
                        HStack(spacing: 10) {
                            Text(
                                "\(targetModel.title) is not downloaded yet (\(sizeMB) MB). "
                                    + "Dictation uses Fast rules until installed."
                            )
                                .dashboardFont(size: 12)
                                .foregroundStyle(DashboardPalette.muted)
                            Spacer()
                            Button {
                                coordinator.s1Downloader.download(targetModel)
                            } label: {
                                Label("Download \(targetModel.title)", systemImage: "icloud.and.arrow.down")
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            .disabled(coordinator.s1Downloader.isDownloading)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Manage in Model Library…") {
                        navigation.select(.modelLibrary, revealing: .section(.modelLibraryTextModels))
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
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

    // MARK: - Health Warning Banner (Shown Only When Unhealthy)

    @ViewBuilder
    private func dictationHealthWarningSection(settings: AppSettings) -> some View {
        let axTrusted = Permissions.isAccessibilityTrusted()
        let stuckIssue = coordinator.accessibilityStuckIssue
        let activeModelInstalled = settings.dictationTranscriptionProvider == .cloud
            || coordinator.models.isInstalled(settings.dictationModel)
        let hasIssue = !axTrusted || stuckIssue != nil || coordinator.holdShortcutIssue != nil || !activeModelInstalled

        if hasIssue {
            DashboardSettingsCard(title: "Needs Attention") {
                if !axTrusted || stuckIssue != nil {
                    healthStatusRow(
                        title: "Accessibility & direct paste",
                        detail: !axTrusted
                            ? "Needed for auto-paste (otherwise copied cleanly)"
                            : (stuckIssue ?? "Direct AX insertion & auto-paste enabled"),
                        isHealthy: false,
                        actionTitle: !axTrusted ? "Open Settings" : "Repair Access…"
                    ) {
                        if !axTrusted {
                            Permissions.openAccessibilitySettings()
                        } else if !hotKeys.repairStuckHotKeyListener() {
                            Permissions.repairStuckAccessibility(force: true)
                        }
                    }
                }

                if let hotkeyIssue = coordinator.holdShortcutIssue {
                    if !axTrusted || stuckIssue != nil { DashboardDivider() }
                    healthStatusRow(
                        title: "Hotkey & Fn/Globe readiness",
                        detail: hotkeyIssue,
                        isHealthy: false,
                        actionTitle: nil
                    ) {}
                }

                if !activeModelInstalled {
                    if !axTrusted || stuckIssue != nil || coordinator.holdShortcutIssue != nil { DashboardDivider() }
                    healthStatusRow(
                        title: "Speech model missing",
                        detail: "Download selected speech model in Model Library",
                        isHealthy: false,
                        actionTitle: "Model Library"
                    ) {
                        navigation.select(.modelLibrary, revealing: .section(.modelLibrarySpeech))
                    }
                }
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

    // MARK: - Dictionary & Vocabulary Packs Section

    @ViewBuilder
    private func dictionarySection(settings: AppSettings) -> some View {
        let manualWords = coordinator.dictionaryStore.words.filter { !$0.isAutoLearned }

        DashboardSettingsCard(
            title: "Your Words",
            trailingText: "\(manualWords.count)"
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

        DashboardSettingsCard(title: "Vocabulary Packs") {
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
                    Text("\(pack.blurb) e.g. \(pack.examples)")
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

        if !manualWords.isEmpty {
            DashboardSettingsCard(
                title: "Custom Terms",
                trailingText: "\(manualWords.count)"
            ) {
                ForEach(Array(manualWords.enumerated()), id: \.element.id) { index, word in
                    if index > 0 {
                        DashboardDivider()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Theme.Spacing.xs) {
                                Text(word.canonical)
                                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                                DashboardStatusBadge(text: word.category, style: .neutral)
                            }
                            if !word.aliases.isEmpty {
                                Text("Aliases: \(word.aliases.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            coordinator.dictionaryStore.removeWord(id: word.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DashboardPalette.errorText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Delete \(word.canonical)"))
                    }
                }
            }
        }
    }

    // MARK: - Snippets Section

    @ViewBuilder
    private func snippetsSection(settings: AppSettings) -> some View {
        DashboardSettingsCard(title: "Dictation Snippets") {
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
                        .accessibilityLabel(String(localized: "Delete \(snippet.keyword)"))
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
                                    .accessibilityLabel(
                                        isPlaying
                                            ? String(localized: "Stop audio")
                                            : String(localized: "Play recording")
                                    )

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
                                        .accessibilityLabel(String(localized: "Re-transcribe with another model"))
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
                                .accessibilityLabel(String(localized: "Copy to clipboard"))

                                Button {
                                    coordinator.pasteHistoryItem(item.text)
                                } label: {
                                    Image(systemName: "arrow.right.doc.on.clipboard")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Paste into frontmost app")
                                .accessibilityLabel(String(localized: "Paste into frontmost app"))

                                Button(role: .destructive) {
                                    coordinator.historyStore.delete(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(DashboardPalette.errorText)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "Delete dictation"))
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

    private var importWordsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Words")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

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

    private var otherAudioModeBinding: Binding<DictationOtherAudioMode> {
        Binding(
            get: {
                settings.dictationPauseMedia ? .pause : settings.dictationOtherAudioMode
            },
            set: { newMode in
                settings.dictationOtherAudioMode = newMode
                settings.dictationPauseMedia = false
            }
        )
    }
}

private struct AddWordSheet: View {
    @Binding var canonical: String
    @Binding var aliases: String
    @Binding var category: String
    let onCancel: () -> Void
    let onSave: () -> Void
    @FocusState private var focusedField: FocusField?

    private enum FocusField: Hashable {
        case canonical
        case aliases
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Word to Dictionary")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Canonical Word (e.g. AngularJS)", text: $canonical)
                .dashboardTextInput(isFocused: focusedField == .canonical)
                .focused($focusedField, equals: .canonical)
                .accessibilityLabel("Canonical Word (e.g. AngularJS)")

            TextField("Aliases comma-separated (e.g. angularge, ingiolarge)", text: $aliases)
                .dashboardTextInput(isFocused: focusedField == .aliases)
                .focused($focusedField, equals: .aliases)
                .accessibilityLabel("Aliases comma-separated (e.g. angularge, ingiolarge)")

            Picker("Category", selection: $category) {
                Text("General").tag("general")
                Text("Tech").tag("tech")
                Text("Brand").tag("brand")
                Text("Name").tag("name")
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Save", action: onSave)
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(canonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }
}

private struct AddSnippetSheet: View {
    @Binding var keyword: String
    @Binding var expansion: String
    let onCancel: () -> Void
    let onSave: () -> Void
    @FocusState private var keywordFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Dictation Snippet")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Spoken Keyword (e.g. my email)", text: $keyword)
                .dashboardTextInput(isFocused: keywordFocused)
                .focused($keywordFocused)
                .accessibilityLabel("Spoken Keyword (e.g. my email)")

            TextEditor(text: $expansion)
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
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Save", action: onSave)
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }
}

private struct BlockedWordsSheet: View {
    let coordinator: DictationCoordinator
    @Binding var isPresented: Bool
    @Binding var searchQuery: String
    @Binding var unblockUndoToken: UnblockWordToken?
    @Binding var confirmClearBlockedWords: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = coordinator.dictionaryStore.blockedWords.filter { entry in
            guard !query.isEmpty else { return true }
            return entry.canonical.lowercased().contains(query)
                || entry.heard.lowercased().contains(query)
        }

        VStack(alignment: .leading, spacing: 14) {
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

            TextField("Search blocked words…", text: $searchQuery)
                .dashboardTextInput(isFocused: searchFocused)
                .focused($searchFocused)
                .accessibilityLabel("Search blocked words…")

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
                Button("Done") { isPresented = false }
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
}
