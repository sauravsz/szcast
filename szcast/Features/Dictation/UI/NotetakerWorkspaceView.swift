import SwiftUI
import UniformTypeIdentifiers

// MARK: - Flow Browser List & Empty State

struct NotetakerBrowserListView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    let isImportsTab: Bool
    let onStartNotetaker: () -> Void

    @State private var showImportPopover = false
    @State private var isDropTargeted = false

    private var groupedSections: [(label: String, items: [TranscriptRecord])] {
        let records = coordinator.filteredRecords
        guard !records.isEmpty else { return [] }
        let cal = Calendar.current
        var today = [TranscriptRecord]()
        var yesterday = [TranscriptRecord]()
        var earlier = [TranscriptRecord]()

        for rec in records {
            if cal.isDateInToday(rec.createdAt) {
                today.append(rec)
            } else if cal.isDateInYesterday(rec.createdAt) {
                yesterday.append(rec)
            } else {
                earlier.append(rec)
            }
        }
        var result = [(String, [TranscriptRecord])]()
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
                                Text(group.label)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DashboardPalette.muted)
                                    .padding(.horizontal, Theme.Spacing.xs)

                                ForEach(group.items) { item in
                                    FlowMeetingNoteRow(
                                        item: item,
                                        onOpen: { coordinator.selectRecord(item.id) },
                                        onRegenerate: { coordinator.generateNotes(for: item) },
                                        onExportMarkdown: { coordinator.export(item, format: .md) },
                                        onDelete: { coordinator.deleteRecord(item) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xxl)
                    .padding(.vertical, Theme.Spacing.xl)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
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
    }

    private var importsToolbar: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button {
                coordinator.pickMediaFilesAndFolders()
            } label: {
                Label("Audio / Video Files…", systemImage: "folder.badge.plus")
            }
            .controlSize(.small)

            Button {
                meetingNotetaker.promptImportTranscript()
            } label: {
                Label("Transcript File…", systemImage: "doc.badge.plus")
            }
            .controlSize(.small)

            Button {
                coordinator.isURLSheetPresented = true
            } label: {
                Label("YouTube / Podcast URL…", systemImage: "link")
            }
            .controlSize(.small)

            Spacer()

            Text("Drop files anywhere")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.md)
    }

    @ViewBuilder
    private var emptyBrowserState: some View {
        if !coordinator.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: Theme.Spacing.md) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(DashboardPalette.muted)
                Text("No matching meeting notes")
                    .font(.system(size: 15, weight: .semibold))
                Button("Clear search") {
                    coordinator.searchQuery = ""
                    coordinator.isSearchExpanded = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: Theme.Spacing.lg) {
                FlowEmptyCardArtwork()
                    .padding(.bottom, Theme.Spacing.xs)

                VStack(spacing: Theme.Spacing.xs) {
                    Text(isImportsTab ? "No imported media yet" : "No meeting notes")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        isImportsTab
                            ? "Drop audio, video, or transcripts here — or import a YouTube or podcast URL"
                            : "Pick up where you left off - record a call or import from other tools"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(DashboardPalette.muted)
                    .multilineTextAlignment(.center)
                }

                Button {
                    showImportPopover.toggle()
                } label: {
                    Text("Import meetings")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DashboardPalette.ink)
                        .padding(.horizontal, Theme.Spacing.lg)
                        .padding(.vertical, 7)
                        .background(DashboardPalette.surfaceSoft, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(DashboardPalette.hairlineHover, lineWidth: Theme.Size.hairline)
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, Theme.Spacing.xs)
                .popover(isPresented: $showImportPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        importMenuButton(
                            title: "Import Transcript (MD, SRT, TXT)",
                            icon: "doc.badge.plus"
                        ) {
                            showImportPopover = false
                            meetingNotetaker.promptImportTranscript()
                        }
                        importMenuButton(
                            title: "Import Audio or Video Files…",
                            icon: "waveform.badge.plus"
                        ) {
                            showImportPopover = false
                            coordinator.pickMediaFilesAndFolders()
                        }
                        importMenuButton(
                            title: "Transcribe YouTube or Podcast URL…",
                            icon: "link"
                        ) {
                            showImportPopover = false
                            coordinator.isURLSheetPresented = true
                        }
                        Divider().padding(.vertical, 2)
                        importMenuButton(
                            title: "Start New Meeting Recording",
                            icon: "record.circle"
                        ) {
                            showImportPopover = false
                            onStartNotetaker()
                        }
                    }
                    .padding(Theme.Spacing.md)
                    .frame(width: 280)
                }
            }
            .padding(Theme.Spacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func importMenuButton(
        title: LocalizedStringKey, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5))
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
                        Image(systemName: "clock").foregroundStyle(.secondary)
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

