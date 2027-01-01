import SwiftUI
import UniformTypeIdentifiers

struct NotetakerSettingsView: View {
    @Environment(TranscriptStudioCoordinator.self) private var coordinator
    @Environment(MeetingNotetakerCoordinator.self) private var meetingNotetaker
    @Environment(AppSettings.self) private var settings
    @Environment(AppCore.self) private var core
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var urlInput = ""
    @State private var renamingSpeaker: String?
    @State private var speakerNewName = ""
    @State private var showingTutorialSheet = false
    @State private var providersPresented = false

    private var isInSubView: Bool {
        coordinator.activeSection == .settings
            || coordinator.selectedRecord != nil
            || coordinator.isShowingLiveWorkspace
    }

    var body: some View {
        @Bindable var coordinator = coordinator

        VStack(spacing: 0) {
            if isInSubView {
                subViewNavigationBar
                Divider()
            } else {
                browserTopShell
            }

            if meetingNotetaker.isRecording && isInSubView {
                LiveMeetingStatusBar(meetingNotetaker: meetingNotetaker)
                Divider()
            }

            if case .processing(let progress) = meetingNotetaker.phase {
                HStack(spacing: Theme.Spacing.md) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, Theme.Spacing.md)
                .background(DashboardPalette.rauschSoft)
                Divider()
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DashboardPalette.canvas)
        .settingsEditorPanel(isPresented: $providersPresented) {
            AIProvidersPanel(onDone: { providersPresented = false })
        }
        .onAppear {
            core.applyInstalledAILifecycle()
            syncSectionForScrollRequest(navigation.scrollRequest)
            coordinator.playback.prepare(record: coordinator.selectedRecord, store: coordinator.transcriptStore)
        }
        .onChange(of: navigation.scrollRequest) { _, request in
            syncSectionForScrollRequest(request)
        }
        .sheet(isPresented: $coordinator.isURLSheetPresented) {
            URLAndPodcastSheet(coordinator: coordinator, urlInput: $urlInput)
        }
        .sheet(isPresented: $showingTutorialSheet) {
            NotetakerTutorialSheet(
                hasAIProvider: coordinator.hasAnyAIProvider,
                onStartRecording: {
                    showingTutorialSheet = false
                    startMeetingRecording()
                },
                onImportTranscript: {
                    showingTutorialSheet = false
                    meetingNotetaker.promptImportTranscript()
                },
                onConfigureAI: {
                    showingTutorialSheet = false
                    providersPresented = true
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { renamingSpeaker != nil },
            set: { if !$0 { renamingSpeaker = nil } }
        )) {
            if let old = renamingSpeaker, let record = coordinator.selectedRecord {
                RenameSpeakerSheet(
                    oldName: old,
                    speakerNewName: $speakerNewName,
                    onCancel: { renamingSpeaker = nil },
                    onRename: {
                        coordinator.renameSpeaker(oldName: old, to: speakerNewName, in: record)
                        renamingSpeaker = nil
                    }
                )
            }
        }
    }

    // MARK: - Flow Browser Shell

    private var browserTopShell: some View {
        @Bindable var coordinator = coordinator

        return VStack(alignment: .leading, spacing: 0) {
            flowHeaderBar
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, Theme.Spacing.md)

            FlowUpcomingCard(
                meetingNotetaker: meetingNotetaker,
                hasAIProvider: coordinator.hasAnyAIProvider,
                detectCallsEnabled: settings.notetakerDetectCalls,
                onStartNotetaker: { startMeetingRecording() },
                onOpenLiveNotes: { coordinator.openLiveWorkspace() },
                onEnableCallDetection: { settings.notetakerDetectCalls = true },
                onConfigureAI: { providersPresented = true }
            )
            .padding(.horizontal, 24)
            .padding(.bottom, Theme.Spacing.lg)

            FlowUnderlineTabBar(
                coordinator: coordinator,
                activeSection: $coordinator.activeSection,
                searchQuery: $coordinator.searchQuery,
                isSearchExpanded: $coordinator.isSearchExpanded
            )
            .padding(.horizontal, 24)

            Divider()
        }
    }

