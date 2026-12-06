import AppKit
import SwiftUI

struct DuckDuckGoEmailSettingsView: View {
    @Environment(AppCore.self) private var core
    @State private var tokenInput = ""
    @State private var statusMessage: String?
    @State private var isGenerating = false
    @FocusState private var tokenFocused: Bool

    private var service: DuckDuckGoEmailService { core.duckDuckGoEmailService }

    var body: some View {
        DashboardSettingsPage(tab: .duckDuckGoEmail) {
            DashboardPageHeader(
                "DuckDuckGo Email",
                subtitle: "Generate private @duck.com forwarding addresses that strip tracker scripts."
            )

            DashboardSettingsCard(
                anchor: .duckDuckGoEmailAccount,
                footer: "Log into duckduckgo.com/email in your browser, open Network inspector, and copy the Bearer token."
            ) {
                SettingsRow(
                    title: "DuckDuckGo Email Protection",
                    subtitle: "Generate private @duck.com forwarding addresses that strip tracker scripts."
                ) {
                    SettingsTabIcon(
                        systemImage: "envelope.badge.shield.half.filled",
                        tint: DashboardPalette.rausch,
                        size: Theme.Size.settingsRowIcon * 1.5
                    )
                } trailing: {
                    Button(isGenerating ? "Generating…" : "Generate Test") {
                        generateTestAlias()
                    }
                    .buttonStyle(.brandSecondary)
                    .disabled(!service.hasToken || isGenerating)
                }

                DashboardDivider()

                SettingsRow(
                    title: "Bearer Token",
                    subtitle: statusMessage
                        ?? (service.hasToken
                            ? "Configured in macOS Keychain."
                            : "Paste your Bearer token from duckduckgo.com/email.")
                ) {
                    HStack(spacing: 8) {
                        SecureField("Bearer token", text: $tokenInput)
                            .dashboardTextInput(isFocused: tokenFocused, compact: true)
                            .focused($tokenFocused)
                            .frame(width: 200)

                        Button(service.hasToken ? "Update" : "Save") {
                            service.token = tokenInput
                            tokenInput = service.token ?? ""
                            statusMessage = service.hasToken ? "Saved to Keychain." : nil
                        }
                        .buttonStyle(.brandPrimary(compact: true))
                        .disabled(DuckDuckGoEmailService.normalizeToken(tokenInput) == nil)

                        if service.hasToken {
                            Button("Clear") {
                                service.token = nil
                                tokenInput = ""
                                statusMessage = "Removed."
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                    }
                }
            }

            FeatureCommandsCard(owner: .duckDuckGoEmail, anchor: .duckDuckGoEmailCommands)
        }
        .releasesFocusOnOutsideClick()
        .task {
            if let saved = service.token {
                tokenInput = saved
            }
        }
    }

    private func generateTestAlias() {
        isGenerating = true
        statusMessage = nil
        Task {
            do {
                let address = try await service.generateAlias()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(address, forType: .string)
                statusMessage = "Created and copied: \(address)"
            } catch {
                statusMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }
}
