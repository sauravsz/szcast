import SwiftUI

struct ChatPresetsSection: View {
    @Environment(AIChatCoordinator.self) private var coordinator
    @Environment(ChatPresetStore.self) private var store
    @State private var editing: ChatPresetEditRequest?
    @State private var pendingDeletion: ChatPreset?

    private static let iconSize: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiChatPresets,
                trailingText: "\(store.presets.count) presets"
            )

            if store.presets.isEmpty {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No chat presets yet")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("A preset's instructions replace the system prompt in the chats it starts.")
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    Spacer()
                    addPresetButton
                }
                .dashboardSurfaceCard(padding: 16, alignment: .leading)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 255), spacing: 12, alignment: .top)],
                    spacing: 12
                ) {
                    ForEach(store.presets) { preset in
                        presetCard(preset)
                    }
                }

                HStack(spacing: 12) {
                    addPresetButton
                    Text("A preset's instructions replace the system prompt in the chats it starts.")
                        .font(.system(size: 11))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        }
        .settingsEditorPanel(item: $editing) { request in
            ChatPresetEditorPanel(request: request)
        }
        .confirmationDialog(
            pendingDeletion.map { String(localized: "Delete “\($0.name)”?") } ?? "",
            isPresented: deletionBinding, presenting: pendingDeletion
        ) { preset in
            Button("Delete", role: .destructive) {
                coordinator.deleteChatPreset(id: preset.id)
            }
        } message: { _ in
            Text("Chats it started keep their instructions.")
        }
    }

    private var addPresetButton: some View {
        DashboardPrimaryPillButton(action: { editing = ChatPresetEditRequest(preset: nil) }) {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                SettingsRowTitle(.aiChatPresets, "Add Chat Preset")
            }
        }
    }

    private func presetCard(_ preset: ChatPreset) -> some View {
        let modelLabel = modelTitle(of: preset) ?? String(localized: "Default model")
        return SettingsInteractiveCard(isActive: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Button {
                        editing = ChatPresetEditRequest(preset: preset)
                    } label: {
                        HStack(spacing: 10) {
                            SymbolImage(name: preset.symbol, size: Self.iconSize)
                                .foregroundStyle(DashboardPalette.rausch)
                                .frame(width: 30, height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(DashboardPalette.rauschSoft)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DashboardPalette.ink)
                                    .lineLimit(1)
                                Text(modelLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(DashboardPalette.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 6) {
                        DashboardCircleIconButton(systemImage: "pencil", helpText: "Edit \(preset.name)") {
                            editing = ChatPresetEditRequest(preset: preset)
                        }
                        DashboardCircleIconButton(
                            systemImage: "trash",
                            helpText: "Delete \(preset.name)",
                            tint: DashboardPalette.rausch
                        ) {
                            pendingDeletion = preset
                        }
                    }
                }
            }
        }
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
    }

    private func modelTitle(of preset: ChatPreset) -> String? {
        guard let model = preset.model else { return nil }
        return coordinator.modelTitle(of: model, among: coordinator.modelOptions)
    }
}
