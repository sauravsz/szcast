import SwiftUI

struct CommandsSettingsView: View {
    @Environment(CustomCommandStore.self) private var store
    @Environment(CustomCommandCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .commands) {
            DashboardPageHeader("Commands")

            DashboardSettingsCard(anchor: .commandsLaunchShortcut) {
                SettingsRow(title: "Launch szcast", anchor: .commandsLaunchShortcut) {
                    ShortcutRecorder(action: .togglePalette)
                }
            }

            SuggestedHotKeysSection()

            LauncherCategorySwitchSection(
                kind: .command, anchor: .commandsCommands, title: "Enable Commands")

            LauncherItemsSection(
                kind: .command,
                anchor: .commandsCommands,
                searchPrompt: "Search commands…",
                emptyMessage: LocalizedStringResource("commands-empty", defaultValue: "Nothing here yet."))

            ExtensionCommandsSettingsSection()

            DashboardFeatureSwitchCard(
                anchor: .commandsCustomCommands,
                enableTitle: "Enable custom commands",
                isEnabled: $settings.customCommandsEnabled,
                showsInLauncher: $settings.customCommandsShowInLauncher
            )
            .help("Runs as you in /bin/zsh or a #! interpreter. Use full executable paths.")

            WorkflowLibrary(commands: store.commands.filter { $0.workflow != nil })

            DashboardSettingsCard(
                title: "Custom Script Commands",
                trailingText: "\(sortedCommands.count)"
            ) {
                ForEach(Array(CommandCatalog.entries(ownedBy: .commands).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        DashboardDivider()
                    }
                    FeatureCommandRow(entry: entry, anchor: .commandsCustomCommands)
                }

                DashboardDivider()

                if sortedCommands.isEmpty {
                    Text("No custom commands yet.")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                } else {
                    ForEach(Array(sortedCommands.enumerated()), id: \.element.id) { index, command in
                        if index > 0 {
                            DashboardDivider()
                        }
                        CustomCommandSettingsRow(
                            command: command,
                            showsInLauncher: settings.customCommandsShowInLauncher,
                            isEnabled: Binding(
                                get: { command.isEnabled },
                                set: {
                                    coordinator.setCustomCommandEnabled(
                                        $0, id: command.id)
                                }),
                            onEdit: { coordinator.editCustomCommand(command) },
                            onDelete: { Task { await coordinator.deleteCustomCommand(id: command.id) } },
                            anchor: .commandsCustomCommands)
                    }
                }

                DashboardDivider()

                HStack(spacing: 10) {
                    Button {
                        coordinator.editCustomCommand(nil)
                    } label: {
                        SettingsRowTitle(.commandsCustomCommands, "Add Custom Command")
                    }
                    .buttonStyle(.brandPrimary(compact: true))

                    Button {
                        Task { await coordinator.importScriptDirectory() }
                    } label: {
                        SettingsRowTitle(.commandsCustomCommands, "Import Raycast Scripts")
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    .help("Reads a folder of Raycast script commands.")
                }
            }
            .settingsEnabled(settings.customCommandsEnabled)
        }
        .releasesFocusOnOutsideClick()
    }

    private var sortedCommands: [CustomCommand] {
        store.commands.filter { $0.workflow == nil }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

private struct SuggestedHotKeysSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppIndex.self) private var appIndex
    @Environment(HotKeyManager.self) private var hotKeys

    private var suggestions: [SuggestedHotKey] {
        var candidates: [SuggestedHotKeyCandidate] = []
        var boundActions = Set<HotKeyAction>()
        for entry in appIndex.apps {
            guard let action = entry.hotKeyAction else { continue }
            if hotKeys.binding(for: action) != nil {
                boundActions.insert(action)
                continue
            }
            candidates.append(
                SuggestedHotKeyCandidate(
                    id: entry.id,
                    title: entry.name,
                    entryKey: entry.preferenceKey,
                    action: action))
        }
        return SuggestedHotKeys.rank(
            candidates: candidates,
            visits: core.launcherRanking.visits,
            boundActions: boundActions,
            limit: 6)
    }

    var body: some View {
        let items = suggestions
        DashboardSettingsCard(anchor: .commandsSuggestedShortcuts) {
            if items.isEmpty {
                SettingsRowTitle(.commandsSuggestedShortcuts, "Use commands more to see suggestions.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        DashboardDivider()
                    }
                    SettingsRow(title: item.title) {
                        ShortcutRecorder(action: item.action)
                    }
                }
            }
        }
    }
}

struct CustomCommandSettingsRow: View {
    let command: CustomCommand
    let showsInLauncher: Bool
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    var anchor: SettingsAnchor?

    var body: some View {
        let subtitle = command.workflow.map { String(localized: "Workflow · \($0.count) steps") } ?? command.command
        SettingsRow(title: command.name, subtitle: subtitle, anchor: anchor) {
            Image(systemName: command.symbol)
        } trailing: {
            if !command.showsInRootSearch {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.secondary)
                    .help("Hidden from root search")
            }

            // An alias only reaches the ranker through the launcher slice, so it dims with it.
            AliasField(key: command.entryID, name: command.name)
                .settingsEnabled(command.isEnabled && showsInLauncher && command.showsInRootSearch)

            // A disabled command's shortcut fires into the funnel's refusal, so it dims too.
            ShortcutRecorder(action: .customCommand(id: command.id))
                .settingsEnabled(command.isEnabled)

            if command.workflow != nil {
                WorkflowRunButton(command: command)
            }

            Button(action: onEdit) {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .help("Edit")
            .accessibilityLabel("Edit \(command.name)")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(DashboardPalette.errorText)
            }
            .buttonStyle(.plain)
            .help("Delete")
            .accessibilityLabel("Delete \(command.name)")

            Toggle("", isOn: $isEnabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
                .help("Enabled")
                .accessibilityLabel("Enable \(command.name)")
        }
    }
}

private struct ExtensionCommandsSettingsSection: View {
    @Environment(AppIndex.self) private var appIndex
    @Environment(VisibilityStore.self) private var visibility
    @State private var query = ""

    private var entries: [AppEntry] {
        let scoped = appIndex.apps.filter { $0.kind == .extensionCommand }
        guard !query.isEmpty else { return scoped }
        let matched = Set(appIndex.matches(query).map(\.id))
        return scoped.filter { matched.contains($0.id) }
    }

    var body: some View {
        DashboardSettingsCard(
            title: "Extension Commands",
            trailingText: entries.isEmpty ? nil : "\(entries.count)"
        ) {
            if appIndex.apps.contains(where: { $0.kind == .extensionCommand }) {
                DashboardSearchPill(
                    "Search extension commands…",
                    text: $query,
                    clearAccessibilityLabel: String(localized: "Clear extension command search")
                )
                DashboardDivider()
                LauncherItemsList(
                    entries: entries,
                    query: query,
                    isEnabled: visibility.isKindEnabled(.extensionCommand),
                    emptyMessage: LocalizedStringResource("No extension commands found.")
                )
            } else {
                Text("No extension commands installed yet. Install extensions from the Extensions tab.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }
}