    private var flowHeaderBar: some View {
        HStack(spacing: Theme.Spacing.md) {
            Spacer(minLength: Theme.Spacing.sm)

            Button {
                coordinator.closeDetail()
                coordinator.activeSection = .settings
            } label: {
                Image(systemName: "gearshape")
                    .dashboardFont(size: 13, weight: .medium)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(DashboardPalette.body)
            .background(DashboardPalette.surfaceSoft, in: Circle())
            .overlay(Circle().strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline))
            .help("Notetaker Settings")
            .accessibilityLabel(String(localized: "Notetaker Settings"))

            Button {
                showingTutorialSheet = true
            } label: {
                Label("Start tutorial", systemImage: "play.circle")
                    .dashboardFont(size: 12, weight: .medium)
                    .padding(.horizontal, Theme.Spacing.md)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .foregroundStyle(DashboardPalette.body)
            .background(DashboardPalette.surfaceSoft, in: Capsule())
            .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline))

            Button {
                if meetingNotetaker.isRecording {
                    meetingNotetaker.stopRecording()
                } else {
                    startMeetingRecording()
                }
            } label: {
                let rec = meetingNotetaker.isRecording
                HStack(spacing: 6) {
                    if rec {
                        LivePulseDot(color: .white)
                    } else {
                        Image(systemName: "record.circle")
                            .dashboardFont(size: 11, weight: .semibold)
                            .foregroundStyle(DashboardPalette.rausch)
                    }
                    Text(
                        rec
                            ? "Stop · \(TranscriptTimeFormat.formatClock(meetingNotetaker.recordingElapsed))"
                            : "Start Notetaker"
                    )
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .foregroundStyle(meetingNotetaker.isRecording ? Color.white : DashboardPalette.ink)
            .background(
                meetingNotetaker.isRecording ? DashboardPalette.destructiveFill : DashboardPalette.surfaceStrong,
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    meetingNotetaker.isRecording
                        ? DashboardPalette.destructiveFill.opacity(0.6) : DashboardPalette.hairlineHover,
                    lineWidth: Theme.Size.hairline
                )
            )
        }
    }

    // MARK: - Sub-view Header (Detail / Live / Settings)

    private var subViewNavigationBar: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button {
                if coordinator.activeSection == .settings {
                    coordinator.activeSection = .pastNotes
                } else {
                    coordinator.closeDetail()
                }
            } label: {
                Label(
                    coordinator.activeSection == .settings ? "Notetaker" : "Past notes",
                    systemImage: "chevron.left"
                )
                .dashboardFont(size: 12.5, weight: .medium)
            }
            .buttonStyle(.brandSecondary(compact: true))

            if coordinator.activeSection == .settings {
                Text("Notetaker Settings")
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
            } else if coordinator.isShowingLiveWorkspace {
                Text("Live Meeting")
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

            Spacer()

            if coordinator.activeSection != .settings {
                Button {
                    coordinator.closeDetail()
                    coordinator.activeSection = .settings
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.brandSecondary(compact: true))
                .help("Notetaker Settings")
                .accessibilityLabel(String(localized: "Notetaker Settings"))
            }

            Button {
                if meetingNotetaker.isRecording {
                    meetingNotetaker.stopRecording()
                } else {
                    startMeetingRecording()
                }
            } label: {
                Label(
                    meetingNotetaker.isRecording ? "Stop & Summarize" : "Start Notetaker",
                    systemImage: meetingNotetaker.isRecording ? "stop.fill" : "record.circle"
                )
            }
            .buttonStyle(.brandPrimary(compact: true))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, Theme.Spacing.md)
    }

    // MARK: - Content Router

    @ViewBuilder
    private var contentArea: some View {
        if coordinator.activeSection == .settings {
            NotetakerPreferencesForm(
                coordinator: coordinator,
                meetingNotetaker: meetingNotetaker,
                onManageProviders: { providersPresented = true }
            )
        } else if coordinator.isShowingLiveWorkspace && meetingNotetaker.isRecording {
            NotetakerLiveWorkspaceView(
                coordinator: coordinator,
                meetingNotetaker: meetingNotetaker
            )
        } else if let record = coordinator.selectedRecord {
            NotetakerDetailWorkspaceView(
                coordinator: coordinator,
                meetingNotetaker: meetingNotetaker,
                record: record,
                renamingSpeaker: $renamingSpeaker,
                speakerNewName: $speakerNewName,
                onManageProviders: { providersPresented = true }
            )
        } else {
            switch coordinator.activeSection {
            case .pastNotes, .imports:
                NotetakerBrowserListView(
                    coordinator: coordinator,
                    meetingNotetaker: meetingNotetaker,
                    isImportsTab: coordinator.activeSection == .imports,
                    onStartNotetaker: { startMeetingRecording() }
                )
            case .askAll:
                NotetakerAskAllView(
                    coordinator: coordinator,
                    onManageProviders: { providersPresented = true }
                )
            case .settings:
                EmptyView()
            }
        }
    }

    private func startMeetingRecording() {
        meetingNotetaker.startRecording()
        if meetingNotetaker.isRecording {
            coordinator.openLiveWorkspace()
        }
    }

    private func syncSectionForScrollRequest(_ request: SettingsScrollRequest?) {
        guard let anchor = request?.target.anchor else { return }
        switch anchor {
        case .notetakerNotetaker, .notetakerDetection, .notetakerRecording,
            .notetakerAI, .notetakerImport, .notetakerCommands:
            coordinator.closeDetail()
            coordinator.activeSection = .settings
        default:
            break
        }
    }
}

