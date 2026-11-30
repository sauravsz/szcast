import SwiftUI

struct ChatPromptsSection: View {
    @Environment(ChatPromptStore.self) private var store
    @Environment(AIChatCoordinator.self) private var coordinator

    @State private var editing: PromptEditRequest?
    @State private var pendingDeletion: ChatPrompt?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(anchor: .aiChatPrompts) {
                HStack(spacing: 10) {
                    Text("\(store.prompts.count) templates")
                        .font(.system(size: 12))
                        .foregroundStyle(DashboardPalette.muted)
                    DashboardSecondaryPillButton("Reset Built-ins") {
                        coordinator.resetChatPrompts()
                    }
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 255), spacing: 12, alignment: .top)],
                spacing: 12
            ) {
                ForEach(store.prompts) { prompt in
                    promptRow(prompt)
                }
            }

            HStack(spacing: 12) {
                DashboardPrimaryPillButton(action: { editing = .create }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        SettingsRowTitle(.aiChatPrompts, "Add Prompt")
                    }
                }
                Text("Type /slug or pick Prompts in AI Chat. Supports @{{variable}}, @{{variable|default}}, and @{{TODAY}}.")
                    .font(.system(size: 11))
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .settingsEditorPanel(item: $editing) { request in
            ChatPromptEditorPanel(request: request)
        }
        .confirmationDialog(
            "Delete “\(pendingDeletion?.name ?? "")”?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let target = pendingDeletion {
                    coordinator.deleteChatPrompt(id: target.id)
                }
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        }
    }

    private func promptRow(_ prompt: ChatPrompt) -> some View {
        let subtitle = prompt.variables.isEmpty
            ? String(localized: "Type /\(prompt.slug) in composer")
            : prompt.variables.map { "@{{\($0.name)}}" }.joined(separator: "  ")

        return SettingsInteractiveCard(isActive: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        editing = .edit(prompt)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: prompt.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(DashboardPalette.ink)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(DashboardPalette.surfaceSoft)
                                )
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(prompt.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DashboardPalette.ink)
                                        .lineLimit(1)
                                    DashboardStatusBadge(text: "/\(prompt.slug)", style: .neutral)
                                }
                                Text(subtitle)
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
                        DashboardCircleIconButton(systemImage: "pencil", helpText: "Edit \(prompt.name)") {
                            editing = .edit(prompt)
                        }
                        if !prompt.isBuiltIn {
                            DashboardCircleIconButton(
                                systemImage: "trash",
                                helpText: "Delete \(prompt.name)",
                                tint: DashboardPalette.rausch
                            ) {
                                pendingDeletion = prompt
                            }
                        }
                    }
                }
            }
        }
    }
}

private enum PromptEditRequest: Identifiable {
    case create
    case edit(ChatPrompt)

    var id: UUID {
        switch self {
        case .create: return UUID()
        case .edit(let prompt): return prompt.id
        }
    }

    var existing: ChatPrompt? {
        if case .edit(let prompt) = self { return prompt }
        return nil
    }
}

private struct ChatPromptEditorPanel: View {
    @Environment(\.settingsEditorDismiss) private var dismiss
    @Environment(AIChatCoordinator.self) private var coordinator

    private let existing: ChatPrompt?
    @State private var name: String
    @State private var slug: String
    @State private var iconSymbol: String?
    @State private var promptBody: String
    @State private var failure: String?
    @State private var showingIconPicker = false

    init(request: PromptEditRequest) {
        self.existing = request.existing
        _name = State(initialValue: request.existing?.name ?? "")
        _slug = State(initialValue: request.existing?.slug ?? "")
        _iconSymbol = State(initialValue: request.existing?.iconSymbol)
        _promptBody = State(initialValue: request.existing?.body ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            Text(existing == nil ? "New Prompt Template" : "Edit Prompt Template")
                .font(.headline)

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Button {
                        showingIconPicker = true
                    } label: {
                        Image(systemName: iconSymbol ?? ChatPrompt.sfSymbol)
                            .frame(width: 28, height: 28)
                    }
                    .popover(isPresented: $showingIconPicker, arrowEdge: .bottom) {
                        SymbolPicker(
                            selection: $iconSymbol,
                            fallback: ChatPrompt.sfSymbol,
                            symbols: [
                                "text.badge.plus", "text.alignleft", "globe", "lightbulb",
                                "checkmark.seal", "wand.and.stars", "theatermasks",
                                "arrow.up.and.down", "doc.text", "curlybraces", "terminal"
                            ]
                        ) {
                            showingIconPicker = false
                        }
                    }

                    TextField("Prompt name", text: $name)
                        .settingsEditorTextField()
                }

                TextField("Slash keyword (e.g. summarize)", text: $slug)
                    .settingsEditorTextField()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Template Body")
                        .font(.subheadline.weight(.medium))
                    TextEditor(text: $promptBody)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(Theme.Spacing.sm)
                        .frame(minHeight: 130, maxHeight: 220)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.formField, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.formField, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                    Text("Placeholders: @{{name}}, @{{name|default}}, @{{TODAY}}.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || promptBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            }
        }
        .settingsEditorPanelSurface()
    }

    private func save() {
        let draft = ChatPrompt(
            id: existing?.id ?? UUID(),
            slug: slug,
            name: name,
            iconSymbol: iconSymbol,
            body: promptBody,
            isBuiltIn: existing?.isBuiltIn ?? false,
            createdAt: existing?.createdAt ?? Date()
        )
        do {
            if existing == nil {
                try coordinator.addChatPrompt(draft)
            } else {
                try coordinator.updateChatPrompt(draft)
            }
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
