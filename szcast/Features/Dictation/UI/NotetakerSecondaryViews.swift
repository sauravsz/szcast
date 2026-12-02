import SwiftUI

struct NoAIProvidersBanner: View {
    let onManageProviders: () -> Void
    let onOpenAISettings: () -> Void
    @Binding var useFallbacks: Bool
    @Environment(AppSettings.self) private var settings
    @State private var groqKeyDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("No AI providers available")
                    .font(.headline)
                Spacer()
                Button("Configure Providers…") {
                    onManageProviders()
                }
                .buttonStyle(.brandPrimary(compact: true))

                Button("AI Settings") {
                    onOpenAISettings()
                }
                .buttonStyle(.brandSecondary(compact: true))
            }
            Text(
                """
                Notetaker uses Groq as primary and other configured szcast AI providers as fallbacks \
                (S1-mini is not used). Enter a Groq API key below or configure providers directly.
                """
            )
            .font(.caption)
            .foregroundStyle(DashboardPalette.muted)

            HStack(spacing: Theme.Spacing.md) {
                Text("Groq API Key")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DashboardPalette.ink)
                SecureField("gsk_...", text: $groqKeyDraft)
                    .dashboardTextInput(compact: true)
                    .frame(maxWidth: 240)
                    .onSubmit { saveGroqKey() }
                Button("Save Key") {
                    saveGroqKey()
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(groqKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button {
                    if let url = URL(string: "https://console.groq.com/keys") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Get Key", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.brandSecondary(compact: true))
            }

            Toggle("Allow fallback to szcast AI providers", isOn: $useFallbacks)
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .controlSize(.small)
        }
        .dashboardSurfaceCard(
            padding: Theme.Spacing.xl,
            background: DashboardPalette.surfaceCard,
            stroke: Color.orange.opacity(0.4)
        )
    }

    private func saveGroqKey() {
        let trimmed = groqKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.groqAPIKey = trimmed
        groqKeyDraft = ""
    }
}

struct FlowPromptChips: View {
    let prompts: [String]
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.md) {
                ForEach(prompts, id: \.self) { prompt in
                    Button(prompt) {
                        onSelect(prompt)
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }
}

// MARK: - Cross-Meeting Ask All

struct NotetakerAskAllView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    let onManageProviders: () -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    if !coordinator.hasAnyAIProvider {
                        NoAIProvidersBanner(
                            onManageProviders: onManageProviders,
                            onOpenAISettings: { navigation.select(.ai) },
                            useFallbacks: Binding(
                                get: { settings.notetakerUseFallbackProviders },
                                set: { settings.notetakerUseFallbackProviders = $0 }
                            )
                        )
                    }

                    if coordinator.crossMeetingHistory.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                            Text("Ask Across All Meetings & Transcripts")
                                .font(.headline)
                            Text("Search decisions, commitments, blockers, and quotes across your entire Notetaker history.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            FlowPromptChips(
                                prompts: [
                                    "What did we decide across recent meetings?",
                                    "List all my open action items",
                                    "Summarize key themes from recent calls",
                                    "What risks or blockers came up lately?"
                                ]
                            ) { prompt in
                                coordinator.askAcrossAllMeetings(prompt)
                            }
                        }
                        .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                    }

                    ForEach(coordinator.crossMeetingHistory) { msg in
                        VStack(alignment: msg.isUser ? .trailing : .leading, spacing: Theme.Spacing.sm) {
                            HStack {
                                if msg.isUser { Spacer(minLength: 48) }
                                Text(msg.text)
                                    .textSelection(.enabled)
                                    .padding(Theme.Spacing.lg)
                                    .background(
                                        msg.isUser ? DashboardPalette.rauschSoft : DashboardPalette.surfaceCard,
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.card)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.Radius.card)
                                            .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                                    )
                                if !msg.isUser { Spacer(minLength: 48) }
                            }

                            if !msg.isUser, !msg.citedRecordIDs.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: Theme.Spacing.sm) {
                                        ForEach(msg.citedRecordIDs, id: \.self) { recID in
                                            if let rec = coordinator.transcriptStore.record(id: recID) {
                                                Button {
                                                    coordinator.selectRecord(rec.id)
                                                    coordinator.activeSection = .pastNotes
                                                } label: {
                                                    Label(rec.title, systemImage: rec.kind.symbol)
                                                        .font(.caption2)
                                                }
                                                .buttonStyle(.brandSecondary(compact: true))
                                            }
                                        }
                                        if let provider = msg.providerLabel {
                                            Text("via \(provider)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if coordinator.isAnsweringCrossMeeting {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(Theme.Spacing.xxl)
            }

            Divider()

            HStack(spacing: Theme.Spacing.md) {
                TextField("Ask anything across your meeting history…", text: $query)
                    .dashboardTextInput()
                    .onSubmit {
                        let q = query
                        query = ""
                        coordinator.askAcrossAllMeetings(q)
                    }
                Button("Ask All") {
                    let q = query
                    query = ""
                    coordinator.askAcrossAllMeetings(q)
                }
                .buttonStyle(.brandPrimary)
                .disabled(
                    query.trimmingCharacters(in: .whitespaces).isEmpty
                        || coordinator.isAnsweringCrossMeeting
                        || !coordinator.hasAnyAIProvider
                )
            }
            .padding(Theme.Spacing.xl)
        }
    }
}

