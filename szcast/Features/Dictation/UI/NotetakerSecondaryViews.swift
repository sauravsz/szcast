import SwiftUI

struct NoAIProvidersBanner: View {
    let onManageProviders: () -> Void
    let onOpenAISettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DashboardPalette.rawAmber)
                Text("No AI model available")
                    .dashboardFont(size: 13.5, weight: .semibold)
                Spacer()
                Button("Configure Providers…") {
                    onManageProviders()
                }
                .buttonStyle(.brandPrimary(compact: true))

                Button("Quick AI Settings") {
                    onOpenAISettings()
                }
                .buttonStyle(.brandSecondary(compact: true))
            }
            Text("Notetaker uses the Notetaker model chosen in Dictation & AI › Quick AI.")
                .dashboardFont(size: 11.5)
                .foregroundStyle(DashboardPalette.muted)
        }
        .dashboardSurfaceCard(
            padding: Theme.Spacing.xl,
            background: DashboardPalette.surfaceCard,
            stroke: Color.orange.opacity(0.4)
        )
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
    @FocusState private var groqKeyFocused: Bool

    @State private var query = ""
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    if !coordinator.hasAnyAIProvider {
                        NoAIProvidersBanner(
                            onManageProviders: onManageProviders,
                            onOpenAISettings: { navigation.select(.dictationAndAI, revealing: .section(.aiAI)) }
                        )
                    }

                    if coordinator.crossMeetingHistory.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                            Text("Ask Across All Meetings & Transcripts")
                                .dashboardFont(size: 13.5, weight: .semibold)
                            Text("Search decisions, commitments, blockers, and quotes across your entire Notetaker history.")
                                .dashboardFont(size: 11.5)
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
                                                        .dashboardFont(size: 10.5)
                                                }
                                                .buttonStyle(.brandSecondary(compact: true))
                                            }
                                        }
                                        if let provider = msg.providerLabel {
                                            Text("via \(provider)")
                                                .dashboardFont(size: 10.5)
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
                    .dashboardTextInput(isFocused: queryFocused)
                    .focused($queryFocused)
                    .accessibilityLabel("Ask anything across your meeting history…")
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

        DashboardSettingsPage(tab: .dictationAndAI) {
            DashboardFeatureSwitchCard(
                anchor: .notetakerNotetaker,
                enableTitle: "Enable Notetaker",
                isEnabled: $bSettings.notetakerEnabled
            )

            DashboardSettingsCard(anchor: .notetakerAI) {
                if providers.isEmpty {
                    NoAIProvidersBanner(
                        onManageProviders: onManageProviders,
                        onOpenAISettings: { navigation.select(.dictationAndAI, revealing: .section(.aiAI)) }
                    )
                } else {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DashboardPalette.liveGreen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Active Notetaker model")
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(providers.joined(separator: ", "))
                                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        Button("Manage Providers…") {
                            onManageProviders()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        Button("Quick AI Settings…") {
                            navigation.select(.dictationAndAI, revealing: .section(.aiAI))
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notetakerAI, "Summary synthesis style")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .help(settings.notetakerAutonomy.summary)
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
                        .help("Zoom, Meet, Teams, Slack, FaceTime, Discord, and browsers.")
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
                        .help("No Screen Recording permission needed.")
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
                        .help("Markdown, TXT, SRT/VTT, audio/video files.")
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

            FeatureCommandsCard(
                owner: .dictationAndAI,
                anchor: .notetakerCommands,
                excluding: [.dictationInsights, .switchTranscriptionModel])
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
                        .dashboardFont(size: 18, weight: .bold)
                    Text("Bot-free local call recording, live thoughts, and AI meeting notes.")
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Dismiss"))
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
                    .dashboardFont(size: 11.5)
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
