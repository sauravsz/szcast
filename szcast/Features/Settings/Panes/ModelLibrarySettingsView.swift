import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BYOKTextModelEntry: Identifiable {
    let connection: AIConnection
    let model: String

    var id: String { "\(connection.id.uuidString):\(model)" }
}

enum CloudVoiceProviderTarget: String, Identifiable {
    case groq
    case deepgram

    var id: String { rawValue }
}

struct ModelLibrarySettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) var settings
    @Environment(AISettingsStore.self) var aiSettings
    @Environment(ChatGPTSubscriptionManager.self) var subscription
    @Environment(InstalledAIManager.self) var installedAI
    @Environment(DictationCoordinator.self) var coordinator

    @State var modelSizes: [DictationModel: Int64] = [:]
    @State var textModelSizes: [DictationTextModel: Int64] = [:]
    @State var byokEditor: AIConnectionEditorTarget?
    @State var cloudVoiceEditor: CloudVoiceProviderTarget?
    @State var byokModelEditor: BYOKTextModelEntry?
    @State var byokKeyStatuses: [UUID: Bool] = [:]
    @State var byokErrorMessage: String?
    @State var downloadErrorMessage: String?

    var body: some View {
        @Bindable var bSettings = settings

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 22) {
                if let errorText = downloadErrorMessage ?? byokErrorMessage {
                    errorBanner(errorText)
                }
                modelsSection(bSettings: $bSettings)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.dictationAndAI)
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
}
