import SwiftUI
import UniformTypeIdentifiers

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
            stroke: DashboardPalette.rawAmber.opacity(0.35)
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
                                Group {
                                    if msg.isUser {
                                        Text(msg.text)
                                            .font(.system(size: 13))
                                            .foregroundStyle(DashboardPalette.ink)
                                            .textSelection(.enabled)
                                    } else {
                                        NotetakerMarkdownView(
                                            markdown: msg.text,
                                            style: .message
                                        )
                                    }
                                }
                                .padding(Theme.Spacing.lg)
                                .background(
                                    msg.isUser ? DashboardPalette.rauschSoft : DashboardPalette.surfaceCard,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                        .strokeBorder(
                                            msg.isUser ? DashboardPalette.rauschGlowStroke : DashboardPalette.hairline,
                                            lineWidth: Theme.Size.hairline
                                        )
                                )
                                if !msg.isUser { Spacer(minLength: 48) }
                            }

                            if !msg.isUser {
                                HStack(spacing: Theme.Spacing.sm) {
                                    Button {
                                        Paster.copyPlainText(msg.text)
                                    } label: {
                                        Label("Copy", systemImage: "doc.on.doc")
                                            .dashboardFont(size: 10.5)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(DashboardPalette.muted)

                                    if !msg.citedRecordIDs.isEmpty {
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
                                            }
                                        }
                                    }

                                    if let provider = msg.providerLabel {
                                        Text("via \(provider)")
                                            .dashboardFont(size: 10.5)
                                            .foregroundStyle(DashboardPalette.muted)
                                    }
                                }
                            }
                        }
                    }

                    if coordinator.isAnsweringCrossMeeting {
                        HStack(spacing: Theme.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Searching across meetings…")
                                .dashboardFont(size: 11.5)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .padding(.vertical, Theme.Spacing.xs)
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
                excluding: Set(SettingsTab.dictationAndAI.ownedCommands).subtracting(
                    [.transcriptStudio, .recordMeeting, .transcribeMediaURL]
                ))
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

// MARK: - Browser List & Empty State

struct NotetakerBrowserListView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    let isImportsTab: Bool
    let onStartNotetaker: () -> Void

    @State private var showImportPopover = false
    @State private var isDropTargeted = false
    @State private var pendingDelete: TranscriptRecord?

    private var groupedSections: [(label: String, items: [TranscriptRecord])] {
        let records = coordinator.filteredRecords
        guard !records.isEmpty else { return [] }
        let cal = Calendar.current
        var today: [TranscriptRecord] = []
        var yesterday: [TranscriptRecord] = []
        var earlier: [TranscriptRecord] = []

        for rec in records {
            if cal.isDateInToday(rec.createdAt) {
                today.append(rec)
            } else if cal.isDateInYesterday(rec.createdAt) {
                yesterday.append(rec)
            } else {
                earlier.append(rec)
            }
        }
        var result: [(String, [TranscriptRecord])] = []
        if !today.isEmpty { result.append((String(localized: "Today"), today)) }
        if !yesterday.isEmpty { result.append((String(localized: "Yesterday"), yesterday)) }
        if !earlier.isEmpty { result.append((String(localized: "Earlier"), earlier)) }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            if isImportsTab {
                importsToolbar
                Divider()
            }

            if !coordinator.ingest.jobs.isEmpty {
                batchQueueBar
                Divider()
            }

            if coordinator.filteredRecords.isEmpty {
                emptyBrowserState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        ForEach(groupedSections, id: \.label) { group in
                            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                                HStack(spacing: Theme.Spacing.sm) {
                                    Text(group.label)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DashboardPalette.muted)
                                    Text("\(group.items.count)")
                                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                                        .foregroundStyle(DashboardPalette.muted.opacity(0.8))
                                }
                                .padding(.horizontal, Theme.Spacing.xs)

                                ForEach(group.items) { item in
                                    FlowMeetingNoteRow(
                                        item: item,
                                        onOpen: { coordinator.selectRecord(item.id) },
                                        onRegenerate: { coordinator.generateNotes(for: item) },
                                        onCopyMarkdown: {
                                            Paster.copyPlainText(TranscriptExporter.renderMarkdown(item))
                                        },
                                        onCopyRichText: {
                                            NotetakerClipboard.copyRichText(
                                                markdown: TranscriptExporter.renderMarkdown(item)
                                            )
                                        },
                                        onExportMarkdown: { coordinator.export(item, format: .md) },
                                        onDelete: { pendingDelete = item }
                                    )
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 920, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Theme.Spacing.xxl)
                    .padding(.vertical, Theme.Spacing.xl)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(DashboardPalette.rausch, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(Theme.Spacing.lg)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in coordinator.handleDroppedURLs([url]) }
                }
            }
            return true
        }
        .confirmationDialog(
            "Delete this meeting note?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { shown in if !shown { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let record = pendingDelete {
                    coordinator.deleteRecord(record)
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("This removes the transcript, summary, and saved audio for \"\(pendingDelete?.title ?? "")\".")
        }
    }

    private var importsToolbar: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button { coordinator.pickMediaFilesAndFolders() } label: {
                Label("Audio / Video Files…", systemImage: "folder.badge.plus")
            }
            .controlSize(.small)

            Button { meetingNotetaker.promptImportTranscript() } label: {
                Label("Transcript File…", systemImage: "doc.badge.plus")
            }
            .controlSize(.small)

            Button { coordinator.isURLSheetPresented = true } label: {
                Label("URL / Podcast…", systemImage: "link")
            }
            .controlSize(.small)

            Spacer()

            Text("Drop files anywhere")
                .font(.caption)
                .foregroundStyle(DashboardPalette.muted)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
    }

    @ViewBuilder
    private var emptyBrowserState: some View {
        if !coordinator.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: Theme.Spacing.md) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(DashboardPalette.muted)
                Text("No matching meeting notes")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(DashboardPalette.ink)
                Button("Clear search") {
                    coordinator.searchQuery = ""
                    coordinator.isSearchExpanded = false
                }
                .buttonStyle(.brandSecondary(compact: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: Theme.Spacing.lg) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DashboardPalette.surfaceCard)
                        .frame(width: 56, height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                        )
                    Image(systemName: isImportsTab ? "waveform.badge.plus" : "doc.text.magnifyingglass")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(DashboardPalette.rausch)
                }

                VStack(spacing: Theme.Spacing.xs) {
                    Text(isImportsTab ? "No imported media yet" : "No meeting notes yet")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        isImportsTab
                            ? "Drop audio, video, or transcripts here, or transcribe a YouTube or podcast URL."
                            : "Record a call locally or import transcripts to generate clean, structured notes."
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(DashboardPalette.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                }

                HStack(spacing: Theme.Spacing.md) {
                    if !isImportsTab {
                        Button { onStartNotetaker() } label: {
                            Label("Start Notetaker", systemImage: "record.circle")
                        }
                        .buttonStyle(.brandPrimary(compact: true))
                    }

                    Button { showImportPopover.toggle() } label: {
                        Label("Import meetings", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    .popover(isPresented: $showImportPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            importMenuButton("Import Transcript (MD, SRT, TXT)", icon: "doc.badge.plus") {
                                showImportPopover = false
                                meetingNotetaker.promptImportTranscript()
                            }
                            importMenuButton("Import Audio or Video Files…", icon: "waveform.badge.plus") {
                                showImportPopover = false
                                coordinator.pickMediaFilesAndFolders()
                            }
                            importMenuButton("Transcribe YouTube or Podcast URL…", icon: "link") {
                                showImportPopover = false
                                coordinator.isURLSheetPresented = true
                            }
                        }
                        .padding(Theme.Spacing.md)
                        .frame(width: 280)
                    }
                }
            }
            .padding(Theme.Spacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func importMenuButton(
        _ title: LocalizedStringKey, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5))
                .foregroundStyle(DashboardPalette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var batchQueueBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(
                    coordinator.ingest.isProcessingBatch
                        ? coordinator.ingest.activeStatusText
                        : String(localized: "Queue finished")
                )
                .font(.caption.weight(.medium))
                .lineLimit(1)
                Spacer()
                if !coordinator.ingest.isProcessingBatch {
                    Button("Clear") { coordinator.ingest.clearFinishedJobs() }
                        .font(.caption2)
                        .buttonStyle(.borderless)
                }
            }
            ForEach(coordinator.ingest.jobs.suffix(4)) { job in
                HStack(spacing: Theme.Spacing.sm) {
                    switch job.status {
                    case .queued:
                        Image(systemName: "clock").foregroundStyle(DashboardPalette.muted)
                    case .preparing, .transcribing:
                        ProgressView().controlSize(.mini)
                    case .completed:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(DashboardPalette.liveGreen)
                    case .failed:
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DashboardPalette.errorText)
                    }
                    Text(job.title).font(.caption2).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
        .background(DashboardPalette.rauschSoft)
    }
}

