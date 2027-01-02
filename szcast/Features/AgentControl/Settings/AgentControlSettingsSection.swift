import AppKit
import SwiftUI
import SzcastAgentControlCore

struct AgentControlSettingsSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var copiedNotice: String?

    private var channel: AgentControlChannel {
        #if DEBUG
        .dev
        #else
        .release
        #endif
    }

    private var socketPath: String {
        (try? AgentControlPaths.socketURL(for: channel).path) ?? "Unavailable"
    }

    private var isListening: Bool {
        core.agentControlBridge?.isRunning == true
    }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard(anchor: .generalGeneral, showsHeader: false) {
            DashboardLabeledRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agent CLI (szcast-cli)")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Allow local agents like Claude Code, Codex, and Pi to query szcast via an owner-only socket.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }
            } control: {
                HStack(spacing: 10) {
                    DashboardStatusBadge(
                        text: isListening ? "Listening" : "Off",
                        style: isListening ? .greenSoft : .neutral
                    )
                    Toggle("", isOn: $settings.agentControlEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                        .accessibilityLabel("Enable Agent CLI")
                }
            }

            if let error = core.agentControlStatusError, !error.isEmpty {
                DashboardDivider()
                Text(error)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(.red)
            }

            if settings.agentControlEnabled {
                DashboardDivider()
                permissionRow("Allow read actions", binding: $settings.agentControlAllowRead)
                DashboardDivider()
                permissionRow("Allow write actions (Phase 4)", binding: $settings.agentControlAllowWrite)
                DashboardDivider()
                permissionRow("Allow UI & external actions (Phase 4)", binding: $settings.agentControlAllowUIActions)
                DashboardDivider()
                permissionRow("Allow AI prompts (Phase 4)", binding: $settings.agentControlAllowAI)
                DashboardDivider()
                permissionRow("Write audit log (0600 JSONL)", binding: $settings.agentControlAuditLogEnabled)

                DashboardDivider()
                DashboardLabeledRow {
                    Text(verbatim: socketPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } control: {
                    HStack(spacing: 8) {
                        DashboardSecondaryPillButton("Copy Path") {
                            copyToPasteboard(socketPath, label: "Socket path copied")
                        }
                        DashboardSecondaryPillButton("Copy Setup") {
                            let helper = Bundle.main.bundleURL
                                .appendingPathComponent("Contents/Helpers/szcast-cli").path
                            let snippet = "ln -sf \"\(helper)\" ~/.local/bin/szcast-cli && szcast-cli status --json"
                            copyToPasteboard(snippet, label: "Setup command copied")
                        }
                    }
                }

                if let copiedNotice {
                    Text(copiedNotice)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                let recent = core.agentControlBridge?.recentAuditEntries(limit: 20) ?? []
                if !recent.isEmpty {
                    DashboardDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Recent requests")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize, weight: .semibold)
                            .foregroundStyle(DashboardPalette.muted)
                        ForEach(Array(recent.enumerated()), id: \.offset) { _, entry in
                            HStack(spacing: 8) {
                                Text(verbatim: entry.command)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(DashboardPalette.ink)
                                Spacer()
                                Text(verbatim: entry.ok ? "ok" : (entry.errorCode?.rawValue ?? "err"))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(entry.ok ? DashboardPalette.muted : .red)
                                Text(verbatim: "\(entry.durationMs)ms")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    private func permissionRow(_ title: String, binding: Binding<Bool>) -> some View {
        DashboardLabeledRow {
            Text(title)
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .regular)
                .foregroundStyle(DashboardPalette.ink)
        } control: {
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .accessibilityLabel(title)
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedNotice = label
    }
}
