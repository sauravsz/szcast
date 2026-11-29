import SwiftUI
import UniformTypeIdentifiers

struct NotetakerWorkspaceView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    @Binding var renamingSpeaker: String?
    @Binding var speakerNewName: String
    let onManageProviders: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var showSidebar = true
    @State private var editableTitle = ""
    @State private var thoughtsDraft = ""
    @State private var questionInput = ""

    private static let timestampRegex = try? Regex(#"\[(\d{1,2}:\d{2}(?::\d{2})?)\]"#)

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                sidebarPane
                    .frame(width: 230)
                Divider()
            }

            if meetingNotetaker.isRecording && coordinator.selectedRecord == nil {
                liveOnlyDetailView
            } else if let record = coordinator.selectedRecord {
                detailPane(record: record)
            } else {
                emptyDetailView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sidebar

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            VStack(spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search notes & transcripts…", text: $coordinator.searchQuery)
                        .textFieldStyle(.plain)
                    if !coordinator.searchQuery.isEmpty {
                        Button { coordinator.searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, Theme.Spacing.sm)
                .background(DashboardPalette.surfaceSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.barControl))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.xs) {
                        filterChip(title: "All", kind: nil)
                        ForEach(TranscriptRecordKind.allCases) { kind in
                            filterChip(title: kind.label, kind: kind)
                        }
                    }
                }

                HStack(spacing: Theme.Spacing.xs) {
                    Button {
                        coordinator.pickMediaFilesAndFolders()
                    } label: {
                        Label("Audio", systemImage: "folder.badge.plus")
                    }
                    .controlSize(.small)

                    Button {
                        meetingNotetaker.promptImportTranscript()
                    } label: {
                        Label("Transcript", systemImage: "doc.badge.plus")
                    }
                    .controlSize(.small)

                    Button {
                        coordinator.isURLSheetPresented = true
                    } label: {
                        Label("URL", systemImage: "link")
                    }
                    .controlSize(.small)
                }
            }
            .padding(Theme.Spacing.lg)

            Divider()

            if !coordinator.ingest.jobs.isEmpty {
                batchQueueBar
                Divider()
            }

            List(
                coordinator.filteredRecords,
                selection: Binding(
                    get: { coordinator.selectedRecordID },
                    set: { coordinator.selectRecord($0) }
                )
            ) { item in
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: item.kind.symbol)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(item.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                        Text("·")
                        Text(TranscriptTimeFormat.formatClock(item.duration))
                        if !item.actionItems.isEmpty {
                            Text("· \(item.actionItems.count) act")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, Theme.Spacing.xxs)
                .tag(item.id)
                .contextMenu {
                    Button("Regenerate Summary") {
                        coordinator.generateNotes(for: item)
                    }
                    Button("Export Markdown…") {
                        coordinator.export(item, format: .md)
                    }
                    Divider()
                    Button("Delete", role: .destructive) {
                        coordinator.deleteRecord(item)
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in coordinator.handleDroppedURLs([url]) }
                }
            }
            return true
        }
    }

    private func filterChip(title: String, kind: TranscriptRecordKind?) -> some View {
        let active = coordinator.selectedKind == kind
        return Button(title) {
            coordinator.selectedKind = kind
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: active ? .semibold : .regular))
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.xs)
        .background(
            active ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft,
            in: Capsule()
        )
        .foregroundStyle(active ? DashboardPalette.rausch : DashboardPalette.ink)
    }

    private var batchQueueBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(coordinator.ingest.isProcessingBatch ? coordinator.ingest.activeStatusText : "Queue finished")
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
                        Image(systemName: "clock").foregroundStyle(.secondary)
                    case .preparing, .transcribing:
                        ProgressView().controlSize(.mini)
                    case .completed:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed:
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    Text(job.title).font(.caption2).lineLimit(1)
                }
            }
        }
        .padding(Theme.Spacing.md)
        .background(DashboardPalette.rauschSoft)
    }

    // MARK: - Detail

    private func detailPane(record: TranscriptRecord) -> some View {
        VStack(spacing: 0) {
            detailHeader(record: record)
            Divider()

            if coordinator.playback.canPlay {
                audioScrubberBar
                Divider()
            }

            if coordinator.isFindBarVisible {
                findAndReplaceBar(record: record)
                Divider()
            }

            switch coordinator.activeTab {
            case .thoughts:
                thoughtsTab(record: record)
            case .summary:
                summaryTab(record: record)
            case .transcript:
                transcriptTab(record: record)
            case .askAI:
                askAITab(record: record)
            }
        }
        .onAppear {
            editableTitle = record.title
            thoughtsDraft = record.userNotes
        }
        .onChange(of: record.id) { _, _ in
            editableTitle = record.title
            thoughtsDraft = record.userNotes
        }
    }

    private var liveOnlyDetailView: some View {
        VStack(spacing: 0) {
            Picker("", selection: $coordinator.activeTab) {
                Text("My Thoughts").tag(TranscriptStudioCoordinator.StudioTab.thoughts)
                Text("Live Transcript").tag(TranscriptStudioCoordinator.StudioTab.transcript)
            }
            .pickerStyle(.segmented)
            .padding(Theme.Spacing.xl)

            Divider()

            if coordinator.activeTab == .transcript {
                liveTranscriptStreamView
            } else {
                liveThoughtsEditor
            }
        }
    }

    private func detailHeader(record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Button {
                    showSidebar.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.borderless)
                .help("Toggle Notes List")

                TextField("Title", text: $editableTitle, onCommit: {
                    coordinator.updateTitle(editableTitle, for: record)
                })
                .font(.title3.weight(.semibold))
                .textFieldStyle(.plain)

                if coordinator.isBusyProcessing {
                    ProgressView().controlSize(.small)
                }

                Menu {
                    Button("Auto Speakers") { coordinator.rediarize(record, speakerCount: 0) }
                    Divider()
                    ForEach(1...12, id: \.self) { count in
                        Button("\(count) Speaker\(count == 1 ? "" : "s")") {
                            coordinator.rediarize(record, speakerCount: count)
                        }
                    }
                } label: {
                    Label("Speakers", systemImage: "person.2.wave.2")
                }
                .controlSize(.small)
                .disabled(coordinator.isBusyProcessing)

                Button {
                    coordinator.isFindBarVisible.toggle()
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: [.command])
                .controlSize(.small)
                .help("Find & Replace  ⌘F")

                Menu {
                    Button("Copy Markdown Memo") {
                        Paster.copyPlainText(TranscriptExporter.renderMarkdown(record))
                    }
                    Button("Copy Action Items") {
                        let list = record.actionItems.enumerated().map { idx, item in
                            let mark = record.completedActionIndices.contains(idx) ? "x" : " "
                            return "- [\(mark)] \(item)"
                        }.joined(separator: "\n")
                        Paster.copyPlainText(list)
                    }
                    .disabled(record.actionItems.isEmpty)
                    Divider()
                    ForEach(TranscriptExportFormat.allCases) { fmt in
                        Button(fmt.displayName) {
                            coordinator.export(record, format: fmt)
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .controlSize(.small)
            }

            HStack(spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Label(record.kind.label, systemImage: record.kind.symbol)
                    Text("·")
                    Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                    Text("·")
                    Text("\(record.wordCount) words")
                    Text("·")
                    Text(TranscriptTimeFormat.formatClock(record.duration))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Spacer()

                Picker("", selection: $coordinator.activeTab) {
                    ForEach(TranscriptStudioCoordinator.StudioTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.lg)
    }

    private var audioScrubberBar: some View {
        HStack(spacing: Theme.Spacing.lg) {
            Button {
                coordinator.playback.togglePlayPause()
            } label: {
                Image(systemName: coordinator.playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button { coordinator.playback.skip(by: -10) } label: {
                Image(systemName: "gobackward.10")
            }
            .buttonStyle(.borderless)

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.currentTime))
                .font(.caption.monospacedDigit())

            Slider(
                value: Binding(
                    get: { coordinator.playback.currentTime },
                    set: { coordinator.playback.seek(to: $0) }
                ),
                in: 0...max(0.1, coordinator.playback.duration)
            )

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.duration))
                .font(.caption.monospacedDigit())

            Button { coordinator.playback.skip(by: 10) } label: {
                Image(systemName: "goforward.10")
            }
            .buttonStyle(.borderless)

            Button(String(format: "%.2gx", coordinator.playback.rate)) {
                coordinator.playback.cycleRate()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.sm)
        .background(DashboardPalette.surfaceSoft)
    }

    private func findAndReplaceBar(record: TranscriptRecord) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            TextField("Find…", text: $coordinator.findQuery)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
            TextField("Replace with…", text: $coordinator.replaceQuery)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
            Toggle("Aa", isOn: $coordinator.findCaseSensitive)
                .toggleStyle(.button)
                .controlSize(.small)
            Button("Replace All") {
                coordinator.replaceAllOccurrences(in: record)
            }
            .controlSize(.small)
            if coordinator.undoManager.canUndo {
                Button("Undo") { coordinator.undoManager.undo() }
                    .controlSize(.small)
            }
            Spacer()
            Button { coordinator.isFindBarVisible = false } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.sm)
        .background(DashboardPalette.surfaceSoft)
    }

    // MARK: - My Thoughts Tab

    private func thoughtsTab(record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            if meetingNotetaker.isRecording {
                liveThoughtsEditor
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text("My Thoughts")
                            .font(.headline)
                        Text("Jot rough bullets or key takeaways. AI preserves your notes and blends them with the transcript.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Enhance Notes with AI") {
                        coordinator.updateUserNotes(thoughtsDraft, for: record)
                        coordinator.generateNotes(for: record)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DashboardPalette.rausch)
                    .controlSize(.small)
                    .disabled(coordinator.isBusyProcessing)
                }

                TextEditor(text: $thoughtsDraft)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(Theme.Spacing.lg)
                    .background(
                        DashboardPalette.surfaceCard,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card)
                            .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                    )
                    .onChange(of: thoughtsDraft) { _, updated in
                        coordinator.updateUserNotes(updated, for: record)
                    }
            }
        }
        .padding(Theme.Spacing.xl)
    }

    private var liveThoughtsEditor: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("Live Meeting Scratchpad")
                .font(.headline)
            Text("Type rough cues while the call runs—they automatically guide your AI summary when recording stops.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $meetingNotetaker.liveUserNotes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(Theme.Spacing.lg)
                .background(
                    DashboardPalette.surfaceCard,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                )
        }
        .padding(Theme.Spacing.xl)
    }

    // MARK: - Summary Tab

    private func summaryTab(record: TranscriptRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                if !coordinator.hasAnyAIProvider {
                    NoAIProvidersBanner(
                        onManageProviders: onManageProviders,
                        onOpenAISettings: { navigation.select(.ai) },
                        useFallbacks: Binding(
                            get: { settings.notetakerUseFallbackProviders },
                            set: { settings.notetakerUseFallbackProviders = $0 }
                        )
                    )
                } else if let errorMsg = coordinator.aiErrorMessage ?? meetingNotetaker.lastAIError {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorMsg)
                            .font(.caption)
                        Spacer()
                        Button("AI Settings") { navigation.select(.ai) }
                            .controlSize(.small)
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.lg)
                }

                summaryControlsBar(record: record)

                if !record.summary.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        Text("Summary")
                            .font(.headline)
                        Text(record.summary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if !record.actionItems.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        HStack {
                            Text("Action Items")
                                .font(.headline)
                            Spacer()
                            Button("Copy Open") {
                                let open = record.actionItems.enumerated()
                                    .filter { !record.completedActionIndices.contains($0.offset) }
                                    .map { "- [ ] \($0.element)" }
                                    .joined(separator: "\n")
                                Paster.copyPlainText(open)
                            }
                            .controlSize(.mini)
                        }

                        ForEach(Array(record.actionItems.enumerated()), id: \.offset) { idx, item in
                            let done = record.completedActionIndices.contains(idx)
                            Button {
                                coordinator.toggleActionItem(at: idx, in: record)
                            } label: {
                                HStack(alignment: .top, spacing: Theme.Spacing.md) {
                                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(done ? DashboardPalette.liveGreen : .secondary)
                                    Text(item)
                                        .strikethrough(done)
                                        .foregroundStyle(done ? .secondary : .primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if !record.decisions.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        Text("Key Decisions")
                            .font(.headline)
                        ForEach(record.decisions, id: \.self) { decision in
                            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                                Image(systemName: "checkmark.seal")
                                    .foregroundStyle(DashboardPalette.rausch)
                                Text(decision)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if !record.openQuestions.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        Text("Open Questions")
                            .font(.headline)
                        ForEach(record.openQuestions, id: \.self) { question in
                            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(DashboardPalette.rawAmber)
                                Text(question)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if let draft = coordinator.followUpDraft {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        HStack {
                            Text("Follow-Up Draft")
                                .font(.headline)
                            if let provider = coordinator.followUpProviderLabel {
                                Text("via \(provider)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Copy") {
                                Paster.copyPlainText(draft)
                            }
                            .controlSize(.small)
                        }
                        Text(draft)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if record.summary.isEmpty && record.actionItems.isEmpty && record.decisions.isEmpty {
                    Text("Click \"Generate Summary\" to synthesize takeaways, decisions, and action items.")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
            }
            .padding(Theme.Spacing.xl)
        }
    }

    private func summaryControlsBar(record: TranscriptRecord) -> some View {
        @Bindable var settings = settings
        return HStack(spacing: Theme.Spacing.md) {
            Menu {
                ForEach(meetingNotetaker.templateStore.allTemplates) { template in
                    Button {
                        coordinator.generateNotes(for: record, templateID: template.id)
                    } label: {
                        Label(template.name, systemImage: template.icon)
                    }
                }
            } label: {
                let activeTemplate = meetingNotetaker.templateStore.template(
                    id: record.templateID ?? settings.notetakerDefaultTemplateID
                )
                Label(activeTemplate.name, systemImage: activeTemplate.icon)
            }
            .controlSize(.small)
            .disabled(coordinator.isBusyProcessing)

            Picker("", selection: $settings.notetakerAutonomy) {
                ForEach(MeetingAIAutonomy.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 170)

            Spacer()

            Menu {
                ForEach(NotetakerAIService.FollowUpFormat.allCases) { format in
                    Button(format.rawValue) {
                        coordinator.draftFollowUp(for: record, format: format)
                    }
                }
            } label: {
                Label("Draft Follow-Up", systemImage: "paperplane")
            }
            .controlSize(.small)
            .disabled(coordinator.isDraftingFollowUp || !coordinator.hasAnyAIProvider)

            Button(record.summary.isEmpty ? "Generate Summary" : "Regenerate") {
                coordinator.generateNotes(for: record)
            }
            .buttonStyle(.borderedProminent)
            .tint(DashboardPalette.rausch)
            .controlSize(.small)
            .disabled(coordinator.isBusyProcessing)
        }
    }

    // MARK: - Transcript Tab

    private func transcriptTab(record: TranscriptRecord) -> some View {
        Group {
            if meetingNotetaker.isRecording {
                liveTranscriptStreamView
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        ForEach(record.segments) { segment in
                            let isActive = coordinator.playback.isPlaying
                                && coordinator.playback.currentTime >= segment.start
                                && coordinator.playback.currentTime <= max(segment.end, segment.start + 0.5)

                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                HStack(spacing: Theme.Spacing.md) {
                                    Button(TranscriptTimeFormat.formatClock(segment.start)) {
                                        coordinator.playback.seek(to: segment.start, autoPlay: true)
                                    }
                                    .font(.caption.monospacedDigit())
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(isActive ? DashboardPalette.rausch : .secondary)

                                    if !segment.speaker.isEmpty {
                                        Button(segment.speaker) {
                                            renamingSpeaker = segment.speaker
                                            speakerNewName = segment.speaker
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, Theme.Spacing.md)
                                        .padding(.vertical, Theme.Spacing.xxs)
                                        .background(DashboardPalette.rauschSoft, in: Capsule())
                                        .buttonStyle(.plain)
                                        .help("Click to rename speaker across this transcript")
                                    }

                                    Spacer()
                                    Button {
                                        Paster.copyPlainText(segment.text)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                }

                                if !segment.words.isEmpty && coordinator.playback.canPlay {
                                    NotetakerFlowWordView(
                                        words: segment.words,
                                        currentTime: coordinator.playback.currentTime
                                    ) { word in
                                        coordinator.playback.seek(to: word.start, autoPlay: true)
                                    }
                                } else {
                                    Text(segment.text)
                                        .font(.body)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(Theme.Spacing.lg)
                            .background(
                                isActive ? DashboardPalette.rauschSoft : DashboardPalette.surfaceCard,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.card)
                                    .strokeBorder(
                                        isActive ? DashboardPalette.rauschGlowStroke : DashboardPalette.hairline,
                                        lineWidth: Theme.Size.hairline
                                    )
                            )
                        }
                    }
                    .padding(Theme.Spacing.xl)
                }
            }
        }
    }

    private var liveTranscriptStreamView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.md) {
                if meetingNotetaker.liveSegments.isEmpty {
                    Text("Listening… Live transcript turns appear here every few seconds.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(meetingNotetaker.liveSegments) { seg in
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            HStack(spacing: Theme.Spacing.md) {
                                Text(TranscriptTimeFormat.formatClock(seg.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if !seg.speaker.isEmpty {
                                    Text(seg.speaker)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, Theme.Spacing.sm)
                                        .padding(.vertical, Theme.Spacing.xxs)
                                        .background(DashboardPalette.rauschSoft, in: Capsule())
                                }
                            }
                            Text(seg.text)
                                .textSelection(.enabled)
                        }
                        .dashboardSurfaceCard(padding: Theme.Spacing.lg)
                    }
                }
            }
            .padding(Theme.Spacing.xl)
        }
    }

    // MARK: - Ask AI Tab

    private func askAITab(record: TranscriptRecord) -> some View {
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

                    let history = coordinator.qaHistories[record.id] ?? []
                    if history.isEmpty {
                        FlowPromptChips(
                            prompts: [
                                "Summarize key points",
                                "List all action items & owners",
                                "What were the open questions?",
                                "What decisions were made?"
                            ]
                        ) { prompt in
                            coordinator.askQuestion(prompt, for: record)
                        }
                    }

                    ForEach(history) { msg in
                        VStack(alignment: msg.isUser ? .trailing : .leading, spacing: Theme.Spacing.xs) {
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

                            if !msg.isUser {
                                let stamps = Self.extractTimestamps(from: msg.text)
                                if !stamps.isEmpty || msg.providerLabel != nil {
                                    HStack(spacing: Theme.Spacing.sm) {
                                        ForEach(stamps, id: \.self) { stamp in
                                            Button {
                                                coordinator.jumpToTimestamp(stamp, in: record)
                                            } label: {
                                                Label(stamp, systemImage: "play.circle")
                                                    .font(.caption2.monospacedDigit())
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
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

                    if coordinator.isAnsweringQuestion {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(Theme.Spacing.xl)
            }
            Divider()
            HStack(spacing: Theme.Spacing.md) {
                TextField("Ask anything about this meeting…", text: $questionInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let q = questionInput
                        questionInput = ""
                        coordinator.askQuestion(q, for: record)
                    }
                Button("Ask") {
                    let q = questionInput
                    questionInput = ""
                    coordinator.askQuestion(q, for: record)
                }
                .buttonStyle(.borderedProminent)
                .tint(DashboardPalette.rausch)
                .disabled(
                    questionInput.trimmingCharacters(in: .whitespaces).isEmpty
                        || coordinator.isAnsweringQuestion
                        || !coordinator.hasAnyAIProvider
                )
            }
            .padding(Theme.Spacing.lg)
        }
    }

    private var emptyDetailView: some View {
        VStack(spacing: Theme.Spacing.xl) {
            Image(systemName: "captions.bubble")
                .font(.system(size: 38))
                .foregroundStyle(.secondary)
            Text("No Meeting Note Selected")
                .font(.headline)
            Text(
                """
                Record a meeting, drop audio/video files here, import Otter/Granola transcripts, \
                or transcribe a YouTube / Apple Podcasts link.
                """
            )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: Theme.Spacing.lg) {
                Button("Record Meeting") { meetingNotetaker.startRecording() }
                    .buttonStyle(.borderedProminent)
                    .tint(DashboardPalette.rausch)
                Button("Import Transcript") { meetingNotetaker.promptImportTranscript() }
                Button("Import URL / Podcast") { coordinator.isURLSheetPresented = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func extractTimestamps(from text: String) -> [String] {
        guard let regex = timestampRegex else { return [] }
        var seen = Set<String>()
        var result = [String]()
        for match in text.matches(of: regex) {
            guard match.output.count > 1, let sub = match.output[1].substring else { continue }
            let value = String(sub)
            if seen.insert(value).inserted {
                result.append(value)
                if result.count >= 6 { break }
            }
        }
        return result
    }
}

private struct NotetakerFlowWordView: View {
    let words: [TranscriptWord]
    let currentTime: TimeInterval
    let onTap: (TranscriptWord) -> Void

    var body: some View {
        NotetakerWordWrapLayout(spacing: 4) {
            ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                let highlighted = currentTime >= word.start && currentTime <= max(word.end, word.start + 0.15)
                Button {
                    onTap(word)
                } label: {
                    Text(word.text)
                        .font(.body)
                        .padding(.horizontal, 2)
                        .background(
                            highlighted ? DashboardPalette.rauschSoft : Color.clear,
                            in: RoundedRectangle(cornerRadius: 3)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct NotetakerWordWrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 520
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
