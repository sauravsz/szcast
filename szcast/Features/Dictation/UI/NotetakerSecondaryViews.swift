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
                .buttonStyle(.borderedProminent)
                .tint(DashboardPalette.rausch)
                .controlSize(.small)

                Button("AI Settings") {
                    onOpenAISettings()
                }
                .controlSize(.small)
            }
            Text(
                """
                Notetaker uses Groq as primary and other configured szcast AI providers as fallbacks \
                (S1-mini is not used). Enter a Groq API key below or configure providers directly.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: Theme.Spacing.md) {
                Text("Groq API Key")
                    .font(.caption.weight(.semibold))
                SecureField("gsk_...", text: $groqKeyDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .onSubmit { saveGroqKey() }
                Button("Save Key") {
                    saveGroqKey()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(groqKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button {
                    if let url = URL(string: "https://console.groq.com/keys") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Get Key", systemImage: "arrow.up.right.square")
                }
                .controlSize(.small)
            }

            Toggle("Allow fallback to szcast AI providers", isOn: $useFallbacks)
                .toggleStyle(.switch)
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
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
                                                .buttonStyle(.bordered)
                                                .controlSize(.mini)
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
                    .textFieldStyle(.roundedBorder)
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
                .buttonStyle(.borderedProminent)
                .tint(DashboardPalette.rausch)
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
                    .buttonStyle(.borderedProminent)
                    .tint(DashboardPalette.rausch)
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    Text("Default Summary Style")
                        .font(.subheadline.weight(.semibold))
                    Picker("", selection: $settings.notetakerAutonomy) {
                        ForEach(MeetingAIAutonomy.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(settings.notetakerAutonomy.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                                    .font(.system(size: 13, weight: .semibold))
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
                            .controlSize(.small)
                        }

                        Button(isDefault ? "Selected" : "Set Default") {
                            settings.notetakerDefaultTemplateID = template.id
                        }
                        .controlSize(.small)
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
                .font(.headline)

            TextField("Template name (e.g. Weekly Product Sync)", text: $name)
                .textFieldStyle(.roundedBorder)
            TextField("Short description", text: $summary)
                .textFieldStyle(.roundedBorder)
            TextField("Sections (comma-separated)", text: $sectionsText)
                .textFieldStyle(.roundedBorder)
            TextField("AI formatting instructions", text: $guidance)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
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
                .buttonStyle(.borderedProminent)
                .tint(DashboardPalette.rausch)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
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

        Form {
            Section {
                Toggle(isOn: $bSettings.notetakerEnabled) {
                    SettingsFeatureToggleLabel(
                        anchor: .notetakerNotetaker,
                        title: "Enable Notetaker",
                        subtitle: "Record meetings locally without bots, capture system audio, and generate notes."
                    )
                }
            }
            .settingsAnchor(.notetakerNotetaker)

            Section {
                if providers.isEmpty {
                    NoAIProvidersBanner(
                        onManageProviders: onManageProviders,
                        onOpenAISettings: { navigation.select(.ai) },
                        useFallbacks: $bSettings.notetakerUseFallbackProviders
                    )
                } else {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Active AI chain (S1-mini excluded)")
                                .font(.system(size: 13, weight: .medium))
                            Text(providers.joined(separator: " → "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Manage Providers…") {
                            onManageProviders()
                        }
                        .controlSize(.small)
                        Button("AI Settings…") {
                            navigation.select(.ai)
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: Theme.Spacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Groq API key (Primary)")
                                .font(.system(size: 13, weight: .medium))
                            Text("Stored securely in macOS Keychain.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        SecureField("gsk_...", text: $bSettings.groqAPIKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                    }
                }

                Toggle(isOn: $bSettings.notetakerUseFallbackProviders) {
                    SettingsRowTitle(.notetakerAI, "Use fallback AI providers")
                    Text("Uses Groq as primary and falls back to enabled szcast AI providers if Groq is unset or fails.")
                }

                Picker(selection: $bSettings.notetakerDefaultTemplateID) {
                    ForEach(meetingNotetaker.templateStore.allTemplates) { template in
                        Text(template.name).tag(template.id)
                    }
                } label: {
                    SettingsRowTitle(.notetakerAI, "Default template")
                    Text("Template applied automatically after recording stops.")
                }

                Picker(selection: $bSettings.notetakerAutonomy) {
                    ForEach(MeetingAIAutonomy.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    SettingsRowTitle(.notetakerAI, "Summary synthesis style")
                    Text(settings.notetakerAutonomy.summary)
                }
            } header: {
                SettingsSectionHeader(.notetakerAI)
            }

            Section {
                Toggle(isOn: $bSettings.notetakerDetectCalls) {
                    SettingsRowTitle(.notetakerDetection, "Automatically detect calls")
                    Text("Detects active mic usage in Zoom, Meet, Teams, Slack, FaceTime, Discord, and browsers.")
                }

                Toggle(isOn: $bSettings.notetakerAutoStartOnCall) {
                    SettingsRowTitle(.notetakerDetection, "Start Notetaker automatically")
                    Text("Begins recording automatically as soon as an eligible call is detected.")
                }
                .disabled(!settings.notetakerDetectCalls)

                Toggle(isOn: $bSettings.notetakerStopWhenCallEnds) {
                    SettingsRowTitle(.notetakerDetection, "Stop Notetaker when call ends")
                    Text("Automatically stops recording and summarizes when the external call closes.")
                }
                .disabled(!settings.notetakerDetectCalls)

                Picker(selection: $bSettings.notetakerMaxDuration) {
                    ForEach(NotetakerMaxDuration.allCases) { duration in
                        Text(duration.title).tag(duration)
                    }
                } label: {
                    SettingsRowTitle(.notetakerDetection, "Maximum recording length")
                    Text("Caps forgotten background recordings automatically.")
                }
            } header: {
                SettingsSectionHeader(.notetakerDetection)
            }
            .settingsEnabled(settings.notetakerEnabled)

            Section {
                Toggle(isOn: $bSettings.dictationMeetingCapturesSystemAudio) {
                    SettingsRowTitle(.notetakerRecording, "Capture system audio")
                    Text("Uses macOS CoreAudio Process Tap (no Screen Recording permission) for remote \"Others\" track.")
                }

                Toggle(isOn: $bSettings.dictationMeetingStartMuted) {
                    SettingsRowTitle(.notetakerRecording, "Start meetings muted")
                    Text("Starts recording with microphone muted until you unmute.")
                }
            } header: {
                SettingsSectionHeader(.notetakerRecording)
            }
            .settingsEnabled(settings.notetakerEnabled)

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsRowTitle(.notetakerImport, "Import transcripts & media")
                        Text("Import Otter, Granola, Markdown, SRT/VTT, audio/video files, or install szcast-cli.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Import Transcript…") {
                        meetingNotetaker.promptImportTranscript()
                    }
                    .controlSize(.small)
                    Button("Import Media…") {
                        coordinator.pickMediaFilesAndFolders()
                    }
                    .controlSize(.small)
                }
            } header: {
                SettingsSectionHeader(.notetakerImport)
            }

            FeatureCommandsSection(owner: .notetaker, anchor: .notetakerCommands)
        }
        .formStyle(.grouped)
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
                }
                Button("Import Meetings…", action: onImportTranscript)
                Spacer()
                Button("Start Notetaker", action: onStartRecording)
                    .buttonStyle(.borderedProminent)
                    .tint(DashboardPalette.rausch)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .frame(width: 480)
    }

    private func tutorialStep(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.md) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DashboardPalette.rausch)
                .frame(width: 28, height: 28)
                .background(DashboardPalette.rauschSoft, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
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
