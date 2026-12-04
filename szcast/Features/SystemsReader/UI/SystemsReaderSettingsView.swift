import AppKit
import SwiftUI

struct SystemsReaderSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppCore.self) private var core

    @State private var apiKeyInput = ""
    @State private var gistlyKeyInput = ""
    @State private var baseURLInput = ""
    @State private var statusMessage: String?
    @State private var isTesting = false
    @State private var isSyncingTranscripts = false
    @FocusState private var focusedField: FocusField?

    private enum FocusField {
        case baseURL
    }

    var body: some View {
        DashboardSettingsPage(tab: .systemsReader) {
            DashboardPageHeader(
                "Systems Reader",
                subtitle: "Save URLs, active browser tabs, clipboard links, and selections using your API key."
            )

            DashboardSettingsCard(
                anchor: .systemsReaderAccount,
                footer: "Generate a scoped sr_live_ API key on your Systems Reader Account page."
            ) {
                statusHeaderRow
                DashboardDivider()
                apiKeyRow
                DashboardDivider()
                gistlyKeyRow
                DashboardDivider()
                instanceURLRow
                DashboardDivider()
                defaultLocationRow
            }

            FeatureCommandsCard(owner: .systemsReader, anchor: .systemsReaderCommands)
        }
        .releasesFocusOnOutsideClick()
        .task {
            if let existingKey = core.systemsReaderService.apiKey {
                apiKeyInput = existingKey
            }
            if let existingGistly = core.systemsReaderService.gistlyAPIKey {
                gistlyKeyInput = existingGistly
            }
            baseURLInput = settings.systemsReaderBaseURL
        }
    }

    private var statusHeaderRow: some View {
        SettingsRow(
            title: "Systems Reader",
            subtitle: statusMessage ?? (core.systemsReaderService.hasAPIKey
                ? "API key stored in macOS Keychain."
                : "Add your sr_live_ API key to start saving articles."),
            anchor: .systemsReaderAccount
        ) {
            SettingsTabIcon(
                systemImage: "bookmark.fill",
                tint: DashboardPalette.rausch,
                size: Theme.Size.settingsRowIcon * 1.5
            )
        } trailing: {
            HStack(spacing: 8) {
                Button("Open Account") {
                    openAccountPage()
                }
                .buttonStyle(.brandSecondary(compact: true))

                Button(isTesting ? "Testing…" : "Test Connection") {
                    testConnection()
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(!core.systemsReaderService.hasAPIKey || isTesting)

                Button(isSyncingTranscripts ? "Syncing…" : "Sync Videos") {
                    syncVideos()
                }
                .buttonStyle(.brandSecondary(compact: true))
                .disabled(!core.systemsReaderService.hasAPIKey || isSyncingTranscripts)
            }
        }
    }

    private var apiKeyRow: some View {
        SettingsRow(
            title: "API Key",
            subtitle: core.systemsReaderService.hasAPIKey
                ? "Bearer token stored securely in macOS Keychain."
                : "Paste your sr_live_ token from Systems Reader."
        ) {
            EmptyView()
        } trailing: {
            HStack(spacing: 8) {
                RevealableSecureField(
                    title: String(localized: "API Key"),
                    text: $apiKeyInput,
                    prompt: Text("sr_live_...")
                )
                .frame(width: 210)

                Button(core.systemsReaderService.hasAPIKey ? "Update" : "Save") {
                    core.systemsReaderService.apiKey = apiKeyInput
                    statusMessage = "API key saved to Keychain."
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if core.systemsReaderService.hasAPIKey {
                    Button("Clear") {
                        core.systemsReaderService.apiKey = nil
                        apiKeyInput = ""
                        statusMessage = "API key removed."
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    private var gistlyKeyRow: some View {
        SettingsRow(
            title: "Gistly / Supadata Key",
            subtitle: core.systemsReaderService.hasGistlyAPIKey
                ? "Primary YouTube transcript API key stored in Keychain (falls back to yt-dlp)."
                : "Optional primary transcript API key. Falls back automatically to local yt-dlp."
        ) {
            EmptyView()
        } trailing: {
            HStack(spacing: 8) {
                RevealableSecureField(
                    title: String(localized: "Gistly Key"),
                    text: $gistlyKeyInput,
                    prompt: Text("Optional key")
                )
                .frame(width: 210)

                Button(core.systemsReaderService.hasGistlyAPIKey ? "Update" : "Save") {
                    core.systemsReaderService.gistlyAPIKey = gistlyKeyInput
                    statusMessage = "Gistly key saved to Keychain."
                }
                .buttonStyle(.brandSecondary(compact: true))
                .disabled(gistlyKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if core.systemsReaderService.hasGistlyAPIKey {
                    Button("Clear") {
                        core.systemsReaderService.gistlyAPIKey = nil
                        gistlyKeyInput = ""
                        statusMessage = "Gistly key removed."
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    private var instanceURLRow: some View {
        SettingsRow(
            title: "Instance URL",
            subtitle: "Base origin for /api/save requests."
        ) {
            EmptyView()
        } trailing: {
            HStack(spacing: 8) {
                TextField(SystemsReaderURLParser.defaultBaseURL, text: $baseURLInput)
                    .dashboardTextInput(isFocused: focusedField == .baseURL, compact: true)
                    .focused($focusedField, equals: .baseURL)
                    .frame(width: 220)
                    .onSubmit(applyBaseURL)

                Button("Save") {
                    applyBaseURL()
                }
                .buttonStyle(.brandSecondary(compact: true))
            }
        }
    }

    private var defaultLocationRow: some View {
        SettingsRow(
            title: "Default Save Location",
            subtitle: "Destination used when quick-saving links from clipboard, selection, or browser."
        ) {
            EmptyView()
        } trailing: {
            Picker(
                "",
                selection: Binding(
                    get: {
                        SystemsReaderSaveLocation(rawValue: settings.systemsReaderDefaultLocation) ?? .inbox
                    },
                    set: { settings.systemsReaderDefaultLocation = $0.rawValue }
                )
            ) {
                ForEach(SystemsReaderSaveLocation.allCases) { loc in
                    Text(loc.title).tag(loc)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 130)
        }
    }

    private func applyBaseURL() {
        guard let normalized = SystemsReaderURLParser.normalizedBaseURL(baseURLInput) else {
            statusMessage = SystemsReaderService.ServiceError.invalidBaseURL.localizedDescription
            return
        }
        settings.systemsReaderBaseURL = normalized.absoluteString
        baseURLInput = normalized.absoluteString
        statusMessage = "Saved instance URL."
    }

    private func openAccountPage() {
        let base = SystemsReaderURLParser.normalizedBaseURL(settings.systemsReaderBaseURL)
            ?? URL(string: SystemsReaderURLParser.defaultBaseURL)
        guard let url = base?.appendingPathComponent("account") else { return }
        NSWorkspace.shared.open(url)
    }

    private func testConnection() {
        isTesting = true
        statusMessage = nil
        Task {
            do {
                try await core.systemsReaderService.testConnection()
                statusMessage = "Connected and authenticated."
            } catch {
                statusMessage = error.localizedDescription
            }
            isTesting = false
        }
    }

    private func syncVideos() {
        isSyncingTranscripts = true
        statusMessage = nil
        Task {
            let count = await core.systemsReaderService.syncMissingYouTubeTranscripts(force: true)
            statusMessage = count > 0
                ? "Synced \(count) video transcript(s)."
                : "No missing video transcripts found."
            isSyncingTranscripts = false
        }
    }
}
