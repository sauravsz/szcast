import AppKit
import SwiftUI

struct LibraryPipelineSegment: View {
    let eyebrow: String
    let value: String
    let meta: String
    let dotColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(eyebrow)
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text(value)
                    .dashboardFont(size: 13.5, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(meta)
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? DashboardPalette.surfaceSoft : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(eyebrow): \(value), \(meta)")
    }
}

struct LibraryRowContainer<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if isActive {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DashboardPalette.rausch)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isActive { return DashboardPalette.rauschSoft.opacity(0.45) }
        return isHovered ? DashboardPalette.surfaceSoft.opacity(0.7) : .clear
    }
}

struct CloudVoiceSetupPanel: View {
    @Environment(AppSettings.self) private var settings
    let target: CloudVoiceProviderTarget
    let hasBYOKGroqKey: Bool
    let onActivate: () -> Void
    let onClose: () -> Void

    private var title: LocalizedStringResource {
        switch target {
        case .groq: "Groq Speech API"
        case .deepgram: "Deepgram Speech API"
        }
    }

    private var hasKey: Bool {
        switch target {
        case .groq:
            return !settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasBYOKGroqKey
        case .deepgram:
            return !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var consoleURL: URL? {
        switch target {
        case .groq: URL(string: "https://console.groq.com/keys")
        case .deepgram: URL(string: "https://console.deepgram.com/")
        }
    }

    var body: some View {
        @Bindable var bSettings = settings
        VStack(spacing: 0) {
            SettingsEditorHeader(title: title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)

            DashboardDivider()

            VStack(alignment: .leading, spacing: 14) {
                DashboardSettingsCard {
                    if target == .deepgram {
                        SettingsEditorField("Model") {
                            Picker("Deepgram model", selection: $bSettings.dictationDeepgramModel) {
                                Text("nova-3").tag("nova-3")
                                Text("nova-3-medical").tag("nova-3-medical")
                                Text("nova-2").tag("nova-2")
                                Text("whisper-large").tag("whisper-large")
                            }
                            .labelsHidden()
                        }
                        DashboardDivider()
                    }

                    SettingsEditorField("API Key") {
                        RevealableSecureField(
                            title: String(localized: "API Key"),
                            text: target == .groq ? $bSettings.groqAPIKey : $bSettings.deepgramAPIKey,
                            prompt: Text(target == .groq ? "gsk_..." : "Deepgram API key")
                        )
                        .settingsEditorTextField()
                    }

                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasKey ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                            .frame(width: 6, height: 6)
                        if target == .groq,
                           settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           hasBYOKGroqKey
                        {
                            Text("Using BYOK Groq key")
                                .dashboardFont(size: 11, weight: .medium)
                                .foregroundStyle(DashboardPalette.liveGreen)
                        } else {
                            Text(hasKey ? "API key ready" : "Enter an API key to use this provider")
                                .dashboardFont(size: 11)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        if let consoleURL {
                            Button {
                                NSWorkspace.shared.open(consoleURL)
                            } label: {
                                Label("Get API Key", systemImage: "arrow.up.right")
                                    .dashboardFont(size: 11, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            DashboardDivider()

            HStack(spacing: Theme.Spacing.md) {
                Button("Done", action: onClose)
                    .buttonStyle(.brandSecondary(fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Use Provider", action: onActivate)
                    .buttonStyle(.brandPrimary(fillsWidth: true))
                    .disabled(!hasKey)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 460)
        .settingsEditorPanelSurface()
    }
}

struct BYOKModelNameEditorPanel: View {
    let connection: AIConnection
    let modelID: String
    let onSave: (String) -> Void
    let onEditConnection: () -> Void
    let onCancel: () -> Void

    @State private var displayName: String

    init(
        connection: AIConnection,
        modelID: String,
        onSave: @escaping (String) -> Void,
        onEditConnection: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.connection = connection
        self.modelID = modelID
        self.onSave = onSave
        self.onEditConnection = onEditConnection
        self.onCancel = onCancel
        let current = connection.modelDisplayNames?[modelID] ?? ""
        _displayName = State(initialValue: current)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsEditorHeader(title: "Edit Model Name")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)

            DashboardDivider()

            VStack(alignment: .leading, spacing: 14) {
                DashboardSettingsCard {
                    SettingsEditorField("Display Name") {
                        TextField("Display Name", text: $displayName, prompt: Text(modelID))
                            .settingsEditorTextField()
                    }

                    DashboardDivider()

                    SettingsEditorField("Model ID") {
                        Text(verbatim: modelID)
                            .font(.callout.monospaced())
                            .foregroundStyle(DashboardPalette.muted)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    DashboardDivider()

                    HStack {
                        Button("Reset Name") {
                            displayName = ""
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        Button("Edit Connection…", action: onEditConnection)
                            .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            DashboardDivider()

            HStack(spacing: Theme.Spacing.md) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary(fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(displayName) }
                    .buttonStyle(.brandPrimary(fillsWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 480)
        .settingsEditorPanelSurface()
    }
}
