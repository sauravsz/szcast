import SwiftUI
import UniformTypeIdentifiers

// MARK: - Meeting Note Detail Workspace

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
    @State private var previewThoughts = false
    @State private var transcriptFilter = ""
    @State private var questionInput = ""
    @State private var showDeleteConfirm = false
    @State private var copiedFeedback: String?
    @FocusState private var titleFocused: Bool

    private static let playbackRates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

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
            transcriptFilter = ""
        }
        .onChange(of: record.title) { _, updated in
            if !titleFocused { editableTitle = updated }
        }
        .onChange(of: titleFocused) { _, focused in
            if !focused { commitTitleIfChanged() }
        }
        .confirmationDialog(
            "Delete this meeting note?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                coordinator.deleteRecord(record)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the transcript, summary, and saved audio for \"\(record.title)\".")
        }
    }

    private func commitTitleIfChanged() {
        let trimmed = editableTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            editableTitle = record.title
            return
        }
        if trimmed != record.title {
            coordinator.updateTitle(trimmed, for: record)
        }
    }

    private func flashCopied(_ label: String) {
        copiedFeedback = label
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedFeedback == label { copiedFeedback = nil }
        }
    }

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.md) {
                TextField("Untitled Meeting", text: $editableTitle, onCommit: {
                    commitTitleIfChanged()
                })
                .focused($titleFocused)
                .accessibilityLabel("Title")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DashboardPalette.ink)
                .textFieldStyle(.plain)

                if let copiedFeedback {
                    Label(copiedFeedback, systemImage: "checkmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.liveGreen)
                        .transition(.opacity)
                }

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

                Button { coordinator.isFindBarVisible.toggle() } label: {
                    Image(systemName: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: [.command])
                .controlSize(.small)
                .help("Find & Replace (Cmd+F)")
                .accessibilityLabel(String(localized: "Find and replace"))

                Menu {
                    Button("Copy Markdown Memo") {
                        Paster.copyPlainText(TranscriptExporter.renderMarkdown(record))
                        flashCopied(String(localized: "Copied Markdown"))
                    }
                    Button("Copy Rich Text") {
                        NotetakerClipboard.copyRichText(markdown: TranscriptExporter.renderMarkdown(record))
                        flashCopied(String(localized: "Copied Rich Text"))
                    }
                    Button("Copy Action Items") {
                        let list = record.actionItems.enumerated().map { idx, item in
                            let mark = record.completedActionIndices.contains(idx) ? "x" : " "
                            return "- [\(mark)] \(item)"
                        }.joined(separator: "\n")
                        Paster.copyPlainText(list)
                        flashCopied(String(localized: "Copied Actions"))
                    }
                    .disabled(record.actionItems.isEmpty)
                    Divider()
                    ForEach(TranscriptExportFormat.allCases) { fmt in
                        Button(fmt.displayName) { coordinator.export(record, format: fmt) }
                    }
                    Divider()
                    Button("Delete Note", role: .destructive) { showDeleteConfirm = true }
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
                    .monospacedDigit()
                Text("·")
                Text(TranscriptTimeFormat.formatClock(record.duration))
                    .monospacedDigit()
                if !record.speakerNames.isEmpty {
                    Text("·")
                    Text(record.speakerNames.count == 1
                        ? "1 speaker"
                        : "\(record.speakerNames.count) speakers")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(DashboardPalette.muted)

            HStack(spacing: Theme.Spacing.xl) {
                ForEach(TranscriptStudioCoordinator.StudioTab.allCases) { tab in
                    detailTabButton(tab)
                }
                Spacer()
            }
            .padding(.top, Theme.Spacing.xs)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.top, Theme.Spacing.lg)
    }

    private func detailTabButton(_ tab: TranscriptStudioCoordinator.StudioTab) -> some View {
        let active = coordinator.activeTab == tab
        let badge: Int? = {
            switch tab {
            case .thoughts: return nil
            case .summary:
                let open = max(0, record.actionItems.count - record.completedActionIndices.count)
                return open > 0 ? open : nil
            case .transcript:
                return record.segments.isEmpty ? nil : record.segments.count
            case .askAI:
                let count = coordinator.qaHistories[record.id]?.count ?? 0
                return count > 0 ? count : nil
            }
        }()
        return Button { coordinator.activeTab = tab } label: {
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    Text(tab.title)
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? DashboardPalette.ink : DashboardPalette.muted)
                    if let badge {
                        Text("\(badge)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                active ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft,
                                in: Capsule()
                            )
                            .foregroundStyle(active ? DashboardPalette.rausch : DashboardPalette.muted)
                    }
                }
                Rectangle()
                    .fill(active ? DashboardPalette.rausch : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private var audioScrubberBar: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button { coordinator.playback.togglePlayPause() } label: {
                Image(systemName: coordinator.playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DashboardPalette.onAccent)
                    .frame(width: 26, height: 26)
                    .background(DashboardPalette.rausch, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                coordinator.playback.isPlaying ? String(localized: "Pause") : String(localized: "Play")
            )

            Button { coordinator.playback.skip(by: -10) } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 13))
                    .foregroundStyle(DashboardPalette.body)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Skip back 10 seconds"))

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.currentTime))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(DashboardPalette.body)
                .frame(minWidth: 38, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { coordinator.playback.currentTime },
                    set: { position in coordinator.playback.seek(to: position) }
                ),
                in: 0...max(0.1, coordinator.playback.duration)
            )
            .tint(DashboardPalette.rausch)
            .controlSize(.small)
            .accessibilityLabel(String(localized: "Playback position"))

            Text(TranscriptTimeFormat.formatClock(coordinator.playback.duration))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(DashboardPalette.muted)
                .frame(minWidth: 38, alignment: .leading)

            Button { coordinator.playback.skip(by: 10) } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 13))
                    .foregroundStyle(DashboardPalette.body)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Skip forward 10 seconds"))

            Menu {
                ForEach(Self.playbackRates, id: \.self) { rate in
                    Button {
                        coordinator.playback.rate = rate
                    } label: {
                        HStack {
                            Text(String(format: "%.2gx", rate))
                            if abs(coordinator.playback.rate - rate) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(String(format: "%.2gx", coordinator.playback.rate))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DashboardPalette.surfaceStrong, in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(String(localized: "Playback speed"))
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
            Button("Replace All") { coordinator.replaceAllOccurrences(in: record) }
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
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("My Thoughts")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Jot cues and priorities. AI blends them with the transcript.")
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
                .frame(width: 128)

                Button {
                    coordinator.updateUserNotes(thoughtsDraft, for: record)
                    coordinator.generateNotes(for: record)
                } label: {
                    Label("Enhance with AI", systemImage: "sparkles")
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(coordinator.isBusyProcessing)
            }

            ZStack(alignment: .topLeading) {
                if previewThoughts {
                    ScrollView {
                        if thoughtsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Nothing to preview yet. Switch to Edit to add notes.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(DashboardPalette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            NotetakerMarkdownView(
                                markdown: thoughtsDraft,
                                style: .summary,
                                onTimestampTap: { stamp in
                                    coordinator.jumpToTimestamp(stamp, in: record)
                                }
                            )
                        }
                    }
                    .padding(Theme.Spacing.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    TextEditor(text: $thoughtsDraft)
                        .font(.system(size: 13.5))
                        .lineSpacing(3.5)
                        .scrollContentBackground(.hidden)
                        .padding(Theme.Spacing.lg)
                        .onChange(of: thoughtsDraft) { _, updated in
                            coordinator.updateUserNotes(updated, for: record)
                        }
                    if thoughtsDraft.isEmpty {
                        Text("Write bullets, questions, or decisions to anchor the summary…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(DashboardPalette.muted.opacity(0.65))
                            .padding(.horizontal, Theme.Spacing.lg + 5)
                            .padding(.vertical, Theme.Spacing.lg + 1)
                            .allowsHitTesting(false)
                    }
                }
            }
            .background(
                DashboardPalette.surfaceCard,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
            )

            HStack {
                Text("Supports Markdown headings, bold, lists, and [MM:SS] timestamps")
                    .font(.system(size: 11))
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text("\(NotetakerMarkdownParser.wordCount(thoughtsDraft)) words")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .frame(maxWidth: 860, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.xxl)
    }

    // MARK: - Summary Tab

    private var summaryTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                if !coordinator.hasAnyAIProvider {
                    NoAIProvidersBanner(
                        onManageProviders: onManageProviders,
                        onOpenAISettings: { navigation.select(.dictationAndAI, revealing: .section(.aiAI)) }
                    )
                } else if let errorMsg = coordinator.aiErrorMessage ?? meetingNotetaker.lastAIError {
                    HStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DashboardPalette.rawAmber)
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.body)
                        Spacer()
                        Button("Retry") { coordinator.generateNotes(for: record) }
                            .buttonStyle(.brandSecondary(compact: true))
                        Button("Providers…", action: onManageProviders)
                            .buttonStyle(.brandSecondary(compact: true))
                    }
                    .dashboardSurfaceCard(
                        padding: Theme.Spacing.lg,
                        stroke: DashboardPalette.rawAmber.opacity(0.35)
                    )
                }

                summaryControlsBar

                if coordinator.isBusyProcessing {
                    HStack(spacing: Theme.Spacing.md) {
                        ProgressView().controlSize(.small)
                        Text("Generating structured notes…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(DashboardPalette.body)
                        Spacer()
                    }
                    .dashboardSurfaceCard(
                        padding: Theme.Spacing.lg,
                        background: DashboardPalette.rauschSoft,
                        stroke: DashboardPalette.rauschGlowStroke
                    )
                }

                if !record.summary.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        HStack {
                            Label("Summary", systemImage: "doc.text")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                            Spacer()
                            Menu {
                                Button("Copy Markdown") {
                                    Paster.copyPlainText(
                                        NotetakerMarkdownParser.normalizeForDisplay(record.summary)
                                    )
                                    flashCopied(String(localized: "Copied Summary"))
                                }
                                Button("Copy Rich Text") {
                                    NotetakerClipboard.copyRichText(markdown: record.summary)
                                    flashCopied(String(localized: "Copied Rich Text"))
                                }
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("Copy summary")
                            .accessibilityLabel(String(localized: "Copy summary"))
                        }

                        NotetakerMarkdownView(
                            markdown: record.summary,
                            style: .summary,
                            onTimestampTap: { stamp in
                                coordinator.jumpToTimestamp(stamp, in: record)
                            }
                        )
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if !record.actionItems.isEmpty {
                    actionItemsCard
                }

                if !record.decisions.isEmpty {
                    structuredBulletCard(
                        title: "Key Decisions",
                        icon: "checkmark.seal.fill",
                        iconColor: DashboardPalette.rausch,
                        items: record.decisions
                    )
                }

                if !record.openQuestions.isEmpty {
                    structuredBulletCard(
                        title: "Open Questions",
                        icon: "questionmark.circle",
                        iconColor: DashboardPalette.rawAmber,
                        items: record.openQuestions
                    )
                }

                if let draft = coordinator.followUpDraft {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        HStack(spacing: Theme.Spacing.sm) {
                            Label("Follow-Up Draft", systemImage: "paperplane.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                            if let provider = coordinator.followUpProviderLabel {
                                Text("via \(provider)")
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            Spacer()
                            Button("Copy Markdown") {
                                Paster.copyPlainText(draft)
                                flashCopied(String(localized: "Copied Draft"))
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            Button("Copy Rich Text") {
                                NotetakerClipboard.copyRichText(markdown: draft)
                                flashCopied(String(localized: "Copied Rich Text"))
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            Button {
                                coordinator.followUpDraft = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Dismiss follow-up draft"))
                        }

                        NotetakerMarkdownView(
                            markdown: draft,
                            style: .summary,
                            onTimestampTap: { stamp in
                                coordinator.jumpToTimestamp(stamp, in: record)
                            }
                        )
                    }
                    .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                }

                if record.summary.isEmpty
                    && record.actionItems.isEmpty
                    && record.decisions.isEmpty
                    && !coordinator.isBusyProcessing
                {
                    VStack(spacing: Theme.Spacing.md) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 22))
                            .foregroundStyle(DashboardPalette.rausch)
                        Text("No summary generated yet")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Synthesize clean headings, key decisions, action items with owners, and open questions.")
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.muted)
                            .multilineTextAlignment(.center)
                        Button("Generate Summary") {
                            coordinator.generateNotes(for: record)
                        }
                        .buttonStyle(.brandPrimary(compact: true))
                        .disabled(!coordinator.hasAnyAIProvider)
                    }
                    .frame(maxWidth: .infinity)
                    .dashboardSurfaceCard(padding: Theme.Spacing.xxl)
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.xxl)
        }
    }

    private var actionItemsCard: some View {
        let doneCount = record.completedActionIndices.count
        let total = record.actionItems.count
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                Label("Action Items", systemImage: "checklist")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(doneCount)/\(total) done")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        doneCount == total ? DashboardPalette.liveGreen.opacity(0.14) : DashboardPalette.surfaceStrong,
                        in: Capsule()
                    )
                    .foregroundStyle(doneCount == total ? DashboardPalette.liveGreen : DashboardPalette.muted)
                Spacer()
                Button("Copy Open") {
                    let open = record.actionItems.enumerated()
                        .filter { !record.completedActionIndices.contains($0.offset) }
                        .map { "- [ ] \($0.element)" }
                        .joined(separator: "\n")
                    Paster.copyPlainText(open)
                    flashCopied(String(localized: "Copied Open Items"))
                }
                .buttonStyle(.brandSecondary(compact: true))
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                ForEach(Array(record.actionItems.enumerated()), id: \.offset) { idx, item in
                    let done = record.completedActionIndices.contains(idx)
                    let parsed = NotetakerMarkdownParser.splitOwnerAndBody(item)
                    Button {
                        coordinator.toggleActionItem(at: idx, in: record)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
                            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(done ? DashboardPalette.liveGreen : DashboardPalette.muted)

                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let owner = parsed.owner {
                                    Text(owner)
                                        .font(.system(size: 11, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            done ? DashboardPalette.surfaceSoft : DashboardPalette.rauschSoft,
                                            in: Capsule()
                                        )
                                        .foregroundStyle(done ? DashboardPalette.muted : DashboardPalette.rausch)
                                }
                                NotetakerInlineMarkdownText(
                                    text: parsed.body,
                                    fontSize: 13,
                                    color: done ? DashboardPalette.muted : DashboardPalette.body,
                                    strikethrough: done,
                                    onTimestampTap: { stamp in
                                        coordinator.jumpToTimestamp(stamp, in: record)
                                    }
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .dashboardSurfaceCard(padding: Theme.Spacing.xl)
    }

    private func structuredBulletCard(
        title: String, icon: String, iconColor: Color, items: [String]
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Label(title, systemImage: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(DashboardPalette.ink)

            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
                        Image(systemName: icon)
                            .font(.system(size: 12))
                            .foregroundStyle(iconColor)
                        NotetakerInlineMarkdownText(
                            text: entry,
                            fontSize: 13,
                            onTimestampTap: { stamp in
                                coordinator.jumpToTimestamp(stamp, in: record)
                            }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .dashboardSurfaceCard(padding: Theme.Spacing.xl)
    }

    private var summaryControlsBar: some View {
        @Bindable var settings = settings
        return HStack(spacing: Theme.Spacing.sm) {
            Label(MeetingNoteTemplate.defaultTemplate.name, systemImage: MeetingNoteTemplate.defaultTemplate.icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DashboardPalette.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(DashboardPalette.surfaceSoft, in: Capsule())

            Picker("", selection: $settings.notetakerAutonomy) {
                ForEach(MeetingAIAutonomy.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .accessibilityLabel(String(localized: "Summary synthesis style"))
            .controlSize(.small)
            .frame(maxWidth: 165)

            Spacer(minLength: Theme.Spacing.sm)

            Menu {
                ForEach(NotetakerAIService.FollowUpFormat.allCases) { format in
                    Button(format.title) {
                        coordinator.draftFollowUp(for: record, format: format)
                    }
                }
            } label: {
                Label(
                    coordinator.isDraftingFollowUp ? "Drafting…" : "Follow-Up",
                    systemImage: "paperplane"
                )
            }
            .controlSize(.small)
            .disabled(coordinator.isDraftingFollowUp || !coordinator.hasAnyAIProvider)

            Button {
                coordinator.generateNotes(for: record)
            } label: {
                Label(
                    record.summary.isEmpty ? "Generate" : "Regenerate",
                    systemImage: "arrow.clockwise"
                )
            }
            .buttonStyle(.brandPrimary(compact: true))
            .disabled(coordinator.isBusyProcessing)
        }
    }

    // MARK: - Transcript Tab

    private var filteredSegments: [TranscriptSegment] {
        let query = transcriptFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return record.segments }
        return record.segments.filter {
            $0.text.localizedCaseInsensitiveContains(query)
                || $0.speaker.localizedCaseInsensitiveContains(query)
        }
    }

    private var transcriptTab: some View {
        VStack(spacing: 0) {
            if !record.segments.isEmpty {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                    TextField("Filter transcript…", text: $transcriptFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .accessibilityLabel(String(localized: "Filter transcript"))
                    if !transcriptFilter.isEmpty {
                        Text("\(filteredSegments.count) of \(record.segments.count)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(DashboardPalette.muted)
                        Button { transcriptFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Clear transcript filter"))
                    }
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, 6)
                .background(DashboardPalette.surfaceSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
                )
                .frame(maxWidth: 860)
                .padding(.horizontal, Theme.Spacing.xxl)
                .padding(.top, Theme.Spacing.md)
                .padding(.bottom, Theme.Spacing.xs)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    let segments = filteredSegments
                    if segments.isEmpty {
                        Text(
                            transcriptFilter.isEmpty
                                ? "No transcript segments recorded."
                                : "No segments match \"\(transcriptFilter)\"."
                        )
                        .font(.subheadline)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.top, Theme.Spacing.lg)
                    } else {
                        ForEach(segments) { segment in
                            transcriptSegmentCard(segment)
                        }
                    }
                }
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(Theme.Spacing.xxl)
            }
        }
    }

    private func transcriptSegmentCard(_ segment: TranscriptSegment) -> some View {
        let isActive = coordinator.playback.isPlaying
            && coordinator.playback.currentTime >= segment.start
            && coordinator.playback.currentTime <= max(segment.end, segment.start + 0.5)

        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                if !segment.speaker.isEmpty {
                    Button {
                        renamingSpeaker = segment.speaker
                        speakerNewName = segment.speaker
                    } label: {
                        SpeakerBadgePill(name: segment.speaker)
                    }
                    .buttonStyle(.plain)
                    .help("Click to rename speaker across this transcript")
                }

                Button {
                    coordinator.playback.seek(to: segment.start, autoPlay: coordinator.playback.canPlay)
                } label: {
                    Text(TranscriptTimeFormat.formatClock(segment.start))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isActive ? DashboardPalette.rausch : DashboardPalette.muted)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    Paster.copyPlainText(segment.text)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Copy segment text"))
            }

            if !segment.words.isEmpty && coordinator.playback.canPlay && transcriptFilter.isEmpty {
                NotetakerFlowWordView(
                    words: segment.words,
                    currentTime: coordinator.playback.currentTime
                ) { word in
                    coordinator.playback.seek(to: word.start, autoPlay: true)
                }
            } else {
                Text(highlightedText(segment.text, query: transcriptFilter))
                    .font(.system(size: 13))
                    .lineSpacing(3.5)
                    .foregroundStyle(DashboardPalette.body)
                    .textSelection(.enabled)
            }
        }
        .padding(Theme.Spacing.lg)
        .background(
            isActive ? DashboardPalette.rauschSoft : DashboardPalette.surfaceCard,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(
                    isActive ? DashboardPalette.rauschGlowStroke : DashboardPalette.hairline,
                    lineWidth: Theme.Size.hairline
                )
        )
    }

    private func highlightedText(_ source: String, query: String) -> AttributedString {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var attributed = AttributedString(source)
        guard !trimmed.isEmpty else { return attributed }
        var searchStart = source.startIndex
        while let range = source.range(
            of: trimmed, options: .caseInsensitive, range: searchStart..<source.endIndex
        ) {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed)
            {
                attributed[lower..<upper].backgroundColor = DashboardPalette.rauschSoft
                attributed[lower..<upper].foregroundColor = DashboardPalette.ink
            }
            searchStart = range.upperBound
        }
        return attributed
    }

    // MARK: - Ask AI Tab

    private var askAITab: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    if !coordinator.hasAnyAIProvider {
                        NoAIProvidersBanner(
                            onManageProviders: onManageProviders,
                            onOpenAISettings: { navigation.select(.dictationAndAI, revealing: .section(.aiAI)) }
                        )
                    }

                    let history = coordinator.qaHistories[record.id] ?? []
                    if history.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                            Text("Ask anything about this meeting")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                            Text("Answers cite exact [MM:SS] moments so you can jump straight to playback.")
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.muted)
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
                        .dashboardSurfaceCard(padding: Theme.Spacing.xl)
                    }

                    ForEach(history) { msg in
                        VStack(alignment: msg.isUser ? .trailing : .leading, spacing: Theme.Spacing.xs) {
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
                                            style: .message,
                                            onTimestampTap: { stamp in
                                                coordinator.jumpToTimestamp(stamp, in: record)
                                            }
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
                                let stamps = NotetakerMarkdownParser.extractTimestamps(from: msg.text)
                                HStack(spacing: Theme.Spacing.sm) {
                                    Button {
                                        Paster.copyPlainText(msg.text)
                                        flashCopied(String(localized: "Copied Answer"))
                                    } label: {
                                        Label("Copy", systemImage: "doc.on.doc")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(DashboardPalette.muted)

                                    ForEach(stamps, id: \.self) { stamp in
                                        Button {
                                            coordinator.jumpToTimestamp(stamp, in: record)
                                        } label: {
                                            Label(stamp, systemImage: "play.circle")
                                                .font(.caption2.monospacedDigit())
                                        }
                                        .buttonStyle(.brandSecondary(compact: true))
                                    }
                                    if let provider = msg.providerLabel {
                                        Text("via \(provider)")
                                            .font(.caption2)
                                            .foregroundStyle(DashboardPalette.muted)
                                    }
                                }
                            }
                        }
                    }

                    if coordinator.isAnsweringQuestion {
                        HStack(spacing: Theme.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…")
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                }
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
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
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(
                    questionInput.trimmingCharacters(in: .whitespaces).isEmpty
                        || coordinator.isAnsweringQuestion
                        || !coordinator.hasAnyAIProvider
                )
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.xl)
        }
    }
}

// MARK: - Speaker Badge & Word-Level Seeking

struct SpeakerBadgePill: View {
    let name: String

    private static let palette: [Color] = [
        Color(red: 0.42, green: 0.62, blue: 0.96),
        Color(red: 0.32, green: 0.78, blue: 0.58),
        Color(red: 0.92, green: 0.60, blue: 0.28),
        Color(red: 0.76, green: 0.48, blue: 0.94),
        Color(red: 0.92, green: 0.44, blue: 0.56),
        Color(red: 0.34, green: 0.76, blue: 0.84)
    ]

    private var tint: Color {
        var hash = 5381
        for byte in name.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ Int(byte)
        }
        return Self.palette[abs(hash) % Self.palette.count]
    }

    private var initials: String {
        let parts = name.split(whereSeparator: \.isWhitespace)
        if parts.count >= 2 {
            return String(parts[0].prefix(1) + parts[1].prefix(1)).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(initials)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 17, height: 17)
                .background(tint.opacity(0.18), in: Circle())
            Text(name)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DashboardPalette.ink)
        }
        .padding(.trailing, 8)
        .padding(.leading, 3)
        .padding(.vertical, 2)
        .background(tint.opacity(0.10), in: Capsule())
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
                Button { onTap(word) } label: {
                    Text(word.text)
                        .font(.system(size: 13))
                        .foregroundStyle(highlighted ? DashboardPalette.ink : DashboardPalette.body)
                        .padding(.horizontal, 2)
                        .background(
                            highlighted ? DashboardPalette.rauschSoft : Color.clear,
                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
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
