import SwiftUI

extension ModelLibrarySettingsView {
    // MARK: - Section 1: Models (Grouped Native Lists)

    @ViewBuilder
    func modelsSection(bSettings: Bindable<AppSettings>) -> some View {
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
                groupSubheader(String(localized: "ON-DEVICE"))

                appleIntelligenceTextModelRow

                ForEach(filteredTextModels, id: \.id) { textModel in
                    DashboardDivider()
                        .padding(.horizontal, 14)
                    localTextModelRow(textModel)
                }

                if !filteredBYOKTextModels.isEmpty {
                    DashboardDivider()
                    groupSubheader(String(localized: "CONFIGURED (BYOK & LOCAL)"))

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

    @ViewBuilder
    private var appleIntelligenceTextModelRow: some View {
        let availability = AppleIntelligenceProvider.status()
        let isSelected = settings.dictationS1Enabled
            && settings.dictationPolishProvider == .appleIntelligence
        LibraryRowContainer(isActive: isSelected) {
            HStack(alignment: .center, spacing: 12) {
                MenuIconImage(icon: AIModelOption.appleIntelligenceIcon, edge: 15)
                    .foregroundStyle(isSelected ? DashboardPalette.rausch : DashboardPalette.ink)
                    .frame(width: 30, height: 30)
                    .background(isSelected ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(String(localized: "Apple Intelligence"))
                            .dashboardFont(size: 13.5, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)
                        if isSelected {
                            DashboardStatusBadge(text: String(localized: "Active"), style: .rausch)
                        } else if !availability.isAvailable {
                            DashboardStatusBadge(text: String(localized: "Unavailable"), style: .neutral)
                        }
                    }
                    Text(availability.message ?? String(localized: "On-device · Built into macOS"))
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }
                .layoutPriority(1)

                Spacer(minLength: 12)

                if !isSelected && availability.isAvailable {
                    DashboardSecondaryPillButton("Use") {
                        aiSettings.selectCleanup(nil)
                        settings.dictationPolishProvider = .appleIntelligence
                        settings.dictationS1Enabled = true
                    }
                    .accessibilityLabel(String(localized: "Use Apple Intelligence for cleanup"))
                }
            }
        }
    }

    private var activeBYOKCleanupSelection: (connectionID: UUID, model: String)? {
        guard settings.dictationS1Enabled,
              settings.dictationPolishProvider == .aiDefault,
              case .api(let connID, let model, _) = aiSettings.cleanupModel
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
        if entry.connection.provider == .ollama {
            settings.dictationOllamaPolishModel = entry.model
        }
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
}
