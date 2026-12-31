import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension DictationSettingsView {
    // MARK: - Dictionary & Vocabulary Packs Section

    @ViewBuilder
    func dictionarySection(settings: AppSettings) -> some View {
        let manualWords = coordinator.dictionaryStore.words.filter { !$0.isAutoLearned }

        DashboardSettingsCard(
            title: "Your Words",
            trailingText: "\(manualWords.count)"
        ) {
            HStack(spacing: 8) {
                Button {
                    newWordCanonical = ""
                    newWordAliases = ""
                    newWordCategory = "general"
                    showingAddWordSheet = true
                } label: {
                    Label("Add word", systemImage: "plus")
                }
                .buttonStyle(.brandPrimary(compact: true))

                Button {
                    importPasteText = ""
                    showingImportSheet = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWords()
                } label: {
                    Label("Export JSON", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWordsPlainText()
                } label: {
                    Label("Export .txt", systemImage: "doc.plaintext")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button {
                    exportWordsCSV()
                } label: {
                    Label("Export .csv", systemImage: "tablecells")
                }
                .buttonStyle(.brandSecondary(compact: true))

                Spacer()
            }
        }

        DashboardSettingsCard(title: "Vocabulary Packs") {
            ForEach(Array(VocabularyPackType.allCases.enumerated()), id: \.element) { index, pack in
                if index > 0 {
                    DashboardDivider()
                }
                let isEnabled = coordinator.dictionaryStore.enabledPacks.contains(pack)
                DashboardLabeledRow {
                    HStack(spacing: 6) {
                        Text(pack.displayName)
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("· \(pack.fixesCount) fixes")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    Text("\(pack.blurb) e.g. \(pack.examples)")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { isEnabled },
                            set: { enabled in
                                if enabled {
                                    coordinator.dictionaryStore.enabledPacks.insert(pack)
                                } else {
                                    coordinator.dictionaryStore.enabledPacks.remove(pack)
                                }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                }
            }
        }

        if !manualWords.isEmpty {
            DashboardSettingsCard(
                title: "Custom Terms",
                trailingText: "\(manualWords.count)"
            ) {
                ForEach(Array(manualWords.enumerated()), id: \.element.id) { index, word in
                    if index > 0 {
                        DashboardDivider()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Theme.Spacing.xs) {
                                Text(word.canonical)
                                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                                DashboardStatusBadge(text: word.category, style: .neutral)
                            }
                            if !word.aliases.isEmpty {
                                Text("Aliases: \(word.aliases.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            coordinator.dictionaryStore.removeWord(id: word.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DashboardPalette.errorText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Delete \(word.canonical)"))
                    }
                }
            }
        }
    }

    // MARK: - Snippets Section

    @ViewBuilder
    func snippetsSection(settings: AppSettings) -> some View {
        DashboardSettingsCard(title: "Dictation Snippets") {
            HStack {
                Button {
                    newSnippetKeyword = ""
                    newSnippetExpansion = ""
                    showingAddSnippetSheet = true
                } label: {
                    Label("Add Snippet", systemImage: "plus")
                }
                .buttonStyle(.brandPrimary(compact: true))
                Spacer()
            }
        }

        if !snippets.isEmpty {
            DashboardSettingsCard(
                title: "Saved Snippets",
                trailingText: "\(snippets.count)"
            ) {
                ForEach(Array(snippets.enumerated()), id: \.element.id) { index, snippet in
                    if index > 0 {
                        DashboardDivider()
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.keyword)
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(snippet.expansion)
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.muted)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deleteSnippet(snippet.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DashboardPalette.errorText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Delete \(snippet.keyword)"))
                    }
                }
            }
        }
    }

    // MARK: - History Section

    @ViewBuilder
    func historySection(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard {
            DashboardSearchPill(
                "Search history…",
                text: $historySearchQuery,
                clearAccessibilityLabel: String(localized: "Clear history search")
            )

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Audio archive retention")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker("", selection: $bSettings.dictationAudioRetentionDays) {
                    Text("Text only (delete audio immediately)").tag(0)
                    Text("Keep audio for 7 days").tag(7)
                    Text("Keep audio for 14 days").tag(14)
                    Text("Keep audio for 30 days").tag(30)
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
        }

        let filteredItems = coordinator.historyStore.items

        if !filteredItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("History (\(filteredItems.count))")
                        .dashboardFont(size: 16, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer()
                    Button("Clear All", role: .destructive) {
                        coordinator.historyStore.clearAll()
                    }
                    .buttonStyle(.brandTertiaryLink)
                    .foregroundStyle(DashboardPalette.errorText)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            DashboardDivider()
                        }
                        let isRecovery = item.text.hasPrefix("[Dictation Recovery")
                        let hasAudio = coordinator.historyStore.audioURL(for: item) != nil
                        let isPlaying = coordinator.historyStore.playingItemID == item.id

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if isRecovery {
                                    DashboardStatusBadge(text: String(localized: "Recovery"), style: .amberSoft)
                                }
                                Text(item.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                                Text("· \(item.wordCount) words")
                                    .font(.caption2)
                                    .foregroundStyle(DashboardPalette.muted)
                                Spacer()

                                if hasAudio {
                                    Button {
                                        coordinator.historyStore.toggleAudioPlayback(for: item)
                                    } label: {
                                        Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle")
                                            .foregroundStyle(isPlaying ? DashboardPalette.rausch : DashboardPalette.muted)
                                    }
                                    .buttonStyle(.plain)
                                    .help(isPlaying ? "Stop audio" : "Play recording")
                                    .accessibilityLabel(
                                        isPlaying
                                            ? String(localized: "Stop audio")
                                            : String(localized: "Play recording")
                                    )

                                    if isRecovery {
                                        Button("Retry") {
                                            coordinator.retranscribeHistoryItem(item)
                                        }
                                        .buttonStyle(.brandPrimary(compact: true))
                                    } else {
                                        Menu {
                                            ForEach(DictationModel.allCases.filter { coordinator.models.isInstalled($0) }) { m in
                                                Button(m.title) {
                                                    coordinator.retranscribeHistoryItem(item, using: m)
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .foregroundStyle(DashboardPalette.muted)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                        .help("Re-transcribe with another model")
                                        .accessibilityLabel(String(localized: "Re-transcribe with another model"))
                                    }
                                }

                                Button {
                                    Paster.copyPlainText(item.text)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Copy to clipboard")
                                .accessibilityLabel(String(localized: "Copy to clipboard"))

                                Button {
                                    coordinator.pasteHistoryItem(item.text)
                                } label: {
                                    Image(systemName: "arrow.right.doc.on.clipboard")
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Paste into frontmost app")
                                .accessibilityLabel(String(localized: "Paste into frontmost app"))

                                Button(role: .destructive) {
                                    coordinator.historyStore.delete(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(DashboardPalette.errorText)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "Delete dictation"))
                            }
                            Text(item.text)
                                .dashboardFont(size: 13)
                                .foregroundStyle(DashboardPalette.ink)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                    if coordinator.historyStore.hasMoreItems {
                        DashboardDivider()
                        HStack {
                            Spacer()
                            Button("Load Older Dictations") {
                                coordinator.historyStore.loadMore()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            Spacer()
                        }
                    }
                }
                .dashboardSurfaceCard(padding: 16, alignment: .leading)
            }
        } else {
            DashboardSettingsCard {
                Text("No dictations recorded yet.")
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }

    // MARK: - Sheets

    var importWordsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Words")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextEditor(text: $importPasteText)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 140)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            HStack {
                Button("Open a File…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json, .plainText, .commaSeparatedText]
                    panel.allowsMultipleSelection = false
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        Task { @MainActor in
                            _ = try? coordinator.dictionaryStore.importFromFile(at: url)
                            showingImportSheet = false
                        }
                    }
                }
                .buttonStyle(.brandSecondary)
                Spacer()
                Button("Cancel") { showingImportSheet = false }
                    .buttonStyle(.brandSecondary)
                Button("Import") {
                    _ = coordinator.dictionaryStore.importFromText(importPasteText)
                    showingImportSheet = false
                }
                .buttonStyle(.brandPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(importPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 460)
    }

    private func exportWords() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "szcast Words.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToJSON(to: url)
            }
        }
    }

    private func exportWordsPlainText() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "szcast Hotwords.txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToPlainText(to: url)
            }
        }
    }

    private func exportWordsCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "szcast Words.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                try? coordinator.dictionaryStore.exportToCSV(to: url)
            }
        }
    }

    // MARK: - Snippet operations

    func addSnippet(keyword: String, expansion: String) {
        coordinator.dictionaryStore.addSnippet(keyword: keyword, expansion: expansion)
    }

    private func deleteSnippet(_ id: UUID) {
        coordinator.dictionaryStore.deleteSnippet(id)
    }

    // MARK: - Bindings & Helpers

    var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.dictationEnabled },
            set: { coordinator.setEnabled($0) })
    }

    var microphoneBinding: Binding<String> {
        Binding(
            get: { settings.dictationMicrophone ?? "" },
            set: { settings.dictationMicrophone = $0.isEmpty ? nil : $0 })
    }

    var otherAudioModeBinding: Binding<DictationOtherAudioMode> {
        Binding(
            get: {
                settings.dictationPauseMedia ? .pause : settings.dictationOtherAudioMode
            },
            set: { newMode in
                settings.dictationOtherAudioMode = newMode
                settings.dictationPauseMedia = false
            }
        )
    }
}
