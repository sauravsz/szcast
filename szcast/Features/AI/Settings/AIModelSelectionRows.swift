import SwiftUI

struct AIModelSelectionRows<ModelLabel: View, EffortLabel: View>: View {
    @Environment(AISettingsStore.self) private var settings
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI

    let selection: AIModelSelection?
    /// Offers `nil` as a choice of its own, for a caller whose empty selection means another route.
    var inheritedTitle: String?
    /// For a caller whose instructions the on-device model would never receive.
    var excludesOnDevice = false
    /// Hides terminal coding-agent CLIs for lightweight tasks such as dictation cleanup.
    var excludesInstalledCLIs = false
    /// Hides the reasoning-effort dropdown when callers keep effort silent.
    var showsEffortPicker = true
    /// Aligns label left and picker control right inside non-`Form` dashboard cards.
    var usesSplitRows = false
    let select: (AIModelSelection?) -> Void
    @ViewBuilder let modelLabel: () -> ModelLabel
    @ViewBuilder let effortLabel: () -> EffortLabel

    var body: some View {
        if modelGroups.isEmpty {
            Label("No AI provider configured", systemImage: "sparkles")
                .foregroundStyle(.secondary)
        } else if usesSplitRows {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(alignment: .center, spacing: Theme.Spacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        modelLabel()
                    }
                    Spacer(minLength: Theme.Spacing.md)
                    modelPicker
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 260, alignment: .trailing)
                }
                if showsEffortPicker && !efforts.isEmpty {
                    Divider()
                    HStack(alignment: .center, spacing: Theme.Spacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            effortLabel()
                        }
                        Spacer(minLength: Theme.Spacing.md)
                        effortPicker
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: 180, alignment: .trailing)
                    }
                }
            }
        } else {
            modelPicker
            if showsEffortPicker && !efforts.isEmpty {
                effortPicker
            }
        }
    }

    private var modelPicker: some View {
        Picker(selection: modelBinding) {
            if let inheritedTitle {
                Text(inheritedTitle).tag(AIModelSelection?.none)
                Divider()
            }
            ForEach(modelGroups) { group in
                Section(group.title) {
                    ForEach(group.options) { option in
                        Text(option.title).tag(Optional(option.selection))
                    }
                }
            }
        } label: {
            modelLabel()
        }
    }

    private var effortPicker: some View {
        Picker(selection: effortBinding) {
            ForEach(efforts) { effort in
                Text(effort.title).tag(effort.id)
            }
        } label: {
            effortLabel()
        }
    }

    private var modelGroups: [AIModelOptionGroup] {
        var groups = AIModelOption.availableGroups(
            settings: settings, subscription: subscription, installedAI: installedAI)
        if excludesOnDevice {
            groups = groups.filter { $0.source != .appleIntelligence }
        }
        if excludesInstalledCLIs {
            groups = groups.filter { $0.source.installedKind == nil }
        }
        return groups
    }

    private var efforts: [ChatGPTSubscription.Effort] {
        AIModelOption.efforts(
            for: selection, settings: settings, subscription: subscription,
            installedAI: installedAI)
    }

    private var modelBinding: Binding<AIModelSelection?> {
        Binding(
            get: { selection?.withEffort(nil) },
            set: { value in
                select(
                    value.map {
                        AIModelOption.withDefaultEffort(
                            $0, settings: settings, subscription: subscription,
                            installedAI: installedAI)
                    })
            })
    }

    private var effortBinding: Binding<String> {
        Binding(
            get: { selection?.effort ?? "" },
            set: { effort in
                guard let selection else { return }
                select(selection.withEffort(effort))
            })
    }
}

struct DictationCleanupModelRows<ModelLabel: View, EffortLabel: View>: View {
    @Environment(AppSettings.self) private var appSettings
    @Environment(AISettingsStore.self) private var aiSettings

    var usesSplitRows = false
    @ViewBuilder let modelLabel: () -> ModelLabel
    @ViewBuilder let effortLabel: () -> EffortLabel

    var body: some View {
        AIModelSelectionRows(
            selection: effectiveSelection,
            inheritedTitle: fallbackTitle,
            excludesInstalledCLIs: true,
            usesSplitRows: usesSplitRows,
            select: applySelection,
            modelLabel: modelLabel,
            effortLabel: effortLabel
        )
    }

    private var fallbackTitle: String {
        switch appSettings.dictationPolishProvider {
        case .groq:
            return "Groq Cloud (\(appSettings.dictationGroqPolishModel))"
        case .ollama:
            let model = appSettings.dictationOllamaPolishModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return model.isEmpty ? String(localized: "Ollama (Local)") : "Ollama (\(model))"
        default:
            return String(localized: "Default model")
        }
    }

    private var effectiveSelection: AIModelSelection? {
        switch appSettings.dictationPolishProvider {
        case .localS1:
            return .localText(model: appSettings.dictationLocalTextModel.rawValue)
        case .appleIntelligence:
            return .appleIntelligence
        case .aiDefault:
            return aiSettings.cleanupModel
        case .groq:
            if let cleanup = aiSettings.cleanupModel { return cleanup }
            return matchingConnectionModel(
                provider: .groq,
                hostHint: "api.groq.com",
                preferredModel: appSettings.dictationGroqPolishModel
            )
        case .ollama:
            if let cleanup = aiSettings.cleanupModel { return cleanup }
            let model = appSettings.dictationOllamaPolishModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return matchingConnectionModel(
                provider: .ollama,
                hostHint: "11434",
                preferredModel: model
            )
        }
    }

    private func matchingConnectionModel(
        provider: AIProviderKind,
        hostHint: String,
        preferredModel: String
    ) -> AIModelSelection? {
        guard !preferredModel.isEmpty else { return nil }
        guard let conn = aiSettings.connections.first(where: {
            ($0.provider == provider || $0.baseURL.localizedCaseInsensitiveContains(hostHint))
                && $0.models.contains(preferredModel)
        }) else { return nil }
        return .api(
            connection: conn.id,
            model: preferredModel,
            effort: conn.reasoningOptions(for: preferredModel)?.resolvedEffort(nil)
        )
    }

    private func applySelection(_ selection: AIModelSelection?) {
        switch selection {
        case .localText(let modelID)?:
            if let textModel = DictationTextModel(rawValue: modelID) {
                appSettings.dictationLocalTextModel = textModel
            }
            appSettings.dictationPolishProvider = .localS1
            aiSettings.selectCleanup(nil)
        case .appleIntelligence?:
            appSettings.dictationPolishProvider = .appleIntelligence
            aiSettings.selectCleanup(nil)
        case .api(let connID, _, _)?:
            aiSettings.enableRoute(.api(connID))
            aiSettings.selectCleanup(selection)
            appSettings.dictationPolishProvider = .aiDefault
        case nil:
            aiSettings.selectCleanup(nil)
            appSettings.dictationPolishProvider = .aiDefault
        default:
            break
        }
    }
}
