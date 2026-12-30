import Combine
import SwiftUI

struct FileSearchSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .fileSearch) {
            DashboardPageHeader("File Search")

            DashboardFeatureSwitchCard(
                anchor: .fileSearchFileSearch,
                enableTitle: "Enable File Search",
                isEnabled: $settings.fileSearchEnabled,
                showsInLauncher: $settings.fileSearchShowInLauncher,
                showsIcon: true,
                showsHeader: false
            )

            FileSearchAccessSection()
            FileSearchIndexSection()
                .settingsEnabled(settings.fileSearchEnabled)
            FeatureCommandsCard(owner: .fileSearch, anchor: .fileSearchCommands)
                .settingsEnabled(settings.fileSearchEnabled)
            FileSearchScopesSection()
                .settingsEnabled(settings.fileSearchEnabled)
            FileSearchIgnoreSection()
                .settingsEnabled(settings.fileSearchEnabled)
        }
    }
}

private struct FileSearchAccessSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var granted = Permissions.hasFullDiskAccess()
    /// Nothing announces a grant made in System Settings, so the pane asks while it is open.
    private let refreshTimer = Timer.publish(every: 1, tolerance: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        DashboardSettingsCard(
            anchor: .fileSearchFullDiskAccess,
            footer: granted ? nil : "Enable szcast in Full Disk Access, then relaunch."
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.fileSearchFullDiskAccess, "Full Disk Access")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                if !granted {
                    Text("File Search can’t index without it.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }
            } control: {
                HStack(spacing: 10) {
                    DashboardStatusBadge(
                        text: granted ? String(localized: "Granted") : String(localized: "Required"),
                        style: granted ? .greenSoft : .amberSoft
                    )
                    if granted {
                        Button("Open…") { Permissions.openFullDiskAccessSettings() }
                            .buttonStyle(.brandSecondary(compact: true))
                            .help("Open Privacy & Security and select Full Disk Access.")
                    } else {
                        Button("Open Privacy Settings…") { Permissions.openFullDiskAccessSettings() }
                            .buttonStyle(.brandPrimary(compact: true))
                            .help("Open Privacy & Security and select Full Disk Access.")
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(refreshTimer) { _ in refresh() }
    }

    private func refresh() {
        let now = Permissions.hasFullDiskAccess()
        guard now != granted else { return }
        granted = now
        core.fileIndexer.refreshAccess()
    }
}

private struct FileSearchIndexSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    private var indexer: FileIndexer { core.fileIndexer }

    var body: some View {
        DashboardSettingsCard(anchor: .fileSearchIndex) {
            DashboardLabeledRow {
                SettingsRowTitle(.fileSearchIndex, "Indexed Items")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                summary
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Rebuild Index") { core.fileSearchCoordinator.rebuildIndex() }
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(!canRebuild)
                    .help("Crawls every scope again from scratch.")
            }
        }
    }

    private var canRebuild: Bool {
        switch indexer.status {
        case .ready, .failed: return true
        case .off, .needsAccess, .building: return false
        }
    }

    @ViewBuilder
    private var summary: some View {
        switch indexer.status {
        case .off:
            Text("Not indexed")
        case .needsAccess:
            Text("Waiting for Full Disk Access")
        case .building(let items):
            HStack(spacing: Theme.Spacing.xs) {
                ProgressView().controlSize(.mini)
                Text("Indexing… \(items.formatted()) items")
                    .monospacedDigit()
            }
        case .ready(let items, let builtAt):
            Text("\(items.formatted()) items · Built \(builtAt, format: .relative(presentation: .named))")
                .monospacedDigit()
        case .failed:
            Text("The last build failed")
        }
    }
}

private struct FileSearchScopesSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppSettings.self) private var settings
    @Environment(AppCore.self) private var core
    /// Recomputed only on change: a `fileExists` per row is too much per body render.
    @State private var missing: Set<String> = []

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var isDefault: Bool { settings.fileSearchScopes == FileSearchScope.defaultScopes }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard(
            anchor: .fileSearchSearchScopes,
            trailingText: "\(settings.fileSearchScopes.count)"
        ) {
            ForEach(Array(settings.fileSearchScopes.enumerated()), id: \.element) { index, scope in
                if index > 0 {
                    DashboardDivider()
                }
                SettingsScopeRow(
                    scope: title(for: scope),
                    path: FileSearchScope.expand(scope, homeDirectory: home).path,
                    isMissing: missing.contains(scope)
                ) {
                    settings.fileSearchScopes.removeAll { $0 == scope }
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.fileSearchSearchScopes, "Include hidden files")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $settings.fileSearchIncludesHiddenFiles)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                    .help("Files and folders whose names start with a dot, like ~/.config.")
            }

            DashboardDivider()

            HStack(spacing: 10) {
                Button("Add…", action: addScopes)
                    .buttonStyle(.brandSecondary(compact: true))
                    .help("Add a folder to index and search.")
                if !isDefault {
                    Button("Restore Defaults") {
                        settings.fileSearchScopes = FileSearchScope.defaultScopes
                    }
                    .buttonStyle(.brandTertiaryLink)
                }
            }
        }
        .onAppear(perform: refreshMissing)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            refreshMissing()
            core.fileIndexer.refreshAccess()
        }
        .onChange(of: settings.fileSearchScopes) { _, _ in refreshMissing() }
    }

    private func title(for scope: String) -> String {
        guard scope == "/" else { return scope }
        let name = try? URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey])
            .volumeLocalizedName
        return name ?? "Macintosh HD"
    }

    private func refreshMissing() {
        let fm = FileManager.default
        missing = Set(
            settings.fileSearchScopes.filter { scope in
                !fm.fileExists(atPath: FileSearchScope.expand(scope, homeDirectory: home).path)
            })
    }

    private func addScopes() {
        Task {
            guard let urls = await chooseFolders(message: String(localized: "Choose folders to index and search."))
            else { return }
            let scopes = FileSearchScope.normalize(
                settings.fileSearchScopes + urls.map(\.path), homeDirectory: home)
            if scopes == settings.fileSearchScopes {
                refreshMissing()
                core.fileSearchCoordinator.rebuildIndex()
            } else {
                settings.fileSearchScopes = scopes
            }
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