private struct FlowEmptyCardArtwork: View {
    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Product Meeting")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.82))

                HStack(spacing: 6) {
                    Text("My thoughts")
                        .foregroundStyle(Color.black.opacity(0.45))
                    Label("Transcript", systemImage: "circle.fill")
                        .foregroundStyle(Color.black.opacity(0.75))
                    Label("Summary", systemImage: "sparkle")
                        .foregroundStyle(Color.black.opacity(0.45))
                }
                .font(.system(size: 6.2, weight: .medium))

                Divider().opacity(0.25)

                miniLine(speaker: "Alex", text: "Can everyone see the roadmap updates?")
                miniLine(speaker: "Maya", text: "Yes, syncing the release checklist right after.")
            }
            .padding(10)
            .frame(width: 148, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [Color(white: 0.93), Color(white: 0.87)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
            .offset(x: -54)

            HStack(spacing: 6) {
                participantTile(
                    name: "Maya",
                    symbol: "person.crop.circle.fill",
                    tint: Color(red: 0.56, green: 0.44, blue: 0.36)
                )
                participantTile(
                    name: "Alex",
                    symbol: "person.crop.circle.fill",
                    tint: Color(red: 0.34, green: 0.43, blue: 0.54)
                )
            }
            .offset(x: 42, y: 8)
        }
        .frame(width: 240, height: 84)
    }

    private func miniLine(speaker: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(speaker)
                .font(.system(size: 5.5, weight: .medium))
                .foregroundStyle(Color.black.opacity(0.45))
            Text(text)
                .font(.system(size: 5.8))
                .foregroundStyle(Color.black.opacity(0.78))
                .lineLimit(1)
        }
    }

    private func participantTile(name: String, symbol: String, tint: Color) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(tint.gradient)
                .frame(width: 44, height: 42)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: 20))
                        .foregroundStyle(Color.white.opacity(0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                )
            Text(name)
                .font(.system(size: 5.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.55), in: Capsule())
                .padding(3)
        }
        .shadow(color: Color.black.opacity(0.25), radius: 6, y: 2)
    }
}

private struct FlowMeetingNoteRow: View {
    let item: TranscriptRecord
    let onOpen: () -> Void
    let onRegenerate: () -> Void
    let onExportMarkdown: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: Theme.Spacing.lg) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(DashboardPalette.surfaceSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: item.kind.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(DashboardPalette.body)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)
                        if !item.actionItems.isEmpty {
                            Text("\(item.actionItems.count) actions")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DashboardPalette.rauschSoft, in: Capsule())
                                .foregroundStyle(DashboardPalette.rausch)
                        }
                    }

                    let preview = (item.summary.isEmpty ? item.text : item.summary)
                        .replacingOccurrences(of: "\n", with: " ")
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: Theme.Spacing.md)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                    Text(TranscriptTimeFormat.formatClock(item.duration))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(DashboardPalette.muted)
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DashboardPalette.muted)
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.vertical, Theme.Spacing.md)
            .background(
                isHovered ? DashboardPalette.surfaceSoft : DashboardPalette.surfaceCard,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Spacing.xl) {
                liveTabButton("My Thoughts", tab: .thoughts)
                liveTabButton("Live Transcript", tab: .transcript)
                Spacer()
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

    private func liveTabButton(_ title: String, tab: TranscriptStudioCoordinator.StudioTab) -> some View {
        let active = coordinator.activeTab == tab || (coordinator.activeTab != .transcript && tab == .thoughts)
        return Button {
            coordinator.activeTab = tab
        } label: {
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? DashboardPalette.ink : DashboardPalette.muted)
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
            Text("Live Meeting Scratchpad")
                .font(.headline)
            Text("Type rough cues while the call runs — they guide your AI summary when recording stops.")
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
        .padding(Theme.Spacing.xxl)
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
            .padding(Theme.Spacing.xxl)
        }
    }
}

// MARK: - Full-Width Meeting Note Detail Workspace

struct NotetakerDetailWorkspaceView: View {
    @Bindable var coordinator: TranscriptStudioCoordinator
    @Bindable var meetingNotetaker: MeetingNotetakerCoordinator
    let record: TranscriptRecord
    @Binding var renamingSpeaker: String?
    @Binding var speakerNewName: String
    let onManageProviders: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var editableTitle = ""
    @State private var thoughtsDraft = ""
    @State private var questionInput = ""