private struct URLAndPodcastSheet: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Binding var urlInput: String
    @FocusState private var focusedField: FocusField?

    private enum FocusField: Hashable {
        case url
        case podcastQuery
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsEditorHeader(title: "Transcribe URL or Apple Podcast")

            HStack(spacing: Theme.Spacing.md) {
                TextField("https://youtube.com/... or https://podcasts.apple.com/...", text: $urlInput)
                    .dashboardTextInput(isFocused: focusedField == .url, compact: true)
                    .focused($focusedField, equals: .url)
                    .accessibilityLabel("https://youtube.com/... or https://podcasts.apple.com/...")
                    .onSubmit {
                        coordinator.ingestURLString(urlInput)
                        urlInput = ""
                    }
                Button("Transcribe URL") {
                    coordinator.ingestURLString(urlInput)
                    urlInput = ""
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(urlInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            DashboardDivider()

            Text("Search Apple Podcasts")
                .dashboardFont(size: 13, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            HStack(spacing: Theme.Spacing.md) {
                TextField("Search shows or episodes…", text: $coordinator.podcastQuery)
                    .dashboardTextInput(isFocused: focusedField == .podcastQuery, compact: true)
                    .focused($focusedField, equals: .podcastQuery)
                    .accessibilityLabel("Search shows or episodes…")
                    .onSubmit { coordinator.runPodcastSearch() }
                Button("Search") { coordinator.runPodcastSearch() }
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(coordinator.isSearchingPodcasts)
            }

            List(coordinator.podcastResults) { episode in
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(episode.episodeTitle)
                            .dashboardFont(size: 12, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("\(episode.showName) · \(episode.releaseDate)")
                            .font(.caption2)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    Spacer()
                    Button("Transcribe") {
                        coordinator.transcribePodcastEpisode(episode)
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
            .frame(height: 220)

            DashboardDivider()

            HStack {
                Spacer()
                Button("Close", role: .cancel) { coordinator.isURLSheetPresented = false }
                    .buttonStyle(.brandSecondary)
            }
        }
        .padding(24)
        .frame(width: 540)
        .background(DashboardPalette.surfaceCard)
    }
}

private struct RenameSpeakerSheet: View {
    let oldName: String
    @Binding var speakerNewName: String
    let onCancel: () -> Void
    let onRename: () -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsEditorHeader(title: "Rename Speaker \"\(oldName)\"")
            TextField("Speaker name", text: $speakerNewName)
                .dashboardTextInput(isFocused: nameFocused, compact: true)
                .focused($nameFocused)
                .accessibilityLabel("Speaker name")
            DashboardDivider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Rename", action: onRename)
                    .buttonStyle(.brandPrimary)
            }
        }
        .padding(24)
        .frame(width: 340)
        .background(DashboardPalette.surfaceCard)
    }
}

// MARK: - Flow UPCOMING Banner Card

private struct FlowUpcomingCard: View {
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    let hasAIProvider: Bool
    let detectCallsEnabled: Bool
    let onStartNotetaker: () -> Void
    let onOpenLiveNotes: () -> Void
    let onEnableCallDetection: () -> Void
    let onConfigureAI: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text(meetingNotetaker.isRecording ? "IN PROGRESS" : "UPCOMING")
                .dashboardFont(size: 10.5, weight: .semibold)
                .tracking(0.8)
                .foregroundStyle(DashboardPalette.muted)

            HStack(spacing: Theme.Spacing.lg) {
                badgeIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(cardTitle)
                        .dashboardFont(size: 13.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(cardSubtitle)
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(2)
                }

                Spacer(minLength: Theme.Spacing.md)

                ctaButton
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.lg)
        .background(DashboardPalette.surfaceCard, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    meetingNotetaker.isRecording
                        ? DashboardPalette.destructiveFill.opacity(0.45)
                        : DashboardPalette.hairline,
                    lineWidth: Theme.Size.hairline
                )
        )
    }

    @ViewBuilder
    private var badgeIcon: some View {
        let iconName: String = {
            if meetingNotetaker.isRecording { return "waveform" }
            if meetingNotetaker.callDetector.activeCall != nil { return "phone.badge.waveform.fill" }
            if !hasAIProvider { return "sparkles" }
            return "calendar.badge.clock"
        }()

        let accentColor: Color = {
            if meetingNotetaker.isRecording { return DashboardPalette.destructiveFill }
            if meetingNotetaker.callDetector.activeCall != nil { return DashboardPalette.liveGreen }
            if !hasAIProvider { return DashboardPalette.rawAmber }
            return DashboardPalette.rausch
        }()

        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(accentColor.opacity(0.14))
                .frame(width: 34, height: 34)
            Image(systemName: iconName)
                .dashboardFont(size: 15, weight: .semibold)
                .foregroundStyle(accentColor)
        }
    }

    private var cardTitle: String {
        if meetingNotetaker.isRecording {
            let clock = TranscriptTimeFormat.formatClock(meetingNotetaker.recordingElapsed)
            return "Recording \(meetingNotetaker.activeTitle) · \(clock)"
        }
        if let call = meetingNotetaker.callDetector.activeCall {
            return "Active call detected in \(call.appName)"
        }
        if !detectCallsEnabled {
            return "Enable automatic call detection"
        }
        if !hasAIProvider {
            return "Connect an AI provider for summaries"
        }
        return "Ready for your next meeting"
    }

    private var cardSubtitle: String {
        if meetingNotetaker.isRecording {
            return "Capturing mic and system audio locally — jot live notes or catch up anytime"
        }
        if meetingNotetaker.callDetector.activeCall != nil {
            return "Capture both you and remote speakers locally without bots"
        }
        if !detectCallsEnabled {
            return "Get instant meeting alerts when Zoom, Meet, Teams, or FaceTime starts"
        }
        if !hasAIProvider {
            return "Add a Groq API key or configure an AI provider for instant summaries and Q&A"
        }
        return "Monitoring Zoom, Meet, Teams, FaceTime & browsers for automatic reminders"
    }

    @ViewBuilder
    private var ctaButton: some View {
        if meetingNotetaker.isRecording {
            HStack(spacing: Theme.Spacing.sm) {
                Button("Live Notes", action: onOpenLiveNotes)
                    .buttonStyle(.brandSecondary(compact: true))
                Button("Stop") {
                    meetingNotetaker.stopRecording()
                }
                .buttonStyle(.brandDestructive(compact: true))
            }
        } else if meetingNotetaker.callDetector.activeCall != nil {
            whitePillButton("Start Notetaker", action: onStartNotetaker)
        } else if !detectCallsEnabled {
            whitePillButton("Enable", action: onEnableCallDetection)
        } else if !hasAIProvider {
            whitePillButton("Connect", action: onConfigureAI)
        } else {
            whitePillButton("Start Notetaker", action: onStartNotetaker)
        }
    }

    private func whitePillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .dashboardFont(size: 12, weight: .semibold)
                .foregroundStyle(DashboardPalette.selectedSegmentInk)
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.vertical, 6)
                .background(DashboardPalette.selectedSegmentBg, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Flow Underline Tab Bar + Inline Search

private struct FlowUnderlineTabBar: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Binding var activeSection: TranscriptStudioCoordinator.NotetakerSection
    @Binding var searchQuery: String
    @Binding var isSearchExpanded: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.xl) {
            ForEach(TranscriptStudioCoordinator.NotetakerSection.browserTabs) { tab in
                let isSelected = activeSection == tab
                Button {
                    activeSection = tab
                } label: {
                    VStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .dashboardFont(size: 13, weight: isSelected ? .semibold : .medium)
                                .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.muted)
                            if tab == .imports && coordinator.mediaImportCount > 0 {
                                Text("\(coordinator.mediaImportCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                        }
                        Rectangle()
                            .fill(isSelected ? DashboardPalette.ink : Color.clear)
                            .frame(height: 2)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: Theme.Spacing.md)

            if isSearchExpanded || !searchQuery.isEmpty {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Search notes…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Search notes…")
                        .dashboardFont(size: 12.5)
                        .frame(width: 170)
                        .focused($searchFocused)
                    Button {
                        searchQuery = ""
                        isSearchExpanded = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Clear search"))
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, 4)
                .background(DashboardPalette.surfaceSoft, in: Capsule())
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline))
                .padding(.bottom, 6)
            } else {
                Button {
                    isSearchExpanded = true
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .dashboardFont(size: 13.5, weight: .medium)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.bottom, 6)
                }
                .buttonStyle(.plain)
                .help("Search meeting notes")
                .accessibilityLabel(String(localized: "Search meeting notes"))
            }
        }
    }
}

