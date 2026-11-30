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
                if !efforts.isEmpty {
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
            if !efforts.isEmpty {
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
        let groups = AIModelOption.availableGroups(
            settings: settings, subscription: subscription, installedAI: installedAI)
        return excludesOnDevice ? groups.filter { $0.source != .appleIntelligence } : groups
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
