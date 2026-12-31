import AppKit
import SwiftUI

extension ModelLibrarySettingsView {
    // MARK: - Section & Filtering Helpers

    var activeCleanupScope: String {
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

    var showsCloudVoiceCards: Bool {
        let groqReady = !settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasEnabledBYOKGroqConnection
        let deepgramReady = !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if installedOnly && !groqReady && !deepgramReady { return false }
        return matchesSearch("groq", "whisper", "deepgram", "nova", "cloud", "byok", "api key")
    }

    var filteredLocalVoiceModels: [DictationModel] {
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

    var filteredBYOKTextModels: [BYOKTextModelEntry] {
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

    var textModelsTrailingSummary: String {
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

    var activeCleanupSummary: String {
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

    var filteredTextModels: [DictationTextModel] {
        DictationTextModel.allCases.filter { model in
            if installedOnly && !coordinator.s1Downloader.isInstalled(model) { return false }
            return matchesSearch(
                model.title, model.rawValue, model.quantizationBadge, "gguf", "local", "text")
        }
    }

    var filteredBYOKConnections: [AIConnection] {
        aiSettings.connections.filter { connection in
            guard connection.provider != .ollama else { return false }
            if installedOnly && byokKeyStatuses[connection.id] != true { return false }
            return matchesSearch(connection.title, connection.baseURL, "byok", "cloud")
        }
    }

    var showsVoiceSection: Bool {
        guard selectedCategory == .models else { return false }
        return showsCloudVoiceCards || !filteredLocalVoiceModels.isEmpty
    }

    var showsTextModelsSection: Bool {
        guard selectedCategory == .models else { return false }
        return !filteredTextModels.isEmpty || !filteredBYOKTextModels.isEmpty
    }

    var showsModelsSection: Bool {
        showsVoiceSection || showsTextModelsSection
    }

    var showsBYOKSection: Bool {
        guard selectedCategory == .byok else { return false }
        if !filteredBYOKConnections.isEmpty { return true }
        if installedOnly { return false }
        return matchesSearch(
            "byok", "openai", "gemini", "groq", "custom",
            "providers", "default model", "quick actions"
        )
    }

    var isEmptySearchResult: Bool {
        !showsModelsSection && !showsBYOKSection
    }

    var activeVoiceLabel: String {
        if settings.dictationTranscriptionProvider == .cloud {
            switch settings.dictationCloudSpeechProvider {
            case .groq: return "Groq · Whisper"
            case .deepgram: return "Deepgram · \(settings.dictationDeepgramModel)"
            }
        }
        return settings.dictationModel.title
    }

    var activeVoiceIsCloud: Bool {
        settings.dictationTranscriptionProvider == .cloud
    }

    var hasEnabledBYOKGroqConnection: Bool {
        aiSettings.connections.contains { conn in
            aiSettings.isRouteEnabled(.api(conn.id))
                && byokKeyStatuses[conn.id] == true
                && conn.matchesGroqConnection
        }
    }

    var readyBYOKCount: Int {
        aiSettings.connections.filter { $0.provider != .ollama && byokKeyStatuses[$0.id] == true }.count
    }

    var byokBentoTitle: String {
        let count = readyBYOKCount
        if count == 0 { return String(localized: "Add API Key") }
        return String(localized: "\(count) Keys Ready")
    }

    @ViewBuilder
    func downloadProgressBar(received: Int64, total: Int64) -> some View {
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

    func formattedModelSize(for model: DictationModel) -> String {
        if let bytes = modelSizes[model] {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "~\(model.approximateInstalledMegabytes) MB"
    }

    func formattedTextModelSize(for model: DictationTextModel) -> String {
        if let bytes = textModelSizes[model] {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "~\(model.approximateMegabytes) MB"
    }

    var providerSummary: String {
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

    func refreshBYOKSnapshots() {
        let snapshot = AIConnectionKeychainHelper.loadSnapshot(for: aiSettings.connections)
        byokKeyStatuses = snapshot.keyStatuses
        if snapshot.hadError {
            byokErrorMessage = String(localized: "Could not verify saved API key status.")
        }
    }

    func openBYOKEditor(for connection: AIConnection) {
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

    func saveBYOKConnection(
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

    func syncAISelection() {
        aiSettings.reconcile(subscription: subscription, installedAI: installedAI)
    }

    func removeBYOKModel(_ model: String, from connection: AIConnection) {
        var updated = connection
        updated.models.removeAll { $0 == model }
        updated.setDisplayName(nil, for: model)
        aiSettings.save(updated)
        aiSettings.reconcile(subscription: subscription, installedAI: installedAI)
    }

    func saveBYOKModelDisplayName(_ displayName: String, model: String, connectionID: UUID) {
        guard var connection = aiSettings.connection(id: connectionID) else {
            byokModelEditor = nil
            return
        }
        connection.setDisplayName(displayName, for: model)
        aiSettings.save(connection)
        byokModelEditor = nil
    }

    func voiceCardSubtitle(for model: DictationModel, sizeText: String) -> String {
        "\(sizeText) · \(model.coverage) · \(model.superwhisperSpeedBadge)"
    }

    func activateSpeechModel(_ model: DictationModel) {
        coordinator.activateLocalModel(model)
    }

    func importCustomModelFolder(for model: DictationModel) {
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

    func downloadSpeechModel(_ model: DictationModel) {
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

    func removeSpeechModel(_ model: DictationModel) {
        Task {
            await coordinator.removeModel(model)
            coordinator.models.refreshInstalledModels()
            modelSizes[model] = nil
        }
    }

    func removeTextModel(_ model: DictationTextModel) {
        Task {
            try? await coordinator.s1Downloader.removeModel(model)
            textModelSizes[model] = nil
        }
    }

    func importLocalGGUFFile(for model: DictationTextModel) {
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

    func refreshLibraryStatus() async {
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
        }
    }
}
