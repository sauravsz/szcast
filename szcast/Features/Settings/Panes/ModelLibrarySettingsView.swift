import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ModelLibraryCategory: String, CaseIterable, Identifiable {
    case voice = "Voice"
    case byok = "BYOK & Routing"

    var id: Self { self }
}

private enum ModelCardMotion {
    static let pop = Animation.spring(response: 0.22, dampingFraction: 0.80)
    static let gentle = Animation.easeOut(duration: 0.16)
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
                selectedCategory =
                    request?.target.anchor == .modelLibraryAIModels ? .byok : .voice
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
                Text("Voice engines & BYOK routing.")
                    .font(.system(size: 13))
                    .foregroundStyle(DashboardPalette.muted)
            }

            HStack(spacing: 12) {
                ModelBentoStatCard(
                    eyebrow: "1 · VOICE",
                    title: activeVoiceLabel,
                    statusText: activeVoiceIsCloud ? "Cloud · BYOK" : "On-Device",
                    statusColor: activeVoiceIsCloud ? DashboardPalette.rausch : DashboardPalette.liveGreen,
                    isSelected: selectedCategory == .voice
                ) {
                    selectCategory(.voice)
                }

                ModelBentoStatCard(
                    eyebrow: "2 · BYOK & ROUTING",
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
        withAnimation(ModelCardMotion.gentle) {
            selectedCategory = category
        }
    }

    private var searchAndCategoryBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DashboardPalette.muted)

                TextField("Search models, sizes, or providers…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(DashboardPalette.ink)

                Button {
                    withAnimation(ModelCardMotion.gentle) { installedOnly.toggle() }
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

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(DashboardPalette.rausch))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear model search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(DashboardPalette.surfaceCard)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))

            HStack(spacing: 20) {
                ForEach(ModelLibraryCategory.allCases) { category in
                    ModelCategoryUnderlineTab(
                        title: category.rawValue,
                        isSelected: selectedCategory == category
                    ) {
                        withAnimation(ModelCardMotion.gentle) { selectedCategory = category }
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
            sectionTitleBar(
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

        ModelInteractiveCard(isActive: isActive) {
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
                            ModelStatusBadge(text: "Active", style: .rausch)
                        } else if hasKey {
                            ModelStatusBadge(text: "Click to use", style: .neutral)
                        } else {
                            ModelStatusBadge(text: "Cloud", style: .neutral)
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

        ModelInteractiveCard(isActive: isActive) {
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
                            ModelStatusBadge(text: "Active", style: .rausch)
                        } else if !key.isEmpty {
                            ModelStatusBadge(text: "Click to use", style: .neutral)
                        } else {
                            ModelStatusBadge(text: "Cloud", style: .neutral)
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
        let sizeText = model == .speechAnalyzer
            ? String(localized: "0 MB") : formattedModelSize(for: model)

        ModelInteractiveCard(isActive: isSelected) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if isInstalled || model == .speechAnalyzer {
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
                                ModelStatusBadge(text: "Active", style: .rausch)
                            } else if isRecommended {
                                ModelStatusBadge(text: "Recommended", style: .rauschSoft)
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
                        ModelCircleIconButton(systemImage: "xmark", helpText: "Cancel download") {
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
                            } else if model != .speechAnalyzer {
                                ModelSecondaryPillButton("Prewarm") { coordinator.models.prewarm(model) }
                            } else {
                                Text("Built-in macOS engine").font(.system(size: 11)).foregroundStyle(DashboardPalette.muted)
                            }
                        } else if isInstalled {
                            Text("Click card to activate")
                                .font(.system(size: 11))
                                .foregroundStyle(DashboardPalette.muted)
                        } else {
                            ModelSecondaryPillButton(
                                "Download",
                                disabled: coordinator.models.downloading != nil || isRemoving
                            ) {
                                downloadSpeechModel(model)
                            }
                        }

                        Spacer(minLength: 0)

                        if !isInstalled && model != .speechAnalyzer {
                            ModelCircleIconButton(systemImage: "folder", helpText: "Use existing local model folder…") {
                                importCustomModelFolder(for: model)
                            }
                        } else if isInstalled && model != .speechAnalyzer {
                            ModelCircleIconButton(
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

    // MARK: - Section 2: BYOK & Routing

    private var byokAndRoutingSection: some View {
        let byokConnections = filteredBYOKConnections

        return VStack(alignment: .leading, spacing: 14) {
            sectionTitleBar(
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
                    quickBYOKTile("Command Code", kind: .commandCode)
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
                    ModelSecondaryPillButton("Manage All…") { providersPresented = true }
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
        let host = URL(string: connection.baseURL)?.host() ?? connection.baseURL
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

                    ModelStatusBadge(
                        text: hasKey ? "Ready" : "No Key",
                        style: hasKey ? .greenSoft : .neutral
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ModelCircleIconButton(systemImage: "trash", helpText: "Remove \(connection.title)") {
                pendingRemoval = connection
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Section & Filtering Helpers

    private func sectionTitleBar(anchor: SettingsAnchor, trailingText: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SettingsSectionHeader(anchor)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            Text(trailingText)
                .font(.system(size: 12))
                .foregroundStyle(DashboardPalette.muted)
        }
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

    private var showsBYOKSection: Bool {
        guard selectedCategory == .byok else { return false }
        if !filteredBYOKConnections.isEmpty { return true }
        if installedOnly { return false }
        return matchesSearch(
            "byok", "openai", "gemini", "groq", "command code", "custom",
            "providers", "default model", "quick actions"
        )
    }

    private var isEmptySearchResult: Bool {
        !showsVoiceSection && !showsBYOKSection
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

    private func refreshLibraryStatus() async {
        coordinator.models.refreshInstalledModels()
        for model in DictationModel.allCases where coordinator.models.isInstalled(model) {
            if let size = await coordinator.models.installedSize(model) {
                modelSizes[model] = size
            }
        }
    }
}

// MARK: - Airbnb x szcast Leaf Card Components

private struct ModelBentoStatCard: View {
    let eyebrow: String
    let title: String
    let statusText: String
    let statusColor: Color
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(eyebrow)
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                }

                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)

                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
        }
        .buttonStyle(.plain)
        .animation(ModelCardMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct ModelCategoryUnderlineTab: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(
                        isSelected ? DashboardPalette.ink : (isHovered ? DashboardPalette.body : DashboardPalette.muted)
                    )
                Rectangle()
                    .fill(isSelected ? DashboardPalette.ink : Color.clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct ModelInteractiveCard<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isActive ? 1.5 : 1
                    )
            )
            .offset(y: isHovered ? -1.5 : 0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
            .animation(ModelCardMotion.pop, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

private struct ModelSecondaryPillButton: View {
    let title: String
    var disabled = false
    let action: () -> Void

    @State private var isHovered = false

    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(disabled ? DashboardPalette.muted : DashboardPalette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { isHovered = $0 }
    }
}

private struct ModelCircleIconButton: View {
    let systemImage: String
    let helpText: String
    var disabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? DashboardPalette.muted : DashboardPalette.ink)
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Circle().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}

private struct ModelStatusBadge: View {
    enum Style {
        case rausch
        case rauschSoft
        case greenSoft
        case neutral
    }

    let text: String
    let style: Style

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
    }

    private var foreground: Color {
        switch style {
        case .rausch: .white
        case .rauschSoft: DashboardPalette.rausch
        case .greenSoft: DashboardPalette.liveGreen
        case .neutral: DashboardPalette.muted
        }
    }

    private var background: Color {
        switch style {
        case .rausch: DashboardPalette.rausch
        case .rauschSoft: DashboardPalette.rauschSoft
        case .greenSoft: DashboardPalette.liveGreen.opacity(0.14)
        case .neutral: DashboardPalette.surfaceSoft
        }
    }
}

private extension DictationModel {
    var superwhisperSpeedBadge: String {
        switch self {
        case .ultra: "~85×"
        case .redux: "~118×"
        case .ctcSmall: "~160×"
        case .nemotron: "Streaming"
        case .speechAnalyzer: "Neural Engine"
        case .qwenSmall: "Fast"
        case .sravaani: "Indic TDT"
        case .whisperApex, .indicFlex: "Phonetic"
        }
    }
}