    private static let timestampRegex = try? Regex(#"\[(\d{1,2}:\d{2}(?::\d{2})?)\]"#)

    var body: some View {
        VStack(spacing: 0) {
            detailHeader
            Divider()

            if coordinator.playback.canPlay {
                audioScrubberBar
                Divider()
            }

            if coordinator.isFindBarVisible {
                findAndReplaceBar
                Divider()
            }

            switch coordinator.activeTab {
            case .thoughts:
                thoughtsTab
            case .summary:
                summaryTab
            case .transcript:
                transcriptTab
            case .askAI:
                askAITab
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

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                TextField("Title", text: $editableTitle, onCommit: {
                    coordinator.updateTitle(editableTitle, for: record)
                })
                .accessibilityLabel("Title")
                .font(.title3.weight(.semibold))
                .textFieldStyle(.plain)

                if coordinator.isBusyProcessing {
                    ProgressView().controlSize(.small)
                }

                Menu {
                    Button("Auto Speakers") { coordinator.rediarize(record, speakerCount: 0) }
                    Divider()
                    ForEach(1...12, id: \.self) { count in
                        Button("\(count) Speakers") {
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
                    Divider()
                    Button("Delete Note", role: .destructive) {
                        coordinator.deleteRecord(record)
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .controlSize(.small)
            }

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

            HStack(spacing: Theme.Spacing.xl) {
                ForEach(TranscriptStudioCoordinator.StudioTab.allCases) { tab in
                    let active = coordinator.activeTab == tab
                    Button {
                        coordinator.activeTab = tab
                    } label: {
                        VStack(spacing: 6) {
                            Text(tab.title)
                                .font(.system(size: 13, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? DashboardPalette.ink : DashboardPalette.muted)
                            Rectangle()
                                .fill(active ? DashboardPalette.ink : Color.clear)
                                .frame(height: 2)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.top, Theme.Spacing.xs)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.top, Theme.Spacing.lg)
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
            .accessibilityLabel(coordinator.playback.isPlaying ? String(localized: "Pause") : String(localized: "Play"))

            Button { coordinator.playback.skip(by: -10) } label: {
                Image(systemName: "gobackward.10")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "Skip back 10 seconds"))

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.currentTime))
                .font(.caption.monospacedDigit())

            Slider(
                value: Binding(
                    get: { coordinator.playback.currentTime },
                    set: { coordinator.playback.seek(to: $0) }
                ),
                in: 0...max(0.1, coordinator.playback.duration)
            )
            .accessibilityLabel(String(localized: "Playback position"))

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.duration))
                .font(.caption.monospacedDigit())

            Button { coordinator.playback.skip(by: 10) } label: {
                Image(systemName: "goforward.10")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "Skip forward 10 seconds"))

            Button(String(format: "%.2gx", coordinator.playback.rate)) {
                coordinator.playback.cycleRate()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.sm)
        .background(DashboardPalette.surfaceSoft)
    }

    private var findAndReplaceBar: some View {
        HStack(spacing: Theme.Spacing.md) {
            TextField("Find…", text: $coordinator.findQuery)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Find…")
                .frame(maxWidth: 160)
            TextField("Replace with…", text: $coordinator.replaceQuery)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Replace with…")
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
            .accessibilityLabel(String(localized: "Close find bar"))
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.vertical, Theme.Spacing.sm)
        .background(DashboardPalette.surfaceSoft)
    }

    // MARK: - My Thoughts Tab

    private var thoughtsTab: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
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
        .padding(Theme.Spacing.xxl)
    }

    // MARK: - Summary Tab

    private var summaryTab: some View {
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
                            .foregroundStyle(DashboardPalette.rawAmber)
                        Text(errorMsg)
                            .font(.caption)
                        Spacer()
                        Button("Configure Providers…", action: onManageProviders)
                            .controlSize(.small)
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.lg)
                }

                summaryControlsBar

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
            .padding(Theme.Spacing.xxl)
        }
    }

    private var summaryControlsBar: some View {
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
            .accessibilityLabel(String(localized: "Summary synthesis style"))
            .controlSize(.small)
            .frame(maxWidth: 170)

            Spacer()

            Menu {
                ForEach(NotetakerAIService.FollowUpFormat.allCases) { format in
                    Button(format.title) {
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

    private var transcriptTab: some View {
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
                            .accessibilityLabel(String(localized: "Copy segment text"))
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
            .padding(Theme.Spacing.xxl)
        }
    }

    // MARK: - Ask AI Tab

    private var askAITab: some View {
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
                .padding(Theme.Spacing.xxl)
            }
            Divider()
            HStack(spacing: Theme.Spacing.md) {
                TextField("Ask anything about this meeting…", text: $questionInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Ask anything about this meeting…")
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
            .padding(Theme.Spacing.xl)
        }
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
