import AppKit
import Darwin
import SwiftUI

struct WordAtlasSection: View {
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings

    @Binding var showingBlockedWordsSheet: Bool
    @Binding var blockedSearchQuery: String
    @Binding var unblockUndoToken: UnblockWordToken?
    @Binding var hasScreenRecordingAccess: Bool

    @State private var repoSearchQuery = ""
    @State private var autoLearnedSearchQuery = ""
    @State private var repositoryDisplayLimit = 100
    @FocusState private var focusedField: FocusField?

    private enum FocusField: Hashable {
        case autoLearnedSearch
        case repoSearch
    }

    private var autoLearnedWords: [CustomWord] {
        coordinator.dictionaryStore.words.filter(\.isAutoLearned)
    }

    private var filteredAutoLearnedWords: [CustomWord] {
        let query = autoLearnedSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return autoLearnedWords }
        return autoLearnedWords.filter { word in
            word.canonical.lowercased().contains(query)
                || word.aliases.contains { $0.lowercased().contains(query) }
        }
    }

    private var matchingRepositoryEntries: [DictationWordEntry] {
        let query = repoSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source = coordinator.wordRepository.entries
        guard !query.isEmpty else { return source }
        return source.filter {
            $0.id.contains(query) || $0.aliases.contains { $0.lowercased().contains(query) }
        }
    }

    var body: some View {
        @Bindable var bSettings = settings

        contextCard(settings: settings, bSettings: $bSettings)
        learnFromCard(settings: settings, bSettings: $bSettings)
        autoLearnedCard
        WordRepositoryFoldersCard(settings: settings, coordinator: coordinator)
        wordRepositoryCard(settings: settings)
    }

    @ViewBuilder
    private func contextCard(settings: AppSettings, bSettings: Bindable<AppSettings>) -> some View {
        DashboardSettingsCard(title: "Context Intelligence") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Share spelling hints")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                Text("External services receive selected vocabulary.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("Share spelling hints", isOn: bSettings.dictationShareVocabulary)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
        }
    }

    @ViewBuilder
    private func learnFromCard(settings: AppSettings, bSettings: Bindable<AppSettings>) -> some View {
        DashboardSettingsCard(title: "Learn From…") {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Self-Learning Dictionary")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: bSettings.dictationAutoLearnDictionary)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Screen context awareness")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Skips KeeSZ & password fields.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: bSettings.dictationScreenContextEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationScreenContextEnabled {
                DashboardDivider()

                DashboardLabeledRow {
                    HStack(spacing: 6) {
                        SettingsRowTitle(.dictationOutput, "Screen OCR fallback")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        if settings.dictationScreenOCREnabled {
                            DashboardStatusBadge(
                                text: hasScreenRecordingAccess ? "Ready" : "Permission needed",
                                style: hasScreenRecordingAccess ? .neutral : .rauschSoft
                            )
                        }
                    }
                } control: {
                    HStack(spacing: 8) {
                        if settings.dictationScreenOCREnabled && !hasScreenRecordingAccess {
                            Button("Allow Access") {
                                if !Permissions.requestScreenRecordingAccess() {
                                    Permissions.openScreenRecordingSettings()
                                }
                                hasScreenRecordingAccess = Permissions.hasScreenRecordingAccess()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                        Toggle("", isOn: bSettings.dictationScreenOCREnabled)
                            .labelsHidden()
                            .accessibilityLabel(String(localized: "Screen OCR fallback"))
                            .toggleStyle(.switch)
                            .tint(DashboardPalette.switchTint)
                    }
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Mac word repository")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: bSettings.dictationMacWordRepoEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
            .onChange(of: settings.dictationMacWordRepoEnabled) { _, enabled in
                coordinator.wordRepository.isEnabled = enabled
                if enabled, let provider = coordinator.macVocabularySourceProvider {
                    coordinator.wordRepository.refreshIfNeeded(minimumInterval: 0, sourceProvider: provider)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Blocked words")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                HStack(spacing: 8) {
                    if !coordinator.dictionaryStore.blockedWords.isEmpty {
                        Text("\(coordinator.dictionaryStore.blockedWords.count)")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                            .monospacedDigit()
                    }
                    Button("Manage…") {
                        blockedSearchQuery = ""
                        unblockUndoToken = nil
                        showingBlockedWordsSheet = true
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    private var autoLearnedCard: some View {
        let learned = autoLearnedWords
        let filtered = filteredAutoLearnedWords

        return DashboardSettingsCard(
            title: "Auto-Learned Words",
            trailingText: "\(learned.count)"
        ) {
            if learned.isEmpty {
                Text("No auto-learned words yet. Edit a pasted dictation and szcast will learn it here.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } else {
                HStack(spacing: 8) {
                    Button(role: .destructive) {
                        coordinator.dictionaryStore.clearAutoLearned()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .buttonStyle(.brandSecondary(compact: true))

                    Spacer()
                }

                if learned.count > 6 {
                    TextField("Filter auto-learned words…", text: $autoLearnedSearchQuery)
                        .accessibilityLabel("Filter auto-learned words…")
                        .dashboardTextInput(isFocused: focusedField == .autoLearnedSearch)
                        .focused($focusedField, equals: .autoLearnedSearch)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, word in
                            if index > 0 {
                                DashboardDivider()
                            }
                            AutoLearnedWordRowView(
                                word: word,
                                titleFontSize: settings.settingsRowTitleFontSize,
                                onPromote: {
                                    coordinator.dictionaryStore.promoteAutoLearnedWord(id: word.id)
                                },
                                onBlock: {
                                    if word.aliases.isEmpty {
                                        coordinator.dictionaryStore.blockWord(
                                            heard: "",
                                            canonical: word.canonical
                                        )
                                    } else {
                                        for alias in word.aliases {
                                            coordinator.dictionaryStore.blockWord(
                                                heard: alias,
                                                canonical: word.canonical
                                            )
                                        }
                                    }
                                },
                                onDelete: {
                                    coordinator.dictionaryStore.removeWord(id: word.id)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: learned.count > 5 ? 240 : nil)
            }
        }
    }

    @ViewBuilder
    private func wordRepositoryCard(settings: AppSettings) -> some View {
        let matchingEntries = matchingRepositoryEntries
        let totalMatches = matchingEntries.count
        let filteredEntries = Array(matchingEntries.prefix(repositoryDisplayLimit))

        DashboardSettingsCard(
            title: "Word Repository",
            trailingText: "\(coordinator.wordRepository.entries.count)"
        ) {
            if coordinator.wordRepository.storageUnavailable {
                Text("Word storage is unavailable. Changes may not be saved. Automatic scans are paused.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.rausch)
            } else if coordinator.wordRepository.savingDecision {
                Text("Saving changes…")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
            HStack(spacing: 8) {
                Button {
                    if let provider = coordinator.macVocabularySourceProvider {
                        coordinator.wordRepository.refreshNow(resumeAfterClear: true, sourceProvider: provider)
                    }
                } label: {
                    Label(
                        coordinator.wordRepository.isRefreshing ? "Refreshing…" : "Refresh Index",
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.brandSecondary(compact: true))
                .disabled(coordinator.wordRepository.isRefreshing || !settings.dictationMacWordRepoEnabled
                          || coordinator.wordRepository.savingDecision || coordinator.wordRepository.storageUnavailable)

                if !coordinator.wordRepository.entries.isEmpty {
                    Button(role: .destructive) {
                        coordinator.wordRepository.clear()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(coordinator.wordRepository.savingDecision || coordinator.wordRepository.storageUnavailable)
                }

                Spacer()

                if let updatedAt = coordinator.wordRepository.lastRefreshedAt {
                    Text(updatedAt, style: .relative)
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }

            if !coordinator.wordRepository.entries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if coordinator.wordRepository.focusedCount > 0 {
                            DashboardStatusBadge(
                                text: String(localized: "Focused \(coordinator.wordRepository.focusedCount)"),
                                style: .rauschSoft
                            )
                        }
                        ForEach(DictationWordSource.allCases, id: \.self) { src in
                            let count = coordinator.wordRepository.count(for: src)
                            if count > 0 {
                                DashboardStatusBadge(text: "\(src.displayTitle) \(count)", style: .neutral)
                            }
                        }
                    }
                }

                TextField("Filter discovered words…", text: $repoSearchQuery)
                    .dashboardTextInput(isFocused: focusedField == .repoSearch)
                    .focused($focusedField, equals: .repoSearch)
                    .accessibilityLabel("Filter discovered words…")
                    .onChange(of: repoSearchQuery) { _, _ in
                        repositoryDisplayLimit = 100
                    }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 {
                                DashboardDivider()
                            }
                            WordRepositoryRowView(
                                entry: entry,
                                titleFontSize: settings.settingsRowTitleFontSize,
                                onPromote: {
                                    coordinator.wordRepository.promoteEntry(entry, to: coordinator.dictionaryStore)
                                },
                                onDelete: {
                                    coordinator.wordRepository.removeEntry(id: entry.id)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 240)

                if totalMatches > filteredEntries.count {
                    HStack(spacing: 8) {
                        Text("\(filteredEntries.count) of \(totalMatches)")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .monospacedDigit()

                        Spacer()

                        Button("Show More") {
                            repositoryDisplayLimit += 200
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Show All") {
                            repositoryDisplayLimit = max(100, totalMatches)
                        }
                        .buttonStyle(.brandTertiaryLink)
                    }
                }
            } else {
                Text("No repository words captured yet.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }
}

private struct AutoLearnedWordRowView: View {
    let word: CustomWord
    let titleFontSize: CGFloat
    let onPromote: () -> Void
    let onBlock: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(word.canonical)
                        .dashboardFont(size: titleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(DashboardPalette.rausch)
                    DashboardStatusBadge(text: word.category, style: .neutral)
                }
                if !word.aliases.isEmpty {
                    Text("Aliases: \(word.aliases.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
            Spacer()
            HStack(spacing: 10) {
                DashboardCircleIconButton(
                    systemImage: "plus",
                    helpText: "Promote “\(word.canonical)” to Custom Terms",
                    action: onPromote
                )
                Button(action: onBlock) {
                    Image(systemName: "hand.raised")
                        .foregroundStyle(DashboardPalette.muted)
                }
                .buttonStyle(.plain)
                .help("Block auto-learned correction")
                .accessibilityLabel("Block auto-learned word “\(word.canonical)”")
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .foregroundStyle(DashboardPalette.errorText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct WordRepositoryRowView: View {
    let entry: DictationWordEntry
    let titleFontSize: CGFloat
    let onPromote: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(entry.canonical)
                        .dashboardFont(size: titleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    if entry.isFocused {
                        DashboardStatusBadge(text: String(localized: "Focused"), style: .rauschSoft)
                    }
                    ForEach(entry.sources.sorted { $0.rawValue < $1.rawValue }.prefix(2), id: \.self) { src in
                        DashboardStatusBadge(text: src.displayTitle, style: .neutral)
                    }
                    if entry.confirmationCount > 0 || entry.editLearnCount > 0 {
                        Text("· \(entry.confirmationCount + entry.editLearnCount)×")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .monospacedDigit()
                    }
                }
                if !entry.aliases.isEmpty {
                    Text("Fixes: \(entry.aliases.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            DashboardCircleIconButton(
                systemImage: "plus",
                helpText: "Promote “\(entry.canonical)” to Custom Terms",
                action: onPromote
            )
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(DashboardPalette.errorText)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

private struct WordRepositoryFoldersCard: View {
    let settings: AppSettings
    let coordinator: DictationCoordinator

    @State private var missingPaths: Set<String> = []
    @State private var missingMarkdownPaths: Set<String> = []
    @State private var directVaultIssue: String?
    @State private var directVaultHasObsidianMarker = false
    @State private var directVaultError: String?
    @State private var refreshDebounceTask: Task<Void, Never>?

    private var focusedCount: Int {
        settings.dictationWordRepoFolders.count { $0.mode == .focus }
    }

    var body: some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(
            title: "Folder Focus",
            trailingText: settings.dictationWordRepoFolders.isEmpty
                ? nil : "\(settings.dictationWordRepoFolders.count)"
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Automatic Mac scan")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $bSettings.dictationWordRepoAutoScan)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Priority folders")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                if focusedCount > 0 {
                    DashboardStatusBadge(
                        text: String(localized: "Focused \(focusedCount)"),
                        style: .rauschSoft
                    )
                }
            }

            if !settings.dictationWordRepoFolders.isEmpty {
                ForEach(settings.dictationWordRepoFolders) { scope in
                    DashboardDivider()
                    WordRepositoryFolderRowView(
                        scope: scope,
                        expandedPath: DictationWordRepoFolderScope.expand(scope.path).path,
                        isMissing: missingPaths.contains(scope.path),
                        titleFontSize: settings.settingsRowTitleFontSize,
                        onModeChange: { newMode in
                            updateMode(for: scope.path, mode: newMode)
                        },
                        onRemove: {
                            settings.dictationWordRepoFolders.removeAll { $0.path == scope.path }
                        }
                    )
                }
            } else {
                Text(
                    settings.dictationWordRepoAutoScan
                        ? "No specific folders selected. Automatic scan covers your whole Mac."
                        : "Automatic scan is off. Add folders below to index their folder and file names."
                )
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            }

            DashboardDivider()

            HStack(spacing: 10) {
                Button("Add Folder…", action: addFolders)
                    .buttonStyle(.brandSecondary(compact: true))
                    .help("Choose folders to include or focus on most in the Mac word repository.")

                if !settings.dictationWordRepoFolders.isEmpty {
                    Button("Clear Folders") {
                        settings.dictationWordRepoFolders = []
                    }
                    .buttonStyle(.brandTertiaryLink)
                }

                Spacer()
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Learn from Markdown files")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $bSettings.dictationWordRepoMarkdownEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            if settings.dictationWordRepoMarkdownEnabled {
                DashboardDivider()

                DashboardLabeledRow {
                    Text("Include Obsidian mirror")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Uses the sanitized AIOS copy only.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("Include Obsidian mirror", isOn: $bSettings.dictationWordRepoIncludeObsidianVaults)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    HStack(spacing: 6) {
                        SettingsRowTitle(.dictationOutput, "Direct Obsidian vault (read-only)")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        if directVaultHasObsidianMarker {
                            DashboardStatusBadge(text: String(localized: "Obsidian vault"), style: .neutral)
                        }
                    }
                    Text("Read-only. Skips .obsidian/, dotfiles, symlinks, credentials, and large or binary files.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    HStack(spacing: 8) {
                        Button("Choose Vault…", action: chooseDirectObsidianVault)
                            .buttonStyle(.brandSecondary(compact: true))
                        if settings.dictationWordRepoDirectObsidianVaultPath != nil {
                            Button("Remove") {
                                settings.dictationWordRepoDirectObsidianVaultPath = nil
                                directVaultError = nil
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                    }
                }

                if let vaultPath = settings.dictationWordRepoDirectObsidianVaultPath {
                    SettingsScopeRow(
                        scope: vaultPath,
                        path: DictationWordRepoFolderScope.expand(vaultPath).path,
                        isMissing: directVaultIssue != nil
                    ) {
                        settings.dictationWordRepoDirectObsidianVaultPath = nil
                        directVaultError = nil
                    }
                    if let directVaultIssue {
                        Text(directVaultIssue)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.rawAmber)
                    }
                } else {
                    Text("Not selected")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                if let directVaultError {
                    Text(directVaultError)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.errorText)
                }

                if !settings.dictationWordRepoMarkdownFolders.isEmpty {
                    ForEach(settings.dictationWordRepoMarkdownFolders, id: \.self) { mdPath in
                        DashboardDivider()
                        SettingsScopeRow(
                            scope: mdPath,
                            path: DictationWordRepoFolderScope.expand(mdPath).path,
                            isMissing: missingMarkdownPaths.contains(mdPath)
                        ) {
                            settings.dictationWordRepoMarkdownFolders.removeAll { $0 == mdPath }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("Add Markdown Folder…", action: addMarkdownFolders)
                        .buttonStyle(.brandSecondary(compact: true))
                        .help("Choose a Markdown folder inside AIOS.")

                    if !settings.dictationWordRepoMarkdownFolders.isEmpty {
                        Button("Clear") {
                            settings.dictationWordRepoMarkdownFolders = []
                        }
                        .buttonStyle(.brandTertiaryLink)
                    }

                    Spacer()
                }
            }
        }
        .settingsEnabled(settings.dictationMacWordRepoEnabled)
        .onAppear {
            refreshMissing()
        }
        .onDisappear {
            refreshDebounceTask?.cancel()
            refreshDebounceTask = nil
        }
        .onChange(of: settings.dictationWordRepoFolders) { _, _ in
            refreshMissing()
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoAutoScan) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoMarkdownEnabled) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoIncludeObsidianVaults) { _, _ in
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoMarkdownFolders) { _, _ in
            refreshMissing()
            scheduleRepositoryRefresh()
        }
        .onChange(of: settings.dictationWordRepoDirectObsidianVaultPath) { _, _ in
            refreshMissing()
            scheduleRepositoryRefresh()
        }
    }

    private func refreshMissing() {
        let fm = FileManager.default
        missingPaths = Set(
            settings.dictationWordRepoFolders
                .map(\.path)
                .filter { !fm.fileExists(atPath: DictationWordRepoFolderScope.expand($0).path) }
        )
        let workspace = fm.homeDirectoryForCurrentUser.appending(path: "AIOS", directoryHint: .isDirectory)
        missingMarkdownPaths = Set(settings.dictationWordRepoMarkdownFolders.filter {
            let url = DictationWordRepoFolderScope.expand($0)
            return !DictationWordRepoFolderScope.allowsMarkdown(url, in: workspace, includeMirror: true)
                || url.resolvingSymlinksInPath().standardizedFileURL.path != url.path
                || !fm.fileExists(atPath: url.path)
        })
        if let rawVault = settings.dictationWordRepoDirectObsidianVaultPath, !rawVault.isEmpty {
            let vaultURL = DictationWordRepoFolderScope.expand(rawVault)
            let issue = directVaultValidationIssue(for: vaultURL)
            directVaultIssue = issue
            directVaultHasObsidianMarker = issue == nil
                && DictationWordRepoFolderScope.hasObsidianMarker(at: vaultURL)
        } else {
            directVaultIssue = nil
            directVaultHasObsidianMarker = false
        }
    }

    private func directVaultValidationIssue(for url: URL) -> String? {
        let std = url.standardizedFileURL
        let resolved = std.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == std.path else {
            return String(localized: "Symlinked folders cannot be used as a direct vault.")
        }
        var st = stat()
        guard Darwin.lstat(std.path, &st) == 0 else {
            return String(localized: "This folder no longer exists.")
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            return String(localized: "Choose a folder, not a file.")
        }
        let name = std.lastPathComponent
        if DictationWordRepoFolderScope.isHiddenComponent(name) {
            return String(localized: "Hidden folders cannot be used as a direct vault.")
        }
        if DictationWordRepoFolderScope.isSensitiveFileName(name)
            || DictationVocabularyExtractor.isSensitiveTextOrPath(std.path)
        {
            return String(localized: "Sensitive folders cannot be used as a direct vault.")
        }
        if DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(name) {
            return String(localized: "This folder is excluded from indexing.")
        }
        let workspace = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "AIOS", directoryHint: .isDirectory)
            .standardizedFileURL
        let stdLower = std.path.lowercased()
        let blockedAIOSPaths = [
            "transcripts",
            "AIOS — 2. Areas/All Documents",
            "AIOS — 2. Areas/Holding Tax",
            "AIOS — 2. Areas/CV"
        ].map { workspace.appending(path: $0, directoryHint: .isDirectory).standardizedFileURL.path.lowercased() }
        if blockedAIOSPaths.contains(where: { stdLower == $0 || stdLower.hasPrefix($0 + "/") }) {
            return String(localized: "This folder is excluded from indexing.")
        }
        guard DictationWordRepoFolderScope.allowsDirectVaultRoot(std) else {
            return String(localized: "This folder cannot be indexed in read-only mode.")
        }
        guard Darwin.access(std.path, R_OK | X_OK) == 0 else {
            return String(localized: "This folder is not readable.")
        }
        return nil
    }

    private func chooseDirectObsidianVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = String(localized: "Choose Vault")
        panel.message = String(localized: "Choose an Obsidian vault folder to index in read-only mode.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let std = url.standardizedFileURL
            Task { @MainActor in
                if let issue = directVaultValidationIssue(for: std) {
                    directVaultError = issue
                    NSSound.beep()
                    return
                }
                directVaultError = nil
                settings.dictationWordRepoDirectObsidianVaultPath = DictationWordRepoFolderScope.abbreviate(std.path)
            }
        }
    }

    private func addMarkdownFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        let workspace = FileManager.default.homeDirectoryForCurrentUser.appending(path: "AIOS", directoryHint: .isDirectory)
        panel.directoryURL = workspace
        panel.message = String(localized: "Choose a Markdown folder inside AIOS.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let paths = panel.urls.filter {
                DictationWordRepoFolderScope.allowsMarkdown($0, in: workspace, includeMirror: true)
                    && $0.standardizedFileURL.path == $0.resolvingSymlinksInPath().standardizedFileURL.path
            }.map(\.path)
            guard paths.count == panel.urls.count else { NSSound.beep(); return }
            Task { @MainActor in
                settings.dictationWordRepoMarkdownFolders = DictationWordRepoFolderScope.normalizePaths(
                    settings.dictationWordRepoMarkdownFolders + paths
                )
            }
        }
    }

    private func updateMode(for path: String, mode: DictationWordFolderFocus) {
        var updated = settings.dictationWordRepoFolders
        guard let idx = updated.firstIndex(where: { $0.path == path }) else { return }
        updated[idx].mode = mode
        settings.dictationWordRepoFolders = updated
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose folders to include or focus on most in your Word Repository.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                let defaultMode: DictationWordFolderFocus = settings.dictationWordRepoAutoScan ? .focus : .include
                let additions = urls.map {
                    DictationWordRepoFolderScope(
                        path: DictationWordRepoFolderScope.abbreviate($0.path),
                        mode: defaultMode
                    )
                }
                settings.dictationWordRepoFolders = DictationWordRepoFolderScope.normalized(
                    settings.dictationWordRepoFolders + additions
                )
            }
        }
    }

    private func scheduleRepositoryRefresh() {
        guard settings.dictationMacWordRepoEnabled,
              let provider = coordinator.macVocabularySourceProvider else { return }
        refreshDebounceTask?.cancel()
        refreshDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            coordinator.wordRepository.refreshNow(sourceProvider: provider)
        }
    }
}

private struct WordRepositoryFolderRowView: View {
    let scope: DictationWordRepoFolderScope
    let expandedPath: String
    let isMissing: Bool
    let titleFontSize: CGFloat
    let onModeChange: (DictationWordFolderFocus) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(forFile: expandedPath))
                .resizable()
                .renderingMode(.original)
                .interpolation(.high)
                .id(IconCache.style.generation)
                .frame(width: SettingsListMetrics.iconSize - 2, height: SettingsListMetrics.iconSize - 1)
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                .accessibilityHidden(true)

            Text(scope.path)
                .dashboardFont(size: titleFontSize, weight: .medium)
                .foregroundStyle(isMissing ? DashboardPalette.muted : DashboardPalette.ink)
                .lineLimit(1)
                .truncationMode(.middle)

            if isMissing {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DashboardPalette.rawAmber)
                    .help("This folder no longer exists.")
            }

            Spacer(minLength: 8)

            Picker(
                "",
                selection: Binding(
                    get: { scope.mode },
                    set: { onModeChange($0) }
                )
            ) {
                Text("Include").tag(DictationWordFolderFocus.include)
                Text("Focus Most").tag(DictationWordFolderFocus.focus)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(minWidth: 176)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(scope.path)")
        }
        .padding(.vertical, 2)
    }
}
