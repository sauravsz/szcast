import SwiftUI

private enum WindowManagementTab: String, CaseIterable, Identifiable {
    case optionsAndPresets = "Options & Presets"
    case layoutsAndRooms = "Layouts & Rooms"
    case shortcutsAndSizes = "Shortcuts & Sizes"

    var id: Self { self }
}

struct WindowManagementSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppCore.self) private var core
    @Environment(SettingsNavigationState.self) private var navigation
    @State private var selectedTab: WindowManagementTab = .optionsAndPresets
    @State private var editor: WindowLayoutEditRequest?
    @State private var pendingDeletion: WindowLayout?
    @State private var customSizeEdit: CustomWindowSizeEditRequest?
    @State private var chosenPreset: WindowShortcutPreset?

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .windowManagement) {
            DashboardPageHeader(
                "Window Management",
                subtitle: "Snap, resize, build multi-window layouts, and manage project rooms."
            )

            DashboardFeatureSwitchCard(
                anchor: .windowManagementWindowManagement,
                enableTitle: "Enable window management",
                enableSubtitle: "Moves the last window you used. Needs Accessibility.",
                isEnabled: $settings.windowManagementEnabled,
                showsInLauncher: $settings.windowManagementShowInLauncher,
                showsIcon: true,
                showsHeader: false
            )

            tabBar

            Group {
                switch selectedTab {
                case .optionsAndPresets:
                    options
                    FeatureCommandsCard(
                        owner: .windowManagement, anchor: .windowManagementLayoutCommands)
                case .layoutsAndRooms:
                    WindowLayoutsSection(
                        onEdit: { editor = WindowLayoutEditRequest(layout: $0) },
                        onDelete: { pendingDeletion = $0 })
                    RoomsSection()
                case .shortcutsAndSizes:
                    CustomWindowSizesSection(onEdit: {
                        customSizeEdit = CustomWindowSizeEditRequest(size: $0)
                    })
                    commands
                }
            }
            .settingsEnabled(settings.windowManagementEnabled)
        }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            guard let anchor = request?.target.anchor, anchor.tab == .windowManagement else { return }
            switch anchor {
            case .windowManagementOptions, .windowManagementLayoutCommands, .windowManagementWindowManagement:
                selectedTab = .optionsAndPresets
            case .windowManagementLayouts, .windowManagementRooms:
                selectedTab = .layoutsAndRooms
            case .windowManagementCustomSizes:
                selectedTab = .shortcutsAndSizes
            default:
                break
            }
        }
        .settingsEditorPanel(item: $editor) { request in
            WindowLayoutEditorPanel(request: request)
        }
        .onChange(of: core.pendingWindowLayoutEdit?.id, initial: true) { _, _ in
            guard let request = core.pendingWindowLayoutEdit else { return }
            selectedTab = .layoutsAndRooms
            editor = request
            core.pendingWindowLayoutEdit = nil
        }
        .settingsEditorPanel(item: $customSizeEdit) { request in
            CustomWindowSizeEditorPanel(request: request)
        }
        .alert(item: $pendingDeletion) { layout in
            Alert(
                title: Text("Delete \u{201C}\(layout.name)\u{201D}?"),
                message: Text("Its global shortcut and launcher references go with it."),
                primaryButton: .destructive(Text("Delete")) {
                    core.windowLayoutCoordinator.deleteWindowLayout(id: layout.id)
                },
                secondaryButton: .cancel())
        }
    }

    private var tabBar: some View {
        HStack(spacing: 20) {
            ForEach(WindowManagementTab.allCases) { tab in
                DashboardUnderlineTab(
                    title: tab.rawValue,
                    isSelected: selectedTab == tab
                ) {
                    withAnimation(DashboardCardMotion.gentle) {
                        selectedTab = tab
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            DashboardDivider()
        }
    }

    private var options: some View {
        @Bindable var settings = settings
        return DashboardSettingsCard(anchor: .windowManagementOptions) {
            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementOptions, "Cycling")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(settings.windowCycle.detail)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $settings.windowCycle) {
                    ForEach(WindowCycle.allCases) { cycle in
                        Text(cycle.title).tag(cycle)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementOptions, "Gap between windows")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Between tiled windows and screen edges.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("\(settings.windowGap) pt")
                        .monospacedDigit()
                        .foregroundStyle(DashboardPalette.muted)
                    Stepper(
                        "Gap between windows", value: $settings.windowGap,
                        in: WindowPlacementEngine.gapRange, step: 2
                    )
                    .labelsHidden()
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementOptions, "Wrap around displays")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Moving past the last display returns to the first.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.windowWrapsDisplays)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementOptions, "Keep aspect ratio")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Off keeps a window's size when it moves to another display.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.windowKeepsProportions)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementOptions, "Shortcut preset")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Fills in another app's shortcuts. Others stay as they are.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: Theme.Spacing.sm) {
                    Picker("Shortcut preset", selection: $chosenPreset) {
                        Text("Choose…").tag(WindowShortcutPreset?.none)
                        ForEach(WindowShortcutPreset.allCases) { preset in
                            Text(preset.title).tag(Optional(preset))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("Apply") {
                        guard let chosenPreset else { return }
                        Task { await core.windowShortcutPresetCoordinator.apply(chosenPreset) }
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                    // Live bindings decide, so one edit to an applied preset re-enables it.
                    .disabled(
                        chosenPreset == nil
                            || chosenPreset == core.windowShortcutPresetCoordinator.matchingPreset)
                }
            }
        }
    }

    /// One spec table card per catalog group.
    private var commands: some View {
        ForEach(WindowCommandCatalog.grouped(), id: \.group) { section in
            DashboardSettingsCard(
                title: LocalizedStringResource(stringLiteral: section.group.title),
                trailingText: "\(section.commands.count)",
                padding: 16,
                spacing: 0
            ) {
                ForEach(Array(section.commands.enumerated()), id: \.element.id) { index, command in
                    if index > 0 {
                        DashboardDivider()
                            .padding(.vertical, 6)
                    }
                    WindowCommandSettingsRow(
                        command: command, showsInLauncher: settings.windowManagementShowInLauncher)
                }
            }
        }
    }
}

private struct WindowCommandSettingsRow: View {
    let command: WindowCommand
    let showsInLauncher: Bool
    @Environment(VisibilityStore.self) private var visibility

    var body: some View {
        let entry = AppEntry(command)
        let isVisible = visibility.isItemVisible(entry)
        SettingsRow(title: command.name) {
            Image(systemName: command.sfSymbol)
        } trailing: {
            // The ranker never sees a hidden entry, so typing here would match nothing.
            AliasField(entry: entry)
                .settingsEnabled(showsInLauncher && isVisible)

            ShortcutRecorder(action: .windowCommand(id: command.id))

            Toggle(
                "", isOn: Binding(get: { isVisible }, set: { visibility.setItemVisible($0, for: entry) })
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .tint(DashboardPalette.switchTint)
            .launcherVisibilityHelp()
            .accessibilityLabel("Show \(command.name) in launcher")
        }
    }
}
