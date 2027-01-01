import SwiftUI

struct CommandsSettingsView: View {
    @Environment(CustomCommandStore.self) private var store
    @Environment(CustomCommandCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings

    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(\.isEmbeddedInTabbedSettings) private var isEmbedded
    @State private var section: SettingsTab = .commands
    @State private var showsAppleShortcuts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !isEmbedded {
                DashboardPageHeader("Commands")
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
            }
            HStack(spacing: 18) {
                ForEach(
                    [
                        (SettingsTab.commands, String(localized: "szcast Commands")),
                        (SettingsTab.systemActions, String(localized: "System Actions")),
                        (SettingsTab.systemSettings, String(localized: "System Settings"))
                    ],
                    id: \.0
                ) { tab, title in
                    DashboardUnderlineTab(
                        title: title,
                        isSelected: section == tab
                    ) {
                        withAnimation(DashboardCardMotion.gentle) {
                            section = tab
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .overlay(alignment: .bottom) {
                DashboardDivider()
            }
            .padding(.horizontal, 24)
            .padding(.top, isEmbedded ? 16 : 0)

            DashboardSettingsPage(tab: .commands) {
                switch section {
                case .systemActions: SystemActionsSettingsView()
                case .systemSettings: SystemSettingsSettingsView()
                default: szcastCommands
                }
            }
        }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            guard let anchor = request?.target.anchor, anchor.tab == .commands else { return }
            switch anchor {
            case .systemActionsSystemActions: section = .systemActions
            case .systemSettingsSystemSettings: section = .systemSettings
            case .appleShortcutsAppleShortcuts, .appleShortcutsShortcuts:
                section = .commands
                showsAppleShortcuts = true
            default: section = .commands
            }
        }
        .releasesFocusOnOutsideClick()
    }

    private var szcastCommands: some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 20) {
            LauncherCategorySwitchSection(
                kind: .command, anchor: .commandsCommands, title: "Enable Commands")

            LauncherItemsSection(
                kind: .command,
                anchor: .commandsCommands,
                searchPrompt: "Search commands…",
                emptyMessage: LocalizedStringResource("commands-empty", defaultValue: "Nothing here yet."))

            DisclosureGroup(isExpanded: $showsAppleShortcuts) {
                AppleShortcutsSettingsView()
                    .padding(.top, 10)
            } label: {
                Text("Apple Shortcuts")
                    .dashboardFont(size: 16, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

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
    }

    private var sortedCommands: [CustomCommand] {
        store.commands.filter { $0.workflow == nil }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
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
