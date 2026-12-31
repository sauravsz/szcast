import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum DictationSettingsSection: String, CaseIterable, Identifiable {
    case insights = "Insights"
    case general = "General"
    case vocabulary = "Vocabulary"
    case history = "History"
    case notetaker = "Notetaker"

    var id: Self { self }

    var title: String { rawValue }
}

struct DictationSettingsView: View {
    @Environment(DictationCoordinator.self) var coordinator
    @Environment(TranscriptStudioCoordinator.self) private var transcriptStudio
    @Environment(AppSettings.self) var settings
    @Environment(HotKeyManager.self) var hotKeys
    @Environment(SettingsNavigationState.self) var navigation
    @State private var selectedSection: DictationSettingsSection = .insights
    @State var microphones: [AVCaptureDevice] = []
    @State var microphoneAccess = Permissions.microphoneAccess()

    // Dictionary sheet states
    @State var showingAddWordSheet = false
    @State var showingImportSheet = false
    @State private var showingBlockedWordsSheet = false
    @State var newWordCanonical = ""
    @State var newWordAliases = ""
    @State var newWordCategory = "general"
    @State var importPasteText = ""
    @State private var blockedSearchQuery = ""
    @State private var unblockUndoToken: UnblockWordToken?
    @State private var confirmClearBlockedWords = false

    // Snippets state
    @State var showingAddSnippetSheet = false
    @State var newSnippetKeyword = ""
    @State var newSnippetExpansion = ""

    var snippets: [DictationSnippet] {
        coordinator.dictionaryStore.snippets
    }

    // History search & permissions
    @State var historySearchQuery = ""
    @State private var hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()

    var dictationPresetBinding: Binding<DictationHotkeyPreset> {
        Binding(
            get: {
                DictationHotkeyPreset.preset(for: hotKeys.binding(for: .dictation))
            },
            set: { newPreset in
                if let binding = newPreset.binding {
                    hotKeys.setBinding(binding, for: .dictation)
                } else {
                    hotKeys.recordingAction = .dictation
                }
            }
        )
    }

    var body: some View {
        @Bindable var settings = settings

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                DashboardPageHeader("Dictation")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(DictationSettingsSection.allCases) { section in
                            DashboardUnderlineTab(
                                title: section.title,
                                isSelected: selectedSection == section
                            ) {
                                withAnimation(DashboardCardMotion.gentle) {
                                    selectedSection = section
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .overlay(alignment: .bottom) {
                    DashboardDivider()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardPalette.canvas)

            if selectedSection == .insights {
                DictationInsightsDashboardView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if selectedSection == .notetaker {
                NotetakerSettingsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                DashboardSettingsPage(tab: .dictation) {
                    switch selectedSection {
                    case .insights, .notetaker:
                        EmptyView()
                    case .general:
                        generalSection(settings: settings)
                    case .vocabulary:
                        dictionarySection(settings: settings)
                        snippetsSection(settings: settings)
                        WordAtlasSection(
                            showingBlockedWordsSheet: $showingBlockedWordsSheet,
                            blockedSearchQuery: $blockedSearchQuery,
                            unblockUndoToken: $unblockUndoToken,
                            hasScreenRecordingAccess: $hasScreenRecordingAccess
                        )
                    case .history:
                        historySection(settings: settings)
                    }
                }
            }
        }
        .background(DashboardPalette.canvas)
        .onAppear {
            microphoneAccess = Permissions.microphoneAccess()
            hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
            if settings.dictationEnabled { microphones = DictationCapture.microphones }
        }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            syncSectionForScrollRequest(request)
        }
        .onChange(of: coordinator.insightsRevealToken) { _, _ in
            selectedSection = .insights
        }
        .onChange(of: transcriptStudio.notetakerRevealToken) { _, _ in
            selectedSection = .notetaker
        }
        .onChange(of: settings.dictationEnabled) { _, enabled in
            if enabled { microphones = DictationCapture.microphones }
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationWarmPreRoll) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationMicrophone) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationVoiceProcessing) { _, _ in
            coordinator.syncCapturePreferences()
        }
        .onChange(of: settings.dictationAudioRetentionDays) { _, _ in
            coordinator.applyAudioRetentionPolicy()
        }
        .onChange(of: settings.dictationAutoLearnDictionary) { _, enabled in
            coordinator.dictionaryStore.selfLearningEnabled = enabled
        }
        .onChange(of: historySearchQuery) { _, query in
            coordinator.historyStore.refreshItems(query: query)
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification)
            {
                microphoneAccess = Permissions.microphoneAccess()
                hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
                if settings.dictationEnabled { microphones = DictationCapture.microphones }
            }
        }
        .sheet(isPresented: $showingAddWordSheet) {
            AddWordSheet(
                canonical: $newWordCanonical,
                aliases: $newWordAliases,
                category: $newWordCategory,
                onCancel: { showingAddWordSheet = false },
                onSave: {
                    let aliases = newWordAliases
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    coordinator.dictionaryStore.addWord(
                        canonical: newWordCanonical, aliases: aliases, category: newWordCategory)
                    showingAddWordSheet = false
                }
            )
        }
        .sheet(isPresented: $showingImportSheet) {
            importWordsSheet
        }
        .sheet(isPresented: $showingAddSnippetSheet) {
            AddSnippetSheet(
                keyword: $newSnippetKeyword,
                expansion: $newSnippetExpansion,
                onCancel: { showingAddSnippetSheet = false },
                onSave: {
                    addSnippet(keyword: newSnippetKeyword, expansion: newSnippetExpansion)
                    showingAddSnippetSheet = false
                }
            )
        }
        .sheet(isPresented: $showingBlockedWordsSheet) {
            BlockedWordsSheet(
                coordinator: coordinator,
                isPresented: $showingBlockedWordsSheet,
                searchQuery: $blockedSearchQuery,
                unblockUndoToken: $unblockUndoToken,
                confirmClearBlockedWords: $confirmClearBlockedWords
            )
        }
    }

    private func syncSectionForScrollRequest(_ request: SettingsScrollRequest?) {
        guard let anchor = request?.target.anchor, anchor.tab == .dictation else { return }
        switch anchor {
        case .dictationDictation, .dictationCommands:
            selectedSection = .general
        case .notetakerNotetaker, .notetakerDetection, .notetakerRecording,
            .notetakerAI, .notetakerImport, .notetakerCommands:
            selectedSection = .notetaker
        case .dictationOutput:
            if case .row(_, let title) = request?.target {
                switch title {
                case "Input device", "Media during dictation",
                    "Cleanup mode", "Enable AI Polish (S1-mini)", "Cleanup model", "Cleanup reasoning effort":
                    selectedSection = .general
                case "Audio archive retention":
                    selectedSection = .history
                default:
                    selectedSection = .vocabulary
                }
            } else {
                selectedSection = .general
            }
        default:
            break
        }
    }
}
