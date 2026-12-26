import SwiftUI

struct WidgetsSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(RootWidgetStore.self) private var store
    @Environment(SettingsNavigationState.self) private var navigation
    @State private var managingWidgets = false
    @State private var initialConfigureWidgetID: String?

    var body: some View {
        _ = settings.appThemePreset
        return DashboardSettingsPage(tab: .widgets) {
            DashboardPageHeader("Widgets")

            DashboardSettingsCard(
                anchor: .widgetsWidgets,
                trailingText: store.slots.isEmpty
                    ? String(localized: "Empty")
                    : String(localized: "\(store.slots.count) of \(WidgetRowLayoutEngine.maxSlots)")
            ) {
                DashboardLabeledRow {
                    SettingsRowTitle(.widgetsWidgets, "Show widgets")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { store.isEnabled },
                            set: { store.setWidgetsEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                    .disabled(store.slots.isEmpty)
                }
                .help("Layout stays saved when turned off.")
                .settingsEnabled(!store.slots.isEmpty)

                DashboardDivider()

                compactWidgetsRow

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.widgetsWidgets, "Manage Widgets")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    if !store.slots.isEmpty {
                        Text(activeSummary)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                } control: {
                    Button("Manage…") {
                        initialConfigureWidgetID = nil
                        managingWidgets = true
                    }
                    .buttonStyle(.brandPrimary(compact: true))
                }
            }

            FeatureCommandsCard(
                owner: .widgets,
                anchor: .widgetsCommands,
                excluding: [.hideWidgets, .showWidgets]
            )
        }
        .settingsEditorPanel(isPresented: $managingWidgets) {
            ManageWidgetsPanel(
                initialConfiguringID: initialConfigureWidgetID,
                onClose: {
                    initialConfigureWidgetID = nil
                    managingWidgets = false
                }
            )
        }
        .onChange(of: core.pendingManageWidgets, initial: true) { _, pending in
            guard pending else { return }
            initialConfigureWidgetID = core.pendingConfigureWidgetID
            core.pendingManageWidgets = false
            core.pendingConfigureWidgetID = nil
            managingWidgets = true
        }
    }

    private var compactWidgetsRow: some View {
        @Bindable var settings = settings
        return DashboardLabeledRow {
            VStack(alignment: .leading, spacing: 2) {
                SettingsRowTitle(.widgetsWidgets, "Show Widgets in Compact Mode")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                    .opacity(settings.compactMode ? 1 : 0.45)
                if !settings.compactMode {
                    Button("Enable Compact in Appearance") {
                        navigation.select(
                            .appearance,
                            revealing: .row(.appearanceAppearance, String(localized: "Window mode")))
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        } control: {
            Toggle("", isOn: $settings.showWidgetsInCompactMode)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .settingsEnabled(settings.compactMode)
        }
        .help("Replaces shortcut buttons while search is empty.")
    }

    private var activeSummary: String {
        store.slots.map { slot in
            switch slot.descriptor {
            case .builtIn(let kind):
                return kind.title
            case .extensionWidget(let extName, let widgetName):
                return core.extensions.extensionNamed(extName)?
                    .widget(named: widgetName)?.title ?? widgetName
            }
        }.joined(separator: " · ")
    }
}
