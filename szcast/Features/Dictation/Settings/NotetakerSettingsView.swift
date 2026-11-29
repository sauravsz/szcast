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
    @State private var showingNewTemplateSheet = false
    @State private var providersPresented = false

    var body: some View {
        @Bindable var coordinator = coordinator

        VStack(spacing: 0) {
            topNavigationBar
            Divider()

            if meetingNotetaker.isRecording {
                LiveMeetingStatusBar(meetingNotetaker: meetingNotetaker)
                Divider()
            } else if let detectedCall = meetingNotetaker.callDetector.activeCall,
                settings.notetakerEnabled
            {
                DetectedCallBanner(
                    call: detectedCall,
                    onStart: { meetingNotetaker.startRecording(title: detectedCall.appName) }
                )
                Divider()
            }

            if case .processing(let progress) = meetingNotetaker.phase {
                HStack(spacing: Theme.Spacing.md) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, Theme.Spacing.xl)
                .padding(.vertical, Theme.Spacing.md)
                .background(DashboardPalette.rauschSoft)
                Divider()
            }

            Group {
                switch coordinator.activeSection {
                case .workspace:
                    NotetakerWorkspaceView(
                        coordinator: coordinator,
                        meetingNotetaker: meetingNotetaker,
                        renamingSpeaker: $renamingSpeaker,
                        speakerNewName: $speakerNewName,
                        onManageProviders: { providersPresented = true }
                    )
                case .askAll:
                    NotetakerAskAllView(
                        coordinator: coordinator,
                        onManageProviders: { providersPresented = true }
                    )
                case .templates:
                    NotetakerTemplatesView(
                        templateStore: meetingNotetaker.templateStore,
                        showingNewSheet: $showingNewTemplateSheet
                    )
                case .settings:
                    NotetakerPreferencesForm(
                        coordinator: coordinator,
                        meetingNotetaker: meetingNotetaker,
                        onManageProviders: { providersPresented = true }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .settingsScrollTarget(.notetaker)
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
            urlAndPodcastSheet
        }
        .sheet(isPresented: Binding(
            get: { renamingSpeaker != nil },
            set: { if !$0 { renamingSpeaker = nil } }
        )) {
            if let old = renamingSpeaker, let record = coordinator.selectedRecord {
                renameSpeakerSheet(oldName: old, record: record)
            }
        }
        .sheet(isPresented: $showingNewTemplateSheet) {
            CustomTemplateEditorSheet(templateStore: meetingNotetaker.templateStore)
        }
    }

    private var topNavigationBar: some View {
        @Bindable var coordinator = coordinator
        return HStack(spacing: Theme.Spacing.md) {
            Picker("", selection: $coordinator.activeSection) {
                ForEach(TranscriptStudioCoordinator.NotetakerSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Spacer(minLength: Theme.Spacing.sm)

            Button {
                if meetingNotetaker.isRecording {
                    meetingNotetaker.stopRecording()
                } else {
                    meetingNotetaker.startRecording()
                }
            } label: {
                Label(
                    meetingNotetaker.isRecording ? "Stop" : "Record",
                    systemImage: meetingNotetaker.isRecording ? "stop.fill" : "record.circle"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(meetingNotetaker.isRecording ? Color.red : DashboardPalette.rausch)
            .controlSize(.small)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
    }

    private func syncSectionForScrollRequest(_ request: SettingsScrollRequest?) {
        guard let anchor = request?.target.anchor, anchor.tab == .notetaker else { return }
        coordinator.activeSection = .settings
    }

    // MARK: - Sheets

    private var urlAndPodcastSheet: some View {
        @Bindable var coordinator = coordinator
        return VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text("Transcribe URL or Apple Podcast")
                .font(.headline)

            HStack(spacing: Theme.Spacing.md) {
                TextField("https://youtube.com/... or https://podcasts.apple.com/...", text: $urlInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        coordinator.ingestURLString(urlInput)
                        urlInput = ""
                    }
                Button("Transcribe URL") {
                    coordinator.ingestURLString(urlInput)
                    urlInput = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Divider()

            Text("Search Apple Podcasts")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: Theme.Spacing.md) {
                TextField("Search shows or episodes…", text: $coordinator.podcastQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { coordinator.runPodcastSearch() }
                Button("Search") { coordinator.runPodcastSearch() }
                    .disabled(coordinator.isSearchingPodcasts)
            }

            List(coordinator.podcastResults) { episode in
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(episode.episodeTitle)
                            .font(.system(size: 12, weight: .semibold))
                        Text("\(episode.showName) · \(episode.releaseDate)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Transcribe") {
                        coordinator.transcribePodcastEpisode(episode)
                    }
                    .controlSize(.small)
                }
            }
            .frame(height: 220)

            HStack {
                Spacer()
                Button("Close", role: .cancel) { coordinator.isURLSheetPresented = false }
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .frame(width: 540)
    }

    private func renameSpeakerSheet(oldName: String, record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text("Rename Speaker \"\(oldName)\"")
                .font(.headline)
            TextField("Speaker name", text: $speakerNewName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { renamingSpeaker = nil }
                Button("Rename") {
                    coordinator.renameSpeaker(oldName: oldName, to: speakerNewName, in: record)
                    renamingSpeaker = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .frame(width: 320)
    }
}

private struct DetectedCallBanner: View {
    let call: DetectedCall
    let onStart: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "phone.badge.waveform.fill")
                .foregroundStyle(DashboardPalette.liveGreen)
            Text("Active call detected in \(call.appName)")
                .font(.caption.weight(.semibold))
            Spacer()
            Button("Start Notetaker", action: onStart)
                .buttonStyle(.borderedProminent)
                .tint(DashboardPalette.rausch)
                .controlSize(.small)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
        .background(DashboardPalette.liveGreen.opacity(0.10))
    }
}

private struct LiveMeetingStatusBar: View {
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    @State private var showCatchUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.lg) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text("Recording \(meetingNotetaker.activeTitle)")
                    .font(.caption.weight(.semibold))
                Text(TranscriptTimeFormat.formatClock(meetingNotetaker.recordingElapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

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
                .tint(meetingNotetaker.isMuted ? .red : .secondary)

                Button("Cancel", role: .cancel) {
                    meetingNotetaker.cancelRecording()
                }
                .controlSize(.small)

                Button("Stop & Summarize") {
                    meetingNotetaker.stopRecording()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }

            if showCatchUp || !meetingNotetaker.liveCatchUpText.isEmpty || meetingNotetaker.isCatchingUp {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack {
                        Label("Catch-Up Briefing", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DashboardPalette.rausch)
                        if !meetingNotetaker.liveCatchUpProvider.isEmpty {
                            Text("via \(meetingNotetaker.liveCatchUpProvider)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { showCatchUp = false } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    if meetingNotetaker.isCatchingUp {
                        ProgressView().controlSize(.small)
                    } else if let err = meetingNotetaker.lastAIError {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    } else if !meetingNotetaker.liveCatchUpText.isEmpty {
                        Text(meetingNotetaker.liveCatchUpText)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                }
                .padding(Theme.Spacing.md)
                .background(DashboardPalette.surfaceCard, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                )
            }
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
        .background(Color.red.opacity(0.08))
    }
}
