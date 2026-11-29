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

    @State private var selectedFamilyFilter: DictationModel.Family?
    @State private var modelSizes: [DictationModel: Int64] = [:]
    @State private var textModelSizes: [DictationTextModel: Int64] = [:]
    @State private var supportSizes: [DictationSupportModel: Int64] = [:]
    @State private var providersPresented = false
    @State private var downloadErrorMessage: String?

    private var filteredSpeechModels: [DictationModel] {
        guard let selectedFamilyFilter else { return DictationModel.allCases }
        return DictationModel.allCases.filter { $0.family == selectedFamilyFilter }
    }

    var body: some View {
        @Bindable var bSettings = settings

        Form {
            if let downloadErrorMessage {
                Section {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DashboardPalette.rausch)
                        Text(downloadErrorMessage)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.body)
                        Spacer()
                        Button("Dismiss") { self.downloadErrorMessage = nil }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            speechRecognitionSection(bSettings: $bSettings)
            audioToolsSection
            voicePolishSection(bSettings: $bSettings)
            aiAndQuickActionsSection
            ollamaLocalModelsSection
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.modelLibrary)
        .settingsEditorPanel(isPresented: $providersPresented) {
            AIProvidersPanel(onDone: { providersPresented = false })
        }
        .task {
            core.applyInstalledAILifecycle()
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
        .onChange(of: subscription.models) { syncAISelection() }
        .onChange(of: subscription.phase) { syncAISelection() }
        .onChange(of: installedAI.statuses) { syncAISelection() }
    }

    // MARK: - Dictation Models: Speech Recognition (ASR)

    @ViewBuilder
    private func speechRecognitionSection(bSettings: Bindable<AppSettings>) -> some View {
        Section {
            Picker(selection: bSettings.dictationTranscriptionProvider) {
                ForEach(DictationTranscriptionProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            } label: {
                SettingsRowTitle(.modelLibrarySpeech, "Transcription engine")
                Text("Choose between on-device Local models or Cloud speech APIs.")
            }

            if settings.dictationTranscriptionProvider == .local {
                Picker(selection: $selectedFamilyFilter) {
                    Text("All families").tag(DictationModel.Family?.none)
                    ForEach(DictationModel.Family.allCases) { family in
                        Text(family.rawValue).tag(Optional(family))
                    }
                } label: {
                    SettingsRowTitle(.modelLibrarySpeech, "Speech model")
                    Text("Download offline CoreML models first, then choose which model is active.")
                }

                ForEach(filteredSpeechModels) { model in
                    speechModelRow(model)
                }
            } else {
                Picker(selection: bSettings.dictationCloudSpeechProvider) {
                    ForEach(DictationCloudSpeechProvider.allCases) { cloud in
                        Text(cloud.title).tag(cloud)
                    }
                } label: {
                    SettingsRowTitle(.modelLibrarySpeech, "Cloud provider")
                    Text("Select a cloud speech-to-text provider and supply its API key.")
                }

                if settings.dictationCloudSpeechProvider == .groq {
                    Picker(selection: bSettings.dictationGroqTranscriptionModel) {
                        Text("whisper-large-v3-turbo (Free)").tag("whisper-large-v3-turbo")
                    } label: {
                        SettingsRowTitle(.modelLibrarySpeech, "Groq STT model")
                        Text("Cloud speech recognition powered by Groq LPU hardware (~250ms).")
                    }

                    groqKeyRow(bSettings: bSettings)
                } else {
                    Picker(selection: bSettings.dictationDeepgramModel) {
                        Text("nova-3 (Recommended)").tag("nova-3")
                        Text("nova-3-medical").tag("nova-3-medical")
                        Text("nova-2").tag("nova-2")
                        Text("whisper-large").tag("whisper-large")
                    } label: {
                        SettingsRowTitle(.modelLibrarySpeech, "Deepgram model")
                        Text("Low-latency cloud speech recognition powered by Deepgram.")
                    }

                    deepgramKeyRow(bSettings: bSettings)
                }
            }
        } header: {
            SettingsSectionHeader(.modelLibrarySpeech)
        }
    }

    @ViewBuilder
    private func speechModelRow(_ model: DictationModel) -> some View {
        let isSelected = settings.dictationModel == model
        let isInstalled = coordinator.models.isInstalled(model)
        let isDownloading = coordinator.models.downloading == model
        let isRemoving = coordinator.models.removing == model
        let isHot = coordinator.models.loadedModel == model && coordinator.models.isWorkerRunning
        let isPrewarming = !isHot && coordinator.models.isPrewarming && isSelected
        let isRecommended = model == DictationModel.recommended(forLanguage: settings.dictationLanguage)
        let sizeText = model == .speechAnalyzer ? String(localized: "Built-in · 0 MB") : formattedModelSize(for: model)

        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(model.title)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        modelPillBadge(
                            sizeText,
                            foreground: DashboardPalette.muted,
                            background: DashboardPalette.surfaceSoft,
                            stroke: DashboardPalette.hairline
                        )
                        if isRecommended {
                            modelPillBadge(
                                "Recommended",
                                foreground: DashboardPalette.ink,
                                background: DashboardPalette.surfaceStrong,
                                stroke: DashboardPalette.hairline,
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
                            Circle().fill(DashboardPalette.liveGreen).frame(width: 6, height: 6)
                            Text("Loaded").font(.caption2).foregroundStyle(DashboardPalette.liveGreen)
                        } else if isPrewarming {
                            Circle().fill(DashboardPalette.rawAmber).frame(width: 6, height: 6)
                            Text("Warming…").font(.caption2).foregroundStyle(DashboardPalette.rawAmber)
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

    // MARK: - Dictation Models: Audio Intelligence (VAD & Diarization)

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

    // MARK: - Text Models: Local GGUF & Cloud Polish

    @ViewBuilder
    private func voicePolishSection(bSettings: Bindable<AppSettings>) -> some View {
        Section {
            Picker(selection: bSettings.dictationPolishProvider) {
                ForEach(DictationPolishProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            } label: {
                SettingsRowTitle(.modelLibraryPolish, "Cleanup & AI engine")
                Text(
                    """
                    Text models below power both Dictation cleanup/formatting and szcast AI \
                    (Chat, Quick Actions & Notetaker).
                    """
                )
            }

            if settings.dictationPolishProvider == .aiDefault {
                let modelLabel = aiSettings.defaultModel?.model ?? String(localized: "None selected")
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Using Default AI / Ollama Model: \(modelLabel)")
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: .medium))
                        Text("Dictation cleanup routes directly through the active Text Model below.")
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

            VStack(alignment: .leading, spacing: 2) {
                SettingsRowTitle(.modelLibraryPolish, "Local text models")
                Text(
                    """
                    Download GGUF models for local Dictation cleanup — also selectable in szcast AI \
                    & Quick Actions.
                    """
                )
                .font(.system(size: settings.settingsRowSubtitleFontSize))
                .foregroundStyle(DashboardPalette.muted)
            }

            ForEach(DictationTextModel.allCases) { textModel in
                localTextModelRow(textModel)
            }
        } header: {
            SettingsSectionHeader(.modelLibraryPolish)
        } footer: {
            Text(
                """
                Downloaded Local GGUF models serve Dictation cleanup and appear under Local Text \
                Models in szcast AI & Quick Actions.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func localTextModelRow(_ model: DictationTextModel) -> some View {
        let isSelected = settings.dictationLocalTextModel == model
        let isInstalled = coordinator.s1Downloader.isInstalled(model)
        let isDownloadingThis = coordinator.s1Downloader.isDownloading && coordinator.s1Downloader.activeDownloadModel == model
        let sizeText = formattedTextModelSize(for: model)

        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(model.title)
                            .font(.system(size: settings.settingsRowTitleFontSize, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(DashboardPalette.ink)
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

    // MARK: - Text Models: AI Chat & Quick Actions LLMs

    private var aiAndQuickActionsSection: some View {
        Section {
            SettingsRow(
                title: "Providers",
                subtitle: providerSummary,
                anchor: .modelLibraryAIModels
            ) {
                Button("Manage…") { providersPresented = true }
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
            Text("Manage cloud providers, API keys, and default local or cloud LLMs for AI Chat and Quick Actions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var ollamaLocalModelsSection: some View {
        let existing = aiSettings.connections.first { $0.provider == .ollama }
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

    // MARK: - Helpers & Actions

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
                Label("Stored securely in macOS Keychain.", systemImage: "checkmark.circle.fill")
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
                Label("Stored securely in macOS Keychain.", systemImage: "checkmark.circle.fill")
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
            providers.append(String(localized: "\(count) API connections"))
        }
        return providers.isEmpty
            ? String(localized: "No external providers ready") : providers.joined(separator: ", ")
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
