import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ModelLibrarySettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(AISettingsStore.self) private var aiSettings
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI
    @Environment(QuickActionSettingsStore.self) private var quickActionSettings
    @Environment(DictationCoordinator.self) private var coordinator

    @State private var modelSizes: [DictationModel: Int64] = [:]
    @State private var textModelSizes: [DictationTextModel: Int64] = [:]
    @State private var supportSizes: [DictationSupportModel: Int64] = [:]
    @State private var providersPresented = false
    @State private var byokEditor: AIConnectionEditorTarget?
    @State private var pendingRemoval: AIConnection?
    @State private var byokKeyStatuses: [UUID: Bool] = [:]
    @State private var byokErrorMessage: String?
    @State private var downloadErrorMessage: String?

    var body: some View {
        @Bindable var bSettings = settings

        Form {
            if let errorText = downloadErrorMessage ?? byokErrorMessage {
                Section {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DashboardPalette.rausch)
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.body)
                        Spacer()
                        Button("Dismiss") {
                            downloadErrorMessage = nil
                            byokErrorMessage = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            twoStepChainOverviewSection
            voiceModelsSection(bSettings: $bSettings)
            audioToolsSection
            onDeviceLanguageModelsSection(bSettings: $bSettings)
            cloudBYOKAndRoutingSection
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.modelLibrary)
        .settingsEditorPanel(isPresented: $providersPresented) {
            AIProvidersPanel(onDone: {
                providersPresented = false
                refreshBYOKSnapshots()
            })
        }
        .settingsEditorPanel(item: $byokEditor) { target in
            AIConnectionEditorPanel(
                target: target,
                onSave: saveBYOKConnection,
                onCancel: { byokEditor = nil }
            )
        }
        .confirmationDialog(
            pendingRemoval.map { String(localized: "Remove “\($0.title)”?") }
                ?? String(localized: "Remove connection?"),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Connection", role: .destructive) {
                if let target = pendingRemoval {
                    if !AIConnectionKeychainHelper.remove(target, settings: aiSettings) {
                        byokErrorMessage = String(localized: "Could not remove saved API credentials.")
                    }
                    pendingRemoval = nil
                    refreshBYOKSnapshots()
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Its saved API key will also be deleted.")
        }
        .task {
            core.applyInstalledAILifecycle()
            refreshBYOKSnapshots()
            await refreshLibraryStatus()
        }
        .onChange(of: settings.aiEnabled) {
            core.applyInstalledAILifecycle()
            syncAISelection()
        }
        .onChange(of: aiSettings.enabledInstalledProviders) {
            core.applyInstalledAILifecycle()
            syncAISelection()
        }
        .onChange(of: aiSettings.connections) { refreshBYOKSnapshots() }
        .onChange(of: subscription.models) { syncAISelection() }
        .onChange(of: subscription.phase) { syncAISelection() }
        .onChange(of: installedAI.statuses) { syncAISelection() }
    }

    // MARK: - Two-Job Chain Overview

    private var activeVoiceLabel: String {
        if settings.dictationTranscriptionProvider == .cloud {
            switch settings.dictationCloudSpeechProvider {
            case .groq:
                return "Groq · \(settings.dictationGroqTranscriptionModel)"
            case .deepgram:
                return "Deepgram · \(settings.dictationDeepgramModel)"
            }
        }
        return settings.dictationModel.title
    }

    private var activeVoiceIsCloud: Bool {
        settings.dictationTranscriptionProvider == .cloud
    }

    private var activeLanguageLabel: String {
        switch settings.dictationPolishProvider {
        case .localS1:
            return settings.dictationLocalTextModel.title
        case .appleIntelligence:
            return AppleIntelligence.title
        case .groq:
            return "Groq · \(settings.dictationGroqPolishModel)"
        case .aiDefault:
            return aiSettings.defaultModel?.model ?? String(localized: "Default AI")
        }
    }

    private var activeLanguageIsCloud: Bool {
        switch settings.dictationPolishProvider {
        case .localS1, .appleIntelligence:
            return false
        case .groq:
            return true
        case .aiDefault:
            switch aiSettings.defaultModel {
            case .appleIntelligence?, .localText?, nil:
                return false
            case .api(let connectionID, _, _)?:
                return aiSettings.connection(id: connectionID)?.provider != .ollama
            case .codex?, .claude?, .grok?, .openCode?, .cursor?:
                return true
            }
        }
    }

    private var twoStepChainOverviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text("1. Voice Model")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DashboardPalette.muted)
                            modelPillBadge(
                                activeVoiceIsCloud ? "Cloud · BYOK" : "On-Device",
                                foreground: activeVoiceIsCloud ? DashboardPalette.rausch : DashboardPalette.liveGreen,
                                background: DashboardPalette.surfaceSoft,
                                stroke: DashboardPalette.hairline
                            )
                        }
                        Text(activeVoiceLabel)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                    }

                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.horizontal, Theme.Spacing.xs)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Theme.Spacing.xs) {
                            Text("2. Language Model")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DashboardPalette.muted)
                            modelPillBadge(
                                activeLanguageIsCloud ? "Cloud" : "On-Device",
                                foreground: activeLanguageIsCloud
                                    ? DashboardPalette.rausch : DashboardPalette.liveGreen,
                                background: DashboardPalette.surfaceSoft,
                                stroke: DashboardPalette.hairline
                            )
                        }
                        Text(activeLanguageLabel)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                    }

                    Spacer(minLength: 0)
                }

                Text(
                    """
                    Two jobs, two model types: pair any Voice Model with any Language Model — \
                    run 100% offline on this Mac or connect your own API keys (BYOK).
                    """
                )
                .font(.system(size: settings.settingsRowSubtitleFontSize))
                .foregroundStyle(DashboardPalette.muted)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 1. Voice Models (Cloud BYOK & On-Device)

    @ViewBuilder
    private func voiceModelsSection(bSettings: Bindable<AppSettings>) -> some View {
        Section {
            subsectionHeading(
                title: "Cloud Transcription (BYOK)",
                subtitle: "Stream or upload audio with your own Groq or Deepgram API key.",
                systemImage: "cloud.fill",
                badge: "Cloud"
            )
            cloudGroqVoiceCard(bSettings: bSettings)
            cloudDeepgramVoiceCard(bSettings: bSettings)

            subsectionHeading(
                title: "On-Device Transcription",
                subtitle: "Runs locally on Apple Silicon & CoreML. Audio never leaves this Mac.",
                systemImage: "lock.shield",
                badge: "Offline"
            )
            ForEach(DictationModel.allCases) { model in
                speechModelRow(model)
            }
        } header: {
            SettingsSectionHeader(.modelLibrarySpeech)
        }
    }

    @ViewBuilder
    private func cloudGroqVoiceCard(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .groq
        let key = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("Groq · Whisper Large v3 Turbo")
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        modelPillBadge(
                            "Cloud · BYOK",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            "100+ langs",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        if isActive {
                            modelPillBadge(
                                "Active",
                                foreground: DashboardPalette.rausch,
                                background: DashboardPalette.rauschSoft,
                                weight: .medium
                            )
                        }
                    }
                    Text("Ultra-fast cloud Whisper speech recognition via Groq LPU (~250ms).")
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if !isActive {
                    Button("Set Active") {
                        settings.dictationCloudSpeechProvider = .groq
                        settings.dictationTranscriptionProvider = .cloud
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(key.isEmpty)
                    .help(key.isEmpty ? "Enter a Groq API key below first" : "Use Groq Cloud Whisper for dictation")
                }
            }

            groqKeyRow(bSettings: bSettings)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func cloudDeepgramVoiceCard(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .deepgram
        let key = settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("Deepgram · \(settings.dictationDeepgramModel)")
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        modelPillBadge(
                            "Cloud · BYOK",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            "23× speed",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        if isActive {
                            modelPillBadge(
                                "Active",
                                foreground: DashboardPalette.rausch,
                                background: DashboardPalette.rauschSoft,
                                weight: .medium
                            )
                        }
                    }
                    Text("High-accuracy cloud transcription (Nova 3, Nova 3 Medical, Nova 2, Whisper Large).")
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if !isActive {
                    Button("Set Active") {
                        settings.dictationCloudSpeechProvider = .deepgram
                        settings.dictationTranscriptionProvider = .cloud
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(key.isEmpty)
                    .help(key.isEmpty ? "Enter a Deepgram API key below first" : "Use Deepgram Cloud STT for dictation")
                }
            }

            Picker(selection: bSettings.dictationDeepgramModel) {
                Text("nova-3 (Recommended)").tag("nova-3")
                Text("nova-3-medical").tag("nova-3-medical")
                Text("nova-2").tag("nova-2")
                Text("whisper-large").tag("whisper-large")
            } label: {
                SettingsRowTitle(.modelLibrarySpeech, "Deepgram model")
            }

            deepgramKeyRow(bSettings: bSettings)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func speechModelRow(_ model: DictationModel) -> some View {
        let isSelected = settings.dictationTranscriptionProvider == .local && settings.dictationModel == model
        let isInstalled = coordinator.models.isInstalled(model)
        let isDownloading = coordinator.models.downloading == model
        let isRemoving = coordinator.models.removing == model
        let isHot = coordinator.models.loadedModel == model && coordinator.models.isWorkerRunning
        let isPrewarming = !isHot && coordinator.models.isPrewarming && isSelected
        let isRecommended = model == DictationModel.recommended(forLanguage: settings.dictationLanguage)
        let sizeText = model == .speechAnalyzer
            ? String(localized: "Built-in · 0 MB") : formattedModelSize(for: model)

        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(model.title)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        modelPillBadge(
                            model.isAppleSpeech ? "Built-in" : "Offline",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            model.superwhisperSpeedBadge,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            sizeText,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        if isRecommended {
                            modelPillBadge(
                                "Recommended",
                                foreground: DashboardPalette.rausch,
                                background: DashboardPalette.rauschSoft,
                                weight: .medium
                            )
                        }
                        if isSelected {
                            modelPillBadge(
                                "Active",
                                foreground: DashboardPalette.rausch,
                                background: DashboardPalette.rauschSoft,
                                weight: .medium
                            )
                        }
                        if isHot {
                            HStack(spacing: 3) {
                                Circle().fill(DashboardPalette.liveGreen).frame(width: 6, height: 6)
                                Text("Hot").font(.caption2).foregroundStyle(DashboardPalette.liveGreen)
                            }
                        } else if isPrewarming {
                            Text("Warming…").font(.caption2).foregroundStyle(DashboardPalette.muted)
                        } else if isInstalled {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(DashboardPalette.liveGreen)
                        }
                    }

                    Text("\(model.coverage) — \(model.summary)")
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(2)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if isDownloading {
                    Button("Cancel") { coordinator.models.cancelDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if isInstalled {
                    if !isSelected {
                        Button("Set Active") { activateSpeechModel(model) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    } else if model != .speechAnalyzer && !isHot && !isPrewarming {
                        Button("Prewarm") { coordinator.models.prewarm(model) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    if model != .speechAnalyzer {
                        Button {
                            removeSpeechModel(model)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.models.transcribing || isRemoving || coordinator.models.removing != nil)
                        .help("Remove \(model.title)")
                    }
                } else {
                    Button("Download") { downloadSpeechModel(model) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.models.downloading != nil || isRemoving)
                    Button {
                        importCustomModelFolder(for: model)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Use existing local model folder…")
                }
            }

            if isDownloading, let progress = coordinator.models.downloadProgress {
                downloadProgressBar(received: progress.received, total: progress.total)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Audio Intelligence (VAD & Diarization)

    private var audioToolsSection: some View {
        Section {
            ForEach(DictationSupportModel.allCases) { support in
                supportModelRow(support)
            }
        } header: {
            SettingsSectionHeader(.modelLibraryAudioTools)
        }
    }

    @ViewBuilder
    private func supportModelRow(_ support: DictationSupportModel) -> some View {
        let isInstalled = coordinator.models.isSupportInstalled(support)
        let isDownloading = coordinator.models.downloadingSupport == support
        let isRemoving = coordinator.models.removingSupport == support
        let sizeText = supportSizes[support].map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "~\(support.approximateInstalledMegabytes) MB"

        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        if support == .sileroVAD {
                            SettingsRowTitle(.modelLibraryAudioTools, "Silero VAD v6")
                        } else {
                            SettingsRowTitle(.modelLibraryAudioTools, "Speaker Diarization")
                        }
                        modelPillBadge(
                            "Offline",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            sizeText,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        if isInstalled {
                            Circle().fill(DashboardPalette.liveGreen).frame(width: 6, height: 6)
                            Text("Installed").font(.caption2).foregroundStyle(DashboardPalette.liveGreen)
                        }
                    }
                    Text(support.summary)
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if isDownloading {
                    Button("Cancel") { coordinator.models.cancelSupportDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if isInstalled {
                    Button {
                        removeSupportModel(support)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(coordinator.models.transcribing || isRemoving || coordinator.models.removingSupport != nil)
                    .help("Remove \(support.title)")
                } else {
                    Button("Download") { downloadSupportModel(support) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.models.downloadingSupport != nil || isRemoving)
                }
            }

            if isDownloading, let progress = coordinator.models.supportDownloadProgress {
                downloadProgressBar(received: progress.received, total: progress.total)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 2A. On-Device Language Models (GGUF + Apple Intelligence + Ollama)

    @ViewBuilder
    private func onDeviceLanguageModelsSection(bSettings: Bindable<AppSettings>) -> some View {
        Section {
            Picker(selection: bSettings.dictationPolishProvider) {
                ForEach(DictationPolishProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            } label: {
                SettingsRowTitle(.modelLibraryPolish, "Cleanup & AI engine")
                Text(
                    """
                    Optional second step to format dictation, polish grammar, or drive offline AI Chat.
                    """
                )
            }

            if settings.dictationPolishProvider == .aiDefault {
                let modelLabel = aiSettings.defaultModel?.model ?? String(localized: "None selected")
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Using Default AI / Ollama Model: \(modelLabel)")
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: .medium))
                        Text("Dictation cleanup routes directly through the selected AI model below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Manage Providers…") { providersPresented = true }
                        .controlSize(.small)
                }
            } else if settings.dictationPolishProvider == .appleIntelligence {
                let status = AppleIntelligenceProvider.status()
                let fallbackText = status.message
                    ?? "Apple Intelligence unavailable — falls back to local GGUF automatically."
                Text(status.isAvailable ? "Apple Intelligence is ready on this Mac." : fallbackText)
                    .font(.system(size: settings.settingsRowSubtitleFontSize))
                    .foregroundStyle(status.isAvailable ? DashboardPalette.muted : DashboardPalette.rawAmber)
            } else if settings.dictationPolishProvider == .groq {
                Picker(selection: bSettings.dictationGroqPolishModel) {
                    Text("openai/gpt-oss-120b (Free · Large)").tag("openai/gpt-oss-120b")
                    Text("openai/gpt-oss-20b (Free · Fast)").tag("openai/gpt-oss-20b")
                    Text("qwen/qwen3.8-27b (Free)").tag("qwen/qwen3.8-27b")
                } label: {
                    SettingsRowTitle(.modelLibraryPolish, "Groq polish model")
                    Text("Speech cleanup and normalization via Groq cloud.")
                }

                groqKeyRow(bSettings: bSettings)
            }

            if let status = appleIntelligenceStatus, let reason = status.message {
                LabeledContent {
                    if status.isSupported {
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(AppleIntelligence.settingsURL)
                        }
                    }
                } label: {
                    Label(reason, systemImage: "apple.intelligence")
                        .foregroundStyle(.secondary)
                }
            }

            subsectionHeading(
                title: "On-Device GGUF Models (llama.cpp)",
                subtitle: "Run privately without internet for Dictation cleanup, AI Chat & Quick Actions.",
                systemImage: "cpu",
                badge: "Offline"
            )
            VStack(alignment: .leading, spacing: 2) {
                SettingsRowTitle(.modelLibraryPolish, "Local text models")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            ForEach(DictationTextModel.allCases) { textModel in
                localTextModelRow(textModel)
            }

            ollamaLocalModelsSubsection
        } header: {
            SettingsSectionHeader(.modelLibraryPolish)
        }
    }

    @ViewBuilder
    private var ollamaLocalModelsSubsection: some View {
        let existing = aiSettings.connections.first { $0.provider == .ollama }
        subsectionHeading(
            title: "Local Ollama Models",
            subtitle: "Self-hosted on this Mac and sized to your unified RAM.",
            systemImage: "desktopcomputer",
            badge: "Offline"
        )
        OllamaRAMRecommendationsGroup(
            baseURLString: existing?.baseURL ?? OllamaHardwareCatalog.defaultBaseURL,
            selectedModels: existing?.models ?? [],
            onAddOrActivate: { modelID in
                aiSettings.connectOrSyncOllama(
                    baseURLString: existing?.baseURL ?? OllamaHardwareCatalog.defaultBaseURL,
                    discoveredModels: [modelID],
                    autoSelectModel: modelID
                )
            }
        )
    }

    @ViewBuilder
    private func localTextModelRow(_ model: DictationTextModel) -> some View {
        let isSelected = settings.dictationLocalTextModel == model
        let isInstalled = coordinator.s1Downloader.isInstalled(model)
        let isDownloadingThis = coordinator.s1Downloader.isDownloading
            && coordinator.s1Downloader.activeDownloadModel == model
        let sizeText = formattedTextModelSize(for: model)

        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(model.title)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        modelPillBadge(
                            "Offline",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            model.quantizationBadge,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        modelPillBadge(
                            sizeText,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        ratingDots(filled: model.capabilityDots)
                        if isSelected {
                            modelPillBadge(
                                "Active",
                                foreground: DashboardPalette.rausch,
                                background: DashboardPalette.rauschSoft,
                                weight: .medium
                            )
                        }
                    }

                    Text(model.summary)
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(2)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if isDownloadingThis {
                    Button("Cancel") { coordinator.s1Downloader.cancelDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if isInstalled {
                    if !isSelected {
                        Button("Set Active") {
                            settings.dictationLocalTextModel = model
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    if case .localText(let current) = aiSettings.defaultModel, current == model.rawValue {
                        modelPillBadge(
                            "AI Default",
                            foreground: DashboardPalette.rausch,
                            background: DashboardPalette.rauschSoft,
                            weight: .medium
                        )
                    } else {
                        Button("Use for AI") {
                            aiSettings.setRoute(.localText, enabled: true)
                            aiSettings.select(.localText(model: model.rawValue))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Use \(model.title) as default szcast AI model")
                    }
                    Button {
                        removeTextModel(model)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(coordinator.s1Downloader.isDownloading)
                    .help("Remove \(model.title)")
                } else {
                    Button("Download") {
                        downloadErrorMessage = nil
                        coordinator.s1Downloader.download(model)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(coordinator.s1Downloader.isDownloading)

                    Button("Import…") { importLocalGGUFFile(for: model) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.s1Downloader.isDownloading)
                }
            }

            if isDownloadingThis, case .downloading(let progress, let statusText) = coordinator.s1Downloader.status {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: progress > 0 ? progress : nil)
                        .tint(DashboardPalette.rausch)
                    HStack {
                        Text(statusText)
                        Spacer()
                        if progress > 0 {
                            Text("\(Int(progress * 100))%").monospacedDigit()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)
                }
            }
            if coordinator.s1Downloader.activeDownloadModel == nil,
               case .error(let msg) = coordinator.s1Downloader.status,
               settings.dictationLocalTextModel == model
            {
                Text(msg).font(.caption).foregroundStyle(DashboardPalette.rausch)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 2B. Cloud Language Models, BYOK & Active Routing

    private var cloudBYOKAndRoutingSection: some View {
        let byokConnections = aiSettings.connections.filter { $0.provider != .ollama }

        return Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsRowTitle(.modelLibraryAIModels, "Bring Your Own Key (BYOK)")
                        Text(
                            """
                            Connect your own OpenAI, Anthropic Claude, Google Gemini, OpenRouter, \
                            or custom OpenAI-compatible endpoint.
                            """
                        )
                        .font(.system(size: settings.settingsRowSubtitleFontSize))
                        .foregroundStyle(DashboardPalette.muted)
                    }
                    Spacer()
                }

                HStack(spacing: Theme.Spacing.xs) {
                    quickBYOKButton("OpenAI", kind: .openAI)
                    quickBYOKButton("Anthropic", kind: .anthropic)
                    quickBYOKButton("Gemini", kind: .gemini)
                    quickBYOKButton("OpenRouter", kind: .openRouter)
                    quickBYOKButton("Custom URL", kind: .openAICompatible)
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 2)

            if !byokConnections.isEmpty {
                ForEach(byokConnections) { connection in
                    byokConnectionRow(connection)
                }
            }

            SettingsRow(
                title: "Providers",
                subtitle: providerSummary,
                anchor: .modelLibraryAIModels
            ) {
                Button("Manage All…") { providersPresented = true }
            }

            AIModelSelectionRows(
                selection: aiSettings.defaultModel,
                select: { $0.map(aiSettings.select) },
                modelLabel: {
                    SettingsRowTitle(.modelLibraryAIModels, "Default model")
                },
                effortLabel: {
                    SettingsRowTitle(.modelLibraryAIModels, "Reasoning effort")
                }
            )

            AIModelSelectionRows(
                selection: quickActionSettings.model,
                select: quickActionSettings.select,
                modelLabel: {
                    SettingsRowTitle(.modelLibraryAIModels, "Quick Actions model")
                    Text("Unless a specific Quick Action sets its own override.")
                },
                effortLabel: {
                    SettingsRowTitle(.modelLibraryAIModels, "Quick Actions reasoning effort")
                }
            )
        } header: {
            SettingsSectionHeader(.modelLibraryAIModels)
        } footer: {
            Text(
                """
                BYOK connections route directly to your accounts using encrypted local credentials. \
                Installed CLI tools (Codex, Claude Code, Cursor, OpenCode) live under Manage All.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func quickBYOKButton(_ title: String, kind: AIProviderKind) -> some View {
        Button {
            byokEditor = AIConnectionEditorTarget(
                connection: AIConnection(provider: kind),
                hasStoredKey: false,
                headers: [:],
                isNew: true
            )
        } label: {
            Label(title, systemImage: "plus")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func byokConnectionRow(_ connection: AIConnection) -> some View {
        let hasKey = byokKeyStatuses[connection.id] == true
        let host = URL(string: connection.baseURL)?.host() ?? connection.baseURL
        let icon = AIModelOption.icon(AIBrand.resolve(provider: connection.provider, model: connection.models.first ?? ""))

        HStack(spacing: Theme.Spacing.sm) {
            MenuIconImage(icon: icon, edge: Theme.Size.menuBrandIcon)
                .foregroundStyle(DashboardPalette.ink)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(connection.title)
                        .font(.system(size: settings.settingsRowTitleFontSize, weight: .medium))
                        .foregroundStyle(DashboardPalette.ink)
                    modelPillBadge(
                        "Cloud · BYOK",
                        foreground: DashboardPalette.muted,
                        background: DashboardPalette.surfaceSoft,
                        stroke: DashboardPalette.hairline
                    )
                    modelPillBadge(
                        hasKey ? "Key Ready" : "No Key",
                        foreground: hasKey ? DashboardPalette.liveGreen : DashboardPalette.rawAmber,
                        background: DashboardPalette.surfaceSoft,
                        stroke: DashboardPalette.hairline,
                        weight: .medium
                    )
                    if !connection.models.isEmpty {
                        modelPillBadge(
                            "\(connection.models.count) models",
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                    }
                }
                Text(host)
                    .font(.system(size: settings.settingsRowSubtitleFontSize))
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.Spacing.sm)

            Button("Edit…") { openBYOKEditor(for: connection) }
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button {
                pendingRemoval = connection
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Remove \(connection.title)")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers & Actions

    private func subsectionHeading(
        title: String,
        subtitle: String,
        systemImage: String,
        badge: String
    ) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(DashboardPalette.muted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DashboardPalette.ink)
                    modelPillBadge(
                        badge,
                        foreground: DashboardPalette.muted,
                        background: DashboardPalette.surfaceSoft,
                        stroke: DashboardPalette.hairline
                    )
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func ratingDots(filled: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Circle()
                    .fill(index < filled ? DashboardPalette.rausch : DashboardPalette.hairline)
                    .frame(width: 5, height: 5)
            }
        }
        .accessibilityLabel("Capability \(filled) out of 5")
    }

    @ViewBuilder
    private func groqKeyRow(bSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                SettingsRowTitle(.modelLibrarySpeech, "Groq API key")
                Spacer()
                SecureField("gsk_...", text: bSettings.groqAPIKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Button {
                    if let url = URL(string: "https://console.groq.com/keys") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Get Key", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
            }
            let key = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.hasPrefix("gsk_") {
                Label("Stored securely on this Mac.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.liveGreen)
            } else if key.isEmpty {
                Label("Required for Groq cloud speech or cleanup.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.rawAmber)
            }
        }
    }

    @ViewBuilder
    private func deepgramKeyRow(bSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                SettingsRowTitle(.modelLibrarySpeech, "Deepgram API key")
                Spacer()
                SecureField("Deepgram API key", text: bSettings.deepgramAPIKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Button {
                    if let url = URL(string: "https://console.deepgram.com/") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Get Key", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
            }
            let key = settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                Label("Stored securely on this Mac.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.liveGreen)
            } else {
                Label("Required for Deepgram cloud speech recognition.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.rawAmber)
            }
        }
    }

    @ViewBuilder
    private func downloadProgressBar(received: Int64, total: Int64) -> some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: Double(received), total: Double(total))
                    .tint(DashboardPalette.rausch)
                HStack {
                    Text("\(received.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))")
                    Spacer()
                    Text(Double(received) / Double(total), format: .percent.precision(.fractionLength(0)))
                }
                .font(.caption)
                .foregroundStyle(DashboardPalette.muted)
                .monospacedDigit()
            }
        } else {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(DashboardPalette.rausch)
        }
    }

    @ViewBuilder
    private func modelPillBadge(
        _ text: String,
        foreground: Color,
        background: Color,
        stroke: Color? = nil,
        weight: Font.Weight = .regular
    ) -> some View {
        Text(text)
            .font(.caption2.weight(weight))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(background))
            .overlay(
                Capsule().strokeBorder(stroke ?? .clear, lineWidth: stroke == nil ? 0 : 1)
            )
    }

    private func formattedModelSize(for model: DictationModel) -> String {
        if let bytes = modelSizes[model] {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "~\(model.approximateInstalledMegabytes) MB"
    }

    private func formattedTextModelSize(for model: DictationTextModel) -> String {
        if let bytes = textModelSizes[model] {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "~\(model.approximateMegabytes) MB"
    }

    private var appleIntelligenceStatus: AppleIntelligenceStatus? {
        aiSettings.isAppleIntelligenceAvailable() ? nil : AppleIntelligenceProvider.status()
    }

    private var providerSummary: String {
        var providers: [String] = []
        if subscription.isConnected { providers.append("Codex") }
        for kind in InstalledAIKind.managedCLIKinds
        where installedAI.status(for: kind).isReady {
            providers.append(kind.title)
        }
        if !aiSettings.connections.isEmpty {
            let count = aiSettings.connections.count
            providers.append(String(localized: "\(count) connections"))
        }
        return providers.isEmpty
            ? String(localized: "No external providers ready") : providers.joined(separator: ", ")
    }

    private func refreshBYOKSnapshots() {
        let snapshot = AIConnectionKeychainHelper.loadSnapshot(for: aiSettings.connections)
        byokKeyStatuses = snapshot.keyStatuses
        if snapshot.hadError {
            byokErrorMessage = String(localized: "Could not verify saved API key status.")
        }
    }

    private func openBYOKEditor(for connection: AIConnection) {
        do {
            byokEditor = AIConnectionEditorTarget(
                connection: connection,
                hasStoredKey: byokKeyStatuses[connection.id] == true,
                headers: try AIConnectionKeychainHelper.headers(for: connection.id),
                isNew: false
            )
        } catch {
            byokErrorMessage = String(localized: "Saved custom headers could not be unlocked.")
        }
    }

    private func saveBYOKConnection(
        _ connection: AIConnection, key: String, headers: [String: String], isNew: Bool
    ) -> String? {
        let failure = AIConnectionKeychainHelper.save(
            connection,
            key: key,
            headers: headers,
            isNew: isNew,
            hasStoredKey: byokKeyStatuses[connection.id] == true,
            settings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        if let failure {
            return failure
        }
        byokEditor = nil
        refreshBYOKSnapshots()
        return nil
    }

    private func syncAISelection() {
        aiSettings.reconcile(subscription: subscription, installedAI: installedAI)
    }

    private func activateSpeechModel(_ model: DictationModel) {
        coordinator.activateLocalModel(model)
    }

    private func importCustomModelFolder(for model: DictationModel) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Local Folder for \(model.title)")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folder = panel.url {
            coordinator.models.setCustomDirectory(folder, for: model)
            if !coordinator.models.isInstalled(model) {
                coordinator.models.setCustomDirectory(nil, for: model)
                downloadErrorMessage = String(localized: "Selected folder is missing required model files for \(model.title).")
            } else {
                downloadErrorMessage = nil
            }
        }
    }

    private func downloadSpeechModel(_ model: DictationModel) {
        downloadErrorMessage = nil
        Task {
            do {
                try await coordinator.models.download(model)
                coordinator.models.refreshInstalledModels()
                if let bytes = await coordinator.models.installedSize(model) {
                    modelSizes[model] = bytes
                }
            } catch is CancellationError {
                // User cancelled download.
            } catch {
                downloadErrorMessage = String(localized: "Failed to download \(model.title): \(error.localizedDescription)")
            }
        }
    }

    private func removeSpeechModel(_ model: DictationModel) {
        Task {
            await coordinator.removeModel(model)
            coordinator.models.refreshInstalledModels()
            modelSizes[model] = nil
        }
    }

    private func removeTextModel(_ model: DictationTextModel) {
        Task {
            try? await coordinator.s1Downloader.removeModel(model)
            textModelSizes[model] = nil
        }
    }

    private func downloadSupportModel(_ support: DictationSupportModel) {
        downloadErrorMessage = nil
        Task {
            do {
                _ = try await coordinator.models.downloadSupportModel(support)
                coordinator.models.refreshInstalledModels()
                if let bytes = await coordinator.models.installedSupportSize(support) {
                    supportSizes[support] = bytes
                }
            } catch is CancellationError {
                // User cancelled download.
            } catch {
                downloadErrorMessage = String(localized: "Failed to download \(support.title): \(error.localizedDescription)")
            }
        }
    }

    private func removeSupportModel(_ support: DictationSupportModel) {
        Task {
            try? await coordinator.models.deleteSupportModel(support)
            coordinator.models.refreshInstalledModels()
            supportSizes[support] = nil
        }
    }

    private func importLocalGGUFFile(for model: DictationTextModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Select \(model.fileName)"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                try? await coordinator.s1Downloader.importModelFile(from: url, as: model)
                if let bytes = coordinator.s1Downloader.installedSize(model) {
                    textModelSizes[model] = bytes
                }
            }
        }
    }

    private func refreshLibraryStatus() async {
        coordinator.models.refreshInstalledModels()
        await coordinator.s1Downloader.checkStatus()
        for model in DictationModel.allCases where coordinator.models.isInstalled(model) {
            if let size = await coordinator.models.installedSize(model) {
                modelSizes[model] = size
            }
        }
        for textModel in DictationTextModel.allCases where coordinator.s1Downloader.isInstalled(textModel) {
            if let size = coordinator.s1Downloader.installedSize(textModel) {
                textModelSizes[textModel] = size
            }
        }
        for support in DictationSupportModel.allCases where coordinator.models.isSupportInstalled(support) {
            if let size = await coordinator.models.installedSupportSize(support) {
                supportSizes[support] = size
            }
        }
    }
}

private extension DictationModel {
    var superwhisperSpeedBadge: String {
        switch self {
        case .ultra: "~85×"
        case .redux: "~118×"
        case .v2: "~133×"
        case .ctc: "~125×"
        case .ctcSmall: "~160×"
        case .nemotron: "Streaming"
        case .speechAnalyzer: "Neural Engine"
        case .qwenSmall: "Fast"
        case .qwenLarge: "Accurate"
        case .sravaani: "Indic TDT"
        case .whisperApex, .indicFlex: "Phonetic"
        }
    }
}

private extension DictationTextModel {
    var capabilityDots: Int {
        switch self {
        case .smolLM2: 2
        case .s1Mini, .qwen25Small: 3
        case .qwen3Small, .llama32OneB: 4
        case .gemma3OneB: 5
        }
    }
}