private struct FlowMeetingNoteRow: View {
    let item: TranscriptRecord
    let onOpen: () -> Void
    let onRegenerate: () -> Void
    let onCopyMarkdown: () -> Void
    let onCopyRichText: () -> Void
    let onExportMarkdown: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var previewText: String {
        let source = item.summary.isEmpty ? item.text : item.summary
        return NotetakerMarkdownParser.plainTextPreview(source, maxLength: 140)
    }

    private var actionBadgeText: String? {
        guard !item.actionItems.isEmpty else { return nil }
        let done = item.completedActionIndices.count
        if done > 0 { return "\(done)/\(item.actionItems.count) done" }
        return item.actionItems.count == 1 ? "1 action" : "\(item.actionItems.count) actions"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: Theme.Spacing.lg) {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                        .fill(DashboardPalette.surfaceSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: item.kind.symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isHovered ? DashboardPalette.rausch : DashboardPalette.body)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        if let badge = actionBadgeText {
                            let allDone = item.completedActionIndices.count >= item.actionItems.count
                            Text(badge)
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    allDone ? DashboardPalette.liveGreen.opacity(0.14) : DashboardPalette.rauschSoft,
                                    in: Capsule()
                                )
                                .foregroundStyle(allDone ? DashboardPalette.liveGreen : DashboardPalette.rausch)
                        }
                    }

                    if !previewText.isEmpty {
                        Text(previewText)
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: Theme.Spacing.md)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11))
                        .foregroundStyle(DashboardPalette.muted)
                    Text(TranscriptTimeFormat.formatClock(item.duration))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(DashboardPalette.muted.opacity(0.85))
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isHovered ? DashboardPalette.ink : DashboardPalette.muted)
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.vertical, Theme.Spacing.md)
            .background(
                isHovered ? DashboardPalette.surfaceSoft : DashboardPalette.surfaceCard,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(
                        isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline,
                        lineWidth: Theme.Size.hairline
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in isHovered = hovering }
        .contextMenu {
            Button("Open Note", action: onOpen)
            Button("Copy Markdown", action: onCopyMarkdown)
            Button("Copy Rich Text", action: onCopyRichText)
            Divider()
            Button("Regenerate Summary", action: onRegenerate)
            Button("Export Markdown…", action: onExportMarkdown)
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}

// MARK: - Live Meeting Workspace

struct NotetakerLiveWorkspaceView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    @State private var previewThoughts = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Spacing.xl) {
                liveTabButton("My Thoughts", tab: .thoughts, badge: nil)
                liveTabButton(
                    "Live Transcript",
                    tab: .transcript,
                    badge: meetingNotetaker.liveSegments.isEmpty ? nil : meetingNotetaker.liveSegments.count
                )
                Spacer()
                Text("\(NotetakerMarkdownParser.wordCount(meetingNotetaker.liveUserNotes)) words")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(DashboardPalette.muted)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.top, Theme.Spacing.md)

            Divider()

            if coordinator.activeTab == .transcript {
                liveTranscriptStreamView
            } else {
                liveThoughtsEditor
            }
        }
    }

    private func liveTabButton(
        _ title: String, tab: TranscriptStudioCoordinator.StudioTab, badge: Int?
    ) -> some View {
        let active = coordinator.activeTab == tab || (coordinator.activeTab != .transcript && tab == .thoughts)
        return Button { coordinator.activeTab = tab } label: {
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? DashboardPalette.ink : DashboardPalette.muted)
                    if let badge {
                        Text("\(badge)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(DashboardPalette.muted)
                    }
                }
                Rectangle()
                    .fill(active ? DashboardPalette.ink : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private var liveThoughtsEditor: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Scratchpad")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Capture rough cues while listening. Markdown supported.")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer()
                Picker("", selection: $previewThoughts) {
                    Text("Edit").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 130)
            }

            if previewThoughts {
                ScrollView {
                    if meetingNotetaker.liveUserNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing to preview yet.")
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        NotetakerMarkdownView(markdown: meetingNotetaker.liveUserNotes, style: .summary)
                    }
                }
                .padding(Theme.Spacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    DashboardPalette.surfaceCard,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                )
            } else {
                TextEditor(text: $meetingNotetaker.liveUserNotes)
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .scrollContentBackground(.hidden)
                    .padding(Theme.Spacing.lg)
                    .background(
                        DashboardPalette.surfaceCard,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                    )
            }
        }
        .frame(maxWidth: 860, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.xxl)
    }

    private var liveTranscriptStreamView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.md) {
                if meetingNotetaker.liveSegments.isEmpty {
                    HStack(spacing: Theme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Listening… Live transcript turns appear here every few seconds.")
                            .font(.subheadline)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    .padding(.top, Theme.Spacing.md)
                } else {
                    ForEach(meetingNotetaker.liveSegments) { seg in
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            HStack(spacing: Theme.Spacing.md) {
                                if !seg.speaker.isEmpty {
                                    SpeakerBadgePill(name: seg.speaker)
                                }
                                Text(TranscriptTimeFormat.formatClock(seg.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            Text(seg.text)
                                .font(.system(size: 13))
                                .foregroundStyle(DashboardPalette.body)
                                .textSelection(.enabled)
                        }
                        .dashboardSurfaceCard(padding: Theme.Spacing.lg)
                    }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.xxl)
        }
    }
}
