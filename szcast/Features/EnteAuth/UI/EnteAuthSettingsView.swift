import AppKit
import SwiftUI

struct EnteAuthSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var store = EnteAuthStore()
    @State private var exportPath: String = ""
    @State private var importStatus: String?
    @State private var showingManualInputSheet = false
    @State private var manualText = ""

    var body: some View {
        DashboardSettingsPage(tab: .enteAuth) {
            DashboardPageHeader(
                "Ente Auth (2FA)",
                subtitle: "Offline RFC 6238 TOTP authenticator with encrypted local storage."
            )

            DashboardSettingsCard(anchor: .enteAuthEnteAuth) {
                SettingsRow(
                    title: "Ente Auth 2FA Authenticator",
                    subtitle: "Offline RFC 6238 TOTP generator. Auto-loads accounts and generates 6-digit codes."
                ) {
                    SettingsTabIcon(
                        systemImage: "key.fill",
                        tint: DashboardPalette.ink,
                        size: Theme.Size.settingsRowIcon * 1.5
                    )
                } trailing: {
                    Button("Paste URI…") {
                        showingManualInputSheet = true
                    }
                    .buttonStyle(.airbnbSecondary(compact: true))
                }

                DashboardDivider()

                SettingsRow(
                    title: "Export file",
                    subtitle: exportPath.isEmpty ? "No export file selected" : exportPath
                ) {
                    Button("Browse…") {
                        browseForExport()
                    }
                    .buttonStyle(.airbnbSecondary(compact: true))
                }

                DashboardDivider()

                SettingsRow(
                    title: "Import secrets",
                    subtitle: importStatus ?? "Import accounts from decrypted ente_auth.txt file."
                ) {
                    Button("Import / Refresh") {
                        let url = exportPath.isEmpty ? nil : URL(fileURLWithPath: exportPath)
                        let res = store.importSecrets(from: url)
                        importStatus = res.message
                        store.loadAccounts()
                    }
                    .buttonStyle(.airbnbInk(compact: true))
                }
            }

            FeatureCommandsCard(owner: .enteAuth, anchor: .enteAuthCommands)

            DashboardSettingsCard(
                anchor: .enteAuthAccounts,
                trailingText: store.accounts.isEmpty ? nil : "\(store.accounts.count)",
                footer: "Data is stored encrypted with owner-only (0600) permissions in Application Support/szcast/EnteAuth."
            ) {
                if store.accounts.isEmpty {
                    Text("No 2FA accounts imported yet.")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 {
                            DashboardDivider()
                        }
                        SettingsRow(
                            title: account.issuer,
                            subtitle: account.username
                        ) {
                            Image(systemName: "person.badge.key.fill")
                                .foregroundStyle(DashboardPalette.ink)
                                .frame(width: SettingsListMetrics.iconSize)
                        } trailing: {
                            Text("\(account.digits) digits · \(account.period)s")
                                .font(.caption.monospaced())
                                .foregroundStyle(DashboardPalette.muted)
                                .padding(.trailing, 8)
                            Button(role: .destructive) {
                                store.deleteAccount(id: account.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(DashboardPalette.errorText)
                            }
                            .buttonStyle(.plain)
                            .help("Delete account")
                        }
                    }
                }
            }
        }
        .task {
            store.loadAccounts()
            if let detected = store.findExportFile() {
                exportPath = detected.path
            }
        }
        .sheet(isPresented: $showingManualInputSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Import otpauth:// URIs")
                    .dashboardFont(size: 18, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Paste one or more otpauth://totp/ URIs exported from your authenticator.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)

                TextEditor(text: $manualText)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(width: 440, height: 180)
                    .background(DashboardPalette.surfaceSoft)
                    .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                            .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                    )

                HStack {
                    Spacer()
                    Button("Cancel") {
                        showingManualInputSheet = false
                        manualText = ""
                    }
                    .buttonStyle(.airbnbSecondary)
                    Button("Import") {
                        let lines = manualText.components(separatedBy: .newlines)
                        var count = 0
                        for line in lines {
                            if let acc = EnteAuthStore.parseOTPAuthURI(line) {
                                store.addAccount(acc)
                                count += 1
                            }
                        }
                        importStatus = "Imported \(count) account(s)."
                        store.loadAccounts()
                        showingManualInputSheet = false
                        manualText = ""
                    }
                    .buttonStyle(.airbnbInk)
                }
            }
            .padding(Theme.Spacing.xl)
            .background(DashboardPalette.surfaceCard)
        }
    }

    private func browseForExport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText]
        panel.prompt = "Choose Export File"

        if panel.runModal() == .OK, let url = panel.url {
            exportPath = url.path
            let res = store.importSecrets(from: url)
            importStatus = res.message
            store.loadAccounts()
        }
    }
}
