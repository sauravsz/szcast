import AppKit
import SwiftUI

private enum AISettingsCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case chat = "Chat & Commands"
    case presets = "Presets & Prompts"
    case system = "System & MCP"

    var id: Self { self }
}

struct AISettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AISettingsStore.self) private var settings
    @Environment(AppSettings.self) private var appSettings
    @Environment(ChatPresetStore.self) private var presetStore
    @Environment(ChatPromptStore.self) private var promptStore
    @Environment(MCPSettingsStore.self) private var mcpStore
    @Environment(ChatGPTSubscriptionManager.self) private var subscription
    @Environment(InstalledAIManager.self) private var installedAI
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var selectedCategory: AISettingsCategory = .all
    @State private var providersPresented = false

    var body: some View {
        @Bindable var appSettings = appSettings
        @Bindable var settings = settings

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 22) {
                headerAndBentoStrip
                categoryTabBar
                overviewAISection(appSettings: $appSettings)

                Group {
                    if selectedCategory == .all || selectedCategory == .chat {
                        commandsSection
                        chatSection(settings: $settings)
                        conversationsSection(settings: $settings)
                    }
                    if selectedCategory == .all || selectedCategory == .presets {
                        ChatPresetsSection()
                        ChatPromptsSection()
                    }
                    if selectedCategory == .all || selectedCategory == .system {
                        systemPromptSection(settings: $settings)
                        MCPSettingsSection()
                    }
                }
                .settingsEnabled(appSettings.aiEnabled)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.ai)
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            if request?.target.tab == .ai {
                selectedCategory = .all
            }
        }
        .settingsEditorPanel(isPresented: $providersPresented) {
            AIProvidersPanel(onDone: { providersPresented = false })
        }
        .onAppear {
            core.applyInstalledAILifecycle()
        }
        // Switched on with the pane already open, provider status would otherwise stay empty.
        .onChange(of: appSettings.aiEnabled) { core.applyInstalledAILifecycle() }
    }

    // MARK: - Header & Clickable Bento Strip

    private var headerAndBentoStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardPageHeader(
                "AI",
                subtitle: "Model routing, chat workspace, presets, prompts & MCP tools."
            )

            HStack(spacing: 12) {
                DashboardBentoStatCard(
                    eyebrow: "1 · CHAT & MODEL",
                    title: activeModelLabel,
                    statusText: appSettings.aiEnabled ? (settings.webSearchEnabled ? "Web Search On" : "Ready") : "Off",
                    statusColor: appSettings.aiEnabled ? DashboardPalette.liveGreen : DashboardPalette.muted,
                    isSelected: selectedCategory == .chat
                ) {
                    toggleCategory(.chat)
                }

                DashboardBentoStatCard(
                    eyebrow: "2 · PRESETS & PROMPTS",
                    title: "\(presetStore.presets.count) Presets · \(promptStore.prompts.count) Prompts",
                    statusText: settings.systemPromptEnabled ? "System Prompt On" : "Default Prompt",
                    statusColor: settings.systemPromptEnabled ? DashboardPalette.rausch : DashboardPalette.liveGreen,
                    isSelected: selectedCategory == .presets
                ) {
                    toggleCategory(.presets)
                }

                DashboardBentoStatCard(
                    eyebrow: "3 · MCP & SYSTEM",
                    title: "\(mcpStore.servers.count) MCP Servers",
                    statusText: appSettings.mcpEnabled ? "Tools Active" : "Disabled",
                    statusColor: appSettings.mcpEnabled ? DashboardPalette.liveGreen : DashboardPalette.muted,
                    isSelected: selectedCategory == .system
                ) {
                    toggleCategory(.system)
                }
            }
        }
    }

    private func toggleCategory(_ category: AISettingsCategory) {
        withAnimation(DashboardCardMotion.gentle) {
            selectedCategory = (selectedCategory == category) ? .all : category
        }
    }

    private var categoryTabBar: some View {
        HStack(spacing: 20) {
            ForEach(AISettingsCategory.allCases) { category in
                DashboardUnderlineTab(
                    title: category.rawValue,
                    isSelected: selectedCategory == category
                ) {
                    withAnimation(DashboardCardMotion.gentle) { selectedCategory = category }
                }
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: 1)
        }
    }

    // MARK: - Master AI & Model Selection Card

    @ViewBuilder
    private func overviewAISection(appSettings: Bindable<AppSettings>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiAI,
                trailingText: self.appSettings.aiEnabled ? String(localized: "Enabled") : String(localized: "Disabled")
            )

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    SettingsFeatureToggleLabel(
                        anchor: .aiAI, title: "Enable AI",
                        subtitle: "Nothing is loaded or sent while it is off."
                    )
                    Spacer(minLength: 12)
                    DashboardStatusBadge(
                        text: self.appSettings.aiEnabled ? "Active" : "Off",
                        style: self.appSettings.aiEnabled ? .greenSoft : .neutral
                    )
                    Toggle("", isOn: appSettings.aiEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                Divider().overlay(DashboardPalette.hairline)

                Group {
                    AIModelSelectionRows(
                        selection: settings.defaultModel,
                        usesSplitRows: true,
                        select: { $0.map(settings.select) },
                        modelLabel: {
                            SettingsRowTitle(.aiAI, "Model")
                                .dashboardFont(size: 13, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                        },
                        effortLabel: {
                            SettingsRowTitle(.aiAI, "Reasoning effort")
                                .dashboardFont(size: 13, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                        }
                    )

                    Divider().overlay(DashboardPalette.hairline)

                    DashboardLabeledRow {
                        SettingsRowTitle(.aiAI, "Providers")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(providerSummary)
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    } control: {
                        DashboardSecondaryPillButton("Manage Providers…") {
                            providersPresented = true
                        }
                    }
                }
                .settingsEnabled(self.appSettings.aiEnabled)
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    // MARK: - Commands Card

    private var commandsSection: some View {
        let entries = CommandCatalog.entries(ownedBy: .ai)
        return VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiCommands,
                trailingText: "\(entries.count) commands"
            )

            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Divider().overlay(DashboardPalette.hairline)
                    }
                    FeatureCommandRow(entry: entry)
                        .padding(.vertical, 8)
                }
            }
            .dashboardSurfaceCard(padding: 14, alignment: .leading)
        }
    }

    // MARK: - Chat & Typography Cards

    @ViewBuilder
    private func chatSection(settings: Bindable<AISettingsStore>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiChat,
                trailingText: self.settings.webSearchEnabled
                    ? self.settings.webSearchProvider.title
                    : String(localized: "Chat & appearance")
            )

            VStack(alignment: .leading, spacing: 14) {
                DashboardToggleRow(
                    isOn: settings.webSearchEnabled,
                    subtitle: String(localized: "Prompts query the web for real-time citations and context.")
                ) {
                    SettingsRowTitle(.aiChat, "Web search")
                }

                if self.settings.webSearchEnabled {
                    VStack(alignment: .leading, spacing: 12) {
                        DashboardLabeledRow {
                            SettingsRowTitle(.aiChat, "Search engine")
                                .dashboardFont(size: 13, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                        } control: {
                            Picker("", selection: settings.webSearchProvider) {
                                ForEach(WebSearchProvider.allCases) { provider in
                                    Text(provider.title).tag(provider)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                        }

                        if self.settings.webSearchProvider.requiresAPIKey {
                            WebSearchAPIKeyRow(provider: self.settings.webSearchProvider)
                        } else {
                            Text("Uses free DuckDuckGo web search with no API key required.")
                                .dashboardFont(size: 11)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                    .padding(12)
                    .background(DashboardPalette.surfaceSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardToggleRow(
                    isOn: settings.choicesEnabled,
                    subtitle: String(localized: "Next steps the model offers as buttons after a reply.")
                ) {
                    SettingsRowTitle(.aiChat, "Suggested replies")
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardToggleRow(
                    isOn: settings.expandsReasoning,
                    subtitle: String(localized: "Thinking blocks start expanded instead of collapsed.")
                ) {
                    SettingsRowTitle(.aiChat, "Expand thinking")
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardLabeledRow {
                    SettingsRowTitle(.aiChat, "Response length")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Applied to Quick AI and AI Chat.")
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: settings.responseLength) {
                        ForEach(AIResponseLength.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardLabeledRow {
                    SettingsRowTitle(.aiChat, "Tool call rounds")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("A reply stops after this many; Unlimited runs until Stop. API connections, Codex and Claude.")
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: settings.toolRounds) {
                        ForEach(AIToolRounds.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardToggleRow(
                    isOn: settings.agentMemoryEnabled,
                    subtitle: String(localized: "Loads first 200 lines of <workdir>/memory/MEMORY.md in Agent Mode.")
                ) {
                    SettingsRowTitle(.aiChat, "Agent memory")
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)

            VStack(alignment: .leading, spacing: 14) {
                DashboardLabeledRow {
                    SettingsRowTitle(.aiChat, "Chat font size")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("\(Int(self.settings.chatFontSize)) pt (default: 14 pt)")
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Stepper("", value: settings.chatFontSize, in: 10...24, step: 1)
                        .labelsHidden()
                        .controlSize(.small)
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardLabeledRow {
                    SettingsRowTitle(.aiChat, "Chat font")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: settings.chatFontFamily) {
                        BundledFontPickerOptions()
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 220, alignment: .trailing)
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardLabeledRow {
                    SettingsRowTitle(.aiChat, "Code font")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: settings.chatCodeFontFamily) {
                        Text("System Monospaced").tag(nil as String?)
                        ForEach(availableMonospacedFontFamilies, id: \.self) { family in
                            Text(family).tag(Optional(family))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 220, alignment: .trailing)
                }

                ChatTypographyPreview(
                    fontSize: self.settings.chatFontSize,
                    fontFamily: self.settings.chatFontFamily,
                    codeFontFamily: self.settings.chatCodeFontFamily
                )
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    // MARK: - Conversations & System Prompt Cards

    @ViewBuilder
    private func conversationsSection(settings: Bindable<AISettingsStore>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiConversations,
                trailingText: self.settings.retention.title
            )

            VStack(alignment: .leading, spacing: 14) {
                DashboardLabeledRow {
                    SettingsRowTitle(.aiConversations, "Opens to")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("What Quick AI and the AI Chat window show when you open them.")
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: settings.opensTo) {
                        ForEach(AIOpensTo.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }

                if self.settings.opensTo == .recent {
                    Divider().overlay(DashboardPalette.hairline)

                    DashboardLabeledRow {
                        SettingsRowTitle(.aiConversations, "Start a new conversation after")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    } control: {
                        Picker("", selection: settings.newChatAfter) {
                            ForEach(AINewChatAfter.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }
                }

                Divider().overlay(DashboardPalette.hairline)

                DashboardLabeledRow {
                    SettingsRowTitle(.aiConversations, "Keep conversations")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Older ones are deleted, except pinned chats. Conversations stay on this Mac.")
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: settings.retention) {
                        ForEach(AIRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    @ViewBuilder
    private func systemPromptSection(settings: Bindable<AISettingsStore>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiSystemPrompt,
                trailingText: self.settings.systemPromptEnabled ? String(localized: "Enabled") : String(localized: "Off")
            )

            VStack(alignment: .leading, spacing: 14) {
                DashboardToggleRow(
                    isOn: settings.systemPromptEnabled,
                    subtitle: String(localized: "Off also skips szcast's own prompt. Sent before every message.")
                ) {
                    SettingsRowTitle(.aiSystemPrompt, "Send a system prompt")
                }

                Divider().overlay(DashboardPalette.hairline)

                SystemPromptEditor(text: settings.systemPrompt)
                    .settingsEnabled(self.settings.systemPromptEnabled)
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    private var activeModelLabel: String {
        settings.defaultModel?.model ?? String(localized: "Select Model")
    }

    private var providerSummary: String {
        var providers: [String] = []
        if subscription.isConnected { providers.append("Codex") }
        for kind in InstalledAIKind.managedCLIKinds
        where installedAI.status(for: kind).isReady {
            providers.append(kind.title)
        }
        if !settings.connections.isEmpty {
            let count = settings.connections.count
            providers.append(String(localized: "\(count) BYOK"))
        }
        return providers.isEmpty
            ? String(localized: "Configure API keys, Codex, CLI, or local GGUF.")
            : providers.joined(separator: ", ")
    }

    private var availableMonospacedFontFamilies: [String] {
        let manager = NSFontManager.shared
        let mono = manager.availableFontFamilies.filter { family in
            if let font = NSFont(name: family, size: 12) {
                return manager.traits(of: font).contains(.fixedPitchFontMask)
            }
            return manager.font(withFamily: family, traits: .fixedPitchFontMask, weight: 5, size: 12) != nil
        }
        return mono.isEmpty ? ["Menlo", "Monaco", "Courier New"] : mono.sorted()
    }
}

private struct WebSearchAPIKeyRow: View {
    let provider: WebSearchProvider
    @Environment(AISettingsStore.self) private var settings
    @State private var apiKey: String = ""
    @State private var isStored: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                SettingsRowTitle(.aiChat, "\(provider.title) API key")
                    .dashboardFont(size: 12, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Circle()
                    .fill(isStored ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                    .frame(width: 6, height: 6)
                Spacer()
                Text(isStored ? "Stored securely in Keychain." : "Required for live web search.")
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
            }

            HStack(spacing: 8) {
                RevealableSecureField(
                    title: String(localized: "\(provider.title) API Key"),
                    text: $apiKey,
                    prompt: Text(provider.placeholder)
                )
                .labelsHidden()
                .textFieldStyle(.plain)
                .dashboardFont(size: 12)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DashboardPalette.surfaceCard)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

                if isStored && apiKey.isEmpty {
                    DashboardSecondaryPillButton("Clear") {
                        settings.setWebSearchAPIKey("", for: provider)
                        isStored = false
                        apiKey = ""
                    }
                } else {
                    DashboardPrimaryPillButton(
                        "Save",
                        disabled: apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        settings.setWebSearchAPIKey(apiKey, for: provider)
                        isStored = true
                        apiKey = ""
                    }
                }
            }
        }
        .onAppear { refresh() }
        .onChange(of: provider) { refresh() }
    }

    private func refresh() {
        isStored = settings.hasWebSearchAPIKey(for: provider)
        apiKey = ""
    }
}

private struct ChatTypographyPreview: View {
    let fontSize: CGFloat
    let fontFamily: String?
    let codeFontFamily: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PREVIEW")
                .dashboardFont(size: 10, weight: .bold)
                .tracking(0.4)
                .foregroundStyle(DashboardPalette.muted)
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Text("Heading 2 Preview")
                    .font(previewFont(size: (fontSize * 1.15).rounded(), weight: .semibold))
                    .foregroundStyle(DashboardPalette.ink)
                Text("This is how your AI chat assistant responses will look with styled text.")
                    .font(previewFont(size: fontSize, weight: .regular))
                    .foregroundStyle(DashboardPalette.body)
                Text("let code = \"preview\";")
                    .font(previewCodeFont(size: max(fontSize - 1, 9)))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(DashboardPalette.surfaceCard)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                    )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DashboardPalette.surfaceSoft)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
    }

    private func previewFont(size: CGFloat, weight: Font.Weight) -> Font {
        if let fontFamily, !fontFamily.isEmpty {
            return .custom(fontFamily, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    private func previewCodeFont(size: CGFloat) -> Font {
        if let codeFontFamily, !codeFontFamily.isEmpty {
            return .custom(codeFontFamily, size: size)
        }
        return .system(size: size, design: .monospaced)
    }
}
