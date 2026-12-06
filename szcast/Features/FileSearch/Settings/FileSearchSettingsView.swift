import Combine
import SwiftUI

struct FileSearchSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .fileSearch) {
            DashboardPageHeader(
                "File Search",
                subtitle: "Index folders privately on this Mac for instant file search."
            )

            DashboardFeatureSwitchCard(
                anchor: .fileSearchFileSearch,
                enableTitle: "Enable File Search",
                enableSubtitle: "Indexes your disk for instant results. Needs Full Disk Access.",
                isEnabled: $settings.fileSearchEnabled,
                showsInLauncher: $settings.fileSearchShowInLauncher,
                showsIcon: true,
                showsHeader: false,
                footer: """
                    Tip: type a space at the start of szcast's search — then your query — to jump \
                    straight to this screen. The space is a shortcut, not part of the search, and \
                    Escape returns you to the launcher. It works with File Search on regardless of \
                    the switch above: that switch only adds a Files section to ordinary results.
                    """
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
    private let refreshTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        DashboardSettingsCard(
            anchor: .fileSearchFullDiskAccess,
            footer: granted
                ? nil
                : """
                    File Search reads your disk directly to build a private index on this Mac. \
                    In System Settings › Privacy & Security › Full Disk Access, turn on \
                    szcast. If it isn’t listed, click + and choose szcast from \
                    Applications. If access still shows as required, quit and reopen szcast.
                    """
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.fileSearchFullDiskAccess, "Full Disk Access")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(granted ? "szcast can index every folder." : "File Search can’t index without it.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: 10) {
                    DashboardStatusBadge(
                        text: granted ? String(localized: "Granted") : String(localized: "Required"),
                        style: granted ? .greenSoft : .amberSoft
                    )
                    if granted {
                        Button("Open…") { Permissions.openFullDiskAccessSettings() }
                            .buttonStyle(.brandSecondary(compact: true))
                            .help("Opens Privacy & Security › Full Disk Access.")
                    } else {
                        Button("Open Privacy Settings…") { Permissions.openFullDiskAccessSettings() }
                            .buttonStyle(.brandPrimary(compact: true))
                            .help("Opens Privacy & Security › Full Disk Access.")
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
        DashboardSettingsCard(
            anchor: .fileSearchIndex,
            footer: """
                Built once, then kept current as files change. Indexing uses extra memory only \
                while it runs.
                """
        ) {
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
    @Environment(AppSettings.self) private var settings
    /// Recomputed only on change: a `fileExists` per row is too much per body render.
    @State private var missing: Set<String> = []

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var isDefault: Bool { settings.fileSearchScopes == FileSearchScope.defaultScopes }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard(
            anchor: .fileSearchSearchScopes,
            trailingText: "\(settings.fileSearchScopes.count)",
            footer: """
                Only these folders and their contents are indexed. Subfolders already included do not \
                need to be added separately.
                """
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
                Text("Files and folders whose names start with a dot, like ~/.config.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.fileSearchIncludesHiddenFiles)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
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
            settings.fileSearchScopes = FileSearchScope.normalize(
                settings.fileSearchScopes + urls.map(\.path), homeDirectory: home)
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
            trailingText: "\(patterns.count)",
            footer: """
                Matching folders are skipped while indexing. A name like node_modules or *.tmp \
                matches anywhere; a path like ~/Movies skips that folder.
                """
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
    NSApp.activate()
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
