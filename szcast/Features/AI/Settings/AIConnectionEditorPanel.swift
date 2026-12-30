import SwiftUI

struct AIConnectionEditorTarget: Identifiable {
    let connection: AIConnection
    let hasStoredKey: Bool
    let headers: [String: String]
    let isNew: Bool
    var id: UUID { connection.id }
}

struct AIConnectionEditorPanel: View {
    let target: AIConnectionEditorTarget
    let onSave: (AIConnection, String, [String: String], Bool) -> String?
    let onCancel: () -> Void

    @State private var connection: AIConnection
    @State private var key = ""
    @State private var headers: [HeaderDraft]
    @FocusState private var focusedHeader: UUID?
    @State private var focusedHeaderValueID: UUID?
    @State private var modelQuery = ""
    @State private var modelScrollPosition = ScrollPosition(edge: .top)
    @State private var discovery: ModelDiscoveryState = .waitingForKey
    @State private var discoveryRevision = 0
    @State private var error: String?

    private let modelDiscovery = AIModelDiscoveryService()
    private static let modelRowHeight: CGFloat = 51
    private static let visibleModelRows = 5

    private struct HeaderDraft: Identifiable, Equatable {
        let id = UUID()
        var name = ""
        var value = ""
    }

    init(
        target: AIConnectionEditorTarget,
        onSave: @escaping (AIConnection, String, [String: String], Bool) -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.target = target
        self.onSave = onSave
        self.onCancel = onCancel
        _connection = State(initialValue: target.connection)
        _headers = State(
            initialValue: target.headers.sorted { $0.key < $1.key }.map {
                HeaderDraft(name: $0.key, value: $0.value)
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsEditorHeader(
                title: target.isNew ? "Add API Connection" : "Edit API Connection"
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 16)

            DashboardDivider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    DashboardSettingsCard(title: "Connection") {
                        editorField("Name") {
                            TextField(
                                "Name", text: $connection.name, prompt: Text("Optional label")
                            )
                            .settingsEditorTextField()
                        }
                        editorField("Provider") {
                            Picker("Provider", selection: $connection.provider) {
                                ForEach(
                                    AIProviderKind.selectableCases(
                                        including: target.isNew ? nil : target.connection.provider)
                                ) { provider in
                                    Text(provider.title).tag(provider)
                                }
                            }
                            .labelsHidden()
                        }
                        editorField("Base URL") {
                            TextField(
                                "Base URL", text: $connection.baseURL,
                                prompt: Text(connection.provider.defaultBaseURL)
                            )
                            .settingsEditorTextField()
                        }
                        if connection.provider != .ollama {
                            editorField("API Key") {
                                RevealableSecureField(
                                    title: String(localized: "API Key"), text: $key,
                                    prompt: Text(apiKeyPlaceholder)
                                )
                                .settingsEditorTextField()
                            }
                            if storedKeyMatchesTarget {
                                Label("A key is already stored in Keychain", systemImage: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.muted)
                            } else if target.hasStoredKey {
                                Label(
                                    """
                                    The saved key stays with the endpoint it was saved for. Enter a key for \
                                    this one.
                                    """,
                                    systemImage: "exclamationmark.triangle"
                                )
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.rawAmber)
                            }
                        }
                        if let error {
                            Text(error)
                                .dashboardFont(size: 13)
                                .foregroundStyle(DashboardPalette.errorText)
                        }
                    }

                    if connection.provider == .ollama {
                        OllamaRAMRecommendationsGroup(
                            baseURLString: connection.baseURL,
                            selectedModels: connection.models,
                            onAddOrActivate: { modelID in addModel(modelID) }
                        )
                    }

                    headersSection

                    let presentation = discovery.presentation(
                        query: modelQuery, excluding: Set(connection.models))
                    DashboardSettingsCard(
                        title: "Models",
                        trailingText: connection.models.isEmpty
                            ? nil : "\(connection.models.count) selected",
                        footer: modelFooter(presentation.footer)
                    ) {
                        modelDiscoveryContent(presentation.results)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            DashboardDivider()
            HStack(spacing: Theme.Spacing.md) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary(fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.brandPrimary(fillsWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 620, height: 620)
        .settingsEditorPanelSurface()
        .task(id: discoveryRevision) {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await discoverModels()
        }
        .onChange(of: key) { discoveryRevision += 1 }
        .onChange(of: headers) { discoveryRevision += 1 }
        .onChange(of: connection.baseURL) {
            connection.dropDeclaredLevels()
            connection.outputLimits = nil
            discoveryRevision += 1
        }
        .onChange(of: connection.provider) { oldProvider, newProvider in
            if connection.baseURL.isEmpty || connection.baseURL == oldProvider.defaultBaseURL {
                connection.baseURL = newProvider.defaultBaseURL
            }
            connection.reasoningOptions = nil
            connection.outputLimits = nil
            discoveryRevision += 1
        }
    }

    private var headersSection: some View {
        DashboardSettingsCard(title: "Request Headers") {
            DashboardLabeledRow {
                Text("Custom HTTP headers")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Button("Add Header", action: addHeader)
                    .buttonStyle(.brandSecondary(compact: true))
            }
            .help("Replaces matching default headers.")
            ForEach($headers) { $header in
                DashboardDivider()
                HStack(spacing: Theme.Spacing.sm) {
                    TextField("Name", text: $header.name, prompt: Text("Name"))
                        .labelsHidden()
                        .font(.callout.monospaced())
                        .autocorrectionDisabled()
                        .dashboardTextInput(isFocused: focusedHeader == header.id, compact: true)
                        .frame(width: Theme.Size.aiVariableName)
                        .focused($focusedHeader, equals: header.id)
                    RevealableSecureField(
                        title: String(localized: "Value of \(header.name)"), text: $header.value,
                        prompt: Text("Value"),
                        onFocusChange: { isFocused in
                            if isFocused {
                                focusedHeaderValueID = header.id
                            } else if focusedHeaderValueID == header.id {
                                focusedHeaderValueID = nil
                            }
                        }
                    )
                    .labelsHidden()
                    .font(.callout.monospaced())
                    .dashboardTextInput(isFocused: focusedHeaderValueID == header.id, compact: true)
                    Button {
                        headers.removeAll { $0.id == header.id }
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                    .accessibilityLabel("Remove \(header.name)")
                }
            }
        }
    }

    private func modelFooter(_ footer: ModelDiscoveryState.Footer?) -> LocalizedStringResource? {
        switch footer {
        case .available(let count):
            return "\(count) models available"
        case .filtered(let count, let total):
            return "\(count) of \(total) models"
        case .allAdded:
            return "All models added"
        case .manualEntry:
            return "Enter a model ID manually."
        case nil:
            return nil
        }
    }

    @ViewBuilder
    private func modelDiscoveryContent(_ results: AIModelDiscovery.SearchResults?) -> some View {
        switch discovery {
        case .waitingForKey:
            ForEach(connection.models, id: \.self) { model in selectedModelRow(model) }
            if AIEndpointPolicy.isLoopback(connection.baseURL) {
                Label("Checking this local endpoint for models…", systemImage: "network")
                    .foregroundStyle(DashboardPalette.muted)
            } else {
                Label("Enter an API key to search its available models.", systemImage: "key")
                    .foregroundStyle(DashboardPalette.muted)
            }
        case .loading:
            ForEach(connection.models, id: \.self) { model in selectedModelRow(model) }
            HStack(spacing: Theme.Spacing.md) {
                ProgressView().controlSize(.small)
                Text("Loading available models…").foregroundStyle(DashboardPalette.muted)
            }
        case .loaded(let models):
            ForEach(connection.models, id: \.self) { model in selectedModelRow(model) }
            if let results {
                editorField("Find a model") {
                    TextField(
                        "Find a model", text: $modelQuery,
                        prompt: Text(modelSearchPlaceholder)
                    )
                    .settingsEditorTextField()
                    .onSubmit { addExactMatch(from: models) }
                }
                modelSearchResults(results, in: models)
            } else {
                Label("No compatible text models were returned.", systemImage: "info.circle")
                    .foregroundStyle(DashboardPalette.muted)
            }
        case .failed(let message, _):
            LabeledContent {
                Button("Try Again") { discoveryRevision += 1 }
                    .buttonStyle(.brandSecondary(compact: true))
            } label: {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DashboardPalette.rawAmber)
            }
            ForEach(connection.models, id: \.self) { model in
                selectedModelRow(model)
            }
        }
        if discovery.allowsManualEntry { manualModelField }
    }

    @ViewBuilder
    private func modelSearchResults(
        _ results: AIModelDiscovery.SearchResults, in models: [AIModelDiscovery.Model]
    ) -> some View {
        let query = results.query
        let matches = results.matches
        let isQueryAdded = connection.models.contains {
            $0.caseInsensitiveCompare(query) == .orderedSame
        }
        // A gateway can list dated builds but accept a short alias that a listed ID contains.
        let offersTypedID =
            !query.isEmpty && !isQueryAdded
            && AIModelDiscovery.exactMatch(models, query: query) == nil
        if matches.isEmpty && isQueryAdded {
            Label("This model is already added.", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        } else if matches.isEmpty && results.availableCount > 0 {
            Label("No available model matches this key.", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
        }
        if !matches.isEmpty {
            let visibleRows = min(matches.count, Self.visibleModelRows)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { model in
                        availableModelRow(model)
                            .overlay(alignment: .bottom) {
                                if model.id != matches.last?.id { DashboardDivider() }
                            }
                    }
                }
            }
            .frame(height: CGFloat(visibleRows) * Self.modelRowHeight)
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($modelScrollPosition)
            .onChange(of: query) { modelScrollPosition.scrollTo(edge: .top) }
            .onDisappear { modelScrollPosition = ScrollPosition(edge: .top) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Available models")
        }
        if offersTypedID {
            Button("Use “\(query)” anyway") { addModel(query) }
                .buttonStyle(.brandSecondary(compact: true))
        }
    }

    private func availableModelRow(_ model: AIModelDiscovery.Model) -> some View {
        Button {
            addModel(model)
        } label: {
            HStack(spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(model.name)
                    if model.name != model.id {
                        Text(model.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer()
                Image(systemName: "plus.circle")
                    .foregroundStyle(.secondary)
            }
            .frame(height: Self.modelRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.id)
        .accessibilityLabel("Add \(model.name)")
    }

    private var manualModelField: some View {
        editorField("Model ID") {
            TextField("Model ID", text: $modelQuery, prompt: Text(modelPlaceholder))
                .settingsEditorTextField()
                .onSubmit(addManualModel)
        }
    }

    private func editorField<Content: View>(
        _ title: LocalizedStringResource, @ViewBuilder content: () -> Content
    ) -> some View {
        SettingsEditorField(title, content: content)
    }

    private func selectedModelRow(_ model: String) -> some View {
        let displayTitle = connection.displayName(for: model)
        return LabeledContent {
            HStack(spacing: Theme.Spacing.md) {
                if connection.takesDeclaredLevels { reasoningLevelsMenu(model) }
                Button {
                    removeModel(model)
                } label: {
                    Image(systemName: "minus.circle").foregroundStyle(DashboardPalette.errorText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(displayTitle)")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                if displayTitle != model {
                    Text(model)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reasoningLevelsMenu(_ model: String) -> some View {
        let declared = connection.declaredLevels(for: model)
        return Menu {
            ForEach(connection.declarableLevels, id: \.self) { level in
                Toggle(
                    ChatGPTSubscription.Effort(id: level, detail: nil).title,
                    isOn: Binding(
                        get: { declared.contains(level) },
                        set: { isOn in
                            var levels = declared
                            if isOn { levels.insert(level) } else { levels.remove(level) }
                            connection.declareLevels(levels, for: model)
                        }))
            }
        } label: {
            Text(declaredLevelsTitle(declared)).font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Reasoning levels for \(model)")
    }

    private func declaredLevelsTitle(_ declared: Set<String>) -> String {
        switch declared.count {
        case 0: return String(localized: "Reasoning levels")
        default: return String(localized: "\(declared.count) levels")
        }
    }

    private var modelPlaceholder: String {
        let example: String
        switch connection.provider {
        case .openAI, .openAICompatible: example = "gpt-5.4-mini"
        case .anthropic: example = "claude-sonnet-4-6"
        case .gemini: example = "gemini-3.7-flash"
        case .openRouter: example = "openai/gpt-5.4-mini"
        case .groq: example = "openai/gpt-oss-120b"
        case .commandCode: example = "gpt-6-astra"
        case .ollama: example = "qwen3:8b"
        }
        return String(localized: "Model ID (e.g. \(example))")
    }

    /// Discovery honours the Save rule: a retarget asks for a key rather than reuse the old host's.
    private var storedKeyMatchesTarget: Bool {
        target.hasStoredKey && AIEndpointPolicy.sameDestination(connection, target.connection)
    }

    private var apiKeyPlaceholder: String {
        if storedKeyMatchesTarget { return String(localized: "Leave blank to keep saved key") }
        if !headers.isEmpty { return String(localized: "Optional with request headers") }
        if AIEndpointPolicy.isLoopback(connection.baseURL) {
            return String(localized: "Optional for local endpoint")
        }
        switch connection.provider {
        case .groq: return String(localized: "Paste Groq API key (gsk_...)")
        case .commandCode: return String(localized: "Paste Command Code API key")
        default: return String(localized: "Paste API key")
        }
    }

    private var modelSearchPlaceholder: String {
        connection.provider == .openRouter
            ? String(localized: "Search by model or company") : String(localized: "Search available models")
    }

    private func addExactMatch(from models: [AIModelDiscovery.Model]) {
        guard let match = AIModelDiscovery.exactMatch(models, query: modelQuery) else { return }
        addModel(match)
    }

    private func removeModel(_ model: String) {
        connection.models.removeAll { $0 == model }
        connection.visionModels.removeAll { $0 == model }
        connection.reasoningOptions?[model] = nil
        connection.outputLimits?[model] = nil
        connection.setDisplayName(nil, for: model)
    }

    private func discoverModels() async {
        let requestHeaders: [String: String]
        do {
            requestHeaders = try validatedHeaders()
        } catch {
            discovery = .failed(error.localizedDescription, allowsManualEntry: false)
            return
        }
        let enteredKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey: String
        if !enteredKey.isEmpty {
            apiKey = enteredKey
        } else if storedKeyMatchesTarget {
            do {
                apiKey = try KeychainSecretStore.aiAPIKeys.secret(for: connection.id) ?? ""
            } catch {
                discovery = .failed(
                    String(localized: "The saved key could not be read from Keychain."),
                    allowsManualEntry: false)
                return
            }
        } else if AIEndpointPolicy.isLoopback(connection.baseURL)
            || !requestHeaders.isEmpty
            || connection.provider == .commandCode
        {
            apiKey = ""
        } else {
            discovery = .waitingForKey
            return
        }

        let baseURL: URL
        do {
            baseURL = try AIEndpointPolicy.validate(connection.baseURL)
        } catch {
            discovery = .failed(
                (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "Enter a valid provider base URL."),
                allowsManualEntry: false)
            return
        }
        discovery = .loading
        do {
            let models = try await modelDiscovery.models(
                provider: connection.provider, baseURL: baseURL, apiKey: apiKey,
                headers: requestHeaders)
            guard !Task.isCancelled else { return }
            discovery = .loaded(models)
            connection.adoptCatalog(models)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            let catalogError = error as? AIModelDiscovery.DiscoveryError ?? .unavailable
            discovery = .failed(
                catalogError.localizedDescription,
                allowsManualEntry: catalogError != .rejectedKey)
        }
    }

    private func validatedHeaders() throws -> [String: String] {
        try AIRequestHeaders.validated(headers.map { ($0.name, $0.value) })
    }

    private func addHeader() {
        let draft = HeaderDraft()
        headers.append(draft)
        focusedHeader = draft.id
    }

    private func addManualModel() {
        addModel(modelQuery)
    }

    private func addModel(_ model: AIModelDiscovery.Model) {
        addModel(model.id, acceptsImages: model.acceptsImages)
        connection.adoptCatalog([model])
    }

    private func addModel(_ value: String, acceptsImages: Bool? = nil) {
        let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        if !connection.models.contains(model) { connection.models.append(model) }
        if acceptsImages == true, !connection.visionModels.contains(model) {
            connection.visionModels.append(model)
        }
        modelQuery = ""
    }

    private func save() {
        let requestHeaders: [String: String]
        do {
            requestHeaders = try validatedHeaders()
        } catch {
            self.error = error.localizedDescription
            return
        }
        if case .failed(_, let allowsManualEntry) = discovery, !allowsManualEntry {
            error = String(localized: "Resolve the API key or endpoint error before saving.")
            return
        }
        guard !connection.models.isEmpty else {
            error = String(localized: "Select or add at least one model.")
            return
        }
        do {
            _ = try AIEndpointPolicy.validate(connection.baseURL)
        } catch {
            self.error =
                (error as? LocalizedError)?.errorDescription
                ?? String(localized: "Enter a valid provider base URL.")
            return
        }
        error = onSave(connection, key, requestHeaders, target.isNew)
    }
}

// MARK: - Ollama MacBook RAM Recommendations

struct OllamaRAMRecommendationsGroup: View {
    let baseURLString: String
    let selectedModels: [String]
    let onAddOrActivate: (String) -> Void

    @State private var installedTags: [AIModelDiscoveryService.OllamaTag] = []
    @State private var isChecking = false
    @State private var isOnline = false
    @State private var pullingModelID: String?
    @State private var statusMessage: String?

    private let discovery = AIModelDiscoveryService()
    private let systemRAM = OllamaHardwareCatalog.installedRAMGigabytes

    var body: some View {
        DashboardSettingsCard(
            title: "Suggested Ollama Models for \(systemRAM) GB RAM"
        ) {
            HStack(spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("Your Mac: \(systemRAM) GB RAM")
                            .dashboardFont(size: 13, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                        Circle()
                            .fill(isOnline ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                            .frame(width: 6, height: 6)
                        Text(
                            isOnline
                                ? "Ollama online · \(installedTags.count) installed"
                                : "Ollama not running"
                        )
                        .font(.caption)
                        .foregroundStyle(
                            isOnline ? DashboardPalette.liveGreen : DashboardPalette.rawAmber
                        )
                    }
                    Text(OllamaHardwareCatalog.recommendedTierSummary)
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer()
                if isChecking {
                    ProgressView().controlSize(.small)
                }
                Button("Refresh") {
                    Task { await refreshTags() }
                }
                .buttonStyle(.brandSecondary(compact: true))
                if !isOnline {
                    Button("Download Ollama") {
                        if let url = URL(string: "https://ollama.com/download") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)
            }

            ForEach(OllamaHardwareCatalog.sortedSuggestions(forSystemRAMGB: systemRAM)) { rec in
                DashboardDivider()
                suggestionRow(rec)
            }
        }
        .task(id: baseURLString) {
            await refreshTags()
        }
    }

    @ViewBuilder
    private func suggestionRow(_ rec: OllamaHardwareCatalog.Recommendation) -> some View {
        let isInstalled = installedTags.contains { $0.name.lowercased() == rec.id.lowercased() }
        let isAdded = selectedModels.contains { $0.lowercased() == rec.id.lowercased() }
        let isSweetSpot = rec.isSweetSpot(forSystemRAMGB: systemRAM)
        let fits = rec.fits(systemRAMGB: systemRAM)

        HStack(spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(rec.title)
                        .dashboardFont(size: 13, weight: isSweetSpot ? .semibold : .medium)
                        .foregroundStyle(fits ? .primary : .secondary)
                    badge(rec.tierLabel, highlight: false)
                    if isSweetSpot {
                        badge("Recommended for \(systemRAM) GB", highlight: true)
                    } else if !fits {
                        badge("Needs \(rec.minRAMGB) GB+", highlight: false)
                    }
                    if isInstalled {
                        badge("Installed", highlight: false)
                    }
                }
                Text("\(rec.id) · ~\(String(format: "%.1f", rec.approxDownloadGB)) GB — \(rec.summary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: Theme.Spacing.sm)

            if pullingModelID == rec.id {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.small)
                    Text("Pulling…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if isAdded {
                Label("Added", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DashboardPalette.liveGreen)
            } else if isInstalled {
                Button("Add Model") {
                    onAddOrActivate(rec.id)
                }
                .buttonStyle(.brandPrimary(compact: true))
            } else if isOnline {
                Button("Pull & Add") {
                    pull(rec.id)
                }
                .buttonStyle(.brandSecondary(compact: true))
                .disabled(pullingModelID != nil)
            } else {
                Button("Copy Command") {
                    Paster.copyPlainText("ollama pull \(rec.id)")
                    statusMessage = "Copied: ollama pull \(rec.id)"
                }
                .buttonStyle(.brandSecondary(compact: true))
            }
        }
        .padding(.vertical, 2)
    }

    private func badge(_ text: String, highlight: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(highlight ? .semibold : .regular))
            .foregroundStyle(highlight ? DashboardPalette.rausch : DashboardPalette.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                highlight ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft,
                in: Capsule()
            )
    }

    private func refreshTags() async {
        isChecking = true
        defer { isChecking = false }
        do {
            let tags = try await discovery.fetchOllamaModels(baseURLString: baseURLString)
            installedTags = tags
            isOnline = true
        } catch {
            installedTags = []
            isOnline = false
        }
    }

    private func pull(_ modelID: String) {
        pullingModelID = modelID
        statusMessage = "Pulling \(modelID) via Ollama…"
        Task {
            defer { pullingModelID = nil }
            do {
                try await discovery.pullOllamaModel(modelID, baseURLString: baseURLString)
                await refreshTags()
                onAddOrActivate(modelID)
                statusMessage = "Pulled and enabled \(modelID)."
            } catch {
                statusMessage = "Could not pull \(modelID): \(error.localizedDescription)"
            }
        }
    }
}
