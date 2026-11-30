import SwiftUI

struct MCPSettingsSection: View {
    @Environment(MCPCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var appSettings
    @Environment(MCPSettingsStore.self) private var store
    @State private var editor: MCPServerEditorTarget?
    @State private var pendingRemoval: MCPServer?
    @State private var removalError: String?

    var body: some View {
        @Bindable var appSettings = appSettings
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .aiMCPServers,
                trailingText: appSettings.mcpEnabled
                    ? "\(store.servers.count) servers"
                    : String(localized: "Disabled")
            )

            VStack(alignment: .leading, spacing: 14) {
                DashboardToggleRow(
                    isOn: $appSettings.mcpEnabled,
                    subtitle: String(localized: "Type @slug to address one server. A chat asks before its first tool call.")
                ) {
                    SettingsRowTitle(.aiMCPServers, "Enable MCP servers")
                }

                Group {
                    Divider().overlay(DashboardPalette.hairline)

                    if store.servers.isEmpty {
                        Text("No MCP servers yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.muted)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(store.servers) { server in
                                MCPServerRow(
                                    server: server,
                                    status: coordinator.status(of: server.id),
                                    onEdit: { editor = MCPServerEditorTarget(server: server, isNew: false) },
                                    onRemove: { pendingRemoval = server }
                                )
                            }
                        }
                    }

                    HStack {
                        DashboardPrimaryPillButton(
                            action: { editor = MCPServerEditorTarget(server: MCPServer(), isNew: true) }
                        ) {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                SettingsRowTitle(.aiMCPServers, "Add MCP Server")
                            }
                        }
                        Spacer()
                    }
                }
                .settingsEnabled(appSettings.mcpEnabled)

                if let removalError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DashboardPalette.rausch)
                        Text(removalError)
                            .font(.system(size: 12))
                            .foregroundStyle(DashboardPalette.ink)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DashboardPalette.rauschSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
        .settingsEditorPanel(item: $editor) { target in
            MCPServerEditor(target: target, onSave: save, onCancel: { editor = nil })
        }
        .confirmationDialog(
            pendingRemoval.map { String(localized: "Remove \($0.title)?") }
                ?? String(localized: "Remove this server?"),
            isPresented: removalBinding, presenting: pendingRemoval
        ) { server in
            Button("Remove", role: .destructive) { remove(server) }
        } message: { _ in
            Text("Its tools stop being offered, and its stored credentials are deleted.")
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    /// A returned message is shown in the panel; nil closes it.
    private func save(_ server: MCPServer, _ secrets: MCPSecretStore.Secrets) -> String? {
        do {
            try coordinator.save(server, secrets: secrets)
        } catch {
            return String(localized: "The credentials could not be saved to your login Keychain.")
        }
        editor = nil
        return nil
    }

    private func remove(_ server: MCPServer) {
        pendingRemoval = nil
        do {
            try coordinator.remove(server.id)
            removalError = nil
        } catch {
            removalError = String(
                localized: """
                    \(server.title) was kept: its credentials could not be removed from your login \
                    Keychain.
                    """)
        }
    }
}

private struct MCPServerRow: View {
    let server: MCPServer
    let status: MCPServerStatus
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onEdit) {
                HStack(spacing: 10) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DashboardPalette.surfaceCard)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("@\(server.slug) · \(server.transport.summary)")
                            .font(.system(size: 11))
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    DashboardStatusBadge(
                        text: server.isEnabled ? status.label : String(localized: "Disabled"),
                        style: badgeStyle
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                DashboardCircleIconButton(systemImage: "pencil", helpText: "Edit \(server.title)", action: onEdit)
                DashboardCircleIconButton(
                    systemImage: "trash",
                    helpText: "Remove \(server.title)",
                    tint: DashboardPalette.rausch,
                    action: onRemove
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var badgeStyle: DashboardStatusBadge.Style {
        guard server.isEnabled else { return .neutral }
        switch status {
        case .ready: return .greenSoft
        case .connecting, .signInRequired: return .amberSoft
        case .failed: return .rauschSoft
        case .stopped: return .neutral
        }
    }
}
