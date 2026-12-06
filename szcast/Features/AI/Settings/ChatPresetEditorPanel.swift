import SwiftUI

struct ChatPresetEditRequest: Identifiable {
    let id = UUID()
    let preset: ChatPreset?
}

struct ChatPresetEditorPanel: View {
    @Environment(\.settingsEditorDismiss) private var dismiss
    @Environment(AIChatCoordinator.self) private var coordinator

    private let existing: ChatPreset?
    @State private var name: String
    @State private var slug: String
    @State private var iconSymbol: String?
    @State private var instructions: String
    @State private var userContext: String
    @State private var model: AIModelSelection?
    @State private var toolScope: ChatToolScope
    @State private var webSearchChoice: Int
    @State private var artifactsEnabled: Bool
    @State private var agentModeEnabled: Bool
    @State private var preferredWorkDirectoryPath: String
    @State private var failure: String?
    @State private var showingIconPicker = false

    private static let iconSymbols = [
        "text.bubble", "bubble.left.and.bubble.right", "person.crop.circle", "brain", "lightbulb",
        "sparkles", "graduationcap", "book", "doc.text", "pencil.and.outline", "magnifyingglass",
        "chart.bar", "globe", "character.bubble", "curlybraces", "terminal", "ladybug", "hammer",
        "paintbrush", "megaphone", "envelope", "briefcase", "cart", "heart", "star", "flag", "leaf",
        "bolt"
    ]

    private static let placeholder = String(
        localized: "Describe the role, tone and format the model should follow in these chats.")

