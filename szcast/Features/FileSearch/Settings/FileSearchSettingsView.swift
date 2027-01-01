import SwiftUI

struct FileSearchSettingsView: View {
    var body: some View {
        DashboardSettingsPage(tab: .fileSearch) {
            DashboardPageHeader("File Search")
            FeatureCommandsCard(owner: .fileSearch, anchor: .fileSearchCommands)
            FileSearchIgnoreSection()
        }
    }
}

private struct FileSearchIgnoreSection: View {
    @Environment(AppSettings.self) private var settings
    @State private var draft = ""
    @FocusState private var draftFocused: Bool

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var patterns: [String] { settings.fileSearchEffectiveIgnorePatterns }

    var body: some View {
        DashboardSettingsCard(
            anchor: .fileSearchIgnorePatterns,
            trailingText: "\(patterns.count)"
        ) {
            ForEach(Array(patterns.enumerated()), id: \.element) { index, pattern in
                if index > 0 {
                    DashboardDivider()
                }
                PatternRow(pattern: pattern) { remove(pattern) }
            }

            DashboardDivider()

            HStack(spacing: 8) {
                TextField("Pattern", text: $draft, prompt: Text("node_modules, *.tmp or ~/Movies"))
                    .labelsHidden()
                    .dashboardTextInput(isFocused: draftFocused, compact: true)
                    .focused($draftFocused)
                    .onSubmit { add(draft) }
                Button("Add") { add(draft) }
                    .buttonStyle(.brandPrimary(compact: true))
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Add Folder…", action: addFolders)
                    .buttonStyle(.brandSecondary(compact: true))
                    .help("Skip a folder and everything in it.")
                if patterns != FileSearchIgnoreList.defaults {
                    Button("Restore Defaults", action: restoreDefaults)
                        .buttonStyle(.brandTertiaryLink)
                }
            }
        }
    }

    private func addFolders() {
        Task {
            guard
                let urls = await chooseFolders(
                    message: String(localized: "Choose folders to leave out of the index."))
            else { return }
            for url in urls {
                add(FileSearchScope.abbreviate(url.standardizedFileURL.path, homeDirectory: home))
            }
        }
    }

    private func add(_ text: String) {
        let pattern = text.trimmingCharacters(in: .whitespaces)
        draft = ""
        guard !pattern.isEmpty, !patterns.contains(pattern) else { return }
        if FileSearchIgnoreList.defaults.contains(pattern) {
            settings.fileSearchRemovedDefaultPatterns.removeAll { $0 == pattern }
        } else {
            settings.fileSearchIgnorePatterns.append(pattern)
        }
    }

    private func remove(_ pattern: String) {
        if FileSearchIgnoreList.defaults.contains(pattern) {
            settings.fileSearchRemovedDefaultPatterns.append(pattern)
        } else {
            settings.fileSearchIgnorePatterns.removeAll { $0 == pattern }
        }
    }

    private func restoreDefaults() {
        settings.fileSearchIgnorePatterns = []
        settings.fileSearchRemovedDefaultPatterns = []
    }
}

@MainActor
private func chooseFolders(message: String) async -> [URL]? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = String(localized: "Add")
    panel.message = message
    // szcast is an accessory app, so the panel opens behind the frontmost app without this.
    NSApp.activate(ignoringOtherApps: true)
    return await withCheckedContinuation { continuation in
        panel.begin { response in
            continuation.resume(returning: response == .OK ? panel.urls : nil)
        }
    }
}

private struct PatternRow: View {
    let pattern: String
    let onRemove: () -> Void

    var body: some View {
        LabeledContent {
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(pattern)")
        } label: {
            Text(pattern)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
