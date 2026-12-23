import Foundation
import Observation

@MainActor
@Observable
final class AISettingsStore {
    private let defaults: UserDefaults

    private(set) var connections: [AIConnection] {
        didSet { persistConnections() }
    }
    private(set) var defaultModel: AIModelSelection? {
        didSet { persistDefaultModel() }
    }
    /// Optional model dedicated to dictation & transcript cleanup; falls back to `defaultModel`.
    private(set) var cleanupModel: AIModelSelection? {
        didSet { persistCleanupModel() }
    }
    /// Off by default: a prompt reaches a search engine only once the user has said so.
    var webSearchEnabled: Bool {
        didSet { defaults.set(webSearchEnabled, forKey: AppSettingsKey.aiWebSearch.rawValue) }
    }
    var webSearchProvider: WebSearchProvider {
        didSet { defaults.set(webSearchProvider.rawValue, forKey: AppSettingsKey.webSearchProvider.rawValue) }
    }
    private(set) var webSearchKeysRevision: Int = 0

    func webSearchAPIKey(for provider: WebSearchProvider) -> String? {
        _ = webSearchKeysRevision
        return try? KeychainSecretStore.webSearchAPIKeys.secret(for: provider.rawValue)
    }

    func setWebSearchAPIKey(_ key: String, for provider: WebSearchProvider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? KeychainSecretStore.webSearchAPIKeys.removeSecret(for: provider.rawValue)
        } else {
            try? KeychainSecretStore.webSearchAPIKeys.setSecret(trimmed, for: provider.rawValue)
        }
        webSearchKeysRevision += 1
    }

    func hasWebSearchAPIKey(for provider: WebSearchProvider) -> Bool {
        _ = webSearchKeysRevision
        return (try? KeychainSecretStore.webSearchAPIKeys.hasSecret(for: provider.rawValue)) ?? false
    }

    var hasAnyWebSearchAPIKey: Bool {
        _ = webSearchKeysRevision
        return !webSearchProvider.requiresAPIKey
            || WebSearchProvider.allCases.contains { $0.requiresAPIKey && hasWebSearchAPIKey(for: $0) }
    }

    var choicesEnabled: Bool {
        didSet { defaults.set(choicesEnabled, forKey: AppSettingsKey.aiChoices.rawValue) }
    }
    /// Off by default: a fold keeps the answer in view, and one click opens the thinking.
    var expandsReasoning: Bool {
        didSet {
            defaults.set(expandsReasoning, forKey: AppSettingsKey.aiExpandsReasoning.rawValue)
        }
    }
    /// Applied to both Quick AI and AI Chat; Concise by default for fast launcher answers.
    var responseLength: AIResponseLength {
        didSet {
            defaults.set(responseLength.rawValue, forKey: AppSettingsKey.aiResponseLength.rawValue)
        }
    }
    /// Appended to `AIInstructions.preamble` on every turn, so it is billed on every turn.
    var systemPrompt: String {
        didSet { defaults.set(systemPrompt, forKey: AppSettingsKey.aiSystemPrompt.rawValue) }
    }
    /// On by default: without it a model has no idea what app it is answering for.
    var systemPromptEnabled: Bool {
        didSet {
            defaults.set(systemPromptEnabled, forKey: AppSettingsKey.aiSystemPromptEnabled.rawValue)
        }
    }
    /// Forever by default, so upgrading deletes nothing the reader did not ask to lose.
    var retention: AIRetention {
        didSet { defaults.set(retention.rawValue, forKey: AppSettingsKey.aiRetention.rawValue) }
    }
    /// Font size for AI chat messages, composer, and response elements (default: 14pt).
    var chatFontSize: CGFloat {
        didSet { defaults.set(Double(chatFontSize), forKey: AppSettingsKey.chatFontSize.rawValue) }
    }
    /// Custom font family for AI chat messages; nil uses system font.
    var chatFontFamily: String? {
        didSet { defaults.set(chatFontFamily, forKey: AppSettingsKey.chatFontFamily.rawValue) }
    }
    /// Custom monospaced font family for AI chat code blocks; nil uses system monospace.
    var chatCodeFontFamily: String? {
        didSet { defaults.set(chatCodeFontFamily, forKey: AppSettingsKey.chatCodeFontFamily.rawValue) }
    }
    var opensTo: AIOpensTo {
        didSet { defaults.set(opensTo.rawValue, forKey: AppSettingsKey.aiOpensTo.rawValue) }
    }
    var newChatAfter: AINewChatAfter {
        didSet {
            defaults.set(newChatAfter.rawValue, forKey: AppSettingsKey.aiNewChatAfter.rawValue)
        }
    }
    var toolRounds: AIToolRounds {
        didSet { defaults.set(toolRounds.rawValue, forKey: AppSettingsKey.aiToolRounds.rawValue) }
    }
    var agentMemoryEnabled: Bool {
        didSet { defaults.set(agentMemoryEnabled, forKey: AppSettingsKey.aiAgentMemory.rawValue) }
    }
    /// Per route, the models its picker lists; no entry lists all it offers, later ones too.
    private(set) var shownModels: [String: [String]] {
        didSet { defaults.set(shownModels, forKey: AppSettingsKey.aiShownModels.rawValue) }
    }
    /// The on-device model and API connections switched off without being removed.
    private(set) var disabledRoutes: Set<String> {
        didSet {
            defaults.set(disabledRoutes.sorted(), forKey: AppSettingsKey.aiDisabledRoutes.rawValue)
        }
    }
    var enabledInstalledProviders: Set<InstalledAIKind> {
        didSet {
            guard
                let data = try? JSONEncoder().encode(
                    enabledInstalledProviders.sorted(by: {
                        $0.rawValue < $1.rawValue
                    }))
            else { return }
            defaults.set(data, forKey: AppSettingsKey.aiInstalledProviders.rawValue)
        }
    }
    /// Per installed tool, a command path and variable names; a tool left alone has no entry.
    private(set) var installedOverrides: [InstalledAIKind: InstalledAIOverride] {
        didSet { persistInstalledOverrides() }
    }
    /// Bumped by every edit to a tool's launch, a changed value included, which no name shows.
    private(set) var launchRevisions: [InstalledAIKind: Int] = [:]

    /// Asked each time: the model lands mid-session, and a flag read at launch would never notice.
    @ObservationIgnored let isAppleIntelligenceAvailable: @Sendable () -> Bool
    @ObservationIgnored private let environmentStore: InstalledAIEnvironmentStore

    init(
        defaults: UserDefaults = .standard,
        environmentStore: InstalledAIEnvironmentStore = .none,
        isAppleIntelligenceAvailable: @escaping @Sendable () -> Bool = { false }
    ) {
        self.defaults = defaults
        self.environmentStore = environmentStore
        self.isAppleIntelligenceAvailable = isAppleIntelligenceAvailable
        // Built ahead of AppSettings, so seed the bundled font before reading chatFontFamily.
        BundledFontDefaults.applyIfNeeded(defaults: defaults)
        installedOverrides = Self.decodeInstalledOverrides(
            defaults.data(forKey: AppSettingsKey.aiInstalledOverrides.rawValue))
        connections = Self.decodeConnections(
            defaults.data(forKey: AppSettingsKey.aiConnections.rawValue))
        defaultModel = Self.decodeDefaultModel(
            defaults.data(forKey: AppSettingsKey.aiDefaultModel.rawValue))
        cleanupModel = Self.decodeDefaultModel(
            defaults.data(forKey: AppSettingsKey.aiCleanupModel.rawValue))
        webSearchEnabled =
            defaults.object(forKey: AppSettingsKey.aiWebSearch.rawValue) as? Bool ?? false
        let savedSearchProvider = defaults.string(forKey: AppSettingsKey.webSearchProvider.rawValue)
            .flatMap(WebSearchProvider.init(rawValue:))
        if let savedSearchProvider {
            webSearchProvider = savedSearchProvider
        } else {
            webSearchProvider = .duckDuckGo
        }
        choicesEnabled =
            defaults.object(forKey: AppSettingsKey.aiChoices.rawValue) as? Bool ?? true
        expandsReasoning =
            defaults.object(forKey: AppSettingsKey.aiExpandsReasoning.rawValue) as? Bool ?? false
        responseLength =
            defaults.string(forKey: AppSettingsKey.aiResponseLength.rawValue)
            .flatMap(AIResponseLength.init(rawValue:)) ?? .concise
        systemPrompt = defaults.string(forKey: AppSettingsKey.aiSystemPrompt.rawValue) ?? ""
        systemPromptEnabled =
            defaults.object(forKey: AppSettingsKey.aiSystemPromptEnabled.rawValue) as? Bool ?? true
        // Unset reads as 0, which no retention case carries — `forever` is negative on purpose.
        retention =
            AIRetention(rawValue: defaults.integer(forKey: AppSettingsKey.aiRetention.rawValue))
            ?? .forever
        let storedChatFontSize = defaults.double(forKey: AppSettingsKey.chatFontSize.rawValue)
        chatFontSize = storedChatFontSize > 0 ? CGFloat(storedChatFontSize) : 14.0
        chatFontFamily = defaults.string(forKey: AppSettingsKey.chatFontFamily.rawValue)
        chatCodeFontFamily = defaults.string(forKey: AppSettingsKey.chatCodeFontFamily.rawValue)
        opensTo =
            AIOpensTo(rawValue: defaults.integer(forKey: AppSettingsKey.aiOpensTo.rawValue))
            ?? .recent
        newChatAfter =
            AINewChatAfter(
                rawValue: defaults.integer(forKey: AppSettingsKey.aiNewChatAfter.rawValue))
            ?? .fiveMinutes
        toolRounds =
            AIToolRounds(rawValue: defaults.integer(forKey: AppSettingsKey.aiToolRounds.rawValue))
            ?? .twentyFive
        agentMemoryEnabled =
            defaults.object(forKey: AppSettingsKey.aiAgentMemory.rawValue) as? Bool ?? false
        shownModels =
            defaults.dictionary(forKey: AppSettingsKey.aiShownModels.rawValue) as? [String: [String]]
            ?? [:]
        disabledRoutes = Set(
            defaults.stringArray(forKey: AppSettingsKey.aiDisabledRoutes.rawValue) ?? [])
        enabledInstalledProviders = Self.decodeEnabledInstalledProviders(
            defaults.data(forKey: AppSettingsKey.aiInstalledProviders.rawValue))
        if case .api(let connection, let model, _) = defaultModel,
            !connections.contains(where: { $0.id == connection && $0.models.contains(model) })
        {
            defaultModel = firstAvailableSelection()
        }
        if let source = defaultModel?.source, !isRouteEnabled(source), source.installedKind == nil {
            defaultModel = firstAvailableSelection()
        }
        if case .api(let connection, let model, _) = cleanupModel,
            !connections.contains(where: { $0.id == connection && $0.models.contains(model) })
        {
            cleanupModel = nil
        }
        if let source = cleanupModel?.source, !isRouteEnabled(source), source.installedKind == nil {
            cleanupModel = nil
        }
        reconcileLocalTextModels()
        if defaultModel == nil {
            defaultModel = firstAvailableSelection()
        }
    }

    func connection(id: UUID) -> AIConnection? {
        connections.first { $0.id == id }
    }

    func select(_ selection: AIModelSelection) {
        if case .api(let connection, let model, _) = selection {
            guard self.connection(id: connection)?.models.contains(model) == true else { return }
        } else if case .localText(let model) = selection {
            guard DictationTextModel(rawValue: model) != nil else { return }
        }
        defaultModel = selection
    }

    func clearDefaultModel() {
        defaultModel = nil
    }

    func selectCleanup(_ selection: AIModelSelection?) {
        if case .api(let connection, let model, _) = selection {
            guard self.connection(id: connection)?.models.contains(model) == true else { return }
        } else if case .localText(let model) = selection {
            guard DictationTextModel(rawValue: model) != nil else { return }
        }
        cleanupModel = selection
    }

    @discardableResult
    func connectOrSyncOllama(
        baseURLString: String = OllamaHardwareCatalog.defaultBaseURL,
        discoveredModels: [String],
        autoSelectModel: String? = nil
    ) -> AIConnection {
        let cleanModels = Array(NSOrderedSet(array: discoveredModels)) as? [String] ?? discoveredModels
        if var existing = connections.first(where: { $0.provider == .ollama }) {
            let merged = Array(NSOrderedSet(array: cleanModels + existing.models)) as? [String] ?? cleanModels
            existing.models = merged
            existing.baseURL = baseURLString
            save(existing)
            setRoute(.api(existing.id), enabled: true)
            if let pick = autoSelectModel, existing.models.contains(pick) {
                select(.api(connection: existing.id, model: pick, effort: nil))
            }
            return existing
        }
        let created = AIConnection(
            name: "Ollama (Local)",
            provider: .ollama,
            baseURL: baseURLString,
            models: cleanModels
        )
        save(created)
        setRoute(.api(created.id), enabled: true)
        if let pick = autoSelectModel ?? created.models.first {
            select(.api(connection: created.id, model: pick, effort: nil))
        }
        return created
    }

    func save(_ connection: AIConnection) {
        let connection = normalized(connection)
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        if case .api(connection.id, let model, let effort) = defaultModel {
            if connection.models.contains(model) {
                defaultModel = .api(
                    connection: connection.id, model: model,
                    effort: connection.reasoningOptions(for: model)?.resolvedEffort(effort))
            } else {
                defaultModel = connection.models.first.map {
                    .api(
                        connection: connection.id, model: $0,
                        effort: connection.reasoningOptions(for: $0)?.resolvedEffort(nil))
                }
            }
        }
        if case .api(connection.id, let model, let effort) = cleanupModel {
            if connection.models.contains(model) {
                cleanupModel = .api(
                    connection: connection.id, model: model,
                    effort: connection.reasoningOptions(for: model)?.resolvedEffort(effort))
            } else {
                cleanupModel = nil
            }
        }
        if defaultModel == nil, let model = connection.models.first {
            defaultModel = .api(
                connection: connection.id, model: model,
                effort: connection.reasoningOptions(for: model)?.resolvedEffort(nil))
        }
    }

    func removeConnection(id: UUID) {
        connections.removeAll { $0.id == id }
        shownModels[AIModelSource.api(id).storageKey] = nil
        disabledRoutes.remove(AIModelSource.api(id).storageKey)
        if case .api(id, _, _) = cleanupModel {
            cleanupModel = nil
        }
        guard case .api(id, _, _) = defaultModel else { return }
        defaultModel = firstAvailableSelection()
    }

    /// Prunes removed local text model IDs from persisted defaults, cleanup selection, and picker filters.
    func reconcileLocalTextModels() {
        let localKey = AIModelSource.localText.storageKey
        if let existing = shownModels[localKey] {
            let valid = existing.filter { DictationTextModel(rawValue: $0) != nil }
            if valid != existing {
                if valid.isEmpty && !existing.isEmpty {
                    shownModels.removeValue(forKey: localKey)
                } else {
                    let allIDs = Set(DictationTextModel.allCases.map(\.rawValue))
                    shownModels[localKey] = allIDs.isSubset(of: valid) ? nil : valid
                }
            }
        }
        if case .localText(let id) = defaultModel, DictationTextModel(rawValue: id) == nil {
            defaultModel = firstAvailableSelection()
        }
        if case .localText(let id) = cleanupModel, DictationTextModel(rawValue: id) == nil {
            cleanupModel = nil
        }
    }

    func reconcile(codexModels models: [ChatGPTSubscription.Model], isUnavailable: Bool) {
        reconcileLocalTextModels()
        guard case .codex(let model, let effort) = defaultModel else { return }
        if isUnavailable {
            defaultModel = firstAvailableSelection()
            return
        }
        guard !models.isEmpty else { return }
        if let match = models.first(where: { $0.id == model }) {
            let resolved = match.resolvedEffort(effort)
            if resolved != effort { defaultModel = .codex(model: model, effort: resolved) }
            return
        }
        guard let replacement = models.first(where: \.isDefault) ?? models.first else { return }
        defaultModel = .codex(
            model: replacement.id, effort: replacement.resolvedEffort(nil))
    }

    func reconcile(
        installed kind: InstalledAIKind, models: [InstalledAIModel], isUnavailable: Bool
    ) {
        reconcileLocalTextModels()
        let selectedModel: String
        switch (kind, defaultModel) {
        case (.claude, .claude(let model, _)), (.grok, .grok(let model, _)),
            (.openCode, .openCode(let model, _)), (.cursor, .cursor(let model, _)):
            selectedModel = model
        default:
            return
        }
        if isUnavailable {
            defaultModel = firstAvailableSelection()
            return
        }
        guard !models.isEmpty else { return }
        if let match = models.first(where: { $0.id == selectedModel }) {
            let resolved = match.resolvedEffort(defaultModel?.effort)
            if resolved != defaultModel?.effort { defaultModel = defaultModel?.withEffort(resolved) }
            return
        }
        guard let replacement = models.first else { return }
        switch kind {
        case .claude:
            defaultModel = .claude(
                model: replacement.id, effort: replacement.resolvedEffort(nil))
        case .grok:
            defaultModel = .grok(
                model: replacement.id, effort: replacement.resolvedEffort(nil))
        case .openCode:
            defaultModel = .openCode(
                model: replacement.id, effort: replacement.resolvedEffort(nil))
        case .cursor:
            defaultModel = .cursor(
                model: replacement.id, effort: replacement.resolvedEffort(nil))
        case .codex: break
        }
    }

    /// Nothing chosen yet takes the route that needs no account, leaving a real stored selection.
    func resolveDefaultModel() {
        guard defaultModel == nil, let selection = firstAvailableSelection() else { return }
        defaultModel = selection
    }

    func isRouteEnabled(_ source: AIModelSource) -> Bool {
        if let kind = source.installedKind { return enabledInstalledProviders.contains(kind) }
        return !disabledRoutes.contains(source.storageKey)
    }

    /// Returns the API key from the first enabled BYOK Groq connection, if configured.
    func firstEnabledBYOKGroqKey(
        keyStore: KeychainSecretStore = .aiAPIKeys
    ) -> String? {
        for conn in connections where isRouteEnabled(.api(conn.id)) && conn.matchesGroqConnection {
            if let key = try? keyStore.secret(for: conn.id) {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    func enableRoute(_ source: AIModelSource) {
        if let kind = source.installedKind {
            setInstalledProviderEnabled(true, for: kind)
        } else {
            disabledRoutes.remove(source.storageKey)
        }
    }

    /// An installed route keeps its own switch; the others move the default off when switched off.
    func setRoute(_ source: AIModelSource, enabled: Bool) {
        if let kind = source.installedKind {
            setInstalledProviderEnabled(enabled, for: kind)
            return
        }
        if enabled {
            disabledRoutes.remove(source.storageKey)
        } else {
            disabledRoutes.insert(source.storageKey)
            if cleanupModel?.source == source { cleanupModel = nil }
            if defaultModel?.source == source { defaultModel = firstAvailableSelection() }
        }
        if defaultModel == nil { defaultModel = firstAvailableSelection() }
    }

    func isModelShown(_ model: String, in source: AIModelSource) -> Bool {
        shownModels[source.storageKey]?.contains(model) ?? true
    }

    /// `available` is the route's whole list, needed the first time one model is hidden from it.
    func setModel(
        _ model: String, shown: Bool, in source: AIModelSource, available: [String]
    ) {
        var shownList = shownModels[source.storageKey] ?? available
        shownList.removeAll { $0 == model }
        if shown { shownList.append(model) }
        // All shown again drops the entry, so a model the route adds later appears too.
        let everything = Set(available)
        shownModels[source.storageKey] =
            everything.isSubset(of: shownList) ? nil : shownList.filter(everything.contains)
    }

    func showAllModels(in source: AIModelSource) {
        shownModels[source.storageKey] = nil
    }

    /// The default model stays listed, since the picker must be able to show what is selected.
    func hideAllModels(in source: AIModelSource) {
        let kept = defaultModel.flatMap { $0.source == source ? [$0.model] : nil } ?? []
        shownModels[source.storageKey] = kept
    }

    func setInstalledProviderEnabled(_ enabled: Bool, for kind: InstalledAIKind) {
        var providers = enabledInstalledProviders
        if enabled {
            providers.insert(kind)
        } else {
            providers.remove(kind)
        }
        enabledInstalledProviders = providers
    }

    func override(for kind: InstalledAIKind) -> InstalledAIOverride {
        installedOverrides[kind] ?? InstalledAIOverride()
    }

    func setCommandPath(_ path: String, for kind: InstalledAIKind) {
        var override = override(for: kind)
        override.commandPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard override != self.override(for: kind) else { return }
        installedOverrides[kind] = override.isEmpty ? nil : override
        launchRevisions[kind, default: 0] += 1
    }

    func environment(for kind: InstalledAIKind) throws -> [InstalledAIVariable] {
        let values = try environmentStore.values(kind)
        return override(for: kind).environmentNames.map {
            InstalledAIVariable(name: $0, value: values[$0] ?? "")
        }
    }

    /// Values are saved first: names without their values would launch the tool half configured.
    func setEnvironment(_ variables: [InstalledAIVariable], for kind: InstalledAIKind) throws {
        var seen = Set<String>()
        let kept = variables.filter {
            InstalledAILaunch.isVariableName($0.name) && seen.insert($0.name).inserted
        }
        guard try kept != environment(for: kind) else { return }
        try environmentStore.save(
            Dictionary(uniqueKeysWithValues: kept.map { ($0.name, $0.value) }), kind)
        var override = override(for: kind)
        override.environmentNames = kept.map(\.name)
        installedOverrides[kind] = override.isEmpty ? nil : override
        launchRevisions[kind, default: 0] += 1
    }

    /// Reads the Keychain only for a tool that has variables, so most launches never touch it.
    func launch(for kind: InstalledAIKind) -> InstalledAILaunch {
        let override = override(for: kind)
        guard !override.environmentNames.isEmpty else {
            return InstalledAILaunch(commandPath: override.commandPath)
        }
        let names = Set(override.environmentNames)
        let values = (try? environmentStore.values(kind)) ?? [:]
        return InstalledAILaunch(
            commandPath: override.commandPath,
            environment: values.filter { names.contains($0.key) })
    }

    /// The on-device model leads: free, private, always configured, so never a surprising landing.
    private func firstAvailableSelection() -> AIModelSelection? {
        if isAppleIntelligenceAvailable(), isRouteEnabled(.appleIntelligence) {
            return .appleIntelligence
        }
        for connection in connections where isRouteEnabled(.api(connection.id)) {
            if let model = connection.models.first {
                return .api(
                    connection: connection.id, model: model,
                    effort: connection.reasoningOptions(for: model)?.resolvedEffort(nil))
            }
        }
        return nil
    }

    private func persistConnections() {
        guard let data = try? JSONEncoder().encode(connections) else { return }
        defaults.set(data, forKey: AppSettingsKey.aiConnections.rawValue)
    }

    private func persistInstalledOverrides() {
        let keyed = Dictionary(
            uniqueKeysWithValues: installedOverrides.map { ($0.key.rawValue, $0.value) })
        guard !keyed.isEmpty, let data = try? JSONEncoder().encode(keyed) else {
            defaults.removeObject(forKey: AppSettingsKey.aiInstalledOverrides.rawValue)
            return
        }
        defaults.set(data, forKey: AppSettingsKey.aiInstalledOverrides.rawValue)
    }

    private static func decodeInstalledOverrides(
        _ data: Data?
    ) -> [InstalledAIKind: InstalledAIOverride] {
        guard let data,
            let keyed = try? JSONDecoder().decode([String: InstalledAIOverride].self, from: data)
        else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: keyed.compactMap { key, value in
                InstalledAIKind(rawValue: key).map { ($0, value) }
            })
    }

    private func persistDefaultModel() {
        guard let defaultModel, let data = try? JSONEncoder().encode(defaultModel) else {
            defaults.removeObject(forKey: AppSettingsKey.aiDefaultModel.rawValue)
            return
        }
        defaults.set(data, forKey: AppSettingsKey.aiDefaultModel.rawValue)
    }

    private func persistCleanupModel() {
        guard let cleanupModel, let data = try? JSONEncoder().encode(cleanupModel) else {
            defaults.removeObject(forKey: AppSettingsKey.aiCleanupModel.rawValue)
            return
        }
        defaults.set(data, forKey: AppSettingsKey.aiCleanupModel.rawValue)
    }

    private func normalized(_ connection: AIConnection) -> AIConnection {
        var connection = connection
        connection.name = connection.name.trimmingCharacters(in: .whitespacesAndNewlines)
        connection.baseURL = connection.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        connection.models = connection.models.compactMap {
            let model = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty, seen.insert(model).inserted else { return nil }
            return model
        }
        connection.visionModels = connection.visionModels.filter(seen.contains)
        connection.reasoningOptions = connection.reasoningOptions?.filter {
            seen.contains($0.key) && !$0.value.efforts.isEmpty
        }
        if connection.reasoningOptions?.isEmpty == true { connection.reasoningOptions = nil }
        connection.outputLimits = connection.outputLimits?.filter { seen.contains($0.key) }
        if connection.outputLimits?.isEmpty == true { connection.outputLimits = nil }
        if let names = connection.modelDisplayNames {
            let cleaned = names.reduce(into: [String: String]()) { result, entry in
                let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard seen.contains(entry.key), !trimmed.isEmpty, trimmed != entry.key else { return }
                result[entry.key] = trimmed
            }
            connection.modelDisplayNames = cleaned.isEmpty ? nil : cleaned
        }
        return connection
    }

    private static func decodeConnections(_ data: Data?) -> [AIConnection] {
        guard let data,
            let connections = try? JSONDecoder().decode([AIConnection].self, from: data)
        else { return [] }
        return connections
    }

    private static func decodeDefaultModel(_ data: Data?) -> AIModelSelection? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(AIModelSelection.self, from: data)
    }

    private static func decodeEnabledInstalledProviders(_ data: Data?) -> Set<InstalledAIKind> {
        guard let data,
            let providers = try? JSONDecoder().decode([InstalledAIKind].self, from: data)
        else { return [] }
        return Set(providers)
    }
}
