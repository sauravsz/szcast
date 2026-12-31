import SwiftUI

struct AddWordSheet: View {
    @Binding var canonical: String
    @Binding var aliases: String
    @Binding var category: String
    let onCancel: () -> Void
    let onSave: () -> Void
    @FocusState private var focusedField: FocusField?

    private enum FocusField: Hashable {
        case canonical
        case aliases
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Word to Dictionary")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Canonical Word (e.g. AngularJS)", text: $canonical)
                .dashboardTextInput(isFocused: focusedField == .canonical)
                .focused($focusedField, equals: .canonical)
                .accessibilityLabel("Canonical Word (e.g. AngularJS)")

            TextField("Aliases comma-separated (e.g. angularge, ingiolarge)", text: $aliases)
                .dashboardTextInput(isFocused: focusedField == .aliases)
                .focused($focusedField, equals: .aliases)
                .accessibilityLabel("Aliases comma-separated (e.g. angularge, ingiolarge)")

            Picker("Category", selection: $category) {
                Text("General").tag("general")
                Text("Tech").tag("tech")
                Text("Brand").tag("brand")
                Text("Name").tag("name")
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Save", action: onSave)
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(canonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }
}

struct AddSnippetSheet: View {
    @Binding var keyword: String
    @Binding var expansion: String
    let onCancel: () -> Void
    let onSave: () -> Void
    @FocusState private var keywordFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Dictation Snippet")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            TextField("Spoken Keyword (e.g. my email)", text: $keyword)
                .dashboardTextInput(isFocused: keywordFocused)
                .focused($keywordFocused)
                .accessibilityLabel("Spoken Keyword (e.g. my email)")

            TextEditor(text: $expansion)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 100)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Save", action: onSave)
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 420)
    }
}

struct BlockedWordsSheet: View {
    let coordinator: DictationCoordinator
    @Binding var isPresented: Bool
    @Binding var searchQuery: String
    @Binding var unblockUndoToken: UnblockWordToken?
    @Binding var confirmClearBlockedWords: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = coordinator.dictionaryStore.blockedWords.filter { entry in
            guard !query.isEmpty else { return true }
            return entry.canonical.lowercased().contains(query)
                || entry.heard.lowercased().contains(query)
        }

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text("Blocked Words")
                    .dashboardFont(size: 18, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer()
                if !coordinator.dictionaryStore.blockedWords.isEmpty {
                    Button("Forget All") {
                        confirmClearBlockedWords = true
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }

            if let undo = unblockUndoToken {
                HStack(spacing: 8) {
                    Text("Unblocked “\(undo.entry.canonical)”")
                        .dashboardFont(size: 12, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    Spacer()
                    Button("Undo") {
                        _ = coordinator.dictionaryStore.restoreUnblockedWord(undo)
                        unblockUndoToken = nil
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            }

            TextField("Search blocked words…", text: $searchQuery)
                .dashboardTextInput(isFocused: searchFocused)
                .focused($searchFocused)
                .accessibilityLabel("Search blocked words…")

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Text(coordinator.dictionaryStore.blockedWords.isEmpty
                        ? "No blocked words yet."
                        : "No matching blocked words.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filtered) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.canonical)
                                        .dashboardFont(size: 13, weight: .medium)
                                        .foregroundStyle(DashboardPalette.ink)
                                    if !entry.heard.isEmpty {
                                        Text("When heard as: “\(entry.heard)”")
                                            .font(.caption)
                                            .foregroundStyle(DashboardPalette.muted)
                                    }
                                }
                                Spacer()
                                Button("Remove") {
                                    unblockUndoToken = coordinator.dictionaryStore.unblockWord(id: entry.id)
                                }
                                .buttonStyle(.brandSecondary(compact: true))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(DashboardPalette.surfaceSoft)
                            .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                        }
                    }
                }
                .frame(height: 220)
            }

            HStack {
                Spacer()
                Button("Done") { isPresented = false }
                    .buttonStyle(.brandPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Spacing.dialogInset)
        .background(DashboardPalette.surfaceCard)
        .frame(width: 460)
        .confirmationDialog(
            "Forget all blocked words?",
            isPresented: $confirmClearBlockedWords,
            titleVisibility: .visible
        ) {
            Button("Forget All", role: .destructive) {
                coordinator.dictionaryStore.clearBlockedWords()
                unblockUndoToken = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Previously blocked corrections may be learned again if you edit them.")
        }
    }
}
