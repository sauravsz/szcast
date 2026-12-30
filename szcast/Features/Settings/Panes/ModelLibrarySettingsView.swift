import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ModelLibraryCategory: String, CaseIterable, Identifiable {
    case models = "Models"
    case byok = "BYOK & Routing"

    var id: Self { self }
}

private struct BYOKTextModelEntry: Identifiable {
    let connection: AIConnection
    let model: String

    var id: String { "\(connection.id.uuidString):\(model)" }
}

private enum CloudVoiceProviderTarget: String, Identifiable {
    case groq
    case deepgram

    var id: String { rawValue }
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

    @State private var selectedCategory: ModelLibraryCategory = .models
    @State private var searchQuery = ""
    @State private var installedOnly = false

    @State private var modelSizes: [DictationModel: Int64] = [:]
    @State private var textModelSizes: [DictationTextModel: Int64] = [:]
    @State private var providersPresented = false
    @State private var byokEditor: AIConnectionEditorTarget?
    @State private var cloudVoiceEditor: CloudVoiceProviderTarget?
    @State private var byokModelEditor: BYOKTextModelEntry?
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
                    if showsModelsSection {
                        modelsSection(bSettings: $bSettings)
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
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            applyScrollRequest(request)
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
        .settingsEditorPanel(item: $cloudVoiceEditor) { target in
            CloudVoiceSetupPanel(
                target: target,
                hasBYOKGroqKey: hasEnabledBYOKGroqConnection,
                onActivate: {
                    switch target {
                    case .groq:
                        settings.dictationCloudSpeechProvider = .groq
                        settings.dictationTranscriptionProvider = .cloud
                    case .deepgram:
                        settings.dictationCloudSpeechProvider = .deepgram
                        settings.dictationTranscriptionProvider = .cloud
                    }
                    cloudVoiceEditor = nil
                },
                onClose: { cloudVoiceEditor = nil }
            )
        }
        .settingsEditorPanel(item: $byokModelEditor) { entry in
            BYOKModelNameEditorPanel(
                connection: entry.connection,
                modelID: entry.model,
                onSave: { displayName in
                    saveBYOKModelDisplayName(displayName, model: entry.model, connectionID: entry.connection.id)
                },
                onEditConnection: {
                    byokModelEditor = nil
                    openBYOKEditor(for: entry.connection)
                },
                onCancel: { byokModelEditor = nil }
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

    // MARK: - Header & Active Pipeline Strip

    private var headerAndBentoStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardPageHeader("Model Library")

            HStack(spacing: 0) {
                LibraryPipelineSegment(
                    eyebrow: String(localized: "VOICE"),
                    value: activeVoiceLabel,
                    meta: activeVoiceIsCloud ? String(localized: "Cloud BYOK") : String(localized: "On-Device"),
                    dotColor: activeVoiceIsCloud ? DashboardPalette.rausch : DashboardPalette.liveGreen
                ) {
                    selectCategory(.models)
                }

                Divider().overlay(DashboardPalette.hairline).frame(height: 36)

                LibraryPipelineSegment(
                    eyebrow: String(localized: "CLEANUP"),
                    value: activeCleanupSummary,
                    meta: activeCleanupScope,
                    dotColor: settings.dictationS1Enabled ? DashboardPalette.liveGreen : DashboardPalette.muted
                ) {
                    selectCategory(.models)
                }

                Divider().overlay(DashboardPalette.hairline).frame(height: 36)

                LibraryPipelineSegment(
                    eyebrow: String(localized: "API KEYS"),
                    value: byokBentoTitle,
                    meta: providerSummary,
                    dotColor: readyBYOKCount > 0 ? DashboardPalette.liveGreen : DashboardPalette.muted
                ) {
                    selectCategory(.byok)
                }
            }
            .padding(.vertical, 4)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
    }

    private func applyScrollRequest(_ request: SettingsScrollRequest?) {
        guard request?.target.tab == .modelLibrary else { return }
        switch request?.target.anchor {
        case .modelLibraryAIModels:
            selectedCategory = .byok
        case .modelLibrarySpeech, .modelLibraryTextModels, .none:
            selectedCategory = .models
        default:
            selectedCategory = .models
        }
        searchQuery = ""
        installedOnly = false
    }

    private func selectCategory(_ category: ModelLibraryCategory) {
        withAnimation(DashboardCardMotion.gentle) {
            selectedCategory = category
        }
    }

    private var searchAndCategoryBar: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 18) {
                ForEach(ModelLibraryCategory.allCases) { category in
                    DashboardUnderlineTab(
                        title: category.rawValue,
                        isSelected: selectedCategory == category
                    ) {
                        withAnimation(DashboardCardMotion.gentle) { selectedCategory = category }
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                        .accessibilityHidden(true)

                    TextField("Search models or providers…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.ink)
                        .accessibilityLabel(String(localized: "Search models or providers"))

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Clear model search"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 190, maxWidth: 260)
                .background(DashboardPalette.surfaceCard)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))

                Button {
                    withAnimation(DashboardCardMotion.gentle) { installedOnly.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(installedOnly ? DashboardPalette.liveGreen : DashboardPalette.muted.opacity(0.45))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text("Installed")
                            .dashboardFont(size: 11.5, weight: .medium)
                    }
                    .foregroundStyle(installedOnly ? DashboardPalette.selectedSegmentInk : DashboardPalette.body)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(installedOnly ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft)
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            installedOnly ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Filter installed models only"))
                .accessibilityAddTraits(installedOnly ? .isSelected : [])
            }
            .padding(.bottom, 6)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: 1)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DashboardPalette.rausch)
            Text(message)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            Button("Dismiss") {
                downloadErrorMessage = nil
                byokErrorMessage = nil
            }
            .buttonStyle(.plain)
            .dashboardFont(size: 11, weight: .medium)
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
                .dashboardFont(size: 24)
                .foregroundStyle(DashboardPalette.muted)
            Text("No matching models")
                .dashboardFont(size: 15, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Text("Try another search term or show all models.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            Button("Reset Filters") {
                searchQuery = ""
                installedOnly = false
            }
            .buttonStyle(.plain)
            .dashboardFont(size: 12, weight: .medium)
            .foregroundStyle(DashboardPalette.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(DashboardPalette.rausch))
        }
        .dashboardSurfaceCard(padding: 28, alignment: .center)
    }

