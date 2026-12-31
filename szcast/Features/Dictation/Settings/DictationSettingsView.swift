import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum DictationSettingsSection: String, CaseIterable, Identifiable {
    case insights = "Insights"
    case general = "General"
    case modelLibrary = "Model Library"
    case quickAI = "Quick AI"
    case quickActions = "Quick Actions"
    case notetaker = "Notetaker"
    case vocabulary = "Vocabulary"
    case history = "History"

    var id: Self { self }

    var title: String { rawValue }
}

struct DictationSettingsView: View {
    @Environment(DictationCoordinator.self) var coordinator
    @Environment(TranscriptStudioCoordinator.self) private var transcriptStudio
    @Environment(AppSettings.self) var settings
    @Environment(HotKeyManager.self) var hotKeys
    @Environment(SettingsNavigationState.self) var navigation
    @State var selectedSection: DictationSettingsSection = .insights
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

    var body: some View {
        @Bindable var settings = settings

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                DashboardPageHeader("Dictation & AI")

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

            switch selectedSection {
            case .insights:
                DictationInsightsDashboardView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .modelLibrary:
                ModelLibrarySettingsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .quickAI:
                AISettingsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .quickActions:
                QuickActionsSettingsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .notetaker:
                NotetakerSettingsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .general, .vocabulary, .history:
                DashboardSettingsPage(tab: .dictationAndAI) {
                    switch selectedSection {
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
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .background(DashboardPalette.canvas)
        .onAppear {
            microphoneAccess = Permissions.microphoneAccess()
            hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
            microphones = DictationCapture.microphones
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
                microphones = DictationCapture.microphones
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
        guard let anchor = request?.target.anchor, anchor.tab == .dictationAndAI else { return }
        switch anchor {
        case .dictationCommands:
            selectedSection = .general
        case .modelLibrarySpeech, .modelLibraryTextModels:
            selectedSection = .modelLibrary
        case .aiAI, .aiCommands:
            selectedSection = .quickAI
        case .quickActionsQuickActions, .quickActionsActions, .quickActionsTranslate:
            selectedSection = .quickActions
        case .notetakerNotetaker, .notetakerDetection, .notetakerRecording,
            .notetakerAI, .notetakerImport, .notetakerCommands:
            selectedSection = .notetaker
        case .dictationOutput:
            if case .row(_, let title) = request?.target {
                switch title {
                case "Input device", "Media during dictation", "Cleanup mode":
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