    init(request: ChatPresetEditRequest) {
        existing = request.preset
        _name = State(initialValue: request.preset?.name ?? "")
        _slug = State(initialValue: request.preset?.slug ?? "")
        _iconSymbol = State(initialValue: request.preset?.iconSymbol)
        _instructions = State(initialValue: request.preset?.instructions ?? "")
        _userContext = State(initialValue: request.preset?.userContext ?? "")
        _model = State(initialValue: request.preset?.model)
        _toolScope = State(initialValue: request.preset?.toolScope ?? ChatToolScope())
        _webSearchChoice = State(
            initialValue: request.preset?.webSearchEnabled.map { $0 ? 1 : 2 } ?? 0)
        _artifactsEnabled = State(initialValue: request.preset?.artifactsEnabled ?? false)
        _agentModeEnabled = State(initialValue: request.preset?.agentModeEnabled ?? false)
        _preferredWorkDirectoryPath = State(
            initialValue: request.preset?.preferredWorkDirectoryPath ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            SettingsEditorHeader(
                title: existing == nil ? "New Assistant" : "Edit \(existing?.name ?? "")",
                subtitle: "Chats started from this assistant inherit its instructions, model, tools, and defaults.")

            HStack(alignment: .bottom, spacing: Theme.Spacing.lg) {
                nameField
                iconField
            }

            slugField

            instructionsField

            userContextField

            modelField

            assistantDefaultsField

            if !coordinator.mcpServers.isEmpty {
                toolsField
            }

            if let failure {
                Text(failure)
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.errorText)
            }

            DashboardDivider()

            buttons
        }
        .padding(24)
        .frame(width: Theme.Size.editorSheetWidth)
        .settingsEditorPanelSurface()
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Name")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            TextField("Writing Assistant", text: $name)
                .settingsEditorTextField()
        }
    }

    private var iconField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Icon")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            Button {
                showingIconPicker = true
            } label: {
                HStack(spacing: Theme.Spacing.sm) {
                    SymbolImage(name: iconSymbol ?? ChatPreset.sfSymbol, size: 14)
                    Text(iconSymbol == nil ? "Automatic" : "Custom")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(width: 108)
            }
            .buttonStyle(.brandSecondary)
            .popover(isPresented: $showingIconPicker, arrowEdge: .bottom) {
                SymbolPicker(
                    selection: $iconSymbol, fallback: ChatPreset.sfSymbol, symbols: Self.iconSymbols
                ) {
                    showingIconPicker = false
                }
            }
        }
    }

    private var instructionsField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Instructions")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            TextEditor(text: $instructions)
                .font(.body)
                .settingsEditorTextArea(height: Theme.Size.editorTextHeight * 2)
                .overlay(alignment: .topLeading) {
                    if instructions.isEmpty {
                        Text(Self.placeholder)
                            .foregroundStyle(.tertiary)
                            .padding(Theme.Spacing.md)
                            .allowsHitTesting(false)
                    }
                }
            Text("Sent even when the system prompt is off, but never to Apple Intelligence.")
                .font(.caption)
                .foregroundStyle(DashboardPalette.muted)
        }
    }

    private var userContextField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("User Context & Guidelines (Optional)")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            TextEditor(text: $userContext)
                .font(.body)
                .settingsEditorTextArea(height: Theme.Size.editorTextHeight)
                .overlay(alignment: .topLeading) {
                    if userContext.isEmpty {
                        Text("Add personal background, preferences, or guidelines appended to this preset.")
                            .foregroundStyle(.tertiary)
                            .padding(Theme.Spacing.md)
                            .allowsHitTesting(false)
                    }
                }
            Text("Appended under ### User Context when using this preset.")
                .font(.caption)
                .foregroundStyle(DashboardPalette.muted)
        }
    }

    private var modelField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Model")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            HStack(spacing: Theme.Spacing.lg) {
                AIModelSelectionRows(
                    selection: model,
                    inheritedTitle: String(localized: "Same as AI Chat"),
                    excludesOnDevice: true,
                    select: { model = $0 },
                    modelLabel: { Text("Model") },
                    effortLabel: { Text("Reasoning effort") })
            }
            .labelsHidden()
        }
    }

    private var slugField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Slug (optional)")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            TextField("writing-assistant (for szcast://chat?assistant=...)", text: $slug)
                .settingsEditorTextField()
        }
    }

    private var assistantDefaultsField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Defaults")
                .dashboardFont(size: 13, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            Picker("Web Search", selection: $webSearchChoice) {
                Text("Follow Global").tag(0)
                Text("On").tag(1)
                Text("Off").tag(2)
            }
            Toggle("Artifacts Preview Mode", isOn: $artifactsEnabled)
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
            Toggle("Agent Mode (Tools & Workspace)", isOn: $agentModeEnabled)
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
            if agentModeEnabled {
                HStack {
                    TextField("Default work folder (optional)", text: $preferredWorkDirectoryPath)
                        .settingsEditorTextField()
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        NSApp.activate(ignoringOtherApps: true)
                        panel.begin { response in
                            guard response == .OK, let url = panel.url else { return }
                            Task { @MainActor in
                                preferredWorkDirectoryPath = url.path
                            }
                        }
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    private var toolsField: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Toggle("Use Tools", isOn: $toolScope.isEnabled)
                .font(.callout.weight(.medium))
            ForEach(coordinator.mcpServers) { server in
                Toggle(
                    server.name.isEmpty ? server.slug : server.name,
                    isOn: Binding(
                        get: { toolScope.allows(server.slug) },
                        set: { _ in toolScope.toggle(server.slug) }))
            }
            .disabled(!toolScope.isEnabled)
        }
        .toggleStyle(.checkbox)
        .tint(DashboardPalette.switchTint)
    }

    private var buttons: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button("Cancel") { dismiss() }
                .buttonStyle(.brandSecondary(fillsWidth: true))
                .keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .buttonStyle(.brandPrimary(fillsWidth: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let trimmedContext = userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedWorkDir = preferredWorkDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let webSearchValue: Bool? = switch webSearchChoice {
        case 1: true
        case 2: false
        default: nil
        }
        let draft = ChatPreset(
            id: existing?.id ?? UUID(),
            name: name,
            slug: trimmedSlug.isEmpty ? nil : trimmedSlug,
            iconSymbol: iconSymbol,
            instructions: instructions,
            userContext: trimmedContext.isEmpty ? nil : trimmedContext,
            model: model,
            toolScope: toolScope,
            webSearchEnabled: webSearchValue,
            artifactsEnabled: artifactsEnabled,
            agentModeEnabled: agentModeEnabled,
            preferredWorkDirectoryPath: trimmedWorkDir.isEmpty ? nil : trimmedWorkDir,
            createdAt: existing?.createdAt ?? Date())
        do {
            if existing == nil {
                try coordinator.addChatPreset(draft)
            } else {
                try coordinator.updateChatPreset(draft)
            }
            dismiss()
        } catch {
            failure = error.errorDescription
        }
    }
}