    // MARK: - Section 1: Models (Grouped Native Lists)

    @ViewBuilder
    private func modelsSection(bSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            if showsVoiceSection {
                voiceSection(bSettings: bSettings)
            }
            if showsTextModelsSection {
                textModelsSection
            }
        }
    }

    @ViewBuilder
    private func voiceSection(bSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardAnchorHeader(
                anchor: .modelLibrarySpeech,
                trailingText: "\(filteredLocalVoiceModels.count) local · \(showsCloudVoiceCards ? 2 : 0) cloud"
            )

            VStack(spacing: 0) {
                if !filteredLocalVoiceModels.isEmpty {
                    groupSubheader(String(localized: "ON-DEVICE"))

                    ForEach(Array(filteredLocalVoiceModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            DashboardDivider()
                                .padding(.horizontal, 14)
                        }
                        localVoiceRow(model)
                    }
                }

                if showsCloudVoiceCards {
                    if !filteredLocalVoiceModels.isEmpty {
                        DashboardDivider()
                    }
                    groupSubheader(String(localized: "CLOUD API"))
                    groqVoiceRow(bSettings: bSettings)
                    DashboardDivider()
                        .padding(.horizontal, 14)
                    deepgramVoiceRow(bSettings: bSettings)
                }
            }
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
    }

    private func groupSubheader(_ title: String) -> some View {
        HStack {
            Text(title)
                .dashboardFont(size: 10, weight: .bold)
                .tracking(0.8)
                .foregroundStyle(DashboardPalette.muted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func groqVoiceRow(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .groq
        let directKey = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasBYOK = hasEnabledBYOKGroqConnection
        let hasKey = !directKey.isEmpty || hasBYOK
        let meta = (directKey.isEmpty && hasBYOK)
            ? String(localized: "Cloud · ~250 ms · 100+ languages · Using BYOK key")
            : String(localized: "Cloud · ~250 ms · 100+ languages")

        cloudVoiceRow(
            title: "Groq · Whisper Large v3",
            subtitle: meta,
            isActive: isActive,
            hasKey: hasKey,
            keyHelpText: String(localized: "Configure Groq API key"),
            onPrimaryTap: {
                if hasKey {
                    settings.dictationCloudSpeechProvider = .groq
                    settings.dictationTranscriptionProvider = .cloud
                } else {
                    cloudVoiceEditor = .groq
                }
            },
            onConfigureKey: {
                cloudVoiceEditor = .groq
            }
        )
    }

    @ViewBuilder
    private func deepgramVoiceRow(bSettings: Bindable<AppSettings>) -> some View {
        let isActive = settings.dictationTranscriptionProvider == .cloud
            && settings.dictationCloudSpeechProvider == .deepgram
        let hasKey = !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        cloudVoiceRow(
            title: "Deepgram · \(settings.dictationDeepgramModel)",
            subtitle: String(localized: "Cloud · 23× speed · Streaming"),
            isActive: isActive,
            hasKey: hasKey,
            keyHelpText: String(localized: "Configure Deepgram API key and model"),
            onPrimaryTap: {
                if hasKey {
                    settings.dictationCloudSpeechProvider = .deepgram
                    settings.dictationTranscriptionProvider = .cloud
                } else {
                    cloudVoiceEditor = .deepgram
                }
            },
            onConfigureKey: {
                cloudVoiceEditor = .deepgram
            }
        )
    }

    @ViewBuilder
    private func cloudVoiceRow(
        title: String,
        subtitle: String,
        isActive: Bool,
        hasKey: Bool,
        keyHelpText: String,
        onPrimaryTap: @escaping () -> Void,
        onConfigureKey: @escaping () -> Void
    ) -> some View {
        LibraryRowContainer(isActive: isActive) {
            HStack(alignment: .center, spacing: 12) {
                rowIconBadge(systemImage: "cloud.fill", isActive: isActive)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title)
                            .dashboardFont(size: 13.5, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        if isActive {
                            DashboardStatusBadge(text: String(localized: "Active"), style: .rausch)
                        } else if !hasKey {
                            DashboardStatusBadge(text: String(localized: "Needs Key"), style: .amberSoft)
                        }
                    }

                    Text(subtitle)
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }
                .layoutPriority(1)

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    if !isActive && hasKey {
                        DashboardSecondaryPillButton("Use", action: onPrimaryTap)
                            .accessibilityLabel(String(localized: "Use \(title)"))
                    }

                    DashboardSecondaryPillButton(hasKey ? String(localized: "API Key…") : String(localized: "Add Key…")) {
                        onConfigureKey()
                    }
                    .help(keyHelpText)
                    .accessibilityLabel(keyHelpText)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder
    private func localVoiceRow(_ model: DictationModel) -> some View {
        let isSelected = settings.dictationTranscriptionProvider == .local && settings.dictationModel == model
        let isInstalled = coordinator.models.isInstalled(model)
        let isDownloading = coordinator.models.downloading == model
        let isRemoving = coordinator.models.removing == model
        let isHot = coordinator.models.loadedModel == model && coordinator.models.isWorkerRunning
        let isPrewarming = !isHot && coordinator.models.isPrewarming && isSelected
        let isRecommended = model == DictationModel.recommended(forLanguage: settings.dictationLanguage)
        let sizeText = formattedModelSize(for: model)

        LibraryRowContainer(isActive: isSelected) {
            HStack(alignment: .center, spacing: 12) {
                rowIconBadge(systemImage: model.isQwen ? "globe" : "waveform", isActive: isSelected)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(model.title)
                            .dashboardFont(size: 13.5, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        if isSelected {
                            DashboardStatusBadge(text: String(localized: "Active"), style: .rausch)
                        } else if isRecommended {
                            DashboardStatusBadge(text: String(localized: "Recommended"), style: .rauschSoft)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(voiceCardSubtitle(for: model, sizeText: sizeText))
                            .dashboardFont(size: 12)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)

                        if isSelected && isHot {
                            Text("· Loaded")
                                .dashboardFont(size: 11.5, weight: .medium)
                                .foregroundStyle(DashboardPalette.liveGreen)
                                .fixedSize()
                        } else if isSelected && isPrewarming {
                            Text("· Warming…")
                                .dashboardFont(size: 11.5, weight: .medium)
                                .foregroundStyle(DashboardPalette.muted)
                                .fixedSize()
                        }
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 12)

                if isDownloading, let progress = coordinator.models.downloadProgress {
                    HStack(spacing: 8) {
                        downloadProgressBar(received: progress.received, total: progress.total)
                            .frame(width: 170)
                        DashboardCircleIconButton(systemImage: "xmark", helpText: "Cancel download") {
                            coordinator.models.cancelDownload()
                        }
                        .accessibilityLabel(String(localized: "Cancel \(model.title) download"))
                    }
                } else {
                    HStack(spacing: 8) {
                        if isSelected && !isHot && !isPrewarming {
                            DashboardSecondaryPillButton("Prewarm") {
                                coordinator.models.prewarm(model)
                            }
                            .accessibilityLabel(String(localized: "Prewarm \(model.title)"))
                        } else if !isSelected && isInstalled {
                            DashboardSecondaryPillButton("Use") {
                                activateSpeechModel(model)
                            }
                            .accessibilityLabel(String(localized: "Use \(model.title)"))
                        } else if !isInstalled {
                            DashboardSecondaryPillButton(
                                disabled: coordinator.models.downloading != nil || isRemoving,
                                action: { downloadSpeechModel(model) }
                            ) {
                                Label("Download", systemImage: "icloud.and.arrow.down")
                            }
                            .accessibilityLabel(String(localized: "Download \(model.title)"))
                        }

                        if !isInstalled {
                            DashboardCircleIconButton(
                                systemImage: "folder",
                                helpText: "Use existing local model folder…"
                            ) {
                                importCustomModelFolder(for: model)
                            }
                            .accessibilityLabel(String(localized: "Choose local folder for \(model.title)"))
                        } else {
                            DashboardCircleIconButton(
                                systemImage: "trash",
                                helpText: "Remove \(model.title)",
                                disabled: coordinator.models.transcribing || isRemoving || coordinator.models.removing != nil
                            ) {
                                removeSpeechModel(model)
                            }
                            .accessibilityLabel(String(localized: "Remove \(model.title)"))
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func rowIconBadge(systemImage: String, isActive: Bool) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isActive ? DashboardPalette.rausch : DashboardPalette.body)
            .frame(width: 30, height: 30)
            .background(isActive ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }

    // MARK: - Text Models

    private var textModelsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardAnchorHeader(
                anchor: .modelLibraryTextModels,
                trailingText: textModelsTrailingSummary
            )

            VStack(spacing: 0) {
                if !filteredTextModels.isEmpty {
                    groupSubheader(String(localized: "ON-DEVICE"))

                    ForEach(Array(filteredTextModels.enumerated()), id: \.element.id) { index, textModel in
                        if index > 0 {
                            DashboardDivider()
                                .padding(.horizontal, 14)
                        }
                        localTextModelRow(textModel)
                    }
                }

                if !filteredBYOKTextModels.isEmpty {
                    if !filteredTextModels.isEmpty {
                        DashboardDivider()
                    }
                    groupSubheader(String(localized: "CLOUD (BYOK)"))

                    ForEach(Array(filteredBYOKTextModels.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            DashboardDivider()
                                .padding(.horizontal, 14)
                        }
                        byokTextModelRow(entry)
                    }
                }
            }
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
    }

    private var activeBYOKCleanupSelection: (connectionID: UUID, model: String)? {
        guard settings.dictationS1Enabled,
              settings.dictationPolishProvider == .aiDefault,
              case .api(let connID, let model, _) = (aiSettings.cleanupModel ?? aiSettings.defaultModel)
        else { return nil }
        return (connID, model)
    }

    private func activateBYOKCleanupModel(_ entry: BYOKTextModelEntry) {
        let existingEffort: String? = {
            if case .api(entry.connection.id, entry.model, let effort) = aiSettings.cleanupModel {
                return effort
            }
            return nil
        }()
        let resolvedEffort = entry.connection.reasoningOptions(for: entry.model)?.resolvedEffort(existingEffort)
        aiSettings.enableRoute(.api(entry.connection.id))
        aiSettings.selectCleanup(.api(connection: entry.connection.id, model: entry.model, effort: resolvedEffort))
        settings.dictationPolishProvider = .aiDefault
        settings.dictationS1Enabled = true
    }

    @ViewBuilder
    private func byokTextModelRow(_ entry: BYOKTextModelEntry) -> some View {
        let displayTitle = entry.connection.displayName(for: entry.model)
        let hasKey = byokKeyStatuses[entry.connection.id] == true
        let isReady = hasKey || AIEndpointPolicy.isLoopback(entry.connection.baseURL)
        let isSelected = activeBYOKCleanupSelection.map {
            $0.connectionID == entry.connection.id && $0.model == entry.model
        } ?? false
        let icon = AIModelOption.icon(for: entry.connection.provider, model: entry.model)
        let subtitle = displayTitle == entry.model
            ? entry.connection.title
            : "\(entry.connection.title) · \(entry.model)"

        LibraryRowContainer(isActive: isSelected) {
            HStack(alignment: .center, spacing: 12) {
                MenuIconImage(icon: icon, edge: 15)
                    .foregroundStyle(isSelected ? DashboardPalette.rausch : DashboardPalette.ink)
                    .frame(width: 30, height: 30)
                    .background(isSelected ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(displayTitle)
                            .dashboardFont(size: 13.5, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if isSelected {
                            DashboardStatusBadge(text: String(localized: "Active"), style: .rausch)
                        } else if !isReady {
                            DashboardStatusBadge(text: String(localized: "Needs Key"), style: .amberSoft)
                        }
                    }

                    Text(subtitle)
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    if !isSelected && isReady {
                        DashboardSecondaryPillButton("Use") {
                            activateBYOKCleanupModel(entry)
                        }
                        .accessibilityLabel(String(localized: "Use \(displayTitle) for cleanup"))
                    } else if !isReady {
                        DashboardSecondaryPillButton("Add Key…") {
                            openBYOKEditor(for: entry.connection)
                        }
                        .accessibilityLabel(String(localized: "Add API key for \(entry.connection.title)"))
                    }

                    DashboardCircleIconButton(
                        systemImage: "pencil",
                        helpText: "Rename \(displayTitle)"
                    ) {
                        byokModelEditor = entry
                    }
                    .accessibilityLabel(String(localized: "Rename \(displayTitle)"))

                    DashboardCircleIconButton(
                        systemImage: "trash",
                        helpText: "Remove \(displayTitle)"
                    ) {
                        removeBYOKModel(entry.model, from: entry.connection)
                    }
                    .accessibilityLabel(String(localized: "Remove \(displayTitle)"))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder
    private func localTextModelRow(_ model: DictationTextModel) -> some View {
        let isSelected = settings.dictationS1Enabled
            && settings.dictationPolishProvider == .localS1
            && settings.dictationLocalTextModel == model
        let isInstalled = coordinator.s1Downloader.isInstalled(model)
        let isDownloadingThis = coordinator.s1Downloader.isDownloading
            && coordinator.s1Downloader.activeDownloadModel == model
        let sizeText = formattedTextModelSize(for: model)

        LibraryRowContainer(isActive: isSelected) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    rowIconBadge(systemImage: "sparkles", isActive: isSelected)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(model.title)
                                .dashboardFont(size: 13.5, weight: .semibold)
                                .foregroundStyle(DashboardPalette.ink)
                                .lineLimit(1)

                            if isSelected {
                                DashboardStatusBadge(text: String(localized: "Active"), style: .rausch)
                            }
                        }

                        Text("\(sizeText) · \(model.quantizationBadge) · On-device cleanup")
                            .dashboardFont(size: 12)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 12)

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
                                .dashboardFont(size: 11)
                                .foregroundStyle(DashboardPalette.muted)
                            }
                            .frame(width: 170)

                            DashboardCircleIconButton(systemImage: "xmark", helpText: "Cancel download") {
                                coordinator.s1Downloader.cancelDownload()
                            }
                            .accessibilityLabel(String(localized: "Cancel \(model.title) download"))
                        }
                    } else {
                        HStack(spacing: 8) {
                            if isInstalled && !isSelected {
                                DashboardSecondaryPillButton("Use") {
                                    aiSettings.selectCleanup(nil)
                                    settings.dictationPolishProvider = .localS1
                                    settings.dictationLocalTextModel = model
                                    settings.dictationS1Enabled = true
                                }
                                .accessibilityLabel(String(localized: "Use \(model.title) for cleanup"))
                            } else if !isInstalled {
                                DashboardSecondaryPillButton(
                                    disabled: coordinator.s1Downloader.isDownloading,
                                    action: {
                                        downloadErrorMessage = nil
                                        coordinator.s1Downloader.download(model)
                                    }
                                ) {
                                    Label("Download", systemImage: "icloud.and.arrow.down")
                                }
                                .accessibilityLabel(String(localized: "Download \(model.title)"))

                                DashboardSecondaryPillButton(
                                    "Import…",
                                    disabled: coordinator.s1Downloader.isDownloading
                                ) {
                                    importLocalGGUFFile(for: model)
                                }
                                .accessibilityLabel(String(localized: "Import local GGUF file for \(model.title)"))
                            }

                            if isInstalled {
                                DashboardCircleIconButton(
                                    systemImage: "trash",
                                    helpText: "Remove \(model.title)",
                                    disabled: coordinator.s1Downloader.isDownloading
                                ) {
                                    removeTextModel(model)
                                }
                                .accessibilityLabel(String(localized: "Remove \(model.title)"))
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if coordinator.s1Downloader.activeDownloadModel == nil,
                   case .error(let msg) = coordinator.s1Downloader.status,
                   (coordinator.s1Downloader.failedDownloadModel ?? settings.dictationLocalTextModel) == model
                {
                    Text(msg)
                        .dashboardFont(size: 11, weight: .medium)
                        .foregroundStyle(DashboardPalette.rausch)
                        .padding(.leading, 42)
                }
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
                    .dashboardFont(size: 14, weight: .semibold)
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
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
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
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                            .help("Default unless a Quick Action overrides it.")
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Quick Actions reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                DictationCleanupModelRows(
                    usesSplitRows: true,
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Dictation cleanup model")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Cleanup reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsRowTitle(.modelLibraryAIModels, "Providers")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(providerSummary)
                            .dashboardFont(size: 11)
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
                    .dashboardFont(size: 11, weight: .medium)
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
        let icon = AIModelOption.icon(
            for: connection.provider, model: connection.models.first ?? ""
        )
        let modelCount = connection.models.count
        let countText = modelCount == 1
            ? String(localized: "1 model")
            : String(localized: "\(modelCount) models")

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
                            .dashboardFont(size: 13, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(countText)
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    DashboardStatusBadge(
                        text: hasKey ? "Ready" : "No Key",
                        style: hasKey ? .greenSoft : .neutral,
                        backgroundOverride: hasKey ? nil : DashboardPalette.surfaceCard
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Edit \(connection.title)"))

            DashboardCircleIconButton(systemImage: "trash", helpText: "Remove \(connection.title)") {
                pendingRemoval = connection
            }
            .accessibilityLabel(String(localized: "Remove \(connection.title)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Section & Filtering Helpers

    private var activeCleanupScope: String {
        guard settings.dictationS1Enabled else { return String(localized: "Disabled") }
        switch settings.dictationPolishProvider {
        case .localS1: return String(localized: "On-Device")
        case .ollama: return String(localized: "Local Ollama")
        case .appleIntelligence: return String(localized: "On-Device")
        case .groq, .aiDefault: return String(localized: "Cloud BYOK")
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
            || hasEnabledBYOKGroqConnection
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
        aiSettings.connections
            .filter { $0.provider != .ollama }
            .flatMap { connection in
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
                entry.connection.displayName(for: entry.model),
                entry.connection.title,
                entry.connection.baseURL,
                "byok",
                "cloud",
                "text"
            )
        }
    }

    private var textModelsTrailingSummary: String {
        let byokCount = filteredBYOKTextModels.count
        if filteredTextModels.isEmpty {
            return String(localized: "\(byokCount) BYOK models")
        }
        if byokCount == 0 {
            return DictationTextModel.s1Mini.title
        }
        return "\(byokCount) BYOK · \(DictationTextModel.s1Mini.title)"
    }

    private var modelsBentoStatus: String {
        let voiceScope = activeVoiceIsCloud ? String(localized: "Cloud · BYOK") : String(localized: "On-Device")
        return "\(voiceScope) · \(activeCleanupSummary)"
    }

    private var activeCleanupSummary: String {
        guard settings.dictationS1Enabled else { return "Cleanup Off" }
        switch settings.dictationPolishProvider {
        case .aiDefault:
            if case .api(let connID, let model, _) = (aiSettings.cleanupModel ?? aiSettings.defaultModel) {
                return aiSettings.connection(id: connID)?.displayName(for: model) ?? model
            }
            return "szcast AI"
        case .ollama:
            return settings.dictationOllamaPolishModel.isEmpty
                ? "Ollama" : settings.dictationOllamaPolishModel
        case .appleIntelligence:
            return String(localized: "Apple Intelligence")
        case .groq:
            return settings.dictationGroqPolishModel
        case .localS1:
            return coordinator.s1Downloader.isInstalled(.s1Mini)
                ? DictationTextModel.s1Mini.title
                : "Download S1-mini"
        }
    }

    private var filteredTextModels: [DictationTextModel] {
        DictationTextModel.allCases.filter { model in
            if installedOnly && !coordinator.s1Downloader.isInstalled(model) { return false }
            return matchesSearch(
                model.title, model.rawValue, model.quantizationBadge, "gguf", "local", "text")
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
        guard selectedCategory == .models else { return false }
        return showsCloudVoiceCards || !filteredLocalVoiceModels.isEmpty
    }

    private var showsTextModelsSection: Bool {
        guard selectedCategory == .models else { return false }
        return !filteredTextModels.isEmpty || !filteredBYOKTextModels.isEmpty
    }

    private var showsModelsSection: Bool {
        showsVoiceSection || showsTextModelsSection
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
        !showsModelsSection && !showsBYOKSection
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
                && conn.matchesGroqConnection
        }
    }

    private var readyBYOKCount: Int {
        aiSettings.connections.filter { $0.provider != .ollama && byokKeyStatuses[$0.id] == true }.count
    }

    private var byokBentoTitle: String {
        let count = readyBYOKCount
        if count == 0 { return String(localized: "Add API Key") }
        return String(localized: "\(count) Keys Ready")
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
                .dashboardFont(size: 11)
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
            providers.append(
                count == 1
                    ? String(localized: "1 connection")
                    : String(localized: "\(count) connections")
            )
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

    private func removeBYOKModel(_ model: String, from connection: AIConnection) {
        var updated = connection
        updated.models.removeAll { $0 == model }
        updated.setDisplayName(nil, for: model)
        aiSettings.save(updated)
        aiSettings.reconcile(subscription: subscription, installedAI: installedAI)
    }

    private func saveBYOKModelDisplayName(_ displayName: String, model: String, connectionID: UUID) {
        guard var connection = aiSettings.connection(id: connectionID) else {
            byokModelEditor = nil
            return
        }
        connection.setDisplayName(displayName, for: model)
        aiSettings.save(connection)
        byokModelEditor = nil
    }

    private func voiceCardSubtitle(for model: DictationModel, sizeText: String) -> String {
        "\(sizeText) · \(model.coverage) · \(model.superwhisperSpeedBadge)"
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
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            Task { @MainActor in
                coordinator.models.setCustomDirectory(folder, for: model)
                if !coordinator.models.isInstalled(model) {
                    coordinator.models.setCustomDirectory(nil, for: model)
                    downloadErrorMessage = String(localized: "Selected folder is missing required files for \(model.title).")
                } else {
                    downloadErrorMessage = nil
                }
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
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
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

private struct LibraryPipelineSegment: View {
    let eyebrow: String
    let value: String
    let meta: String
    let dotColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(eyebrow)
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text(value)
                    .dashboardFont(size: 13.5, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(meta)
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? DashboardPalette.surfaceSoft : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(eyebrow): \(value), \(meta)")
    }
}

private struct LibraryRowContainer<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if isActive {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DashboardPalette.rausch)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isActive { return DashboardPalette.rauschSoft.opacity(0.45) }
        return isHovered ? DashboardPalette.surfaceSoft.opacity(0.7) : .clear
    }
}

private extension DictationModel {
    var superwhisperSpeedBadge: String {
        switch self {
        case .ultra: "~85×"
        case .redux: "~118×"
        case .ctcSmall: "~160×"
        case .qwenSmall: "Fast"
        }
    }
}

private struct CloudVoiceSetupPanel: View {
    @Environment(AppSettings.self) private var settings
    let target: CloudVoiceProviderTarget
    let hasBYOKGroqKey: Bool
    let onActivate: () -> Void
    let onClose: () -> Void

    private var title: LocalizedStringResource {
        switch target {
        case .groq: "Groq Speech API"
        case .deepgram: "Deepgram Speech API"
        }
    }

    private var hasKey: Bool {
        switch target {
        case .groq:
            return !settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasBYOKGroqKey
        case .deepgram:
            return !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var consoleURL: URL? {
        switch target {
        case .groq: URL(string: "https://console.groq.com/keys")
        case .deepgram: URL(string: "https://console.deepgram.com/")
        }
    }

    var body: some View {
        @Bindable var bSettings = settings
        VStack(spacing: 0) {
            SettingsEditorHeader(title: title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)

            DashboardDivider()

            VStack(alignment: .leading, spacing: 14) {
                DashboardSettingsCard {
                    if target == .deepgram {
                        SettingsEditorField("Model") {
                            Picker("Deepgram model", selection: $bSettings.dictationDeepgramModel) {
                                Text("nova-3").tag("nova-3")
                                Text("nova-3-medical").tag("nova-3-medical")
                                Text("nova-2").tag("nova-2")
                                Text("whisper-large").tag("whisper-large")
                            }
                            .labelsHidden()
                        }
                        DashboardDivider()
                    }

                    SettingsEditorField("API Key") {
                        RevealableSecureField(
                            title: String(localized: "API Key"),
                            text: target == .groq ? $bSettings.groqAPIKey : $bSettings.deepgramAPIKey,
                            prompt: Text(target == .groq ? "gsk_..." : "Deepgram API key")
                        )
                        .settingsEditorTextField()
                    }

                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasKey ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                            .frame(width: 6, height: 6)
                        if target == .groq,
                           settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           hasBYOKGroqKey
                        {
                            Text("Using BYOK Groq key")
                                .dashboardFont(size: 11, weight: .medium)
                                .foregroundStyle(DashboardPalette.liveGreen)
                        } else {
                            Text(hasKey ? "API key ready" : "Enter an API key to use this provider")
                                .dashboardFont(size: 11)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        if let consoleURL {
                            Button {
                                NSWorkspace.shared.open(consoleURL)
                            } label: {
                                Label("Get API Key", systemImage: "arrow.up.right")
                                    .dashboardFont(size: 11, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            DashboardDivider()

            HStack(spacing: Theme.Spacing.md) {
                Button("Done", action: onClose)
                    .buttonStyle(.brandSecondary(fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Use Provider", action: onActivate)
                    .buttonStyle(.brandPrimary(fillsWidth: true))
                    .disabled(!hasKey)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 460)
        .settingsEditorPanelSurface()
    }
}

private struct BYOKModelNameEditorPanel: View {
    let connection: AIConnection
    let modelID: String
    let onSave: (String) -> Void
    let onEditConnection: () -> Void
    let onCancel: () -> Void

    @State private var displayName: String

    init(
        connection: AIConnection,
        modelID: String,
        onSave: @escaping (String) -> Void,
        onEditConnection: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.connection = connection
        self.modelID = modelID
        self.onSave = onSave
        self.onEditConnection = onEditConnection
        self.onCancel = onCancel
        let current = connection.modelDisplayNames?[modelID] ?? ""
        _displayName = State(initialValue: current)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsEditorHeader(title: "Edit Model Name")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)

            DashboardDivider()

            VStack(alignment: .leading, spacing: 14) {
                DashboardSettingsCard {
                    SettingsEditorField("Display Name") {
                        TextField("Display Name", text: $displayName, prompt: Text(modelID))
                            .settingsEditorTextField()
                    }

                    DashboardDivider()

                    SettingsEditorField("Model ID") {
                        Text(verbatim: modelID)
                            .font(.callout.monospaced())
                            .foregroundStyle(DashboardPalette.muted)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    DashboardDivider()

                    HStack {
                        Button("Reset Name") {
                            displayName = ""
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        Button("Edit Connection…", action: onEditConnection)
                            .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            DashboardDivider()

            HStack(spacing: Theme.Spacing.md) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary(fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(displayName) }
                    .buttonStyle(.brandPrimary(fillsWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 480)
        .settingsEditorPanelSurface()
    }
}
