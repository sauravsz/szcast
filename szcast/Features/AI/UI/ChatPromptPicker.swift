import SwiftUI

struct PendingPromptRequest: Identifiable, Equatable {
    let id = UUID()
    let chatID: UUID
    let prompt: ChatPrompt
    let initialValues: [String: String]
}

/// Composer dropdown for reusable `@{{variable}}` prompt templates.
struct AIChatPromptPicker: View {
    let chat: AIChatState
    let coordinator: AIChatCoordinator

    var body: some View {
        let prompts = coordinator.prompts
        Menu {
            ForEach(prompts) { prompt in
                Button {
                    coordinator.triggerPrompt(prompt, in: chat)
                } label: {
                    if prompt.variables.isEmpty {
                        Label(prompt.name, systemImage: prompt.symbol)
                    } else {
                        Label("\(prompt.name) (/\(prompt.slug))", systemImage: prompt.symbol)
                    }
                }
            }
            Divider()
            Button("Manage Prompts…", systemImage: "slider.horizontal.3") {
                coordinator.showPromptSettings()
            }
        } label: {
            ComposerControlLabel(title: String(localized: "Prompts")) {
                Image(systemName: ChatPrompt.sfSymbol)
                    .font(Theme.Typography.composerSymbol)
            }
        }
        .composerMenu()
        .help("Insert a reusable @{{variable}} prompt template")
    }
}

/// Modal form shown when a selected prompt declares custom `@{{variable}}` placeholders.
struct PromptVariablesSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: PendingPromptRequest
    let onInsert: (String) -> Void

    @State private var values: [String: String]
    @State private var fetchURLVariables: Set<String>
    @State private var isResolving = false
    @State private var errorMessage: String?

    init(request: PendingPromptRequest, onInsert: @escaping (String) -> Void) {
        self.request = request
        self.onInsert = onInsert
        var initial: [String: String] = [:]
        var urlVars: Set<String> = []
        for variable in request.prompt.variables {
            let value = request.initialValues[variable.name] ?? variable.defaultValue
            initial[variable.name] = value
            if ChatPromptTemplateEngine.urlCandidate(in: value) != nil {
                urlVars.insert(variable.name)
            }
        }
        _values = State(initialValue: initial)
        _fetchURLVariables = State(initialValue: urlVars)
    }

    private var variables: [ChatPromptVariable] {
        request.prompt.variables
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: request.prompt.symbol)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.prompt.name)
                        .font(.headline)
                    Text("Fill prompt variables; http(s) URLs can be fetched as text automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    ForEach(variables) { variable in
                        variableField(for: variable)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 340)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.errorText)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    submit()
                } label: {
                    if isResolving {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Text("Insert Prompt")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isResolving)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 480)
    }

    @ViewBuilder
    private func variableField(for variable: ChatPromptVariable) -> some View {
        let binding = Binding<String>(
            get: { values[variable.name] ?? "" },
            set: { newValue in
                values[variable.name] = newValue
                if ChatPromptTemplateEngine.urlCandidate(in: newValue) != nil {
                    fetchURLVariables.insert(variable.name)
                } else {
                    fetchURLVariables.remove(variable.name)
                }
            }
        )
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(variable.name)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if ChatPromptTemplateEngine.urlCandidate(in: values[variable.name] ?? "") != nil {
                    Toggle(
                        "Fetch webpage",
                        isOn: Binding(
                            get: { fetchURLVariables.contains(variable.name) },
                            set: { on in
                                if on {
                                    fetchURLVariables.insert(variable.name)
                                } else {
                                    fetchURLVariables.remove(variable.name)
                                }
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                }
            }
            if variable.isMultiline {
                TextEditor(text: binding)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(Theme.Spacing.sm)
                    .frame(minHeight: 88, maxHeight: 150)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.formField, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.formField, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
            } else {
                TextField(variable.defaultValue.isEmpty ? variable.name : variable.defaultValue, text: binding)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func submit() {
        isResolving = true
        errorMessage = nil
        var resolvedValues = values
        let urlsToFetch: [(name: String, url: URL)] = variables.compactMap { variable in
            guard fetchURLVariables.contains(variable.name),
                  let raw = resolvedValues[variable.name],
                  let url = ChatPromptTemplateEngine.urlCandidate(in: raw)
            else { return nil }
            return (variable.name, url)
        }
        guard !urlsToFetch.isEmpty else {
            let output = ChatPromptTemplateEngine.resolve(request.prompt.body, values: resolvedValues)
            isResolving = false
            onInsert(output)
            dismiss()
            return
        }
        Task {
            for target in urlsToFetch {
                do {
                    let fetched = try await ChatPromptURLFetcher.fetchReadableText(from: target.url)
                    if !fetched.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        resolvedValues[target.name] = "Source: \(target.url.absoluteString)\n\n\(fetched)"
                    }
                } catch {
                    await MainActor.run {
                        let host = target.url.host() ?? "URL"
                        errorMessage = String(localized: "Couldn't fetch \(host): \(error.localizedDescription)")
                        isResolving = false
                    }
                    return
                }
            }
            let output = ChatPromptTemplateEngine.resolve(request.prompt.body, values: resolvedValues)
            await MainActor.run {
                isResolving = false
                onInsert(output)
                dismiss()
            }
        }
    }
}
