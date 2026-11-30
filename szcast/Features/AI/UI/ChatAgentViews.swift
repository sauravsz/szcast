import SwiftUI

struct AgentModePill: View {
    let chat: AIChatState
    let coordinator: AIChatCoordinator

    private var title: String {
        if let dir = chat.agentConfig.workDirectoryURL {
            return String(localized: "Agent · \(dir.lastPathComponent)")
        }
        return String(localized: "Agent")
    }

    var body: some View {
        Menu {
            if let path = chat.agentConfig.workDirectoryPath {
                Text(path)
                    .font(.caption)
            } else {
                Text("No work folder selected")
            }
            Divider()
            Button("Choose Work Folder…", systemImage: "folder") {
                coordinator.chooseWorkDirectory(for: chat)
            }
            if chat.agentConfig.workDirectoryPath != nil {
                Button("Clear Work Folder", systemImage: "folder.badge.minus") {
                    coordinator.clearWorkDirectory(in: chat)
                }
            }
            Divider()
            Toggle(
                "Agent Web Search",
                systemImage: "globe",
                isOn: Binding(
                    get: { chat.agentConfig.webSearchEnabled },
                    set: { coordinator.setWebSearchEnabled($0, in: chat) }
                )
            )
            Toggle(
                "Workspace Memory (MEMORY.md)",
                systemImage: "brain",
                isOn: Binding(
                    get: { coordinator.effectiveAgentMemoryEnabled(for: chat) },
                    set: { coordinator.setAgentMemoryEnabled($0, in: chat) }
                )
            )
            Divider()
            Button("Turn Off Agent Mode", systemImage: "xmark.circle") {
                coordinator.toggleAgentMode(false, in: chat)
            }
        } label: {
            ComposerControlLabel(title: title, showsChevron: true) {
                ComposerSymbol(name: "terminal")
            }
        }
        .composerMenu()
        .help("Agent Mode settings and work folder")
    }
}

struct AgentQuestionCard: View {
    let prompt: AgentQuestionPrompt
    let onAnswer: (String) -> Void

    @State private var selectedIDs: Set<String> = []
    @State private var customText = ""

    private var canSubmit: Bool {
        !selectedIDs.isEmpty || !customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Agent Question")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Skip") {
                    onAnswer("User skipped the question.")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Text(prompt.question)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)

            if !prompt.options.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    ForEach(prompt.options) { option in
                        optionButton(option)
                    }
                }
            }

            if prompt.allowCustomText || prompt.options.isEmpty {
                HStack(spacing: Theme.Spacing.sm) {
                    TextField("Type an answer…", text: $customText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if canSubmit { submit() }
                        }
                    Button("Submit", action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit)
                }
            } else if prompt.allowMultiple {
                HStack {
                    Spacer()
                    Button("Submit Selection", action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedIDs.isEmpty)
                }
            }
        }
        .padding(Theme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(Theme.Colors.border, lineWidth: 1)
        )
    }

    private func optionButton(_ option: AgentQuestionPrompt.Option) -> some View {
        let isSelected = selectedIDs.contains(option.id)
        return Button {
            if prompt.allowMultiple {
                if isSelected {
                    selectedIDs.remove(option.id)
                } else {
                    selectedIDs.insert(option.id)
                }
            } else if !prompt.allowCustomText {
                onAnswer(option.label)
            } else {
                selectedIDs = isSelected ? [] : [option.id]
            }
        } label: {
            HStack(spacing: Theme.Spacing.sm) {
                Image(
                    systemName: prompt.allowMultiple
                        ? (isSelected ? "checkmark.square.fill" : "square")
                        : (isSelected ? "largecircle.fill.circle" : "circle")
                )
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    if let desc = option.description, !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.45) : Theme.Colors.border,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        let picked = prompt.options
            .filter { selectedIDs.contains($0.id) }
            .map(\.label)
        let typed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = picked
        if !typed.isEmpty { parts.append(typed) }
        onAnswer(parts.joined(separator: "\n"))
    }
}
