import AppKit
import SwiftUI

enum AIConnectionKeychainHelper {
    private static let keyStore = KeychainSecretStore.aiAPIKeys
    private static let headerStore = KeychainSecretStore.aiRequestHeaders

    struct KeySnapshot {
        let keyStatuses: [UUID: Bool]
        let connectionsWithHeaders: Set<UUID>
        let hadError: Bool
    }

    static func loadSnapshot(for connections: [AIConnection]) -> KeySnapshot {
        var statuses: [UUID: Bool] = [:]
        var withHeaders: Set<UUID> = []
        do {
            for connection in connections {
                statuses[connection.id] = try keyStore.hasSecret(for: connection.id)
                if try headerStore.hasSecret(for: connection.id) {
                    withHeaders.insert(connection.id)
                }
            }
            return KeySnapshot(keyStatuses: statuses, connectionsWithHeaders: withHeaders, hadError: false)
        } catch {
            return KeySnapshot(keyStatuses: statuses, connectionsWithHeaders: withHeaders, hadError: true)
        }
    }

    static func apiKey(for id: UUID) throws -> String? {
        try keyStore.secret(for: id)
    }

    static func headers(for id: UUID) throws -> [String: String] {
        try headerStore.values(for: id)
    }

    @MainActor
    static func save(
        _ connection: AIConnection,
        key: String,
        headers: [String: String],
        isNew: Bool,
        hasStoredKey: Bool,
        settings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) -> String? {
        let outcome = AIConnectionKeyPolicy.resolve(
            enteredKey: key,
            connection: connection,
            saved: settings.connection(id: connection.id),
            hasStoredKey: hasStoredKey,
            hasHeaders: !headers.isEmpty
        )
        do {
            switch outcome {
            case .store(let secret): try keyStore.setSecret(secret, for: connection.id)
            case .removeStored: try keyStore.removeSecret(for: connection.id)
            case .keep: break
            case .reject(let message): return message
            }
            try headerStore.setValues(headers, for: connection.id)
            settings.save(connection)
            settings.reconcile(subscription: subscription, installedAI: installedAI)
            return nil
        } catch {
            return isNew
                ? String(localized: "The key could not be saved to Keychain.")
                : String(localized: "The saved key could not be updated in Keychain.")
        }
    }

    @MainActor
    static func remove(
        _ connection: AIConnection,
        settings: AISettingsStore
    ) -> Bool {
        do {
            try keyStore.removeSecret(for: connection.id)
            try headerStore.removeSecret(for: connection.id)
            settings.removeConnection(id: connection.id)
            return true
        } catch {
            return false
        }
    }
}

enum AIProviderRoute: Hashable {
    case appleIntelligence
    case ollama
    case localText
    case installed(InstalledAIKind)
    case api(UUID)

    var source: AIModelSource {
        switch self {
        case .appleIntelligence: return .appleIntelligence
        case .ollama: return .api(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!)
        case .localText: return .localText
        case .installed(let kind): return kind.source
        case .api(let id): return .api(id)
        }
    }
}

/// One page of a provider's detail; a route lists only the pages it has something to put on.
enum AIProviderTab: String, CaseIterable, Identifiable {
    case overview
    case models
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "Overview")
        case .models: return String(localized: "Models")
        case .advanced: return String(localized: "Advanced")
        }
    }

    static func tabs(for route: AIProviderRoute) -> [AIProviderTab] {
        switch route {
        case .appleIntelligence, .ollama: return [.overview]
        case .localText: return [.overview, .models]
        case .installed: return [.overview, .models, .advanced]
        case .api: return [.overview, .models]
        }
    }
}

struct AIProvidersPanel: View {
    @Environment(AppCore.self) private var core
    @Environment(AISettingsStore.self) private var settings
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI
    @Environment(\.appearsActive) private var appearsActive

    let onDone: () -> Void

    @State private var selection: AIProviderRoute?
    @State private var keyStatuses: [UUID: Bool] = [:]
    @State private var connectionsWithHeaders: Set<UUID> = []
    @State private var keyError = false
    @State private var editor: AIConnectionEditorTarget?
    @State private var pendingRemoval: AIConnection?
    @State private var modelQuery = ""
    /// Kept across providers, as Mail keeps its tab across accounts; one without it shows Overview.
    @State private var tab = AIProviderTab.overview

    private let keyStore = KeychainSecretStore.aiAPIKeys
    private let headerStore = KeychainSecretStore.aiRequestHeaders

