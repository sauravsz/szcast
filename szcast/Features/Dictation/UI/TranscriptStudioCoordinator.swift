import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class TranscriptStudioCoordinator {
    enum NotetakerSection: String, CaseIterable, Identifiable {
        case workspace = "Notes"
        case askAll = "Ask All"
        case templates = "Templates"
        case settings = "Settings"
        var id: String { rawValue }
    }

    enum StudioTab: String, CaseIterable, Identifiable {
        case thoughts = "My Thoughts"
        case summary = "Summary"
        case transcript = "Transcript"
        case askAI = "Ask AI"
        var id: String { rawValue }
    }

    struct QAMessage: Identifiable, Equatable {
        let id = UUID()
        let isUser: Bool
        let text: String
        var providerLabel: String?
        var citedRecordIDs: [UUID] = []
    }

    private let store: TranscriptStore
    private let models: DictationModelStore
    private let settings: AppSettings
    private let aiSettings: AISettingsStore
    private let chatGPTSubscription: ChatGPTSubscriptionManager
    private let installedAI: InstalledAIManager
    private let dictionaryStore: DictationDictionaryStore
    private let meetingNotetaker: MeetingNotetakerCoordinator
    private let openNotetakerSettings: () -> Void
    private let showMessage: (String, DialogTone) -> Void

    let ingest = MediaIngestService()
    let playback = TranscriptPlaybackCoordinator()
    let undoManager = UndoManager()

    var activeSection: NotetakerSection = .workspace
    var selectedRecordID: UUID?
    var searchQuery = ""
    var selectedKind: TranscriptRecordKind?
    var activeTab: StudioTab = .summary
    var isFindBarVisible = false
    var findQuery = ""
    var replaceQuery = ""
    var findCaseSensitive = false
    var isURLSheetPresented = false
    var isBusyProcessing = false
    var podcastQuery = ""
    var podcastResults: [PodcastEpisodeResult] = []
    var isSearchingPodcasts = false
    var qaHistories: [UUID: [QAMessage]] = [:]
    var crossMeetingHistory: [QAMessage] = []
    var isAnsweringQuestion = false
    var isAnsweringCrossMeeting = false
    var followUpDraft: String?
    var followUpProviderLabel: String?
    var isDraftingFollowUp = false
    var aiErrorMessage: String?

    init(
        store: TranscriptStore,
        models: DictationModelStore,
        settings: AppSettings,
        aiSettings: AISettingsStore,
        chatGPTSubscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager,
        dictionaryStore: DictationDictionaryStore,
        meetingNotetaker: MeetingNotetakerCoordinator,
        openNotetakerSettings: @escaping () -> Void,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.store = store
        self.models = models
        self.settings = settings
        self.aiSettings = aiSettings
        self.chatGPTSubscription = chatGPTSubscription
        self.installedAI = installedAI
        self.dictionaryStore = dictionaryStore
        self.meetingNotetaker = meetingNotetaker
        self.openNotetakerSettings = openNotetakerSettings
        self.showMessage = showMessage
        self.meetingNotetaker.onRecordingSaved = { [weak self] savedID in
            self?.selectedRecordID = savedID
            self?.activeSection = .workspace
            self?.activeTab = .summary
            self?.playback.prepare(record: self?.selectedRecord, store: store)
        }
    }

    var filteredRecords: [TranscriptRecord] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return selectedKind == nil ? store.records : store.records.filter { $0.kind == selectedKind }
        }
        return store.search(query: trimmed, kind: selectedKind, limit: 300)
    }

    var selectedRecord: TranscriptRecord? {
        guard let id = selectedRecordID ?? filteredRecords.first?.id else { return nil }
        return store.records.first(where: { $0.id == id }) ?? store.record(id: id)
    }

    var meetingState: MeetingNotetakerCoordinator { meetingNotetaker }
    var transcriptStore: TranscriptStore { store }
    var modelStore: DictationModelStore { models }
    var appSettings: AppSettings { settings }

    var hasAnyAIProvider: Bool {
        NotetakerAIService.hasAnyProvider(
            settings: settings,
            aiSettings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI
        )
    }

    var availableAIProviderLabels: [String] {
        NotetakerAIService.availableProviderLabels(
            settings: settings,
            aiSettings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI
        )
    }

    /// Routes all Notetaker & Studio entrypoints directly into Settings -> Notetaker (same window).
    func showWindow(selecting id: UUID? = nil, openURLSheet: Bool = false) {
        prepareForDisplay(selecting: id, openURLSheet: openURLSheet)
        openNotetakerSettings()
    }

    func prepareForDisplay(selecting id: UUID? = nil, openURLSheet: Bool = false) {
        store.reload()
        activeSection = .workspace
        if let id {
            selectedRecordID = id
        } else if selectedRecordID == nil {
            selectedRecordID = store.records.first?.id
        }
        if openURLSheet { isURLSheetPresented = true }
        playback.prepare(record: selectedRecord, store: store)
    }

    func selectRecord(_ id: UUID?) {
        selectedRecordID = id
        followUpDraft = nil
        aiErrorMessage = nil
        playback.prepare(record: selectedRecord, store: store)
    }

    func jumpToTimestamp(_ timestampString: String, in record: TranscriptRecord) {
        let parts = timestampString.split(separator: ":").compactMap { Double($0) }
        let seconds: TimeInterval
        if parts.count == 2 {
            seconds = parts[0] * 60 + parts[1]
        } else if parts.count == 3 {
            seconds = parts[0] * 3600 + parts[1] * 60 + parts[2]
        } else {
            return
        }
        selectedRecordID = record.id
        activeSection = .workspace
        activeTab = .transcript
        playback.prepare(record: record, store: store)
        playback.seek(to: seconds, autoPlay: playback.canPlay)
    }

    func updateTitle(_ newTitle: String, for record: TranscriptRecord) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != record.title else { return }
        var updated = record
        updated.title = trimmed
        updated.updatedAt = Date()
        store.upsert(updated)
    }

    func updateUserNotes(_ notes: String, for record: TranscriptRecord) {
        guard notes != record.userNotes else { return }
        meetingNotetaker.updateUserNotes(notes, for: record)
    }

    func toggleActionItem(at index: Int, in record: TranscriptRecord) {
        meetingNotetaker.toggleActionItem(at: index, in: record)
    }

    func renameSpeaker(oldName: String, to newName: String, in record: TranscriptRecord) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != oldName else { return }
        let before = record
        let after = record.renamingSpeaker(oldName, to: clean)
        applyUndoableEdit(previous: before, updated: after, actionName: "Rename Speaker")
    }

    func replaceAllOccurrences(in record: TranscriptRecord) {
        guard !findQuery.isEmpty else { return }
        let (updated, count) = record.replacingOccurrences(
            of: findQuery, with: replaceQuery, caseSensitive: findCaseSensitive)
        guard count > 0 else {
            showMessage(String(localized: "No matches found"), .neutral)
            return
        }
        applyUndoableEdit(previous: record, updated: updated, actionName: "Replace All")
        showMessage(String(localized: "Replaced \(count) occurrence(s)"), .success)
    }

    private func applyUndoableEdit(
        previous: TranscriptRecord, updated: TranscriptRecord, actionName: String
    ) {
        store.upsert(updated)
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in
                target.applyUndoableEdit(previous: updated, updated: previous, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    func deleteRecord(_ record: TranscriptRecord) {
        if playback.loadedRecordID == record.id { playback.stop() }
        store.delete(id: record.id)
        if selectedRecordID == record.id {
            selectedRecordID = filteredRecords.first?.id
        }
        playback.prepare(record: selectedRecord, store: store)
    }

    func pickMediaFilesAndFolders() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Transcribe Audio, Video Files or Folders")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.ingest.enqueueFiles(
                    panel.urls,
                    models: self.models,
                    store: self.store,
                    settings: self.settings,
                    dictionaryStore: self.dictionaryStore
                )
            }
        }
    }

    func handleDroppedURLs(_ urls: [URL]) {
        ingest.enqueueFiles(
            urls,
            models: models,
            store: store,
            settings: settings,
            dictionaryStore: dictionaryStore
        )
    }

    func ingestURLString(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            showMessage(String(localized: "Enter a valid http/https URL"), .danger)
            return
        }
        isURLSheetPresented = false
        ingest.enqueueURL(
            url,
            kind: (url.host?.contains("podcasts.apple.com") == true) ? .podcastImport : .urlImport,
            models: models,
            store: store,
            settings: settings,
            dictionaryStore: dictionaryStore
        )
    }

    func transcribePodcastEpisode(_ episode: PodcastEpisodeResult) {
        guard let target = episode.episodeURL ?? episode.applePodcastsURL else { return }
        isURLSheetPresented = false
        ingest.enqueueURL(
            target,
            title: "\(episode.showName) — \(episode.episodeTitle)",
            kind: .podcastImport,
            models: models,
            store: store,
            settings: settings,
            dictionaryStore: dictionaryStore
        )
    }

    func runPodcastSearch() {
        let query = podcastQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearchingPodcasts = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSearchingPodcasts = false }
            do {
                self.podcastResults = try await MediaIngestService.searchPodcasts(query: query)
            } catch {
                self.showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func rediarize(_ record: TranscriptRecord, speakerCount: Int) {
        guard let audioURL = store.audioURL(for: record) else {
            showMessage(String(localized: "Original audio file unavailable for re-diarization"), .danger)
            return
        }
        let model = models.isInstalled(settings.dictationModel) ? settings.dictationModel : .redux
        guard models.isInstalled(model) else {
            showMessage(String(localized: "Download a dictation model in Settings first"), .danger)
            return
        }
        isBusyProcessing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusyProcessing = false }
            do {
                _ = try? await self.models.downloadSupportModel(.speakerDiarization)
                let samples = try await DictationFileTranscriber.extractSamples(from: audioURL)
                let timed = try await self.models.transcribeTimed(
                    samples,
                    model: model,
                    language: self.settings.dictationLanguage,
                    useVAD: self.settings.dictationVADEnabled,
                    diarizeSpeakers: speakerCount
                )
                var updated = record
                updated.segments = timed.segments
                updated.text = timed.text.isEmpty ? record.text : timed.text
                updated.updatedAt = Date()
                self.store.upsert(updated)
                self.showMessage(String(localized: "Re-diarized speaker turns"), .success)
            } catch {
                self.showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func generateNotes(
        for record: TranscriptRecord,
        templateID: String? = nil,
        autonomy: MeetingAIAutonomy? = nil
    ) {
        aiErrorMessage = nil
        guard hasAnyAIProvider else {
            aiErrorMessage = NotetakerAIService.Failure.noProvidersAvailable.localizedDescription
            activeTab = .summary
            return
        }
        let resolvedTemplate = meetingNotetaker.templateStore.template(
            id: templateID ?? record.templateID ?? settings.notetakerDefaultTemplateID
        )
        let resolvedAutonomy = autonomy ?? settings.notetakerAutonomy
        isBusyProcessing = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusyProcessing = false }
            do {
                let notes = try await NotetakerAIService.generateStructuredNotes(
                    from: record,
                    template: resolvedTemplate,
                    autonomy: resolvedAutonomy,
                    settings: self.settings,
                    aiSettings: self.aiSettings,
                    subscription: self.chatGPTSubscription,
                    installedAI: self.installedAI
                )
                var updated = record
                updated.summary = notes.summary
                updated.actionItems = notes.actionItems
                updated.completedActionIndices = []
                updated.decisions = notes.decisions
                updated.openQuestions = notes.openQuestions
                updated.templateID = resolvedTemplate.id
                if record.title.hasPrefix("Meeting") || record.title.count < 8 {
                    updated.title = notes.title
                }
                updated.updatedAt = Date()
                self.store.upsert(updated)
                self.activeTab = .summary
                self.showMessage(String(localized: "Notes updated via \(notes.providerLabel)"), .success)
            } catch {
                self.aiErrorMessage = error.localizedDescription
                self.showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func draftFollowUp(for record: TranscriptRecord, format: NotetakerAIService.FollowUpFormat) {
        aiErrorMessage = nil
        guard hasAnyAIProvider else {
            aiErrorMessage = NotetakerAIService.Failure.noProvidersAvailable.localizedDescription
            return
        }
        isDraftingFollowUp = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isDraftingFollowUp = false }
            do {
                let result = try await NotetakerAIService.draftFollowUp(
                    for: record,
                    format: format,
                    settings: self.settings,
                    aiSettings: self.aiSettings,
                    subscription: self.chatGPTSubscription,
                    installedAI: self.installedAI
                )
                self.followUpDraft = result.draft
                self.followUpProviderLabel = result.providerLabel
            } catch {
                self.aiErrorMessage = error.localizedDescription
            }
        }
    }

    func askQuestion(_ question: String, for record: TranscriptRecord) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard hasAnyAIProvider else {
            aiErrorMessage = NotetakerAIService.Failure.noProvidersAvailable.localizedDescription
            return
        }
        aiErrorMessage = nil
        qaHistories[record.id, default: []].append(QAMessage(isUser: true, text: trimmed))
        isAnsweringQuestion = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isAnsweringQuestion = false }
            do {
                let res = try await NotetakerAIService.askQuestion(
                    trimmed,
                    about: record,
                    settings: self.settings,
                    aiSettings: self.aiSettings,
                    subscription: self.chatGPTSubscription,
                    installedAI: self.installedAI
                )
                self.qaHistories[record.id, default: []].append(
                    QAMessage(isUser: false, text: res.answer, providerLabel: res.providerLabel)
                )
            } catch {
                self.qaHistories[record.id, default: []].append(
                    QAMessage(isUser: false, text: "Error: \(error.localizedDescription)")
                )
            }
        }
    }

    func askAcrossAllMeetings(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard hasAnyAIProvider else {
            aiErrorMessage = NotetakerAIService.Failure.noProvidersAvailable.localizedDescription
            return
        }
        aiErrorMessage = nil
        crossMeetingHistory.append(QAMessage(isUser: true, text: trimmed))
        isAnsweringCrossMeeting = true
        let matches = store.searchAcrossMeetings(query: trimmed, limit: 10)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isAnsweringCrossMeeting = false }
            do {
                let res = try await NotetakerAIService.askAcrossMeetings(
                    trimmed,
                    records: matches,
                    settings: self.settings,
                    aiSettings: self.aiSettings,
                    subscription: self.chatGPTSubscription,
                    installedAI: self.installedAI
                )
                self.crossMeetingHistory.append(
                    QAMessage(
                        isUser: false,
                        text: res.answer,
                        providerLabel: res.providerLabel,
                        citedRecordIDs: res.citedRecordIDs
                    )
                )
            } catch {
                self.crossMeetingHistory.append(
                    QAMessage(isUser: false, text: "Error: \(error.localizedDescription)")
                )
            }
        }
    }

    func export(_ record: TranscriptRecord, format: TranscriptExportFormat) {
        let savePanel = NSSavePanel()
        savePanel.title = "Export \(format.displayName)"
        let baseName = record.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        savePanel.nameFieldStringValue = "\(baseName).\(format.fileExtension)"
        if let utType = UTType(filenameExtension: format.fileExtension) {
            savePanel.allowedContentTypes = [utType]
        }
        savePanel.begin { [weak self] response in
            guard response == .OK, let url = savePanel.url else { return }
            do {
                let data = try TranscriptExporter.exportData(record, format: format) {
                    TranscriptPDFExporter.render(record: $0)
                }
                try data.write(to: url, options: .atomic)
                self?.showMessage("Exported \(url.lastPathComponent)", .success)
            } catch {
                self?.showMessage(error.localizedDescription, .danger)
            }
        }
    }
}
