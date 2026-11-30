import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ModelLibraryCategory: String, CaseIterable, Identifiable {
    case voice = "Voice"
    case text = "Text Models"
    case byok = "BYOK & Routing"

    var id: Self { self }
}

private struct BYOKTextModelEntry: Identifiable {
    let connection: AIConnection
    let model: String

    var id: String { "\(connection.id.uuidString):\(model)" }
}

struct ModelLibrarySettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(AISettingsStore.self) private var aiSettings
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI
    @Environment(QuickActionSettingsStore.self) private var quickActionSettings
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var selectedCategory: ModelLibraryCategory = .voice
    @State private var searchQuery = ""
    @State private var installedOnly = false

    @State private var modelSizes: [DictationModel: Int64] = [:]
    @State private var textModelSizes: [DictationTextModel: Int64] = [:]
    @State private var providersPresented = false
    @State private var byokEditor: AIConnectionEditorTarget?
    @State private var pendingRemoval: AIConnection?
    @State private var byokKeyStatuses: [UUID: Bool] = [:]
    @State private var byokErrorMessage: String?
    @State private var downloadErrorMessage: String?

    var body: some View {
        @Bindable var bSettings = settings

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 22) {
                headerAndBentoStrip
                searchAndCategoryBar

                if let errorText = downloadErrorMessage ?? byokErrorMessage {
                    errorBanner(errorText)
                }

                if isEmptySearchResult {
                    emptySearchCard
                } else {
                    if showsVoiceSection {
                        voiceSection(bSettings: $bSettings)
                    }
                    if showsTextModelsSection {
                        textModelsSection
                    }
                    if showsBYOKSection {
                        byokAndRoutingSection
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.modelLibrary)
        .onChange(of: navigation.scrollRequest) { _, request in
            if request?.target.tab == .modelLibrary {
                switch request?.target.anchor {
                case .modelLibraryAIModels:
                    selectedCategory = .byok
                case .modelLibraryTextModels:
                    selectedCategory = .text
                default:
                    selectedCategory = .voice
                }
                searchQuery = ""
                installedOnly = false
            }
        }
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

    // MARK: - Header & Clickable Pipeline Bento Strip

    private var headerAndBentoStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Model Library")
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Voice engines, local text models & BYOK routing.")
                    .font(.system(size: 13))
                    .foregroundStyle(DashboardPalette.muted)
            }

            HStack(spacing: 12) {
                DashboardBentoStatCard(
                    eyebrow: "1 · VOICE",
                    title: activeVoiceLabel,
                    statusText: activeVoiceIsCloud ? "Cloud · BYOK" : "On-Device",
                    statusColor: activeVoiceIsCloud ? DashboardPalette.rausch : DashboardPalette.liveGreen,
                    isSelected: selectedCategory == .voice
                ) {
                    selectCategory(.voice)
                }

                DashboardBentoStatCard(
                    eyebrow: "2 · TEXT MODELS",
                    title: textModelsBentoTitle,
                    statusText: textModelsBentoStatus,
                    statusColor: textModelsBentoStatusColor,
                    isSelected: selectedCategory == .text
                ) {
                    selectCategory(.text)
                }

                DashboardBentoStatCard(
                    eyebrow: "3 · BYOK & ROUTING",
                    title: byokBentoTitle,
                    statusText: providerSummary,
                    statusColor: readyBYOKCount > 0 ? DashboardPalette.liveGreen : DashboardPalette.muted,
                    isSelected: selectedCategory == .byok
                ) {
                    selectCategory(.byok)
                }
            }
        }
    }

    private func selectCategory(_ category: ModelLibraryCategory) {
        withAnimation(DashboardCardMotion.gentle) {
            selectedCategory = category
        }
    }

    private var searchAndCategoryBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardSearchPill(
                "Search models, sizes, or providers…",
                text: $searchQuery,
                clearAccessibilityLabel: String(localized: "Clear model search")
            ) {
                Button {
                    withAnimation(DashboardCardMotion.gentle) { installedOnly.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(installedOnly ? DashboardPalette.liveGreen : DashboardPalette.muted.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text("Installed")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(installedOnly ? DashboardPalette.selectedSegmentInk : DashboardPalette.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(installedOnly ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft)
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 20) {
                ForEach(ModelLibraryCategory.allCases) { category in
                    DashboardUnderlineTab(
                        title: category.rawValue,
                        isSelected: selectedCategory == category
                    ) {
                        withAnimation(DashboardCardMotion.gentle) { selectedCategory = category }
                    }
                }
                Spacer(minLength: 0)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(DashboardPalette.hairline)
                    .frame(height: 1)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DashboardPalette.rausch)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            Button("Dismiss") {
                downloadErrorMessage = nil
                byokErrorMessage = nil
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DashboardPalette.rausch)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DashboardPalette.rauschSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DashboardPalette.rauschGlowStroke, lineWidth: 1)
        )
    }

    private var emptySearchCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24))
                .foregroundStyle(DashboardPalette.muted)
            Text("No matching models")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DashboardPalette.ink)
            Text("Try another search term or show all models.")
                .font(.system(size: 12))
                .foregroundStyle(DashboardPalette.muted)
            Button("Reset Filters") {
                searchQuery = ""
                installedOnly = false
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(DashboardPalette.rausch))
        }
        .dashboardSurfaceCard(padding: 28, alignment: .center)
    }

    // MARK: - Section 1: Voice Models

    private var twoColGrid: [GridItem] {
        [GridItem(.adaptive(minimum: 255), spacing: 12, alignment: .top)]
    }

    @ViewBuilder
    private func voiceSection(bSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .modelLibrarySpeech,
                trailingText: "\(filteredLocalVoiceModels.count) local · \(showsCloudVoiceCards ? 2 : 0) cloud"
            )

            if showsCloudVoiceCards {
                LazyVGrid(columns: twoColGrid, spacing: 12) {
                    groqVoiceCard(bSettings: bSettings)
                    deepgramVoiceCard(bSettings: bSettings)
                }
            }

            if !filteredLocalVoiceModels.isEmpty {
                LazyVGrid(columns: twoColGrid, spacing: 12) {
                    ForEach(filteredLocalVoiceModels) { model in
                        localVoiceCard(model)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func groqVoiceCard(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .groq
        let hasKey = !settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasEnabledBYOKGroqConnection

        SettingsInteractiveCard(isActive: isActive) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    guard hasKey else { return }
                    settings.dictationCloudSpeechProvider = .groq
                    settings.dictationTranscriptionProvider = .cloud
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Groq · Whisper Large v3")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                            Text("Cloud BYOK · ~250ms · 100+ langs")
                                .font(.system(size: 12))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer(minLength: 6)
                        if isActive {
                            DashboardStatusBadge(text: "Active", style: .rausch)
                        } else if hasKey {
                            DashboardStatusBadge(text: "Click to use", style: .neutral)
                        } else {
                            DashboardStatusBadge(text: "Cloud", style: .neutral)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(DashboardPalette.hairline)

                groqKeyInputBlock(bSettings: bSettings) {
                    SettingsRowTitle(.modelLibrarySpeech, "Groq API key")
                }
            }
        }
    }

    @ViewBuilder
    private func groqKeyInputBlock<TitleView: View>(
        bSettings: Bindable<AppSettings>,
        @ViewBuilder titleView: () -> TitleView
    ) -> some View {
        let directKey = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasBYOK = hasEnabledBYOKGroqConnection

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                titleView()
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DashboardPalette.muted)
                Circle()
                    .fill(!directKey.isEmpty || hasBYOK ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                    .frame(width: 6, height: 6)
                if directKey.isEmpty, hasBYOK {
                    Text("Using BYOK Groq key")
                        .font(.system(size: 11))
                        .foregroundStyle(DashboardPalette.liveGreen)
                }
                Spacer()
                Button {
                    if let url = URL(string: "https://console.groq.com/keys") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Key", systemImage: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                }
                .buttonStyle(.plain)
            }

            SecureField("gsk_...", text: bSettings.groqAPIKey)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    private func deepgramVoiceCard(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .deepgram
        let key = settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        SettingsInteractiveCard(isActive: isActive) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    guard !key.isEmpty else { return }
                    settings.dictationCloudSpeechProvider = .deepgram
                    settings.dictationTranscriptionProvider = .cloud
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Deepgram · \(settings.dictationDeepgramModel)")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                            Text("Cloud BYOK · 23× speed")
                                .font(.system(size: 12))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer(minLength: 6)
                        if isActive {
                            DashboardStatusBadge(text: "Active", style: .rausch)
                        } else if !key.isEmpty {
                            DashboardStatusBadge(text: "Click to use", style: .neutral)
                        } else {
                            DashboardStatusBadge(text: "Cloud", style: .neutral)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(DashboardPalette.hairline)

                HStack {
                    SettingsRowTitle(.modelLibrarySpeech, "Deepgram model")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Picker("", selection: bSettings.dictationDeepgramModel) {
                        Text("nova-3").tag("nova-3")
                        Text("nova-3-medical").tag("nova-3-medical")
                        Text("nova-2").tag("nova-2")
                        Text("whisper-large").tag("whisper-large")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        SettingsRowTitle(.modelLibrarySpeech, "Deepgram API key")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DashboardPalette.muted)
                        Circle()
                            .fill(key.isEmpty ? DashboardPalette.rawAmber : DashboardPalette.liveGreen)
                            .frame(width: 6, height: 6)
                        Spacer()
                        Button {
                            if let url = URL(string: "https://console.deepgram.com/") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Label("Key", systemImage: "arrow.up.right")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .buttonStyle(.plain)
                    }

                    SecureField("Deepgram API key", text: bSettings.deepgramAPIKey)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(DashboardPalette.surfaceSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                        )
                }
            }
        }
    }

    @ViewBuilder
    private func localVoiceCard(_ model: DictationModel) -> some View {
        let isSelected = settings.dictationTranscriptionProvider == .local && settings.dictationModel == model
        let isInstalled = coordinator.models.isInstalled(model)
        let isDownloading = coordinator.models.downloading == model
        let isRemoving = coordinator.models.removing == model
        let isHot = coordinator.models.loadedModel == model && coordinator.models.isWorkerRunning
        let isPrewarming = !isHot && coordinator.models.isPrewarming && isSelected
        let isRecommended = model == DictationModel.recommended(forLanguage: settings.dictationLanguage)
        let sizeText = formattedModelSize(for: model)

        SettingsInteractiveCard(isActive: isSelected) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if isInstalled {
                        activateSpeechModel(model)
                    } else if coordinator.models.downloading == nil && !isRemoving {
                        downloadSpeechModel(model)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(model.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DashboardPalette.ink)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if isSelected {
                                DashboardStatusBadge(text: "Active", style: .rausch)
                            } else if isRecommended {
                                DashboardStatusBadge(text: "Recommended", style: .rauschSoft)
                            } else if isInstalled {
                                Circle().fill(DashboardPalette.liveGreen).frame(width: 7, height: 7)
                            }
                        }

                        Text("\(sizeText) · \(model.coverage) · \(model.superwhisperSpeedBadge)")
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isDownloading, let progress = coordinator.models.downloadProgress {
                    HStack(spacing: 8) {
                        downloadProgressBar(received: progress.received, total: progress.total)
                        DashboardCircleIconButton(systemImage: "xmark", helpText: "Cancel download") {
                            coordinator.models.cancelDownload()
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        if isSelected {
                            if isHot {
                                HStack(spacing: 4) {
                                    Circle().fill(DashboardPalette.liveGreen).frame(width: 6, height: 6)
                                    Text("Loaded in memory").font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(DashboardPalette.liveGreen)
                                }
                            } else if isPrewarming {
                                Text("Warming…").font(.system(size: 11)).foregroundStyle(DashboardPalette.muted)
                            } else {
                                DashboardSecondaryPillButton("Prewarm") { coordinator.models.prewarm(model) }
                            }
                        } else if isInstalled {
                            Text("Click card to activate")
                                .font(.system(size: 11))
                                .foregroundStyle(DashboardPalette.muted)
                        } else {
                            DashboardSecondaryPillButton(
                                "Download",
                                disabled: coordinator.models.downloading != nil || isRemoving
                            ) {
                                downloadSpeechModel(model)
                            }
                        }

                        Spacer(minLength: 0)

                        if !isInstalled {
                            DashboardCircleIconButton(systemImage: "folder", helpText: "Use existing local model folder…") {
                                importCustomModelFolder(for: model)
                            }
                        } else {
                            DashboardCircleIconButton(
                                systemImage: "trash",
                                helpText: "Remove \(model.title)",
                                disabled: coordinator.models.transcribing || isRemoving || coordinator.models.removing != nil
                            ) {
                                removeSpeechModel(model)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Section 2: Text Models

    private var textModelsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .modelLibraryTextModels,
                trailingText: textModelsTrailingSummary
            )

            if !filteredBYOKTextModels.isEmpty {
                Text("BYOK text models")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DashboardPalette.muted)

                LazyVGrid(columns: twoColGrid, spacing: 12) {
                    ForEach(filteredBYOKTextModels) { entry in
                        byokTextModelCard(entry)
                    }
                }
            }

            if !filteredTextModels.isEmpty {
                SettingsRowTitle(.modelLibraryTextModels, "Local text models")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DashboardPalette.muted)

                LazyVGrid(columns: twoColGrid, spacing: 12) {
                    ForEach(filteredTextModels) { textModel in
                        localTextModelCard(textModel)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func byokTextModelCard(_ entry: BYOKTextModelEntry) -> some View {
        let host = connectionHostLabel(entry.connection.baseURL)
        let hasKey = byokKeyStatuses[entry.connection.id] == true
        let isReady = hasKey || AIEndpointPolicy.isLoopback(entry.connection.baseURL)
        let icon = AIModelOption.icon(for: entry.connection.provider, model: entry.model)
        let isAIDefault = isBYOKSelectedForAI(entry)
        let isCleanupDefault = isBYOKSelectedForCleanup(entry)

        let aiBinding = Binding<Bool>(
            get: { isBYOKSelectedForAI(entry) },
            set: { enabled in
                if enabled {
                    selectBYOKTextModel(entry)
                } else if isBYOKSelectedForAI(entry) {
                    aiSettings.clearDefaultModel()
                }
            }
        )
        let cleanupBinding = Binding<Bool>(
            get: { isBYOKSelectedForCleanup(entry) },
            set: { enabled in
                if enabled {
                    selectBYOKCleanupModel(entry)
                } else if isBYOKSelectedForCleanup(entry) {
                    aiSettings.selectCleanup(nil)
                    settings.dictationS1Enabled = false
                }
            }
        )

        SettingsInteractiveCard(isActive: isAIDefault || isCleanupDefault) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        MenuIconImage(icon: icon, edge: 14)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(entry.model)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Circle()
                            .fill(isReady ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                            .frame(width: 7, height: 7)

                        DashboardCircleIconButton(
                            systemImage: "pencil",
                            helpText: "Edit \(entry.connection.title)…"
                        ) {
                            openBYOKEditor(for: entry.connection)
                        }
                        DashboardCircleIconButton(
                            systemImage: "trash",
                            helpText: "Remove \(entry.model)"
                        ) {
                            removeBYOKModel(entry.model, from: entry.connection)
                        }
                    }

                    Text("\(entry.connection.title) · \(host)")
                        .font(.system(size: 12))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }

                textModelRoleToggles(useWithAI: aiBinding, useForCleanup: cleanupBinding)
            }
        }
    }

    @ViewBuilder
    private func localTextModelCard(_ model: DictationTextModel) -> some View {
        let isInstalled = coordinator.s1Downloader.isInstalled(model)
        let isDownloadingThis = coordinator.s1Downloader.isDownloading
            && coordinator.s1Downloader.activeDownloadModel == model
        let sizeText = formattedTextModelSize(for: model)
        let isAIDefault = isLocalSelectedForAI(model)
        let isCleanupDefault = isLocalSelectedForCleanup(model)

        let aiBinding = Binding<Bool>(
            get: { isLocalSelectedForAI(model) },
            set: { enabled in
                if enabled {
                    aiSettings.setRoute(.localText, enabled: true)
                    aiSettings.select(.localText(model: model.rawValue))
                } else if isLocalSelectedForAI(model) {
                    aiSettings.clearDefaultModel()
                }
            }
        )
        let cleanupBinding = Binding<Bool>(
            get: { isLocalSelectedForCleanup(model) },
            set: { enabled in
                if enabled {
                    aiSettings.selectCleanup(nil)
                    settings.dictationPolishProvider = .localS1
                    settings.dictationLocalTextModel = model
                    settings.dictationS1Enabled = true
                } else if isLocalSelectedForCleanup(model) {
                    settings.dictationS1Enabled = false
                }
            }
        )

        SettingsInteractiveCard(isActive: isAIDefault || isCleanupDefault) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(model.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if isInstalled {
                            Circle().fill(DashboardPalette.liveGreen).frame(width: 7, height: 7)
                            DashboardCircleIconButton(
                                systemImage: "trash",
                                helpText: "Remove \(model.title)",
                                disabled: coordinator.s1Downloader.isDownloading
                            ) {
                                removeTextModel(model)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text("\(sizeText) · \(model.quantizationBadge)")
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.muted)
                        Spacer()
                        ratingDots(filled: model.capabilityDots)
                    }
                }

                if isDownloadingThis, case .downloading(let progress, let statusText) = coordinator.s1Downloader.status {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: progress > 0 ? progress : nil)
                                .tint(DashboardPalette.rausch)
                            HStack {
                                Text(statusText)
                                Spacer()
                                if progress > 0 {
                                    Text("\(Int(progress * 100))%").monospacedDigit()
                                }
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                        }
                        DashboardCircleIconButton(systemImage: "xmark", helpText: "Cancel download") {
                            coordinator.s1Downloader.cancelDownload()
                        }
                    }
                } else if isInstalled {
                    textModelRoleToggles(useWithAI: aiBinding, useForCleanup: cleanupBinding)
                } else {
                    HStack(spacing: 8) {
                        DashboardSecondaryPillButton(
                            "Download",
                            disabled: coordinator.s1Downloader.isDownloading
                        ) {
                            downloadErrorMessage = nil
                            coordinator.s1Downloader.download(model)
                        }
                        Spacer(minLength: 0)
                        DashboardSecondaryPillButton(
                            "Import…",
                            disabled: coordinator.s1Downloader.isDownloading
                        ) {
                            importLocalGGUFFile(for: model)
                        }
                    }
                }

                if coordinator.s1Downloader.activeDownloadModel == nil,
                   case .error(let msg) = coordinator.s1Downloader.status,
                   (coordinator.s1Downloader.failedDownloadModel ?? settings.dictationLocalTextModel) == model
                {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.rausch)
                }
            }
        }
    }

    @ViewBuilder
    private func textModelRoleToggles(
        useWithAI: Binding<Bool>,
        useForCleanup: Binding<Bool>
    ) -> some View {
        VStack(spacing: 6) {
            Divider().overlay(DashboardPalette.hairline)

            HStack(spacing: 8) {
                Text("Use with AI")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DashboardPalette.ink)
                Spacer(minLength: 8)
                Toggle("", isOn: useWithAI)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(DashboardPalette.rausch)
            }

            HStack(spacing: 8) {
                Text("Use for Cleanup")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DashboardPalette.ink)
                Spacer(minLength: 8)
                Toggle("", isOn: useForCleanup)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(DashboardPalette.rausch)
            }
        }
    }

    // MARK: - Section 3: BYOK & Routing

    private var byokAndRoutingSection: some View {
        let byokConnections = filteredBYOKConnections

        return VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .modelLibraryAIModels,
                trailingText: byokBentoTitle
            )

            VStack(alignment: .leading, spacing: 14) {
                SettingsRowTitle(.modelLibraryAIModels, "Bring Your Own Key (BYOK)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DashboardPalette.ink)

                HStack(spacing: 8) {
                    quickBYOKTile("OpenAI", kind: .openAI)
                    quickBYOKTile("Gemini", kind: .gemini)
                    quickBYOKTile("Groq", kind: .groq)
                    quickBYOKTile("Custom URL", kind: .openAICompatible)
                }

                if !byokConnections.isEmpty {
                    Divider().overlay(DashboardPalette.hairline)
                    VStack(spacing: 8) {
                        ForEach(byokConnections) { connection in
                            byokConnectionRow(connection)
                        }
                    }
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)

            VStack(alignment: .leading, spacing: 14) {
                AIModelSelectionRows(
                    selection: aiSettings.defaultModel,
                    usesSplitRows: true,
                    select: { $0.map(aiSettings.select) },
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Default model")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Reasoning effort")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                AIModelSelectionRows(
                    selection: quickActionSettings.model,
                    usesSplitRows: true,
                    select: quickActionSettings.select,
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Quick Actions model")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Default model unless a Quick Action overrides it.")
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Quick Actions reasoning effort")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsRowTitle(.modelLibraryAIModels, "Providers")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DashboardPalette.ink)
                        Text(providerSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    DashboardSecondaryPillButton("Manage All…") { providersPresented = true }
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    private func quickBYOKTile(_ title: String, kind: AIProviderKind) -> some View {
        let icon = AIModelOption.icon(for: kind)
        return Button {
            byokEditor = AIConnectionEditorTarget(
                connection: AIConnection(provider: kind),
                hasStoredKey: false,
                headers: [:],
                isNew: true
            )
        } label: {
            VStack(spacing: 6) {
                MenuIconImage(icon: icon, edge: 16)
                    .foregroundStyle(DashboardPalette.ink)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(DashboardPalette.surfaceSoft)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func byokConnectionRow(_ connection: AIConnection) -> some View {
        let hasKey = byokKeyStatuses[connection.id] == true
        let host = connectionHostLabel(connection.baseURL)
        let icon = AIModelOption.icon(
            for: connection.provider, model: connection.models.first ?? ""
        )

        HStack(spacing: 10) {
            Button {
                openBYOKEditor(for: connection)
            } label: {
                HStack(spacing: 10) {
                    MenuIconImage(icon: icon, edge: 16)
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("\(host) · \(connection.models.count) models")
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    DashboardStatusBadge(
                        text: hasKey ? "Ready" : "No Key",
                        style: hasKey ? .greenSoft : .neutral
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            DashboardCircleIconButton(systemImage: "trash", helpText: "Remove \(connection.title)") {
                pendingRemoval = connection
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Section & Filtering Helpers

    private func ratingDots(filled: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                Circle()
                    .fill(index < filled ? DashboardPalette.rausch : DashboardPalette.hairline)
                    .frame(width: 5, height: 5)
            }
        }
        .accessibilityLabel("Capability \(filled) out of 5")
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesSearch(_ fields: String...) -> Bool {
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return true }
        return fields.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private var showsCloudVoiceCards: Bool {
        let groqReady = !settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let deepgramReady = !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if installedOnly && !groqReady && !deepgramReady { return false }
        return matchesSearch("groq", "whisper", "deepgram", "nova", "cloud", "byok", "api key")
    }

    private var filteredLocalVoiceModels: [DictationModel] {
        DictationModel.allCases.filter { model in
            if installedOnly && !coordinator.models.isInstalled(model) { return false }
            return matchesSearch(model.title, model.coverage, model.superwhisperSpeedBadge, model.family.rawValue)
        }
    }

    private var allBYOKTextModels: [BYOKTextModelEntry] {
        aiSettings.connections.flatMap { connection in
            connection.models.map { BYOKTextModelEntry(connection: connection, model: $0) }
        }
    }

    private var filteredBYOKTextModels: [BYOKTextModelEntry] {
        allBYOKTextModels.filter { entry in
            let isReady = byokKeyStatuses[entry.connection.id] == true
                || AIEndpointPolicy.isLoopback(entry.connection.baseURL)
            if installedOnly && !isReady { return false }
            return matchesSearch(
                entry.model,
                entry.connection.title,
                entry.connection.baseURL,
                "byok",
                "cloud",
                "text"
            )
        }
    }

    private var textModelsTrailingSummary: String {
        if filteredBYOKTextModels.isEmpty {
            return "\(filteredTextModels.count) local GGUF"
        }
        return "\(filteredBYOKTextModels.count) BYOK · \(filteredTextModels.count) local GGUF"
    }

    private var textModelsBentoTitle: String {
        if settings.dictationS1Enabled,
           settings.dictationPolishProvider == .aiDefault,
           case .api(_, let model, _) = aiSettings.cleanupModel {
            return model
        }
        return settings.dictationLocalTextModel.title
    }

    private var textModelsBentoStatus: String {
        let base: String
        if settings.dictationS1Enabled,
           settings.dictationPolishProvider == .aiDefault,
           case .api(let connID, _, _) = aiSettings.cleanupModel,
           let conn = aiSettings.connection(id: connID) {
            base = "\(conn.title) Cleanup"
        } else if !settings.dictationS1Enabled {
            base = "Cleanup Off"
        } else {
            base = coordinator.s1Downloader.isInstalled(settings.dictationLocalTextModel)
                ? "On-Device GGUF" : "Download Required"
        }
        let byokCount = allBYOKTextModels.count
        return byokCount > 0 ? "\(base) · \(byokCount) BYOK" : base
    }

    private var textModelsBentoStatusColor: Color {
        if settings.dictationS1Enabled,
           settings.dictationPolishProvider == .aiDefault,
           aiSettings.cleanupModel != nil {
            return DashboardPalette.liveGreen
        }
        if !settings.dictationS1Enabled {
            return DashboardPalette.muted
        }
        return coordinator.s1Downloader.isInstalled(settings.dictationLocalTextModel)
            ? DashboardPalette.liveGreen : DashboardPalette.rawAmber
    }

    private var filteredTextModels: [DictationTextModel] {
        DictationTextModel.allCases.filter { model in
            if installedOnly && !coordinator.s1Downloader.isInstalled(model) { return false }
            return matchesSearch(model.title, model.quantizationBadge, "gguf", "local", "text")
        }
    }

    private var filteredBYOKConnections: [AIConnection] {
        aiSettings.connections.filter { connection in
            guard connection.provider != .ollama else { return false }
            if installedOnly && byokKeyStatuses[connection.id] != true { return false }
            return matchesSearch(connection.title, connection.baseURL, "byok", "cloud")
        }
    }

    private var showsVoiceSection: Bool {
        guard selectedCategory == .voice else { return false }
        return showsCloudVoiceCards || !filteredLocalVoiceModels.isEmpty
    }

    private var showsTextModelsSection: Bool {
        guard selectedCategory == .text else { return false }
        return !filteredTextModels.isEmpty || !filteredBYOKTextModels.isEmpty
    }

    private var showsBYOKSection: Bool {
        guard selectedCategory == .byok else { return false }
        if !filteredBYOKConnections.isEmpty { return true }
        if installedOnly { return false }
        return matchesSearch(
            "byok", "openai", "gemini", "groq", "custom",
            "providers", "default model", "quick actions"
        )
    }

    private var isEmptySearchResult: Bool {
        !showsVoiceSection && !showsTextModelsSection && !showsBYOKSection
    }

    private var activeVoiceLabel: String {
        if settings.dictationTranscriptionProvider == .cloud {
            switch settings.dictationCloudSpeechProvider {
            case .groq: return "Groq · Whisper"
            case .deepgram: return "Deepgram · \(settings.dictationDeepgramModel)"
            }
        }
        return settings.dictationModel.title
    }

    private var activeVoiceIsCloud: Bool {
        settings.dictationTranscriptionProvider == .cloud
    }

    private var hasEnabledBYOKGroqConnection: Bool {
        aiSettings.connections.contains { conn in
            aiSettings.isRouteEnabled(.api(conn.id))
                && byokKeyStatuses[conn.id] == true
                && (conn.provider == .groq
                    || conn.baseURL.localizedCaseInsensitiveContains("api.groq.com")
                    || conn.name.localizedCaseInsensitiveContains("groq"))
        }
    }

    private var readyBYOKCount: Int {
        aiSettings.connections.filter { $0.provider != .ollama && byokKeyStatuses[$0.id] == true }.count
    }

    private var byokBentoTitle: String {
        let count = readyBYOKCount
        if count == 0 { return String(localized: "Add API Key") }
        return count == 1 ? String(localized: "1 Key Ready") : String(localized: "\(count) Keys Ready")
    }

    @ViewBuilder
    private func downloadProgressBar(received: Int64, total: Int64) -> some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: Double(received), total: Double(total))
                    .tint(DashboardPalette.rausch)
                HStack {
                    Text("\(received.formatted(.byteCount(style: .file))) / \(total.formatted(.byteCount(style: .file)))")
                    Spacer()
                    Text(Double(received) / Double(total), format: .percent.precision(.fractionLength(0)))
                }
                .font(.system(size: 11))
                .foregroundStyle(DashboardPalette.muted)
                .monospacedDigit()
            }
        } else {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(DashboardPalette.rausch)
        }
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
            ? String(localized: "No external providers") : providers.joined(separator: ", ")
    }

    // MARK: - Actions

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

    private func connectionHostLabel(_ baseURL: String) -> String {
        guard let url = URL(string: baseURL), let host = url.host() else { return baseURL }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    private func selectBYOKTextModel(_ entry: BYOKTextModelEntry) {
        let effort = entry.connection.reasoningOptions(for: entry.model)?.resolvedEffort(nil)
        aiSettings.setRoute(.api(entry.connection.id), enabled: true)
        aiSettings.select(.api(connection: entry.connection.id, model: entry.model, effort: effort))
    }

    private func selectBYOKCleanupModel(_ entry: BYOKTextModelEntry) {
        let effort = entry.connection.reasoningOptions(for: entry.model)?.resolvedEffort(nil)
        aiSettings.enableRoute(.api(entry.connection.id))
        aiSettings.selectCleanup(.api(connection: entry.connection.id, model: entry.model, effort: effort))
        settings.dictationPolishProvider = .aiDefault
        settings.dictationS1Enabled = true
    }

    private func isBYOKSelectedForAI(_ entry: BYOKTextModelEntry) -> Bool {
        if case .api(entry.connection.id, entry.model, _) = aiSettings.defaultModel {
            return true
        }
        return false
    }

    private func isBYOKSelectedForCleanup(_ entry: BYOKTextModelEntry) -> Bool {
        guard settings.dictationS1Enabled, settings.dictationPolishProvider == .aiDefault else {
            return false
        }
        if case .api(entry.connection.id, entry.model, _) = aiSettings.cleanupModel {
            return true
        }
        return false
    }

    private func isLocalSelectedForAI(_ model: DictationTextModel) -> Bool {
        if case .localText(let current) = aiSettings.defaultModel {
            return current == model.rawValue
        }
        return false
    }

    private func isLocalSelectedForCleanup(_ model: DictationTextModel) -> Bool {
        settings.dictationS1Enabled
            && settings.dictationPolishProvider == .localS1
            && settings.dictationLocalTextModel == model
    }

    private func removeBYOKModel(_ model: String, from connection: AIConnection) {
        var updated = connection
        updated.models.removeAll { $0 == model }
        aiSettings.save(updated)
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
                downloadErrorMessage = String(localized: "Selected folder is missing required files for \(model.title).")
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
    }
}

private extension DictationModel {
    var superwhisperSpeedBadge: String {
        switch self {
        case .ultra: "~85×"
        case .redux: "~118×"
        case .ctcSmall: "~160×"
        case .qwenSmall: "Fast"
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
