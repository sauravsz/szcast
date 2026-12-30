import AppKit
import SwiftUI

struct SystemsReaderFormView: View {
    @Bindable var draft: SystemsReaderDraft
    let service: SystemsReaderService

    @Environment(PaletteState.self) private var palette
    @Environment(\.metrics) private var metrics
    @State private var focusedField: SystemsReaderDraft.Field?
    @State private var urlSelection: TextSelection?

    var body: some View {
        ScrollView {
            VStack(spacing: metrics.spacing.xxl) {
                if !service.hasAPIKey {
                    FormRow("API Key", alignment: .top) { apiKeySection }
                }

                FormRow("URL(s)", alignment: .top) { urlsEditor }
                FormRow("Save To") { locationPicker }
                FormRow("Tags") { tagsField }
                FormRow("Note", alignment: .top) { noteField }

                if draft.isSubmitting {
                    FormRow {
                        HStack(spacing: metrics.spacing.sm) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Saving to Systems Reader…")
                                .font(metrics.typography.rowTrailing)
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }

                if let errorMessage = draft.errorMessage {
                    FormRow {
                        Text(errorMessage)
                            .font(metrics.typography.rowTrailing)
                            .foregroundStyle(DashboardPalette.rawAmber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(metrics.typography.rowTitle)
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, metrics.spacing.xxxl * 2)
            .padding(.vertical, metrics.spacing.md)
        }
        .scrollClipDisabled()
        .edgeDissolve()
        .focusEffectDisabled()
        .task(id: palette.focusToken) {
            palette.noteEditingField(true)
            await Task.yield()
            guard !Task.isCancelled else { return }
            focusedField = service.hasAPIKey ? draft.focusedField : .apiKey
        }
        .onChange(of: draft.focusedField) { _, field in focusedField = field }
        .onChange(of: focusedField) { _, field in
            if let field, !palette.menuOpen { draft.focusedField = field }
        }
        .onChange(of: palette.menuOpen) { wasOpen, isOpen in
            if wasOpen, !isOpen {
                focusedField = service.hasAPIKey ? draft.focusedField : (draft.focusedField ?? .apiKey)
            }
        }
        .onDisappear {
            palette.noteEditingField(false)
            if !draft.isSubmitting {
                service.activeDraft = nil
            }
        }
    }

    private var urlsEditor: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                FormTextArea(
                    text: $draft.urlsText,
                    selection: $urlSelection,
                    focused: focusBinding(.urls),
                    minimumHeight: metrics.size.textAreaUnit * 2 + metrics.spacing.xl,
                    label: String(localized: "Article or YouTube URLs"),
                    isCode: true,
                    allowsLineBreaks: true,
                    moveFocus: { service.activeDraft?.advanceFocus(backwards: $0, needsAPIKey: !service.hasAPIKey) }
                )
            }
            .padding(.vertical, metrics.spacing.xs)
            .formFieldChrome(focused: focusedField == .urls)

            sourceMetadataFooter
        }
    }

    @ViewBuilder
    private var sourceMetadataFooter: some View {
        let count = draft.parsedURLs.count
        HStack(spacing: metrics.spacing.md) {
            if let badge = draft.detectedSource.badgeLabel {
                Label {
                    Text(badge)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } icon: {
                    SymbolImage(name: draft.detectedSource.systemImage, size: metrics.size.menuIcon)
                }
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(Theme.Colors.textSecondary)
            } else {
                Text("Paste one or more http(s) URLs, separated by lines.")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }
            Spacer()
            if count > 1 {
                Text("\(count) links")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.accent)
            }
        }
    }

    private var locationPicker: some View {
        HStack {
            SteadySegmentedPicker(
                title: String(localized: "Save Location"),
                options: SystemsReaderSaveLocation.allCases.map {
                    SteadySegmentedPicker.Option(value: $0, title: $0.title)
                },
                selection: $draft.location
            )
            Spacer()
        }
    }

    private var tagsField: some View {
        FormTextInput(
            text: $draft.tagsText,
            focused: focusBinding(.tags),
            placeholder: String(localized: "reading, systems, essays (comma-separated)"),
            label: String(localized: "Tags"),
            moveFocus: { draft.advanceFocus(backwards: $0, needsAPIKey: !service.hasAPIKey) }
        )
        .frame(height: metrics.size.dialogButtonHeight)
        .formFieldChrome(focused: focusedField == .tags)
    }

    private var noteField: some View {
        FormTextInput(
            text: $draft.noteText,
            focused: focusBinding(.note),
            placeholder: String(localized: "Optional note or quick thought"),
            label: String(localized: "Note"),
            moveFocus: { draft.advanceFocus(backwards: $0, needsAPIKey: !service.hasAPIKey) }
        )
        .frame(height: metrics.size.dialogButtonHeight)
        .formFieldChrome(focused: focusedField == .note)
    }

    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            FormTextInput(
                text: $draft.apiKeyInput,
                focused: focusBinding(.apiKey),
                placeholder: String(localized: "sr_live_... (copied from Systems Reader Account)"),
                label: String(localized: "Systems Reader API Key"),
                moveFocus: { draft.advanceFocus(backwards: $0, needsAPIKey: !service.hasAPIKey) }
            )
            .frame(height: metrics.size.dialogButtonHeight)
            .formFieldChrome(focused: focusedField == .apiKey)

            Text("Saved once in macOS Keychain for future quick-saves.")
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(Theme.Colors.textTertiary)
        }
    }

    private func focusBinding(_ field: SystemsReaderDraft.Field) -> Binding<Bool> {
        Binding(
            get: { focusedField == field },
            set: { value in
                if value { focusedField = field } else if focusedField == field { focusedField = nil }
            }
        )
    }
}