// MARK: - Templates

struct NotetakerTemplatesView: View {
    @Bindable var templateStore: MeetingTemplateStore
    @Binding var showingNewSheet: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text("Note Templates & AI Autonomy")
                            .font(.headline)
                        Text("Control how AI structures summaries and how strictly it follows your My Thoughts notes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showingNewSheet = true
                    } label: {
                        Label("New Template", systemImage: "plus")
                    }
                    .buttonStyle(.brandPrimary(compact: true))
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    Text("Default Summary Style")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    HStack(spacing: 16) {
                        ForEach(MeetingAIAutonomy.allCases) { mode in
                            DashboardUnderlineTab(
                                title: mode.title,
                                isSelected: settings.notetakerAutonomy == mode
                            ) {
                                settings.notetakerAutonomy = mode
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .overlay(alignment: .bottom) {
                        DashboardDivider()
                    }
                    Text(settings.notetakerAutonomy.summary)
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }
                .dashboardSurfaceCard(padding: Theme.Spacing.xl)

                ForEach(templateStore.allTemplates) { template in
                    let isDefault = settings.notetakerDefaultTemplateID == template.id
                    HStack(alignment: .top, spacing: Theme.Spacing.lg) {
                        Image(systemName: template.icon)
                            .font(.title3)
                            .foregroundStyle(isDefault ? DashboardPalette.rausch : DashboardPalette.ink)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            HStack(spacing: Theme.Spacing.sm) {
                                Text(template.name)
                                    .dashboardFont(size: 13, weight: .semibold)
                                if isDefault {
                                    Text("Default")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, Theme.Spacing.sm)
                                        .padding(.vertical, 2)
                                        .background(DashboardPalette.rauschSoft, in: Capsule())
                                        .foregroundStyle(DashboardPalette.rausch)
                                }
                            }
                            Text(template.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Sections: \(template.sections.joined(separator: " · "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !template.isBuiltIn {
                            Button("Delete", role: .destructive) {
                                if isDefault { settings.notetakerDefaultTemplateID = "default" }
                                templateStore.deleteCustom(id: template.id)
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }

                        Button(isDefault ? "Selected" : "Set Default") {
                            settings.notetakerDefaultTemplateID = template.id
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(isDefault)
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }
            }
            .padding(Theme.Spacing.xxl)
        }
    }
}

struct CustomTemplateEditorSheet: View {
    @Bindable var templateStore: MeetingTemplateStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var summary = ""
    @State private var sectionsText = "Overview, Key Takeaways, Action Items, Decisions"
    @State private var guidance = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            Text("New Notetaker Template")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Template name (e.g. Weekly Product Sync)", text: $name)
                .dashboardTextInput()
            TextField("Short description", text: $summary)
                .dashboardTextInput()
            TextField("Sections (comma-separated)", text: $sectionsText)
                .dashboardTextInput()
            TextField("AI formatting instructions", text: $guidance)
                .dashboardTextInput()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.brandSecondary)
                Button("Save Template") {
                    let sections = sectionsText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let template = MeetingNoteTemplate(
                        id: "custom-\(UUID().uuidString)",
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        icon: "doc.badge.gearshape",
                        summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                        sections: sections.isEmpty ? ["Overview", "Action Items"] : sections,
                        guidance: guidance.trimmingCharacters(in: .whitespacesAndNewlines),
                        isBuiltIn: false
                    )
                    templateStore.saveCustom(template)
                    dismiss()
                }
                .buttonStyle(.brandPrimary)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 460)
    }
}

// MARK: - Settings Form

struct NotetakerPreferencesForm: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    let onManageProviders: () -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation

