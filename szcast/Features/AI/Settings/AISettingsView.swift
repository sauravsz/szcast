import AppKit
import SwiftUI

/// Quick AI sub-tab inside unified Dictation & AI Settings.
struct AISettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AISettingsStore.self) private var settings
    @Environment(AppSettings.self) private var appSettings
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI

    @State private var providersPresented = false
    @State private var byokEditor: AIConnectionEditorTarget?
    @State private var pendingRemoval: AIConnection?
    @State private var byokKeyStatuses: [UUID: Bool] = [:]
    @State private var byokErrorMessage: String?

    var body: some View {
        @Bindable var appSettings = appSettings

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 22) {
                DashboardFeatureSwitchCard(
                    anchor: .aiAI,
                    enableTitle: "Enable Quick AI",
                    isEnabled: $appSettings.aiEnabled,
                    showsHeader: false
                )

                if let byokErrorMessage {
                    errorBanner(byokErrorMessage)
                }

                Group {
                    byokSection
                    modelsSection
                    commandsSection
                }
                .settingsEnabled(appSettings.aiEnabled)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.dictationAndAI)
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
                    if !AIConnectionKeychainHelper.remove(target, settings: settings) {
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
        .onAppear {
            core.applyInstalledAILifecycle()
            refreshBYOKSnapshots()
        }
        .onChange(of: appSettings.aiEnabled) { core.applyInstalledAILifecycle() }
        .onChange(of: settings.enabledInstalledProviders) { core.applyInstalledAILifecycle() }
        .onChange(of: settings.connections) { refreshBYOKSnapshots() }
    }

    // MARK: - BYOK Section

    private var byokSection: some View {
        DashboardSettingsCard(title: "Bring Your Own Key (BYOK)") {
            HStack(spacing: 8) {
                quickBYOKTile("Ollama", kind: .ollama)
                quickBYOKTile("OpenAI", kind: .openAI)
                quickBYOKTile("Gemini", kind: .gemini)
                quickBYOKTile("Groq", kind: .groq)
                quickBYOKTile("Custom URL", kind: .openAICompatible)
            }

            if !settings.connections.isEmpty {
                DashboardDivider()
                VStack(spacing: 8) {
                    ForEach(settings.connections) { connection in
                        byokConnectionRow(connection)
                    }
                }
            }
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
        let isLocal = AIEndpointPolicy.isLoopback(connection.baseURL)
        let hasKey = byokKeyStatuses[connection.id] == true
        let isReady = isLocal || hasKey
        let icon = AIModelOption.icon(for: connection.provider, model: connection.models.first ?? "")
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
                        text: isLocal ? "Local" : (isReady ? "Ready" : "No Key"),
                        style: isReady ? .greenSoft : .neutral,
                        backgroundOverride: isReady ? nil : DashboardPalette.surfaceCard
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

    // MARK: - Models Section

    private var modelsSection: some View {
        DashboardSettingsCard(title: "Models") {
            AIModelSelectionRows(
                selection: settings.defaultModel,
                showsEffortPicker: false,
                usesSplitRows: true,
                select: { selection in
                    guard let selection else { return }
                    settings.select(selection.withEffort(AIConnection.ReasoningOptions.noEffort))
                },
                modelLabel: {
                    SettingsRowTitle(.aiAI, "Default model")
                        .dashboardFont(size: appSettings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                },
                effortLabel: { EmptyView() }
            )

            DashboardDivider()

            AIModelSelectionRows(
                selection: settings.notetakerModel,
                inheritedTitle: String(localized: "Same as Quick AI"),
                showsEffortPicker: false,
                usesSplitRows: true,
                select: { selection in
                    settings.selectNotetaker(
                        selection?.withEffort(AIConnection.ReasoningOptions.noEffort))
                },
                modelLabel: {
                    SettingsRowTitle(.aiAI, "Notetaker model")
                        .dashboardFont(size: appSettings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                },
                effortLabel: { EmptyView() }
            )

            DashboardDivider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    SettingsRowTitle(.aiAI, "Providers")
                        .dashboardFont(size: appSettings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(providerSummary)
                        .dashboardFont(size: appSettings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }
                Spacer()
                DashboardSecondaryPillButton("Manage All…") { providersPresented = true }
            }
        }
    }

    // MARK: - Commands Section

    private var commandsSection: some View {
        let aiCommands: [CommandID] = [.quickAI, .askAIAboutScreenArea]
        return DashboardSettingsCard(anchor: .aiCommands, spacing: 0) {
            ForEach(Array(aiCommands.enumerated()), id: \.element) { index, command in
                if index > 0 {
                    DashboardDivider()
                        .padding(.vertical, 6)
                }
                HStack(spacing: 12) {
                    Image(systemName: command.sfSymbol)
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(width: SettingsListMetrics.iconSize)
                    Text(command.name)
                        .dashboardFont(size: appSettings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer()
                    ShortcutRecorder(action: .command(command))
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Helpers

    private var providerSummary: String {
        var providers: [String] = []
        if subscription.isConnected { providers.append("Codex") }
        for kind in InstalledAIKind.managedCLIKinds
        where installedAI.status(for: kind).isReady {
            providers.append(kind.title)
        }
        if !settings.connections.isEmpty {
            let count = settings.connections.count
            providers.append(
                count == 1
                    ? String(localized: "1 connection")
                    : String(localized: "\(count) connections")
            )
        }
        return providers.isEmpty
            ? String(localized: "No CLI or API providers ready") : providers.joined(separator: ", ")
    }

    private func refreshBYOKSnapshots() {
        let snapshot = AIConnectionKeychainHelper.loadSnapshot(for: settings.connections)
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
            settings: settings,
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

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DashboardPalette.rausch)
            Text(message)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            Button("Dismiss") { byokErrorMessage = nil }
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