    var body: some View {
        VStack(spacing: 0) {
            SettingsEditorHeader(
                title: "AI Providers",
                subtitle: "Installed tools, API connections, and the models each one offers."
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 16)
            DashboardDivider()
            HStack(spacing: 0) {
                list
                    .frame(width: Theme.Size.aiProvidersList)
                    .background(DashboardPalette.surfaceSoft)
                DashboardDivider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Stated, never intrinsic: selecting a longer provider must not resize the panel.
            .frame(height: Theme.Size.aiProvidersPanel.height)
            DashboardDivider()
            HStack {
                Spacer(minLength: 0)
                Button("Done", action: onDone)
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: Theme.Size.aiProvidersPanel.width)
        .settingsEditorPanelSurface(controlsOnGlass: false)
        .releasesFocusOnOutsideClick()
        .settingsEditorPanel(item: $editor) { target in
            AIConnectionEditorPanel(
                target: target,
                onSave: saveConnection,
                onCancel: { editor = nil })
        }
        .confirmationDialog(
            pendingRemoval.map { String(localized: "Remove “\($0.title)”?") }
                ?? String(localized: "Remove connection?"),
            isPresented: removalPresented,
            titleVisibility: .visible
        ) {
            Button("Remove Connection", role: .destructive) {
                if let pendingRemoval { removeConnection(pendingRemoval) }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Its saved API key will also be deleted from Keychain.")
        }
        .onAppear {
            selection = selection ?? initialSelection
            loadKeyStatuses()
            core.applyInstalledAILifecycle()
        }
        .onChange(of: selection) { modelQuery = "" }
        .onChange(of: settings.connections.map(\.id)) { _, ids in
            if case .api(let id) = selection, !ids.contains(id) { selection = .installed(.codex) }
        }
    }

    // MARK: - List

    private var list: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section("On This Mac") {
                    listRow(.appleIntelligence)
                    listRow(.ollama)
                    listRow(.localText)
                }
                Section(String(localized: "ai-installed-tools", defaultValue: "Installed")) {
                    ForEach(InstalledAIKind.allCases) { listRow(.installed($0)) }
                }
                Section("API Connections") {
                    if settings.connections.isEmpty {
                        Text("None yet")
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(settings.connections) { listRow(.api($0.id)) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            DashboardDivider()
            listActions
        }
    }

    private func listRow(_ route: AIProviderRoute) -> some View {
        HStack(spacing: Theme.Spacing.lg) {
            AIProviderTile(icon: icon(for: route))
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title(for: route))
                    .lineLimit(1)
                Text(caption(for: route))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .tag(route)
        .settingsSidebarRowHighlight(isSelected: selection == route, appearsActive: appearsActive)
    }

    private var listActions: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Menu {
                ForEach(AIProviderKind.uiSelectableCases) { provider in
                    Button(provider.title) {
                        editor = AIConnectionEditorTarget(
                            connection: AIConnection(provider: provider),
                            hasStoredKey: false, headers: [:], isNew: true)
                    }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add API Connection")
            .accessibilityLabel("Add API Connection")
            Button {
                pendingRemoval = selectedConnection
            } label: {
                Image(systemName: "minus")
                    .frame(
                        width: Theme.Size.settingsRowButton, height: Theme.Size.settingsRowButton
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(selectedConnection == nil)
            .help("Remove API Connection")
            .accessibilityLabel("Remove API Connection")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.md)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .appleIntelligence?:
            detailForm(.appleIntelligence) { _ in appleIntelligenceSections }
        case .ollama?:
            detailForm(.ollama) { _ in ollamaQuickSetupSections }
        case .localText?:
            detailForm(.localText) { localTextSections(tab: $0) }
        case .installed(let kind)?:
            detailForm(.installed(kind)) { installedSections(kind, tab: $0) }
        case .api(let id)?:
            if let connection = settings.connection(id: id) {
                detailForm(.api(id)) { connectionSections(connection, tab: $0) }
            }
        case nil:
            ContentUnavailableView("Select a provider", systemImage: "sparkles")
        }
    }

    private func detailForm<Content: View>(
        _ route: AIProviderRoute, @ViewBuilder content: (AIProviderTab) -> Content
    ) -> some View {
        let tabs = AIProviderTab.tabs(for: route)
        let shown = tabs.contains(tab) ? tab : .overview
        return VStack(spacing: 0) {
            detailHeader(route)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, tabs.count > 1 ? 10 : 14)
            if tabs.count > 1 {
                HStack(spacing: 20) {
                    ForEach(tabs) { item in
                        DashboardUnderlineTab(title: item.title, isSelected: shown == item) {
                            tab = item
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
            }
            DashboardDivider()
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    content(shown)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .id(route)
    }

    private func detailHeader(_ route: AIProviderRoute) -> some View {
        HStack(spacing: Theme.Spacing.xl) {
            AIProviderTile(icon: icon(for: route), size: Theme.Size.settingsRowIcon * 1.5)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title(for: route))
                    .dashboardFont(size: 18, weight: .semibold)
                    .tracking(-0.2)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                Text(kindCaption(for: route))
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.lg)
            switch route {
            case .installed(let kind):
                if let version = installedAI.status(for: kind).version,
                    settings.enabledInstalledProviders.contains(kind)
                {
                    Text("v" + version)
                        .font(.callout.monospaced())
                        .foregroundStyle(DashboardPalette.muted)
                        .textSelection(.enabled)
                }
            case .api(let id):
                if let connection = settings.connection(id: id) {
                    Button("Edit…") { edit(connection) }
                        .buttonStyle(.brandSecondary(compact: true))
                }
            case .ollama:
                if let existing = ollamaConnection {
                    Button("Edit…") { edit(existing) }
                        .buttonStyle(.brandSecondary(compact: true))
                }
            case .appleIntelligence, .localText:
                EmptyView()
            }
            if route != .ollama {
                routeToggle(route)
            } else if let existing = ollamaConnection {
                routeToggle(.api(existing.id))
            }
        }
    }

    private var ollamaConnection: AIConnection? {
        settings.connections.first { $0.provider == .ollama }
    }

    @ViewBuilder
    private var ollamaQuickSetupSections: some View {
        let existing = ollamaConnection
        if let existing {
            if !settings.isRouteEnabled(.api(existing.id)) { turnedOffSection() }
            DashboardSettingsCard(title: "Ollama Connection") {
                LabeledContent("Endpoint") {
                    Text(existing.baseURL)
                        .font(.callout.monospaced())
                        .foregroundStyle(DashboardPalette.muted)
                }
                DashboardDivider()
                LabeledContent("Active models") {
                    Text(
                        existing.models.isEmpty
                            ? "None added yet"
                            : existing.models.map { existing.displayName(for: $0) }.joined(separator: ", ")
                    )
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(2)
                }
                DashboardDivider()
                HStack {
                    Button("Open in Connection Editor…") { edit(existing) }
                        .buttonStyle(.brandSecondary(compact: true))
                    Spacer()
                }
            }
        } else {
            DashboardSettingsCard(title: "Setup") {
                DashboardLabeledRow {
                    Text("Local Ollama Server")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Connect localhost:11434 to run open-weight LLMs privately with zero API keys.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Button("Connect Ollama") {
                        let created = settings.connectOrSyncOllama(discoveredModels: [])
                        selection = .api(created.id)
                    }
                    .buttonStyle(.brandPrimary(compact: true))
                }
            }
        }

        OllamaRAMRecommendationsGroup(
            baseURLString: existing?.baseURL ?? OllamaHardwareCatalog.defaultBaseURL,
            selectedModels: existing?.models ?? [],
            onAddOrActivate: { modelID in
                settings.connectOrSyncOllama(
                    baseURLString: existing?.baseURL ?? OllamaHardwareCatalog.defaultBaseURL,
                    discoveredModels: [modelID],
                    autoSelectModel: modelID
                )
            }
        )
    }

    @ViewBuilder
    private func localTextSections(tab: AIProviderTab) -> some View {
        if !settings.isRouteEnabled(.localText) { turnedOffSection() }
        let installed = installedLocalTextModels
        if tab == .models {
            modelsSection(
                route: .localText,
                models: installed.map { ProviderModel(id: $0.rawValue, name: $0.title) }
            )
        } else {
            DashboardSettingsCard(
                title: "S1-mini 1.0 (GGUF)",
                footer: """
                    S1-mini 1.0 downloaded under Model Library → Models serves Dictation \
                    cleanup and szcast AI (Chat, Quick Actions).
                    """
            ) {
                LabeledContent("Engine") {
                    Text(DictationLlamaServerManager.isBinaryAvailable ? "llama-server ready" : "Binary missing")
                        .foregroundStyle(DashboardPalette.muted)
                }
                DashboardDivider()
                LabeledContent("Model") {
                    Text(installed.isEmpty ? "Not downloaded" : "S1-mini 1.0 ready")
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
        }
    }

    private var installedLocalTextModels: [DictationTextModel] {
        DictationTextModel.allCases.filter { DictationLlamaServerManager.resolveGGUFModel(for: $0) != nil }
    }

    // MARK: On this Mac

    @ViewBuilder
    private var appleIntelligenceSections: some View {
        let available = settings.isAppleIntelligenceAvailable()
        if !settings.isRouteEnabled(.appleIntelligence) { turnedOffSection() }
        DashboardSettingsCard(
            title: "Status",
            footer: "Choose the default model on the AI pane."
        ) {
            DashboardLabeledRow {
                Text(AppleIntelligence.title)
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    available
                        ? String(localized: "Runs on this Mac. Nothing leaves it.")
                        : AppleIntelligenceProvider.status().message
                            ?? String(localized: "Not available on this Mac.")
                )
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            } control: {
                if available {
                    Text("Ready")
                        .foregroundStyle(DashboardPalette.muted)
                } else if AppleIntelligenceProvider.status().isSupported {
                    Button("Open System Settings…") {
                        NSWorkspace.shared.open(AppleIntelligence.settingsURL)
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    // MARK: Installed commands

    @ViewBuilder
    private func installedSections(_ kind: InstalledAIKind, tab: AIProviderTab) -> some View {
        let isOn = settings.enabledInstalledProviders.contains(kind)
        switch tab {
        case .advanced:
            AIProviderAdvancedSection(kind: kind, detected: isOn ? executable(for: kind) : nil)
        case .overview, .models:
            if !isOn {
                turnedOffSection(footer: installedFooter(kind))
            } else if tab == .models {
                modelsSection(route: .installed(kind), models: installedModels(kind))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    DashboardSettingsCard(title: "Status") {
                        if kind == .codex {
                            codexStatusRows
                        } else {
                            installedStatusRows(kind)
                        }
                    }
                    Text(installedFooter(kind))
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
        }
    }

    private func turnedOffSection(footer: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardSettingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Turned off", systemImage: "pause.circle")
                        .dashboardFont(size: 13, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("szcast leaves it alone, and its models stay out of every model picker.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
            if let footer {
                Text(footer)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }

    @ViewBuilder
    private var codexStatusRows: some View {
        switch subscription.phase {
        case .idle, .starting:
            checkingRow("Codex")
        case .signedOut:
            signInRow(.codex, check: { subscription.refresh() })
        case .connected:
            DashboardLabeledRow {
                Text("Ready")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(subscription.models.count) models available")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Refresh") { subscription.refresh() }
                    .buttonStyle(.brandSecondary(compact: true))
            }
            if let account = subscription.account {
                DashboardDivider()
                DashboardLabeledRow {
                    Text("Account")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    if let email = account.email {
                        RedactedText(
                            value: email,
                            revealHelp: String(localized: "Click to reveal the signed-in account"),
                            hideHelp: String(localized: "Click to hide the signed-in account"))
                    }
                } control: {
                    Text(
                        account.usesAPIKey
                            ? String(localized: "Codex API key") : "ChatGPT \(account.planTitle)"
                    )
                    .foregroundStyle(DashboardPalette.muted)
                }
            }
            if let limits = subscription.rateLimits {
                if let primary = limits.primary {
                    DashboardDivider()
                    usageRow(primary, fallbackTitle: String(localized: "Primary window"))
                }
                if let secondary = limits.secondary {
                    DashboardDivider()
                    usageRow(secondary, fallbackTitle: String(localized: "Secondary window"))
                }
            }
            if let executable = subscription.executable {
                DashboardDivider()
                commandRow(executable)
            }
        case .unavailable(let message):
            DashboardLabeledRow {
                Text("Not installed")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(message)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: Theme.Spacing.sm) {
                    Button("Install Codex CLI…") { NSWorkspace.shared.open(InstalledAIKind.codex.installURL) }
                        .buttonStyle(.brandSecondary(compact: true))
                    Button("Check Again") { subscription.refresh() }
                        .buttonStyle(.brandSecondary(compact: true))
                }
                .fixedSize()
            }
        case .failed(let message):
            failedRow(message, retry: { subscription.refresh() })
        }
    }

    @ViewBuilder
    private func installedStatusRows(_ kind: InstalledAIKind) -> some View {
        let status = installedAI.status(for: kind)
        switch status.phase {
        case .idle, .checking:
            checkingRow(kind.title)
        case .ready:
            DashboardLabeledRow {
                Text("Ready")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(status.models.count) models available")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Refresh") { installedAI.refresh(kind: kind) }
                    .buttonStyle(.brandSecondary(compact: true))
            }
            if let account = status.account {
                DashboardDivider()
                accountRow(account, kind: kind)
            }
        case .signInRequired:
            signInRow(kind, check: { installedAI.refresh(kind: kind) })
        case .notInstalled:
            DashboardLabeledRow {
                Text("Not installed")
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("szcast could not find the \(kind.command) command.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: Theme.Spacing.sm) {
                    Button("Install…") { NSWorkspace.shared.open(kind.installURL) }
                        .buttonStyle(.brandSecondary(compact: true))
                    Button("Check Again") { installedAI.refresh(kind: kind) }
                        .buttonStyle(.brandSecondary(compact: true))
                }
                .fixedSize()
            }
        case .failed(let message):
            failedRow(message, retry: { installedAI.refresh(kind: kind) })
        }
        if let executable = status.executable {
            DashboardDivider()
            commandRow(executable)
        }
    }

    private func commandRow(_ executable: URL) -> some View {
        LabeledContent("Command") {
            Text((executable.path as NSString).abbreviatingWithTildeInPath)
                .font(.callout.monospaced())
                .foregroundStyle(DashboardPalette.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func accountRow(_ account: InstalledAIAccount, kind: InstalledAIKind) -> some View {
        DashboardLabeledRow {
            Text("Account")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            if let email = account.email {
                RedactedText(
                    value: email,
                    revealHelp: String(localized: "Click to reveal the signed-in account"),
                    hideHelp: String(localized: "Click to hide the signed-in account"))
            }
        } control: {
            if let plan = account.planTitle {
                Text(verbatim: "\(kind.title) \(plan)").foregroundStyle(DashboardPalette.muted)
            }
        }
    }

    private func executable(for kind: InstalledAIKind) -> URL? {
        kind == .codex ? subscription.executable : installedAI.status(for: kind).executable
    }

    private func checkingRow(_ title: String) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            ProgressView().controlSize(.small)
            Text("Checking \(title)…").foregroundStyle(DashboardPalette.muted)
        }
    }

    private func signInRow(_ kind: InstalledAIKind, check: @escaping () -> Void) -> some View {
        DashboardLabeledRow {
            Text("Sign in required")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            Text("Run \(kind.signInCommand) in Terminal, then check again.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
        } control: {
            HStack(spacing: Theme.Spacing.sm) {
                Button("Copy Sign-In Command") { copySignInCommand(kind) }
                    .buttonStyle(.brandSecondary(compact: true))
                Button("Check Again", action: check)
                    .buttonStyle(.brandSecondary(compact: true))
            }
            .fixedSize()
        }
    }

    private func failedRow(_ message: String, retry: @escaping () -> Void) -> some View {
        DashboardLabeledRow {
            Label("Check failed", systemImage: "exclamationmark.triangle")
                .dashboardFont(size: 13, weight: .semibold)
                .foregroundStyle(DashboardPalette.errorText)
            Text(message)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
        } control: {
            Button("Try Again", action: retry)
                .buttonStyle(.brandSecondary(compact: true))
        }
    }

    private func usageRow(
        _ window: ChatGPTSubscription.UsageWindow, fallbackTitle: String
    ) -> some View {
        DashboardLabeledRow {
            Text(usageTitle(window, fallback: fallbackTitle))
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            if let reset = window.resetsAt {
                Text("Resets \(reset, style: .relative)")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        } control: {
            HStack(spacing: Theme.Spacing.md) {
                ProgressView(value: Double(window.remainingPercent), total: 100)
                    .frame(width: Theme.Size.aiUsageBar)
                Text("\(window.remainingPercent)% left")
                    .monospacedDigit()
            }
        }
    }

    private func installedFooter(_ kind: InstalledAIKind) -> String {
        kind.isolationCaveat(hasManagedMCPPolicy: InstalledAIManager.hasManagedMCPPolicy)
            ?? String(
                localized: """
                    Uses the \(kind.command) command signed in on this Mac. Its keys are never stored.
                    """)
    }

    private func installedModels(_ kind: InstalledAIKind) -> [ProviderModel] {
        if kind == .codex {
            guard subscription.isConnected else { return [] }
            return subscription.models.map { ProviderModel(id: $0.id, name: $0.name) }
        }
        let status = installedAI.status(for: kind)
        guard status.isReady else { return [] }
        return status.models.map { ProviderModel(id: $0.id, name: $0.name) }
    }

    // MARK: API connections

    @ViewBuilder
    private func connectionSections(
        _ connection: AIConnection, tab: AIProviderTab
    ) -> some View {
        if !settings.isRouteEnabled(.api(connection.id)) { turnedOffSection() }
        if tab == .models {
            modelsSection(
                route: .api(connection.id),
                models: connection.models.map { ProviderModel(id: $0, name: connection.displayName(for: $0)) })
        } else {
            connectionSection(connection)
            if connection.provider == .ollama {
                OllamaRAMRecommendationsGroup(
                    baseURLString: connection.baseURL,
                    selectedModels: connection.models,
                    onAddOrActivate: { modelID in
                        settings.connectOrSyncOllama(
                            baseURLString: connection.baseURL,
                            discoveredModels: [modelID],
                            autoSelectModel: modelID
                        )
                    }
                )
            }
        }
    }

    private func connectionSection(_ connection: AIConnection) -> some View {
        DashboardSettingsCard(
            title: "Connection",
            footer: "Keys stay in your login Keychain, tied to the endpoint they were saved for."
        ) {
            LabeledContent("Provider", value: connection.provider.title)
            DashboardDivider()
            LabeledContent("Base URL") {
                Text(connection.baseURL)
                    .font(.callout.monospaced())
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            DashboardDivider()
            LabeledContent("API key") {
                Text(keyStatus(connection))
                    .foregroundStyle(
                        keyIsMissing(connection)
                            ? AnyShapeStyle(DashboardPalette.errorText)
                            : AnyShapeStyle(DashboardPalette.muted))
            }
            if connectionsWithHeaders.contains(connection.id) {
                DashboardDivider()
                LabeledContent("Request headers") {
                    Text("Stored in Keychain").foregroundStyle(DashboardPalette.muted)
                }
            }
            if keyError {
                DashboardDivider()
                Label("The login Keychain could not be accessed.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DashboardPalette.errorText)
            }
        }
    }

    // MARK: Models

    @ViewBuilder
    private func modelsSection(route: AIProviderRoute, models: [ProviderModel]) -> some View {
        if models.isEmpty {
            DashboardSettingsCard {
                Text("Models are listed here once \(title(for: route)) is ready.")
                    .foregroundStyle(DashboardPalette.muted)
            }
        } else {
            let source = route.source
            let shownSet = settings.shownModels[source.storageKey].map(Set.init)
            let shownCount = shownSet.map { set in models.count { set.contains($0.id) } } ?? models.count
            let matches = filtered(models)
            DashboardSettingsCard(
                footer: """
                    Ticked models appear in the model picker. The default model always does; \
                    choose it on the AI pane.
                    """
            ) {
                LabeledContent {
                    HStack(spacing: Theme.Spacing.sm) {
                        Button("Show All") { settings.showAllModels(in: source) }
                            .buttonStyle(.brandSecondary(compact: true))
                            .disabled(shownCount == models.count)
                        Button("Hide All") { settings.hideAllModels(in: source) }
                            .buttonStyle(.brandSecondary(compact: true))
                    }
                    .fixedSize()
                } label: {
                    Text("\(shownCount) of \(models.count) models in the model picker")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                }
                if models.count > Self.filterThreshold {
                    DashboardDivider()
                    SettingsFilterField(prompt: "Filter models", query: $modelQuery)
                        .dashboardTextInput(compact: true)
                }
                if matches.isEmpty {
                    DashboardDivider()
                    Text("No model matches “\(modelQuery)”.")
                        .foregroundStyle(DashboardPalette.muted)
                }
                if !matches.isEmpty {
                    DashboardDivider()
                    AIModelChecklist(
                        items: matches.map { model in
                            AIModelChecklist.Item(
                                id: model.id, title: model.name,
                                isOn: shownSet?.contains(model.id) ?? true,
                                isLocked: isDefault(model.id, route: route))
                        },
                        onToggle: { id, isOn in
                            settings.setModel(
                                id, shown: isOn, in: source, available: models.map(\.id))
                        })
                }
            }
        }
    }

    /// Past a screenful, OpenCode alone lists hundreds, so the list gets the Settings filter row.
    private static let filterThreshold = 8

    private func filtered(_ models: [ProviderModel]) -> [ProviderModel] {
        let query = modelQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return models }
        return models.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    private func isDefault(_ model: String, route: AIProviderRoute) -> Bool {
        guard let selection = settings.defaultModel else { return false }
        return selection.source == route.source && selection.model == model
    }

    // MARK: - Titles and glyphs

    private func title(for route: AIProviderRoute) -> String {
        switch route {
        case .appleIntelligence: return AppleIntelligence.title
        case .ollama: return "Ollama (Local)"
        case .localText: return "S1-mini 1.0"
        case .installed(let kind): return kind.title
        case .api(let id):
            return settings.connection(id: id)?.title ?? String(localized: "API Connection")
        }
    }

    private func kindCaption(for route: AIProviderRoute) -> String {
        switch route {
        case .appleIntelligence: return String(localized: "On this Mac · No account needed")
        case .ollama:
            return "Local Ollama · \(OllamaHardwareCatalog.installedRAMGigabytes) GB Mac RAM"
        case .localText: return String(localized: "On-device GGUF · Model Library → Models")
        case .installed(let kind): return String(localized: "Installed command · \(kind.command)")
        case .api(let id):
            let provider = settings.connection(id: id)?.provider.title ?? ""
            return String(localized: "API connection · \(provider)")
        }
    }

    /// The one line a reader scans the list for: is it usable, and if not, why.
    private func caption(for route: AIProviderRoute) -> String {
        switch route {
        case .appleIntelligence:
            guard settings.isRouteEnabled(.appleIntelligence) else { return String(localized: "Off") }
            return settings.isAppleIntelligenceAvailable()
                ? String(localized: "Ready · Runs on this Mac") : String(localized: "Unavailable")
        case .ollama:
            if let existing = ollamaConnection {
                guard settings.isRouteEnabled(.api(existing.id)) else { return String(localized: "Off") }
                return modelCount(existing.models.count)
            }
            return "Local · \(OllamaHardwareCatalog.installedRAMGigabytes) GB RAM"
        case .localText:
            guard settings.isRouteEnabled(.localText) else { return String(localized: "Off") }
            return installedLocalTextModels.isEmpty
                ? String(localized: "No GGUF downloaded") : String(localized: "Ready")
        case .installed(let kind):
            guard settings.enabledInstalledProviders.contains(kind) else {
                return String(localized: "Off")
            }
            return kind == .codex ? codexCaption : installedCaption(kind)
        case .api(let id):
            guard let connection = settings.connection(id: id) else { return "" }
            guard settings.isRouteEnabled(.api(id)) else { return String(localized: "Off") }
            if keyIsMissing(connection) { return String(localized: "Key missing") }
            let count = modelCount(connection.models.count)
            return connection.name.isEmpty ? count : "\(connection.provider.title) · \(count)"
        }
    }

    private var codexCaption: String {
        switch subscription.phase {
        case .idle, .starting: return String(localized: "Checking…")
        case .signedOut: return String(localized: "Sign in required")
        case .unavailable: return String(localized: "Not installed")
        case .failed: return String(localized: "Check failed")
        case .connected:
            let count = modelCount(subscription.models.count)
            guard let account = subscription.account else { return String(localized: "Ready · \(count)") }
            let plan = account.usesAPIKey ? account.planTitle : "ChatGPT \(account.planTitle)"
            return "\(plan) · \(count)"
        }
    }

    private func installedCaption(_ kind: InstalledAIKind) -> String {
        let status = installedAI.status(for: kind)
        switch status.phase {
        case .idle, .checking: return String(localized: "Checking…")
        case .ready: return String(localized: "Ready · \(modelCount(status.models.count))")
        case .signInRequired: return String(localized: "Sign in required")
        case .notInstalled: return String(localized: "Not installed")
        case .failed: return String(localized: "Check failed")
        }
    }

    private func icon(for route: AIProviderRoute) -> PopoverMenuIcon {
        switch route {
        case .appleIntelligence: return AIModelOption.appleIntelligenceIcon
        case .ollama: return .symbol("desktopcomputer")
        case .localText: return .symbol("cpu")
        case .installed(.codex): return .asset(AIBrand.openAI.assetName)
        case .installed(.claude): return .asset(AIBrand.claude.assetName)
        case .installed(.grok): return .asset(AIBrand.grok.assetName)
        case .installed(.openCode): return .asset(AIBrand.openCode.assetName)
        case .installed(.cursor): return AIModelOption.cursorIcon
        case .api(let id):
            guard let connection = settings.connection(id: id) else { return .symbol("sparkles") }
            return AIModelOption.icon(
                for: connection.provider, model: connection.models.first ?? "")
        }
    }

    private func modelCount(_ count: Int) -> String {
        String(localized: "\(count) models")
    }

    // MARK: - Actions

    /// Opens on whichever route the default model uses, since that is the one most often checked.
    private var initialSelection: AIProviderRoute {
        switch settings.defaultModel?.source {
        case .appleIntelligence?: return .appleIntelligence
        case .localText?: return .localText
        case .api(let id)?: return .api(id)
        case let source?:
            return source.installedKind.map(AIProviderRoute.installed) ?? .installed(.codex)
        case nil: return .installed(.codex)
        }
    }

    private var selectedConnection: AIConnection? {
        guard case .api(let id) = selection else { return nil }
        return settings.connection(id: id)
    }

    private func routeToggle(_ route: AIProviderRoute) -> some View {
        // Off for display only: the stored choice belongs to the reader, not to this Mac.
        let unsupported =
            route == .appleIntelligence && !AppleIntelligenceProvider.status().isSupported
        return Toggle(
            "Enable \(title(for: route))",
            isOn: Binding(
                get: { !unsupported && settings.isRouteEnabled(route.source) },
                set: { settings.setRoute(route.source, enabled: $0) })
        )
        .labelsHidden()
        .toggleStyle(.switch)
        .tint(DashboardPalette.switchTint)
        .disabled(unsupported)
    }

    private var removalPresented: Binding<Bool> {
        Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } })
    }

    private func keyIsMissing(_ connection: AIConnection) -> Bool {
        keyStatuses[connection.id] != true && !AIEndpointPolicy.isLoopback(connection.baseURL)
            && !connectionsWithHeaders.contains(connection.id)
    }

    private func keyStatus(_ connection: AIConnection) -> String {
        if keyStatuses[connection.id] == true { return String(localized: "Stored in Keychain") }
        if AIEndpointPolicy.isLoopback(connection.baseURL) {
            return String(localized: "None needed locally")
        }
        return connectionsWithHeaders.contains(connection.id)
            ? String(localized: "Not set") : String(localized: "Missing")
    }

    private func edit(_ connection: AIConnection) {
        do {
            editor = AIConnectionEditorTarget(
                connection: connection,
                hasStoredKey: keyStatuses[connection.id] == true,
                headers: try AIConnectionKeychainHelper.headers(for: connection.id),
                isNew: false)
        } catch {
            // An editor opened without the saved headers would erase them on Save.
            keyError = true
        }
    }

    private func saveConnection(
        _ connection: AIConnection, key: String, headers: [String: String], isNew: Bool
    ) -> String? {
        let failure = AIConnectionKeychainHelper.save(
            connection,
            key: key,
            headers: headers,
            isNew: isNew,
            hasStoredKey: keyStatuses[connection.id] == true,
            settings: settings,
            subscription: subscription,
            installedAI: installedAI
        )
        if let failure {
            keyError = true
            return failure
        }
        editor = nil
        selection = .api(connection.id)
        loadKeyStatuses()
        return nil
    }

    private func removeConnection(_ connection: AIConnection) {
        if AIConnectionKeychainHelper.remove(connection, settings: settings) {
            pendingRemoval = nil
            loadKeyStatuses()
        } else {
            keyError = true
        }
    }

    private func copySignInCommand(_ kind: InstalledAIKind) {
        Paster.copyPlainText(kind.signInCommand)
        core.showMessage(String(localized: "Copied \(kind.signInCommand)"))
    }

    private func usageTitle(
        _ window: ChatGPTSubscription.UsageWindow, fallback: String
    ) -> String {
        guard let minutes = window.durationMinutes else { return fallback }
        if minutes >= 1_440 { return String(localized: "\(minutes / 1_440)-day window") }
        if minutes >= 60 { return String(localized: "\(minutes / 60)-hour window") }
        return String(localized: "\(minutes)-minute window")
    }

    private func loadKeyStatuses() {
        let snapshot = AIConnectionKeychainHelper.loadSnapshot(for: settings.connections)
        keyStatuses = snapshot.keyStatuses
        connectionsWithHeaders = snapshot.connectionsWithHeaders
        keyError = snapshot.hadError
    }
}

private struct ProviderModel: Identifiable {
    let id: String
    let name: String
}

private struct AIProviderTile: View {
    let icon: PopoverMenuIcon
    var size = Theme.Size.settingsSidebarGlyph + Theme.Spacing.xs * 2

    var body: some View {
        let scale = size / (Theme.Size.settingsSidebarGlyph + Theme.Spacing.xs * 2)
        glyph
            .frame(
                width: Theme.Size.settingsSidebarGlyph * scale,
                height: Theme.Size.settingsSidebarGlyph * scale
            )
            .foregroundStyle(DashboardPalette.ink)
            .padding(Theme.Spacing.xs * scale)
            .background(
                DashboardPalette.surfaceCard,
                in: RoundedRectangle(
                    cornerRadius: Theme.Radius.thumbnail * scale, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.thumbnail * scale, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var glyph: some View {
        switch icon {
        case .asset(let name):
            Image(name).resizable().renderingMode(.template).scaledToFit()
        case .symbol(let name):
            Image(systemName: name).resizable().scaledToFit()
        case .file, .thumbnail, .blank:
            Image(systemName: "sparkles").resizable().scaledToFit()
        }
    }
}

extension AISettingsStore {
    /// Moves the default model off any route that just went away, or onto its current catalogue.
    func reconcile(subscription: ChatGPTSubscriptionManager, installedAI: InstalledAIManager) {
        reconcileLocalTextModels()
        let enabled = enabledInstalledProviders
        reconcile(
            codexModels: enabled.contains(.codex) ? subscription.models : [],
            isUnavailable: !enabled.contains(.codex) || subscription.phase == .signedOut
                || subscription.phase.isUnavailable)
        for kind in InstalledAIKind.managedCLIKinds {
            let status = installedAI.status(for: kind)
            reconcile(
                installed: kind,
                models: enabled.contains(kind) ? status.models : [],
                isUnavailable: !enabled.contains(kind) || status.phase == .signInRequired
                    || status.phase == .notInstalled)
        }
    }
}