    var body: some View {
        @Bindable var bSettings = settings
        let providers = coordinator.availableAIProviderLabels

        DashboardSettingsPage(tab: .notetaker) {
            DashboardFeatureSwitchCard(
                anchor: .notetakerNotetaker,
                enableTitle: "Enable Notetaker",
                enableSubtitle: "Record meetings locally without bots, capture system audio, and generate notes.",
                isEnabled: $bSettings.notetakerEnabled
            )

            DashboardSettingsCard(anchor: .notetakerAI) {
                if providers.isEmpty {
                    NoAIProvidersBanner(
                        onManageProviders: onManageProviders,
                        onOpenAISettings: { navigation.select(.ai) },
                        useFallbacks: $bSettings.notetakerUseFallbackProviders
                    )
                } else {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DashboardPalette.liveGreen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Active AI chain (S1-mini excluded)")
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(providers.joined(separator: " → "))
                                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        Button("Manage Providers…") {
                            onManageProviders()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        Button("AI Settings…") {
                            navigation.select(.ai)
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }

                    DashboardDivider()

                    HStack(spacing: Theme.Spacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Groq API key (Primary)")
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text("Stored securely in macOS Keychain.")
                                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        SecureField("gsk_...", text: $bSettings.groqAPIKey)
                            .dashboardTextInput(compact: true)
                            .frame(maxWidth: 220)
                    }
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerAI, "Use fallback AI providers")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Uses Groq as primary and falls back to enabled szcast AI providers if Groq is unset or fails.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.notetakerUseFallbackProviders)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerAI, "Default template")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Template applied automatically after recording stops.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.notetakerDefaultTemplateID) {
                        ForEach(meetingNotetaker.templateStore.allTemplates) { template in
                            Text(template.name).tag(template.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerAI, "Summary synthesis style")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.notetakerAutonomy.summary)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.notetakerAutonomy) {
                        ForEach(MeetingAIAutonomy.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
            }

            DashboardSettingsCard(anchor: .notetakerDetection) {
                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerDetection, "Automatically detect calls")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Detects active mic usage in Zoom, Meet, Teams, Slack, FaceTime, Discord, and browsers.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.notetakerDetectCalls)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerDetection, "Start Notetaker automatically")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Begins recording automatically as soon as an eligible call is detected.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.notetakerAutoStartOnCall)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.notetakerDetectCalls)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerDetection, "Stop Notetaker when call ends")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Automatically stops recording and summarizes when the external call closes.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.notetakerStopWhenCallEnds)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.notetakerDetectCalls)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerDetection, "Maximum recording length")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Caps forgotten background recordings automatically.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $bSettings.notetakerMaxDuration) {
                        ForEach(NotetakerMaxDuration.allCases) { duration in
                            Text(duration.title).tag(duration)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }
            .settingsEnabled(settings.notetakerEnabled)

            DashboardSettingsCard(anchor: .notetakerRecording) {
                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerRecording, "Capture system audio")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Uses macOS CoreAudio Process Tap (no Screen Recording permission) for remote \"Others\" track.")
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
                    SettingsRowTitle(.notetakerRecording, "Start meetings muted")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Starts recording with microphone muted until you unmute.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $bSettings.dictationMeetingStartMuted)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }
            .settingsEnabled(settings.notetakerEnabled)

            DashboardSettingsCard(anchor: .notetakerImport) {
                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerImport, "Import transcripts & media")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Import Markdown, TXT, SRT/VTT, audio/video files, or install szcast-cli.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    HStack(spacing: 8) {
                        Button("Import Transcript…") {
                            meetingNotetaker.promptImportTranscript()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        Button("Import Media…") {
                            coordinator.pickMediaFilesAndFolders()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }

            FeatureCommandsCard(owner: .notetaker, anchor: .notetakerCommands)
        }
        .releasesFocusOnOutsideClick()
    }
}

// MARK: - Tutorial Sheet

struct NotetakerTutorialSheet: View {
    let hasAIProvider: Bool
    let onStartRecording: () -> Void
    let onImportTranscript: () -> Void
    let onConfigureAI: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Notetaker")
                        .font(.title3.weight(.bold))
                    Text("Bot-free local call recording, live thoughts, and AI meeting notes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                tutorialStep(
                    icon: "waveform.badge.mic",
                    title: "1. Capture calls locally — no meeting bots",
                    subtitle: """
                        Automatic detection watches Zoom, Meet, Teams, FaceTime & browsers \
                        and captures audio privately.
                        """
                )
                tutorialStep(
                    icon: "square.and.pencil",
                    title: "2. Jot rough bullets in My Thoughts",
                    subtitle: """
                        Take quick cues while listening; AI preserves your words and blends \
                        them into structured summaries.
                        """
                )
                tutorialStep(
                    icon: "sparkles",
                    title: "3. Groq-first AI summaries & cross-meeting Ask All",
                    subtitle: """
                        Search decisions and commitments across past meetings while keeping \
                        dictation clips separated.
                        """
                )
            }

            HStack(spacing: Theme.Spacing.md) {
                if !hasAIProvider {
                    Button("Configure AI…", action: onConfigureAI)
                        .buttonStyle(.brandSecondary)
                }
                Button("Import Meetings…", action: onImportTranscript)
                    .buttonStyle(.brandSecondary)
                Spacer()
                Button("Start Notetaker", action: onStartRecording)
                    .buttonStyle(.brandPrimary)
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(DashboardPalette.surfaceCard)
    }

    private func tutorialStep(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.md) {
            Image(systemName: icon)
                .dashboardFont(size: 16, weight: .semibold)
                .foregroundStyle(DashboardPalette.rausch)
                .frame(width: 28, height: 28)
                .background(DashboardPalette.rauschSoft, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .dashboardFont(size: 13, weight: .semibold)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DashboardPalette.surfaceCard, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
        )
    }
}
