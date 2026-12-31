import SwiftUI

extension ModelLibrarySettingsView {
    // MARK: - Section 3: BYOK & Routing

    var byokAndRoutingSection: some View {
        let byokConnections = filteredBYOKConnections

        return VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(
                anchor: .modelLibraryAIModels,
                trailingText: byokBentoTitle
            )

            VStack(alignment: .leading, spacing: 14) {
                SettingsRowTitle(.modelLibraryAIModels, "Bring Your Own Key (BYOK)")
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)

                HStack(spacing: 8) {
                    quickBYOKTile("OpenAI", kind: .openAI)
                    quickBYOKTile("Gemini", kind: .gemini)
                    quickBYOKTile("Groq", kind: .groq)
                    quickBYOKTile("Custom URL", kind: .openAICompatible)
                }

                if !byokConnections.isEmpty {
                    Divider().overlay(DashboardPalette.hairline)
                    VStack(spacing: 8) {
                        ForEach(byokConnections) { connection in
                            byokConnectionRow(connection)
                        }
                    }
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)

            VStack(alignment: .leading, spacing: 14) {
                AIModelSelectionRows(
                    selection: aiSettings.defaultModel,
                    usesSplitRows: true,
                    select: { $0.map(aiSettings.select) },
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Default model")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                AIModelSelectionRows(
                    selection: quickActionSettings.model,
                    usesSplitRows: true,
                    select: quickActionSettings.select,
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Quick Actions model")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                            .help("Default unless a Quick Action overrides it.")
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Quick Actions reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                DictationCleanupModelRows(
                    usesSplitRows: true,
                    modelLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Dictation cleanup model")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.modelLibraryAIModels, "Cleanup reasoning effort")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                Divider().overlay(DashboardPalette.hairline)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsRowTitle(.modelLibraryAIModels, "Providers")
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(providerSummary)
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    DashboardSecondaryPillButton("Manage All…") { providersPresented = true }
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)
        }
    }

    private func quickBYOKTile(_ title: String, kind: AIProviderKind) -> some View {
        let icon = AIModelOption.icon(for: kind)
        return Button {
            byokEditor = AIConnectionEditorTarget(
                connection: AIConnection(provider: kind),
                hasStoredKey: false,
                headers: [:],
                isNew: true
            )
        } label: {
            VStack(spacing: 6) {
                MenuIconImage(icon: icon, edge: 16)
                    .foregroundStyle(DashboardPalette.ink)
                Text(title)
                    .dashboardFont(size: 11, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(DashboardPalette.surfaceSoft)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func byokConnectionRow(_ connection: AIConnection) -> some View {
        let hasKey = byokKeyStatuses[connection.id] == true
        let icon = AIModelOption.icon(
            for: connection.provider, model: connection.models.first ?? ""
        )
        let modelCount = connection.models.count
        let countText = modelCount == 1
            ? String(localized: "1 model")
            : String(localized: "\(modelCount) models")

        HStack(spacing: 10) {
            Button {
                openBYOKEditor(for: connection)
            } label: {
                HStack(spacing: 10) {
                    MenuIconImage(icon: icon, edge: 16)
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection.title)
                            .dashboardFont(size: 13, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(countText)
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    DashboardStatusBadge(
                        text: hasKey ? "Ready" : "No Key",
                        style: hasKey ? .greenSoft : .neutral,
                        backgroundOverride: hasKey ? nil : DashboardPalette.surfaceCard
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Edit \(connection.title)"))

            DashboardCircleIconButton(systemImage: "trash", helpText: "Remove \(connection.title)") {
                pendingRemoval = connection
            }
            .accessibilityLabel(String(localized: "Remove \(connection.title)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