// MARK: - Live Meeting Status Bar (Sub-View)

private struct LiveMeetingStatusBar: View {
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    @State private var showCatchUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.lg) {
                LivePulseDot(color: DashboardPalette.destructiveFill)
                Text("Recording \(meetingNotetaker.activeTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DashboardPalette.ink)
                Text(TranscriptTimeFormat.formatClock(meetingNotetaker.recordingElapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DashboardPalette.muted)

                Spacer()

                Button {
                    showCatchUp = true
                    meetingNotetaker.catchMeUp()
                } label: {
                    Label("What did I miss?", systemImage: "sparkles")
                }
                .controlSize(.small)
                .disabled(meetingNotetaker.isCatchingUp)

                Button {
                    meetingNotetaker.toggleMute()
                } label: {
                    Label(
                        meetingNotetaker.isMuted ? "Unmute" : "Mute",
                        systemImage: meetingNotetaker.isMuted ? "mic.slash.fill" : "mic.fill"
                    )
                }
                .controlSize(.small)
                .tint(meetingNotetaker.isMuted ? DashboardPalette.destructiveFill : .secondary)

                Button("Cancel", role: .cancel) {
                    meetingNotetaker.cancelRecording()
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button("Stop & Summarize") {
                    meetingNotetaker.stopRecording()
                }
                .buttonStyle(.brandDestructive(compact: true))
            }

            if showCatchUp || !meetingNotetaker.liveCatchUpText.isEmpty || meetingNotetaker.isCatchingUp {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    HStack {
                        Label("Catch-Up Briefing", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DashboardPalette.rausch)
                        if !meetingNotetaker.liveCatchUpProvider.isEmpty {
                            Text("via \(meetingNotetaker.liveCatchUpProvider)")
                                .font(.caption2)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        if !meetingNotetaker.liveCatchUpText.isEmpty {
                            Button {
                                Paster.copyPlainText(meetingNotetaker.liveCatchUpText)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(DashboardPalette.muted)
                            .accessibilityLabel(String(localized: "Copy catch-up briefing"))
                        }
                        Button { showCatchUp = false } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(DashboardPalette.muted)
                        .accessibilityLabel(String(localized: "Dismiss catch-up briefing"))
                    }
                    if meetingNotetaker.isCatchingUp {
                        ProgressView().controlSize(.small)
                    } else if let err = meetingNotetaker.lastAIError {
                        Text(err).font(.caption).foregroundStyle(DashboardPalette.rawAmber)
                    } else if !meetingNotetaker.liveCatchUpText.isEmpty {
                        NotetakerMarkdownView(
                            markdown: meetingNotetaker.liveCatchUpText,
                            style: .compact
                        )
                    }
                }
                .padding(Theme.Spacing.md)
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
        .padding(.horizontal, 24)
        .padding(.vertical, Theme.Spacing.md)
        .background(DashboardPalette.destructiveFill.opacity(0.08))
    }
}

private struct LivePulseDot: View {
    let color: Color
    @State private var isPulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .opacity(isPulsing ? 0.45 : 1.0)
            .onAppear {
                guard Motion.isEnabled else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}
